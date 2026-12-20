#![allow(dead_code)]

use std::path::Path;

pub const APP_VERSION: &str = "1.1.0";
pub const AUTOSTART_ARG: &str = "--autostart";

pub const REG_RUN_PATH: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
pub const REG_RUN_VALUE: &str = "MacLink";
pub const REG_APP_PATH: &str = r"Software\MacLink";
pub const REG_PROMPTED_VALUE: &str = "StartupPrompted";
pub const REG_UNINSTALL_PATH: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\MacLink";
pub const REG_PERSONALIZE_PATH: &str =
    r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";

pub mod helpers {
    use super::*;

    /// Removes Windows extended-length verbatim path prefix (`\\?\`) if present.
    pub fn strip_verbatim_prefix(raw: &str) -> String {
        if let Some(rest) = raw.strip_prefix(r"\\?\UNC\") {
            format!(r"\\{rest}")
        } else if let Some(rest) = raw.strip_prefix(r"\\?\") {
            rest.to_string()
        } else {
            raw.to_string()
        }
    }

    /// Formats the HKCU Run command string for MacLink autostart.
    pub fn format_startup_command(exe_path: &Path) -> String {
        let cleaned = strip_verbatim_prefix(&exe_path.to_string_lossy());
        format!("\"{cleaned}\" {AUTOSTART_ARG}")
    }

    /// Returns true if launched automatically by Windows at sign-in (`--autostart`).
    pub fn has_autostart_arg<I, S>(args: I) -> bool
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        args.into_iter().any(|a| {
            let s = a.as_ref().trim();
            s.eq_ignore_ascii_case(AUTOSTART_ARG) || s.eq_ignore_ascii_case("--startup")
        })
    }

    /// Returns true if silent uninstall flag (`/S`, `--silent`, `-s`) was supplied.
    pub fn has_silent_arg<I, S>(args: I) -> bool
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        args.into_iter().any(|a| {
            let s = a.as_ref().trim();
            s.eq_ignore_ascii_case("/s")
                || s.eq_ignore_ascii_case("--silent")
                || s.eq_ignore_ascii_case("-s")
                || s.eq_ignore_ascii_case("/quiet")
        })
    }

    /// Returns true when the first-launch startup prompt should be shown.
    pub fn should_prompt_startup(already_prompted: bool, startup_enabled: bool, is_autostart: bool) -> bool {
        !already_prompted && !startup_enabled && !is_autostart
    }

    /// Safety guard: only attempt `rmdir` on directories explicitly named for MacLink / Btooth.
    /// Even then, `rmdir` without `/s` only deletes an empty folder so unrelated files are safe.
    pub fn is_dedicated_app_dir(dir: &Path) -> bool {
        let Some(name) = dir.file_name().and_then(|n| n.to_str()) else {
            return false;
        };
        let lower = name.to_ascii_lowercase();
        if matches!(
            lower.as_str(),
            "desktop" | "downloads" | "documents" | "program files" | "program files (x86)" | "users" | "windows"
        ) {
            return false;
        }
        lower.contains("maclink") || lower.contains("btooth")
    }

    /// Escapes percent signs so Windows batch scripts do not expand env variables in paths.
    pub fn escape_batch_path(path: &Path) -> String {
        strip_verbatim_prefix(&path.to_string_lossy()).replace('%', "%%")
    }
}

#[cfg(windows)]
mod win32 {
    use super::*;
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::path::PathBuf;
    use windows_sys::Win32::Foundation::{
        CloseHandle, ERROR_ALREADY_EXISTS, ERROR_SUCCESS, GetLastError, HANDLE, HWND, WAIT_OBJECT_0,
    };
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::Registry::{
        RegCloseKey, RegCreateKeyExW, RegDeleteTreeW, RegDeleteValueW, RegOpenKeyExW,
        RegQueryValueExW, RegSetValueExW, HKEY, HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_DWORD,
        REG_OPTION_NON_VOLATILE, REG_SZ, REG_VALUE_TYPE,
    };
    use windows_sys::Win32::System::Threading::{
        CreateEventW, CreateMutexW, CreateProcessW, OpenEventW, OpenProcess, SetEvent,
        TerminateProcess, WaitForSingleObject, CREATE_NO_WINDOW, EVENT_MODIFY_STATE, INFINITE,
        PROCESS_INFORMATION, PROCESS_SYNCHRONIZE, PROCESS_TERMINATE, STARTUPINFOW,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowW, MessageBoxW, PostMessageW, RegisterWindowMessageW, MB_DEFBUTTON2, MB_ICONINFORMATION,
        MB_ICONQUESTION, MB_ICONWARNING, MB_OK, MB_SETFOREGROUND, MB_TOPMOST, MB_YESNO, IDYES,
        WM_CLOSE,
    };

    pub const FLYOUT_WINDOW_CLASS_HINT: &str = "MacLink";
    pub const SHOW_FLYOUT_MSG_NAME: &str = "MacLink_ShowFlyout_V1";

    pub fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn from_wide_slice(slice: &[u16]) -> String {
        let len = slice.iter().position(|&c| c == 0).unwrap_or(slice.len());
        String::from_utf16_lossy(&slice[..len])
    }

    pub fn current_exe_clean() -> Option<PathBuf> {
        let p = std::env::current_exe().ok()?;
        let cleaned = helpers::strip_verbatim_prefix(&p.to_string_lossy());
        Some(PathBuf::from(cleaned))
    }

    pub fn local_data_dir() -> PathBuf {
        let base = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir);
        base.join("MacLink")
    }

    pub fn webview_data_dir() -> PathBuf {
        local_data_dir().join("WebView2")
    }

    pub fn register_show_message() -> u32 {
        let name = to_wide(SHOW_FLYOUT_MSG_NAME);
        unsafe { RegisterWindowMessageW(name.as_ptr()) }
    }

    pub struct SingleInstanceGuard {
        handle: HANDLE,
    }

    impl Drop for SingleInstanceGuard {
        fn drop(&mut self) {
            if !self.handle.is_null() {
                unsafe {
                    let _ = CloseHandle(self.handle);
                }
            }
        }
    }

    /// Acquires a per-user named mutex. Returns None if another instance is already running
    /// (and signals the running instance to reveal its flyout).
    pub fn acquire_single_instance() -> Option<SingleInstanceGuard> {
        let mutex_name = to_wide(r"Local\MacLinkTraySingleInstance");
        unsafe {
            let handle = CreateMutexW(std::ptr::null(), 0, mutex_name.as_ptr());
            if handle.is_null() {
                return Some(SingleInstanceGuard { handle });
            }
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = CloseHandle(handle);
                let wake_name = to_wide(r"Local\MacLinkWakeEvent");
                let ev = OpenEventW(EVENT_MODIFY_STATE, 0, wake_name.as_ptr());
                if !ev.is_null() {
                    let _ = SetEvent(ev);
                    let _ = CloseHandle(ev);
                } else {
                    let title = to_wide(FLYOUT_WINDOW_CLASS_HINT);
                    let existing = FindWindowW(std::ptr::null(), title.as_ptr());
                    if !existing.is_null() {
                        let msg = register_show_message();
                        if msg != 0 {
                            let _ = PostMessageW(existing, msg, 0, 0);
                        }
                    }
                }
                return None;
            }
            Some(SingleInstanceGuard { handle })
        }
    }

    pub fn spawn_wake_listener<F>(on_wake: F)
    where
        F: Fn() + Send + 'static,
    {
        std::thread::spawn(move || {
            let wake_name = to_wide(r"Local\MacLinkWakeEvent");
            let ev = unsafe { CreateEventW(std::ptr::null(), 0, 0, wake_name.as_ptr()) };
            if ev.is_null() {
                return;
            }
            loop {
                let rc = unsafe { WaitForSingleObject(ev, INFINITE) };
                if rc != WAIT_OBJECT_0 {
                    break;
                }
                on_wake();
            }
            unsafe {
                let _ = CloseHandle(ev);
            }
        });
    }

    pub fn has_uninstaller_alongside() -> bool {
        current_exe_clean()
            .and_then(|p| p.parent().map(|d| d.join("uninstall.exe").exists()))
            .unwrap_or(false)
    }

    pub fn launch_uninstaller() -> Result<(), String> {
        let exe = current_exe_clean().ok_or("Could not resolve install directory")?;
        let uninstaller = exe
            .parent()
            .map(|d| d.join("uninstall.exe"))
            .ok_or("Could not resolve uninstall.exe")?;
        if !uninstaller.exists() {
            return Err("uninstall.exe was not found next to MacLink.exe".into());
        }
        let clean = helpers::strip_verbatim_prefix(&uninstaller.to_string_lossy());
        let cmdline = format!("\"{clean}\"");
        let mut cmdline_w = to_wide(&cmdline);
        unsafe {
            let mut si: STARTUPINFOW = std::mem::zeroed();
            si.cb = std::mem::size_of::<STARTUPINFOW>() as u32;
            let mut pi: PROCESS_INFORMATION = std::mem::zeroed();
            let ok = CreateProcessW(
                std::ptr::null(),
                cmdline_w.as_mut_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                0,
                0,
                std::ptr::null(),
                std::ptr::null(),
                &si,
                &mut pi,
            );
            if ok == 0 {
                return Err(format!("Failed launching uninstall.exe (error {})", GetLastError()));
            }
            let _ = CloseHandle(pi.hThread);
            let _ = CloseHandle(pi.hProcess);
        }
        Ok(())
    }

    fn reg_read_dword(subkey: &str, value_name: &str) -> Option<u32> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let sub_w = to_wide(subkey);
            if RegOpenKeyExW(HKEY_CURRENT_USER, sub_w.as_ptr(), 0, KEY_READ, &mut key) != ERROR_SUCCESS
            {
                return None;
            }
            let val_w = to_wide(value_name);
            let mut ty: REG_VALUE_TYPE = 0;
            let mut data: u32 = 0;
            let mut size: u32 = std::mem::size_of::<u32>() as u32;
            let rc = RegQueryValueExW(
                key,
                val_w.as_ptr(),
                std::ptr::null(),
                &mut ty,
                (&mut data as *mut u32).cast(),
                &mut size,
            );
            let _ = RegCloseKey(key);
            if rc == ERROR_SUCCESS && ty == REG_DWORD {
                Some(data)
            } else {
                None
            }
        }
    }

    fn reg_read_sz(subkey: &str, value_name: &str) -> Option<String> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let sub_w = to_wide(subkey);
            if RegOpenKeyExW(HKEY_CURRENT_USER, sub_w.as_ptr(), 0, KEY_READ, &mut key) != ERROR_SUCCESS
            {
                return None;
            }
            let val_w = to_wide(value_name);
            let mut ty: REG_VALUE_TYPE = 0;
            let mut size: u32 = 0;
            let rc = RegQueryValueExW(
                key,
                val_w.as_ptr(),
                std::ptr::null(),
                &mut ty,
                std::ptr::null_mut(),
                &mut size,
            );
            if rc != ERROR_SUCCESS || ty != REG_SZ || size == 0 {
                let _ = RegCloseKey(key);
                return None;
            }
            let mut buf = vec![0u16; (size as usize + 1) / 2];
            let rc2 = RegQueryValueExW(
                key,
                val_w.as_ptr(),
                std::ptr::null(),
                &mut ty,
                buf.as_mut_ptr().cast(),
                &mut size,
            );
            let _ = RegCloseKey(key);
            if rc2 == ERROR_SUCCESS {
                Some(from_wide_slice(&buf))
            } else {
                None
            }
        }
    }

    fn reg_write_sz(subkey: &str, value_name: &str, value: &str) -> Result<(), String> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let sub_w = to_wide(subkey);
            let rc = RegCreateKeyExW(
                HKEY_CURRENT_USER,
                sub_w.as_ptr(),
                0,
                std::ptr::null(),
                REG_OPTION_NON_VOLATILE,
                KEY_WRITE,
                std::ptr::null(),
                &mut key,
                std::ptr::null_mut(),
            );
            if rc != ERROR_SUCCESS {
                return Err(format!("Failed opening HKCU\\{subkey} (error {rc})"));
            }
            let val_w = to_wide(value_name);
            let data_w = to_wide(value);
            let rc2 = RegSetValueExW(
                key,
                val_w.as_ptr(),
                0,
                REG_SZ,
                data_w.as_ptr().cast(),
                (data_w.len() * 2) as u32,
            );
            let _ = RegCloseKey(key);
            if rc2 != ERROR_SUCCESS {
                return Err(format!("Failed setting {value_name} (error {rc2})"));
            }
            Ok(())
        }
    }

    fn reg_write_dword(subkey: &str, value_name: &str, value: u32) -> Result<(), String> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let sub_w = to_wide(subkey);
            let rc = RegCreateKeyExW(
                HKEY_CURRENT_USER,
                sub_w.as_ptr(),
                0,
                std::ptr::null(),
                REG_OPTION_NON_VOLATILE,
                KEY_WRITE,
                std::ptr::null(),
                &mut key,
                std::ptr::null_mut(),
            );
            if rc != ERROR_SUCCESS {
                return Err(format!("Failed opening HKCU\\{subkey} (error {rc})"));
            }
            let val_w = to_wide(value_name);
            let rc2 = RegSetValueExW(
                key,
                val_w.as_ptr(),
                0,
                REG_DWORD,
                (&value as *const u32).cast(),
                std::mem::size_of::<u32>() as u32,
            );
            let _ = RegCloseKey(key);
            if rc2 != ERROR_SUCCESS {
                return Err(format!("Failed setting {value_name} (error {rc2})"));
            }
            Ok(())
        }
    }

    fn reg_delete_value(subkey: &str, value_name: &str) {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let sub_w = to_wide(subkey);
            if RegOpenKeyExW(HKEY_CURRENT_USER, sub_w.as_ptr(), 0, KEY_WRITE, &mut key) == ERROR_SUCCESS
            {
                let val_w = to_wide(value_name);
                let _ = RegDeleteValueW(key, val_w.as_ptr());
                let _ = RegCloseKey(key);
            }
        }
    }

    fn reg_delete_tree(subkey: &str) {
        unsafe {
            let sub_w = to_wide(subkey);
            let _ = RegDeleteTreeW(HKEY_CURRENT_USER, sub_w.as_ptr());
        }
    }

    pub fn is_apps_dark_mode() -> bool {
        // AppsUseLightTheme: 0 = dark mode, 1 = light mode (default light if absent)
        reg_read_dword(REG_PERSONALIZE_PATH, "AppsUseLightTheme").unwrap_or(1) == 0
    }

    pub fn is_system_taskbar_dark() -> bool {
        // SystemUsesLightTheme: 0 = dark taskbar, 1 = light taskbar
        reg_read_dword(REG_PERSONALIZE_PATH, "SystemUsesLightTheme").unwrap_or(0) == 0
    }

    pub fn is_startup_enabled() -> bool {
        reg_read_sz(REG_RUN_PATH, REG_RUN_VALUE)
            .map(|v| !v.trim().is_empty())
            .unwrap_or(false)
    }

    pub fn set_startup_enabled(enable: bool) -> Result<(), String> {
        if enable {
            let exe = current_exe_clean().ok_or("Could not resolve executable path")?;
            let cmd = helpers::format_startup_command(&exe);
            reg_write_sz(REG_RUN_PATH, REG_RUN_VALUE, &cmd)
        } else {
            reg_delete_value(REG_RUN_PATH, REG_RUN_VALUE);
            Ok(())
        }
    }

    pub fn sync_startup_path_if_enabled() {
        if is_startup_enabled() {
            let _ = set_startup_enabled(true);
        }
    }

    pub fn was_startup_prompted() -> bool {
        reg_read_dword(REG_APP_PATH, REG_PROMPTED_VALUE).unwrap_or(0) != 0
    }

    pub fn mark_startup_prompted() {
        let _ = reg_write_dword(REG_APP_PATH, REG_PROMPTED_VALUE, 1);
    }

    pub fn register_uninstall_entry() {
        let Some(exe) = current_exe_clean() else {
            return;
        };
        let Some(dir) = exe.parent() else {
            return;
        };
        let uninstaller = dir.join("uninstall.exe");
        if !uninstaller.exists() {
            return;
        }
        let dir_clean = helpers::strip_verbatim_prefix(&dir.to_string_lossy());
        let exe_clean = helpers::strip_verbatim_prefix(&exe.to_string_lossy());
        let uninst_clean = helpers::strip_verbatim_prefix(&uninstaller.to_string_lossy());

        let _ = reg_write_sz(REG_UNINSTALL_PATH, "DisplayName", "MacLink — realme Buds T310");
        let _ = reg_write_sz(REG_UNINSTALL_PATH, "DisplayVersion", APP_VERSION);
        let _ = reg_write_sz(REG_UNINSTALL_PATH, "Publisher", "auxalus");
        let _ = reg_write_sz(REG_UNINSTALL_PATH, "InstallLocation", &dir_clean);
        let _ = reg_write_sz(REG_UNINSTALL_PATH, "DisplayIcon", &format!("{exe_clean},0"));
        let _ = reg_write_sz(REG_UNINSTALL_PATH, "UninstallString", &format!("\"{uninst_clean}\""));
        let _ = reg_write_sz(
            REG_UNINSTALL_PATH,
            "QuietUninstallString",
            &format!("\"{uninst_clean}\" /S"),
        );
        let _ = reg_write_dword(REG_UNINSTALL_PATH, "NoModify", 1);
        let _ = reg_write_dword(REG_UNINSTALL_PATH, "NoRepair", 1);
        let _ = reg_write_dword(REG_UNINSTALL_PATH, "EstimatedSize", 5300);
    }

    pub fn clear_all_registry_entries() {
        reg_delete_value(REG_RUN_PATH, REG_RUN_VALUE);
        reg_delete_tree(REG_APP_PATH);
        reg_delete_tree(REG_UNINSTALL_PATH);
    }

    pub fn show_startup_prompt_dialog() -> bool {
        let title = to_wide("MacLink — Windows Startup");
        let text = to_wide(
            "Do you want to add MacLink to Windows Startup apps so it launches automatically in your taskbar tray when you sign in?\n\nYou can change this anytime by right-clicking the MacLink tray icon.",
        );
        let res = unsafe {
            MessageBoxW(
                HWND::default(),
                text.as_ptr(),
                title.as_ptr(),
                MB_YESNO | MB_ICONQUESTION | MB_SETFOREGROUND | MB_TOPMOST,
            )
        };
        res == IDYES
    }

    pub fn confirm_uninstall_dialog(install_dir: &Path) -> bool {
        let dir_clean = helpers::strip_verbatim_prefix(&install_dir.to_string_lossy());
        let title = to_wide("Uninstall MacLink");
        let msg = format!(
            "Are you sure you want to completely remove MacLink?\n\nThis will stop MacLink if running, remove it from Windows Startup apps and Installed Apps, and delete its program files from:\n{dir_clean}"
        );
        let text = to_wide(&msg);
        let res = unsafe {
            MessageBoxW(
                HWND::default(),
                text.as_ptr(),
                title.as_ptr(),
                MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2 | MB_SETFOREGROUND | MB_TOPMOST,
            )
        };
        res == IDYES
    }

    pub fn notify_uninstall_complete(detail: Option<&str>) {
        let title = to_wide("Uninstall MacLink");
        let msg = match detail {
            Some(extra) => format!("MacLink has been uninstalled.\n\n{extra}"),
            None => "MacLink has been uninstalled from your computer.".to_string(),
        };
        let text = to_wide(&msg);
        unsafe {
            let _ = MessageBoxW(
                HWND::default(),
                text.as_ptr(),
                title.as_ptr(),
                MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND | MB_TOPMOST,
            );
        }
    }

    pub fn stop_running_maclink_instances() {
        let title = to_wide(FLYOUT_WINDOW_CLASS_HINT);
        unsafe {
            let hwnd = FindWindowW(std::ptr::null(), title.as_ptr());
            if !hwnd.is_null() {
                let _ = PostMessageW(hwnd, WM_CLOSE, 0, 0);
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(250));

        let self_pid = std::process::id();
        unsafe {
            let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snap.is_null() || snap == (-1isize as HANDLE) {
                return;
            }
            let mut pe: PROCESSENTRY32W = std::mem::zeroed();
            pe.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
            if Process32FirstW(snap, &mut pe) != 0 {
                loop {
                    if pe.th32ProcessID != self_pid {
                        let exe_name = from_wide_slice(&pe.szExeFile);
                        if exe_name.eq_ignore_ascii_case("MacLink.exe") {
                            let hproc = OpenProcess(
                                PROCESS_TERMINATE | PROCESS_SYNCHRONIZE,
                                0,
                                pe.th32ProcessID,
                            );
                            if !hproc.is_null() {
                                let _ = TerminateProcess(hproc, 0);
                                let _ = WaitForSingleObject(hproc, 3000) == WAIT_OBJECT_0;
                                let _ = CloseHandle(hproc);
                            }
                        }
                    }
                    if Process32NextW(snap, &mut pe) == 0 {
                        break;
                    }
                }
            }
            let _ = CloseHandle(snap);
        }
        // Allow child msedgewebview2 processes a moment to release DLL/cache handles.
        std::thread::sleep(std::time::Duration::from_millis(350));
    }

    pub fn spawn_hidden_cmd(cmd_path: &Path) -> Result<(), String> {
        let clean = helpers::strip_verbatim_prefix(&cmd_path.to_string_lossy());
        let cmdline = format!("cmd.exe /c \"\"{clean}\"\"");
        let mut cmdline_w = to_wide(&cmdline);
        unsafe {
            let mut si: STARTUPINFOW = std::mem::zeroed();
            si.cb = std::mem::size_of::<STARTUPINFOW>() as u32;
            let mut pi: PROCESS_INFORMATION = std::mem::zeroed();
            let ok = CreateProcessW(
                std::ptr::null(),
                cmdline_w.as_mut_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                0,
                CREATE_NO_WINDOW,
                std::ptr::null(),
                std::ptr::null(),
                &si,
                &mut pi,
            );
            if ok == 0 {
                return Err(format!("CreateProcessW failed (error {})", GetLastError()));
            }
            let _ = CloseHandle(pi.hThread);
            let _ = CloseHandle(pi.hProcess);
        }
        Ok(())
    }
}

#[cfg(windows)]
pub use win32::*;

#[cfg(test)]
mod tests {
    use super::helpers::*;
    use std::path::Path;

    #[test]
    fn startup_command_strips_verbatim_and_quotes() {
        let p = Path::new(r"\\?\C:\Users\Alex\MacLink-Windows\MacLink.exe");
        assert_eq!(
            format_startup_command(p),
            r#""C:\Users\Alex\MacLink-Windows\MacLink.exe" --autostart"#
        );
    }

    #[test]
    fn detects_cli_flags_case_insensitively() {
        assert!(has_autostart_arg(["MacLink.exe", "--Autostart"]));
        assert!(!has_autostart_arg(["MacLink.exe"]));
        assert!(has_silent_arg(["uninstall.exe", "/S"]));
        assert!(has_silent_arg(["uninstall.exe", "--silent"]));
        assert!(!has_silent_arg(["uninstall.exe"]));
    }

    #[test]
    fn dedicated_app_dir_safety_checks() {
        assert!(is_dedicated_app_dir(Path::new(r"C:\Tools\MacLink-Windows")));
        assert!(is_dedicated_app_dir(Path::new(r"C:\Users\Alex\AppData\Local\Programs\MacLink")));
        assert!(is_dedicated_app_dir(Path::new(r"D:\Btooth-link")));
        assert!(!is_dedicated_app_dir(Path::new(r"C:\Users\Alex\Desktop")));
        assert!(!is_dedicated_app_dir(Path::new(r"C:\Users\Alex\Downloads")));
        assert!(!is_dedicated_app_dir(Path::new(r"C:\Program Files")));
    }

    #[test]
    fn startup_prompt_only_when_unprompted_and_manual_launch() {
        assert!(should_prompt_startup(false, false, false));
        assert!(!should_prompt_startup(true, false, false));
        assert!(!should_prompt_startup(false, true, false));
        assert!(!should_prompt_startup(false, false, true));
    }
}
