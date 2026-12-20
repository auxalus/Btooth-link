#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

#[path = "../win_os.rs"]
mod win_os;

#[cfg(windows)]
fn main() {
    uninstall_app::run();
}

#[cfg(not(windows))]
fn main() {
    println!("MacLink uninstaller must target x86_64-pc-windows-gnu/msvc.");
}

#[cfg(windows)]
mod uninstall_app {
    use super::win_os;
    use std::fs;
    use std::path::{Path, PathBuf};

    pub fn run() {
        let silent = win_os::helpers::has_silent_arg(std::env::args());

        let Some(exe_path) = win_os::current_exe_clean() else {
            return;
        };
        let Some(install_dir) = exe_path.parent().map(Path::to_path_buf) else {
            return;
        };

        if !silent && !win_os::confirm_uninstall_dialog(&install_dir) {
            return;
        }

        // 1. Stop any active MacLink tray instances so DLL/WebView2 locks are released.
        win_os::stop_running_maclink_instances();

        // 2. Remove Startup Run value, app preferences, and Installed Apps Uninstall key.
        win_os::clear_all_registry_entries();

        // 3. Remove known shortcuts if present in user Start Menu / Startup / Desktop.
        remove_known_shortcuts();

        // 4. Delete known MacLink files in the install directory and %LOCALAPPDATA%\MacLink.
        let data_dir = win_os::local_data_dir();
        let legacy_wv_dir = install_dir.join("MacLink.exe.WebView2");
        let known_files = [
            install_dir.join("MacLink.exe"),
            install_dir.join("WebView2Loader.dll"),
            install_dir.join("Read Me.txt"),
        ];

        for file in &known_files {
            remove_with_retry(file);
        }
        remove_dir_with_retry(&data_dir);
        remove_dir_with_retry(&legacy_wv_dir);

        // 5. Prepare delayed cleanup of uninstall.exe itself, notify, then launch cleanup on exit.
        let prepared_script =
            prepare_self_cleanup(&exe_path, &install_dir, &data_dir, &legacy_wv_dir);

        if !silent {
            let note = match &prepared_script {
                Ok(_) => None,
                Err(_) => Some(
                    "Registry entries and MacLink.exe were removed. You can delete uninstall.exe manually if it remains.",
                ),
            };
            win_os::notify_uninstall_complete(note);
        }

        if let Ok(script_path) = prepared_script {
            let _ = win_os::spawn_hidden_cmd(&script_path);
        }
    }

    fn remove_known_shortcuts() {
        if let Some(appdata) = std::env::var_os("APPDATA").map(PathBuf::from) {
            let start_menu = appdata.join(r"Microsoft\Windows\Start Menu\Programs");
            for rel in ["MacLink.lnk", r"Startup\MacLink.lnk", r"MacLink\MacLink.lnk"] {
                let p = start_menu.join(rel);
                if p.exists() {
                    let _ = fs::remove_file(&p);
                }
            }
            let sm_dir = start_menu.join("MacLink");
            let _ = fs::remove_dir(sm_dir);
        }
        if let Some(profile) = std::env::var_os("USERPROFILE").map(PathBuf::from) {
            let desktop = profile.join(r"Desktop\MacLink.lnk");
            if desktop.exists() {
                let _ = fs::remove_file(desktop);
            }
        }
    }

    fn remove_with_retry(path: &Path) {
        if !path.exists() {
            return;
        }
        for _ in 0..8 {
            if fs::remove_file(path).is_ok() || !path.exists() {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(150));
        }
    }

    fn remove_dir_with_retry(dir: &Path) {
        if !dir.exists() {
            return;
        }
        for _ in 0..8 {
            if fs::remove_dir_all(dir).is_ok() || !dir.exists() {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(200));
        }
    }

    fn prepare_self_cleanup(
        exe_path: &Path,
        install_dir: &Path,
        data_dir: &Path,
        legacy_wv_dir: &Path,
    ) -> Result<PathBuf, String> {
        let script_path =
            std::env::temp_dir().join(format!("maclink-uninstall-{}.cmd", std::process::id()));

        let exe_s = win_os::helpers::escape_batch_path(exe_path);
        let dir_s = win_os::helpers::escape_batch_path(install_dir);
        let main_exe_s = win_os::helpers::escape_batch_path(&install_dir.join("MacLink.exe"));
        let loader_s = win_os::helpers::escape_batch_path(&install_dir.join("WebView2Loader.dll"));
        let readme_s = win_os::helpers::escape_batch_path(&install_dir.join("Read Me.txt"));
        let data_s = win_os::helpers::escape_batch_path(data_dir);
        let legacy_wv_s = win_os::helpers::escape_batch_path(legacy_wv_dir);

        // Non-recursive `rmdir` deletes the install directory only when it is dedicated and empty.
        let rmdir_line = if win_os::helpers::is_dedicated_app_dir(install_dir) {
            format!("rmdir \"{dir_s}\" >nul 2>&1\r\n")
        } else {
            String::new()
        };

        let batch = format!(
            "@echo off\r\n\
             chcp 65001 >nul 2>&1\r\n\
             for /l %%i in (1,1,20) do (\r\n\
             \x20 if exist \"{main_exe_s}\" del /f /q \"{main_exe_s}\" >nul 2>&1\r\n\
             \x20 if exist \"{loader_s}\" del /f /q \"{loader_s}\" >nul 2>&1\r\n\
             \x20 if exist \"{readme_s}\" del /f /q \"{readme_s}\" >nul 2>&1\r\n\
             \x20 if exist \"{data_s}\" rmdir /s /q \"{data_s}\" >nul 2>&1\r\n\
             \x20 if exist \"{legacy_wv_s}\" rmdir /s /q \"{legacy_wv_s}\" >nul 2>&1\r\n\
             \x20 del /f /q \"{exe_s}\" >nul 2>&1\r\n\
             \x20 if not exist \"{exe_s}\" goto :done\r\n\
             \x20 ping 127.0.0.1 -n 2 >nul\r\n\
             )\r\n\
             :done\r\n\
             {rmdir_line}\
             del /f /q \"%~f0\" >nul 2>&1\r\n"
        );

        fs::write(&script_path, batch.as_bytes()).map_err(|e| e.to_string())?;
        Ok(script_path)
    }
}
