#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

#[cfg(windows)]
mod bluetooth;
mod protocol;
mod win_os;

#[cfg(windows)]
fn main() {
    windows_app::run();
}

#[cfg(not(windows))]
fn main() {
    println!("MacLink Windows binary must target x86_64-pc-windows-gnu/msvc.");
}

#[cfg(windows)]
mod windows_app {
    use super::*;
    use std::sync::{mpsc, Arc, Mutex};
    use std::time::{Duration, Instant};

    use protocol::{
        anc_mask_for, cmd, decode_anc_mask, feature, hold_cycle_payload, push, AppState, Decoded,
    };
    use serde::Deserialize;

    use bluetooth::{find_preferred_connected_device, RfcommTransport, TransportEvent};
    use tao::event::{Event, StartCause, WindowEvent};
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tao::platform::windows::{WindowBuilderExtWindows, WindowExtWindows};
    use tao::window::{Window, WindowBuilder};
    use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem};
    use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
    use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
    use windows_sys::Win32::Graphics::Dwm::{DwmExtendFrameIntoClientArea, DwmSetWindowAttribute};
    use windows_sys::Win32::Graphics::Gdi::{
        GetMonitorInfoW, MonitorFromPoint, MONITORINFO, MONITOR_DEFAULTTONEAREST,
    };
    use windows_sys::Win32::UI::Controls::MARGINS;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetAncestor, GetForegroundWindow, GetWindow, GetWindowLongPtrW, IsChild,
        SetForegroundWindow, SetWindowLongPtrW, SetWindowPos, SystemParametersInfoW, GA_ROOTOWNER,
        GWL_EXSTYLE, GW_OWNER, SPI_GETWORKAREA, SWP_NOACTIVATE, SWP_NOZORDER, WS_EX_TOOLWINDOW,
    };
    use wry::{WebContext, WebView, WebViewBuilder};

    const PANEL_WIDTH: f64 = 392.0;
    const INITIAL_HEIGHT: f64 = 280.0;

    #[derive(Debug)]
    enum UserEvent {
        Tray(TrayIconEvent),
        Menu(MenuEvent),
        Ipc(String),
        SyncUi,
        StartupChanged(bool),
        WakeShowFlyout,
    }

    #[derive(Debug, Clone, Copy, PartialEq)]
    struct FlyoutLayout {
        x: f64,
        y: f64,
        width: f64,
        height: f64,
        max_height: f64,
    }

    #[derive(Deserialize)]
    #[serde(tag = "action")]
    enum IpcCmd {
        #[serde(rename = "ready")]
        Ready,
        #[serde(rename = "resize")]
        Resize { height: f64 },
        #[serde(rename = "close")]
        Close,
        #[serde(rename = "reconnect")]
        Reconnect,
        #[serde(rename = "preview")]
        Preview,
        #[serde(rename = "dismissBanner")]
        DismissBanner,
        #[serde(rename = "setAnc")]
        SetAnc { mode: String, depth: Option<String> },
        #[serde(rename = "setHoldCycle")]
        SetHoldCycle { mask: u32 },
        #[serde(rename = "toggleFeature")]
        ToggleFeature { id: String },
        #[serde(rename = "setEq")]
        SetEq { id: u8 },
        #[serde(rename = "setBassBand")]
        SetBassBand { band: u8, level: i8 },
        #[serde(rename = "setSpatial")]
        SetSpatial { on: bool },
        #[serde(rename = "dualAction")]
        DualAction { mac: Vec<u8>, op: u8 },
        #[serde(rename = "fitTest")]
        FitTest,
        #[serde(rename = "findBuds")]
        FindBuds,
        #[serde(rename = "setGesture")]
        SetGesture {
            side: u8,
            act: u8,
            #[serde(rename = "fn")]
            fn_code: u8,
        },
        #[serde(rename = "toggleStartup")]
        ToggleStartup,
    }

    pub fn run() {
        let Some(_single_instance) = win_os::acquire_single_instance() else {
            return;
        };

        win_os::register_uninstall_entry();
        win_os::sync_startup_path_if_enabled();

        let is_autostart = win_os::helpers::has_autostart_arg(std::env::args());
        let initial_startup = win_os::is_startup_enabled();
        let mut last_taskbar_dark = win_os::is_system_taskbar_dark();
        let mut last_apps_dark = win_os::is_apps_dark_mode();

        let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
        let proxy = event_loop.create_proxy();

        let wake_proxy = proxy.clone();
        win_os::spawn_wake_listener(move || {
            let _ = wake_proxy.send_event(UserEvent::WakeShowFlyout);
        });

        let tray_proxy = proxy.clone();
        TrayIconEvent::set_event_handler(Some(move |ev| {
            let _ = tray_proxy.send_event(UserEvent::Tray(ev));
        }));
        let menu_proxy = proxy.clone();
        MenuEvent::set_event_handler(Some(move |ev| {
            let _ = menu_proxy.send_event(UserEvent::Menu(ev));
        }));

        let menu_reconnect = MenuItem::new("Reconnect Earbuds", true, None);
        let menu_preview = CheckMenuItem::new("Preview UI Mode", true, false, None);
        let menu_find = MenuItem::new("Find My Earbuds", true, None);
        let menu_startup =
            CheckMenuItem::new("Run at Windows Startup", true, initial_startup, None);
        let menu_uninstall = MenuItem::new(
            "Uninstall MacLink...",
            win_os::has_uninstaller_alongside(),
            None,
        );
        let menu_quit = MenuItem::new("Quit MacLink", true, None);

        let tray_menu = Menu::new();
        let _ = tray_menu.append_items(&[
            &menu_reconnect,
            &menu_preview,
            &menu_find,
            &PredefinedMenuItem::separator(),
            &menu_startup,
            &menu_uninstall,
            &PredefinedMenuItem::separator(),
            &menu_quit,
        ]);

        let tray_icon: TrayIcon = TrayIconBuilder::new()
            .with_menu(Box::new(tray_menu))
            .with_menu_on_left_click(false)
            .with_tooltip("MacLink — realme Buds T310")
            .with_icon(build_tray_icon(last_taskbar_dark))
            .build()
            .expect("tray icon");

        let window = WindowBuilder::new()
            .with_title("MacLink")
            .with_inner_size(tao::dpi::LogicalSize::new(PANEL_WIDTH, INITIAL_HEIGHT))
            .with_decorations(false)
            .with_undecorated_shadow(false)
            .with_resizable(false)
            .with_transparent(true)
            .with_always_on_top(true)
            .with_visible(false)
            .with_skip_taskbar(true)
            .build(&event_loop)
            .expect("flyout window");

        configure_windows_acrylic(&window, last_apps_dark);

        let html = build_html();
        let mut web_context = WebContext::new(Some(win_os::webview_data_dir()));
        let ipc_proxy = proxy.clone();
        let webview = WebViewBuilder::with_web_context(&mut web_context)
            .with_transparent(true)
            .with_focused(false)
            .with_html(html)
            .with_ipc_handler(move |req| {
                let _ = ipc_proxy.send_event(UserEvent::Ipc(req.body().to_string()));
            })
            .build(&window)
            .expect("webview");

        let mut initial_state = AppState::default();
        initial_state.startup_enabled = initial_startup;
        let state = Arc::new(Mutex::new(initial_state));
        let transport = Arc::new(RfcommTransport::new());
        let (tx_evt, rx_evt) = mpsc::channel::<TransportEvent>();

        // First-run Windows startup prompt on a worker thread so tray & BT start immediately.
        if win_os::helpers::should_prompt_startup(
            win_os::was_startup_prompted(),
            initial_startup,
            is_autostart,
        ) {
            let startup_proxy = proxy.clone();
            std::thread::spawn(move || {
                std::thread::sleep(Duration::from_millis(450));
                let accepted = win_os::show_startup_prompt_dialog();
                win_os::mark_startup_prompted();
                if accepted && win_os::set_startup_enabled(true).is_ok() {
                    let _ = startup_proxy.send_event(UserEvent::StartupChanged(true));
                } else {
                    let _ = startup_proxy.send_event(UserEvent::StartupChanged(false));
                }
            });
        }

        // Background Bluetooth event dispatcher
        let st_bg = Arc::clone(&state);
        let tr_bg = Arc::clone(&transport);
        let ui_proxy = proxy.clone();
        let tx_bg = tx_evt.clone();
        std::thread::spawn(move || loop {
            let wait_secs = if tr_bg.is_open() { 25 } else { 8 };
            match rx_evt.recv_timeout(Duration::from_secs(wait_secs)) {
                Ok(TransportEvent::Packet(decoded)) => {
                    let mut need_battery_refresh = false;
                    {
                        let mut s = st_bg.lock().unwrap();
                        apply_decoded(&mut s, decoded, &mut need_battery_refresh);
                    }
                    let _ = ui_proxy.send_event(UserEvent::SyncUi);
                    if need_battery_refresh {
                        std::thread::sleep(Duration::from_millis(350));
                        if let Ok(raw) =
                            tr_bg.request(cmd::BATTERY, vec![], Duration::from_secs(2))
                        {
                            if let Some(Decoded::Battery(cells)) =
                                protocol::decode_packet(&protocol::Packet {
                                    cmd: 0x8106,
                                    seq: 0,
                                    payload: raw,
                                })
                            {
                                st_bg.lock().unwrap().apply_battery(&cells);
                                let _ = ui_proxy.send_event(UserEvent::SyncUi);
                            }
                        }
                    }
                }
                Ok(TransportEvent::FastPairBattery(cells)) => {
                    st_bg.lock().unwrap().apply_battery(&cells);
                    let _ = ui_proxy.send_event(UserEvent::SyncUi);
                }
                Ok(TransportEvent::Disconnected) => {
                    let mut s = st_bg.lock().unwrap();
                    if !s.is_preview {
                        s.connection_status = "Disconnected".into();
                    }
                    let _ = ui_proxy.send_event(UserEvent::SyncUi);
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    let is_preview = st_bg.lock().unwrap().is_preview;
                    if !is_preview && !tr_bg.is_open() {
                        connect_and_sync(&tr_bg, &st_bg, &tx_bg, &ui_proxy);
                    } else if !is_preview && tr_bg.is_open() {
                        if let Ok(raw) =
                            tr_bg.request(cmd::BATTERY, vec![], Duration::from_secs(2))
                        {
                            if let Some(Decoded::Battery(cells)) =
                                protocol::decode_packet(&protocol::Packet {
                                    cmd: 0x8106,
                                    seq: 0,
                                    payload: raw,
                                })
                            {
                                st_bg.lock().unwrap().apply_battery(&cells);
                                let _ = ui_proxy.send_event(UserEvent::SyncUi);
                            }
                        }
                    }
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
        });

        // Initial connection attempt on startup
        {
            let tr = Arc::clone(&transport);
            let st = Arc::clone(&state);
            let tx = tx_evt.clone();
            let pr = proxy.clone();
            std::thread::spawn(move || connect_and_sync(&tr, &st, &tx, &pr));
        }

        let hwnd = window.hwnd() as HWND;
        let mut is_visible = false;
        let mut should_exit = false;
        let mut current_height: f64 = INITIAL_HEIGHT;
        let mut last_max_height: f64 = 0.0;
        let mut last_auto_hide: Option<Instant> = None;
        let mut opened_at: Option<Instant> = None;
        let mut suppress_next_left_up = false;
        let mut last_tray_rect: Option<tray_icon::Rect> = None;

        event_loop.run(move |event, _, control_flow| {
            match event {
                Event::UserEvent(UserEvent::Tray(TrayIconEvent::Click {
                    button: MouseButton::Left,
                    button_state: MouseButtonState::Down,
                    rect,
                    ..
                })) => {
                    last_tray_rect = Some(rect);
                    if is_visible {
                        suppress_next_left_up = true;
                        hide_flyout(
                            &window,
                            &webview,
                            &mut is_visible,
                            &mut opened_at,
                            &mut last_auto_hide,
                            false,
                        );
                    } else {
                        suppress_next_left_up = false;
                    }
                }
                Event::UserEvent(UserEvent::Tray(TrayIconEvent::Click {
                    button: MouseButton::Left,
                    button_state: MouseButtonState::Up,
                    rect,
                    ..
                })) => {
                    last_tray_rect = Some(rect);
                    if suppress_next_left_up {
                        suppress_next_left_up = false;
                    } else if is_visible {
                        hide_flyout(
                            &window,
                            &webview,
                            &mut is_visible,
                            &mut opened_at,
                            &mut last_auto_hide,
                            false,
                        );
                    } else if last_auto_hide
                        .map_or(true, |t| t.elapsed() > Duration::from_millis(350))
                    {
                        sync_system_theme(
                            &window,
                            &tray_icon,
                            &mut last_taskbar_dark,
                            &mut last_apps_dark,
                        );
                        show_flyout(
                            &window,
                            &webview,
                            hwnd,
                            current_height,
                            last_tray_rect,
                            &mut last_max_height,
                            &mut is_visible,
                            &mut opened_at,
                        );

                        let tr = Arc::clone(&transport);
                        let st = Arc::clone(&state);
                        let tx = tx_evt.clone();
                        let pr = proxy.clone();
                        std::thread::spawn(move || {
                            if !tr.is_open() && !st.lock().unwrap().is_preview {
                                connect_and_sync(&tr, &st, &tx, &pr);
                            } else {
                                refresh_live(&tr, &st, &pr);
                            }
                        });
                    }
                }
                Event::UserEvent(UserEvent::WakeShowFlyout) => {
                    sync_system_theme(
                        &window,
                        &tray_icon,
                        &mut last_taskbar_dark,
                        &mut last_apps_dark,
                    );
                    show_flyout(
                        &window,
                        &webview,
                        hwnd,
                        current_height,
                        last_tray_rect,
                        &mut last_max_height,
                        &mut is_visible,
                        &mut opened_at,
                    );
                }
                Event::UserEvent(UserEvent::Menu(ev)) => {
                    if ev.id == menu_quit.id() {
                        transport.close();
                        should_exit = true;
                        *control_flow = ControlFlow::Exit;
                    } else if ev.id == menu_reconnect.id() {
                        menu_preview.set_checked(false);
                        state.lock().unwrap().is_preview = false;
                        let tr = Arc::clone(&transport);
                        let st = Arc::clone(&state);
                        let tx = tx_evt.clone();
                        let pr = proxy.clone();
                        std::thread::spawn(move || connect_and_sync(&tr, &st, &tx, &pr));
                    } else if ev.id == menu_preview.id() {
                        let mut s = state.lock().unwrap();
                        if s.is_preview {
                            s.is_preview = false;
                            s.connection_status = "Disconnected".into();
                            s.banner = None;
                            menu_preview.set_checked(false);
                        } else {
                            s.enter_preview();
                            menu_preview.set_checked(true);
                        }
                        let _ = proxy.send_event(UserEvent::SyncUi);
                    } else if ev.id == menu_find.id() {
                        handle_ipc(
                            r#"{"action":"findBuds"}"#,
                            &transport,
                            &state,
                            &tx_evt,
                            &proxy,
                        );
                    } else if ev.id == menu_startup.id() {
                        let want = menu_startup.is_checked();
                        win_os::mark_startup_prompted();
                        if let Err(err) = win_os::set_startup_enabled(want) {
                            menu_startup.set_checked(!want);
                            state.lock().unwrap().banner = Some(err);
                            let _ = proxy.send_event(UserEvent::SyncUi);
                        } else {
                            let _ = proxy.send_event(UserEvent::StartupChanged(want));
                        }
                    } else if ev.id == menu_uninstall.id() {
                        if let Err(err) = win_os::launch_uninstaller() {
                            state.lock().unwrap().banner = Some(err);
                            let _ = proxy.send_event(UserEvent::SyncUi);
                        }
                    }
                }
                Event::UserEvent(UserEvent::StartupChanged(enabled)) => {
                    menu_startup.set_checked(enabled);
                    state.lock().unwrap().startup_enabled = enabled;
                    let _ = proxy.send_event(UserEvent::SyncUi);
                }
                Event::UserEvent(UserEvent::Ipc(raw)) => {
                    match serde_json::from_str::<IpcCmd>(&raw) {
                        Ok(IpcCmd::Resize { height }) => {
                            if (height - current_height).abs() > 0.75 {
                                current_height = height.max(160.0);
                                let applied_max = position_above_tray(
                                    hwnd,
                                    window.scale_factor(),
                                    PANEL_WIDTH,
                                    current_height,
                                    last_tray_rect,
                                );
                                sync_max_height(&webview, applied_max, &mut last_max_height);
                            }
                        }
                        Ok(IpcCmd::Close) => {
                            hide_flyout(
                                &window,
                                &webview,
                                &mut is_visible,
                                &mut opened_at,
                                &mut last_auto_hide,
                                false,
                            );
                        }
                        _ => handle_ipc(&raw, &transport, &state, &tx_evt, &proxy),
                    }
                }
                Event::UserEvent(UserEvent::SyncUi) => {
                    let s = state.lock().unwrap().clone();
                    menu_preview.set_checked(s.is_preview);
                    menu_startup.set_checked(s.startup_enabled);
                    let tip = match s.tray_battery {
                        Some(pct) => format!("MacLink — {} ({pct}%)", s.device_name),
                        None => format!("MacLink — {} ({})", s.device_name, s.connection_status),
                    };
                    let _ = tray_icon.set_tooltip(Some(tip));
                    if let Ok(json) = serde_json::to_string(&s) {
                        let _ = webview.evaluate_script(&format!("window.applyState({json})"));
                    }
                }
                Event::WindowEvent {
                    event: WindowEvent::CloseRequested,
                    ..
                } => {
                    hide_flyout(
                        &window,
                        &webview,
                        &mut is_visible,
                        &mut opened_at,
                        &mut last_auto_hide,
                        false,
                    );
                }
                Event::WindowEvent {
                    event: WindowEvent::Focused(false),
                    ..
                }
                | Event::NewEvents(StartCause::ResumeTimeReached { .. }) => {
                    if should_auto_hide(is_visible, opened_at, hwnd) {
                        hide_flyout(
                            &window,
                            &webview,
                            &mut is_visible,
                            &mut opened_at,
                            &mut last_auto_hide,
                            true,
                        );
                    }
                }
                _ => {}
            }

            if !should_exit {
                *control_flow = if is_visible {
                    ControlFlow::WaitUntil(Instant::now() + Duration::from_millis(80))
                } else {
                    ControlFlow::Wait
                };
            }
        });
    }

    fn sync_system_theme(
        window: &Window,
        tray_icon: &TrayIcon,
        last_taskbar_dark: &mut bool,
        last_apps_dark: &mut bool,
    ) {
        let taskbar_dark = win_os::is_system_taskbar_dark();
        if taskbar_dark != *last_taskbar_dark {
            *last_taskbar_dark = taskbar_dark;
            let _ = tray_icon.set_icon(Some(build_tray_icon(taskbar_dark)));
        }
        let apps_dark = win_os::is_apps_dark_mode();
        if apps_dark != *last_apps_dark {
            *last_apps_dark = apps_dark;
            configure_windows_acrylic(window, apps_dark);
        }
    }

    fn sync_max_height(webview: &WebView, max_h: f64, last_max_height: &mut f64) {
        if (max_h - *last_max_height).abs() > 1.0 {
            *last_max_height = max_h;
            let _ = webview.evaluate_script(&format!(
                "if (window.setMaxHeight) window.setMaxHeight({max_h:.1})"
            ));
        }
    }

    fn show_flyout(
        window: &Window,
        webview: &WebView,
        hwnd: HWND,
        current_height: f64,
        last_tray_rect: Option<tray_icon::Rect>,
        last_max_height: &mut f64,
        is_visible: &mut bool,
        opened_at: &mut Option<Instant>,
    ) {
        let _ = webview.evaluate_script(
            "if (window.resetToMainCollapsed) window.resetToMainCollapsed()",
        );
        let applied_max = position_above_tray(
            hwnd,
            window.scale_factor(),
            PANEL_WIDTH,
            current_height,
            last_tray_rect,
        );
        sync_max_height(webview, applied_max, last_max_height);
        window.set_visible(true);
        window.set_focus();
        unsafe {
            let _ = SetForegroundWindow(hwnd);
        }
        *is_visible = true;
        *opened_at = Some(Instant::now());
    }

    fn hide_flyout(
        window: &Window,
        webview: &WebView,
        is_visible: &mut bool,
        opened_at: &mut Option<Instant>,
        last_auto_hide: &mut Option<Instant>,
        auto: bool,
    ) {
        if !*is_visible {
            return;
        }
        if auto {
            *last_auto_hide = Some(Instant::now());
        }
        *is_visible = false;
        *opened_at = None;
        window.set_visible(false);
        let _ = webview.evaluate_script(
            "if (window.resetToMainCollapsed) window.resetToMainCollapsed()",
        );
    }

    /// Returns true while our flyout window, its WebView2 child HWND, or an owned popup
    /// (such as a `<select>` dropdown) holds foreground activation.
    fn is_flyout_foreground(hwnd: HWND) -> bool {
        unsafe {
            let fg = GetForegroundWindow();
            if fg.is_null() {
                return false;
            }
            if fg == hwnd || IsChild(hwnd, fg) != 0 {
                return true;
            }
            let root_owner = GetAncestor(fg, GA_ROOTOWNER);
            if root_owner == hwnd || (!root_owner.is_null() && IsChild(hwnd, root_owner) != 0) {
                return true;
            }
            let owner = GetWindow(fg, GW_OWNER);
            !owner.is_null() && (owner == hwnd || IsChild(hwnd, owner) != 0)
        }
    }

    fn should_auto_hide(is_visible: bool, opened_at: Option<Instant>, hwnd: HWND) -> bool {
        is_visible
            && opened_at.map_or(false, |t| t.elapsed() >= Duration::from_millis(200))
            && !is_flyout_foreground(hwnd)
    }

    fn build_html() -> String {
        let png_bytes = include_bytes!("../assets/buds_t310.png");
        let b64 = base64_encode(png_bytes);
        let data_uri = format!("data:image/png;base64,{b64}");
        include_str!("ui.html").replace("{{BUDS_IMG}}", &data_uri)
    }

    fn configure_windows_acrylic(window: &Window, dark_mode: bool) {
        unsafe {
            let hwnd = window.hwnd() as HWND;
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | WS_EX_TOOLWINDOW as isize);

            // Extend DWM sheet into client area so Windows 11 Acrylic renders behind transparent WebView2
            let margins = MARGINS {
                cxLeftWidth: -1,
                cxRightWidth: -1,
                cyTopHeight: -1,
                cyBottomHeight: -1,
            };
            let _ = DwmExtendFrameIntoClientArea(hwnd, &margins);

            let dark: u32 = u32::from(dark_mode);
            let corner_round: u32 = 2; // DWMWCP_ROUND
            let acrylic: u32 = 3; // DWMSBT_TRANSIENTWINDOW
            let _ = DwmSetWindowAttribute(hwnd, 20, (&dark as *const u32).cast(), 4);
            let _ = DwmSetWindowAttribute(hwnd, 33, (&corner_round as *const u32).cast(), 4);
            let _ = DwmSetWindowAttribute(hwnd, 38, (&acrylic as *const u32).cast(), 4);
        }
    }

    fn compute_flyout_layout(
        work: RECT,
        scale: f64,
        logical_w: f64,
        requested_h: f64,
        tray_rect: Option<tray_icon::Rect>,
    ) -> FlyoutLayout {
        let scale = if scale > 0.0 { scale } else { 1.0 };
        let work_left = work.left as f64 / scale;
        let work_top = work.top as f64 / scale;
        let work_right = work.right as f64 / scale;
        let work_bottom = work.bottom as f64 / scale;
        let margin = 12.0;

        let max_height = (work_bottom - work_top - (margin * 2.0)).clamp(240.0, 960.0);
        let height = requested_h.clamp(160.0, max_height);
        let width = logical_w.min((work_right - work_left - 16.0).max(280.0));

        let valid_rect = tray_rect.filter(|r| {
            r.size.width > 0
                && r.size.height > 0
                && r.position.x >= work.left as f64 - 16.0
                && r.position.x <= work.right as f64 + 16.0
        });

        let ideal_x = if let Some(r) = valid_rect {
            let center_px = r.position.x + (r.size.width as f64 / 2.0);
            (center_px / scale) - (width / 2.0)
        } else {
            work_right - width - margin
        };
        let min_x = work_left + margin;
        let max_x = (work_right - width - margin).max(min_x);
        let x = ideal_x.clamp(min_x, max_x);
        let y = (work_bottom - height - margin).max(work_top + margin);

        FlyoutLayout {
            x,
            y,
            width,
            height,
            max_height,
        }
    }

    fn work_area_for_tray(tray_rect: Option<tray_icon::Rect>, scale: f64) -> RECT {
        if let Some(r) = tray_rect.filter(|r| r.size.width > 0 && r.size.height > 0) {
            let pt = POINT {
                x: (r.position.x + r.size.width as f64 / 2.0).round() as i32,
                y: (r.position.y + r.size.height as f64 / 2.0).round() as i32,
            };
            unsafe {
                let mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
                if !mon.is_null() {
                    let mut mi: MONITORINFO = std::mem::zeroed();
                    mi.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
                    if GetMonitorInfoW(mon, &mut mi) != 0 {
                        return mi.rcWork;
                    }
                }
            }
        }
        let mut work: RECT = unsafe { std::mem::zeroed() };
        let ok = unsafe {
            SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut work as *mut RECT).cast(), 0)
        };
        if ok != 0 {
            return work;
        }
        RECT {
            left: 0,
            top: 0,
            right: (1920.0 * scale) as i32,
            bottom: (1032.0 * scale) as i32,
        }
    }

    /// Sets size and position in one synchronous Win32 `SetWindowPos` call so undecorated
    /// windows never trigger tao's `set_inner_size` height bug and WebView2 updates immediately.
    fn position_above_tray(
        hwnd: HWND,
        scale: f64,
        logical_w: f64,
        requested_h: f64,
        tray_rect: Option<tray_icon::Rect>,
    ) -> f64 {
        let scale = if scale > 0.0 { scale } else { 1.0 };
        let work = work_area_for_tray(tray_rect, scale);
        let layout = compute_flyout_layout(work, scale, logical_w, requested_h, tray_rect);

        let x_px = (layout.x * scale).round() as i32;
        let y_px = (layout.y * scale).round() as i32;
        let w_px = (layout.width * scale).round().max(1.0) as i32;
        let h_px = (layout.height * scale).round().max(1.0) as i32;

        unsafe {
            let _ = SetWindowPos(
                hwnd,
                std::ptr::null_mut(),
                x_px,
                y_px,
                w_px,
                h_px,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
        }
        layout.max_height
    }

    fn build_tray_icon(dark_taskbar: bool) -> Icon {
        // 4x supersampled (128x128 -> 32x32) earbuds silhouette adaptive to light/dark taskbar.
        const SIZE: usize = 32;
        const SS: usize = 4;
        const HI: usize = SIZE * SS;

        let main_rgb: [f32; 3] = if dark_taskbar {
            [244.0, 247.0, 255.0]
        } else {
            [28.0, 34.0, 48.0]
        };
        let accent_rgb: [f32; 3] = if dark_taskbar {
            [144.0, 190.0, 255.0]
        } else {
            [0.0, 96.0, 224.0]
        };

        let sample_bud = |px: f32, py: f32, cx: f32, dir: f32| -> Option<(f32, f32, f32)> {
            let head_cy = 39.0;
            let dx = px - cx;
            let dy = py - head_cy;
            let d_head = (dx * dx + dy * dy).sqrt();
            // Inner ear tip facing inward
            let tip_cx = cx - dir * 18.0;
            let tip_rx = 12.0;
            let tip_ry = 9.5;
            let tdx = (px - tip_cx) / tip_rx;
            let tdy = (py - head_cy) / tip_ry;
            if tdx * tdx + tdy * tdy <= 1.0 && d_head > 17.5 {
                return Some((accent_rgb[0], accent_rgb[1], accent_rgb[2]));
            }
            if d_head <= 20.5 {
                return Some((main_rgb[0], main_rgb[1], main_rgb[2]));
            }
            // Capsule stem extending downward
            let stem_x = cx + dir * 3.5;
            if py >= 50.0 && py <= 104.0 && (px - stem_x).abs() <= 6.2 {
                return Some((main_rgb[0], main_rgb[1], main_rgb[2]));
            }
            let cap_dx = px - stem_x;
            let cap_dy = py - 104.0;
            if cap_dx * cap_dx + cap_dy * cap_dy <= 6.2 * 6.2 {
                return Some((main_rgb[0], main_rgb[1], main_rgb[2]));
            }
            None
        };

        let mut rgba = vec![0u8; SIZE * SIZE * 4];
        for y in 0..SIZE {
            for x in 0..SIZE {
                let mut r_sum = 0.0f32;
                let mut g_sum = 0.0f32;
                let mut b_sum = 0.0f32;
                let mut a_sum = 0.0f32;
                for sy in 0..SS {
                    for sx in 0..SS {
                        let fx = (x * SS + sx) as f32 + 0.5;
                        let fy = (y * SS + sy) as f32 + 0.5;
                        let hit = sample_bud(fx, fy, 36.0, -1.0)
                            .or_else(|| sample_bud(fx, fy, (HI as f32) - 36.0, 1.0));
                        if let Some((r, g, b)) = hit {
                            r_sum += r;
                            g_sum += g;
                            b_sum += b;
                            a_sum += 1.0;
                        }
                    }
                }
                let samples = (SS * SS) as f32;
                let idx = (y * SIZE + x) * 4;
                if a_sum > 0.0 {
                    rgba[idx] = (r_sum / a_sum).round().clamp(0.0, 255.0) as u8;
                    rgba[idx + 1] = (g_sum / a_sum).round().clamp(0.0, 255.0) as u8;
                    rgba[idx + 2] = (b_sum / a_sum).round().clamp(0.0, 255.0) as u8;
                    rgba[idx + 3] = ((a_sum / samples) * 255.0).round().clamp(0.0, 255.0) as u8;
                }
            }
        }

        if let Ok(icon) = Icon::from_rgba(rgba, SIZE as u32, SIZE as u32) {
            return icon;
        }
        Icon::from_rgba(vec![255u8; 16 * 16 * 4], 16, 16).unwrap()
    }

    fn connect_and_sync(
        transport: &Arc<RfcommTransport>,
        state: &Arc<Mutex<AppState>>,
        tx_evt: &mpsc::Sender<TransportEvent>,
        proxy: &tao::event_loop::EventLoopProxy<UserEvent>,
    ) {
        let Some(dev) = find_preferred_connected_device() else {
            let mut s = state.lock().unwrap();
            if !s.is_preview {
                s.connection_status = "Disconnected".into();
            }
            let _ = proxy.send_event(UserEvent::SyncUi);
            return;
        };

        {
            let mut s = state.lock().unwrap();
            s.connection_status = "Connecting".into();
            s.device_name = dev.name.clone();
            s.banner = None;
        }
        let _ = proxy.send_event(UserEvent::SyncUi);

        if let Err(err) = transport.open(dev.bt_addr, tx_evt.clone()) {
            let mut s = state.lock().unwrap();
            s.connection_status = "Disconnected".into();
            s.banner = Some(err);
            let _ = proxy.send_event(UserEvent::SyncUi);
            return;
        }

        std::thread::sleep(Duration::from_millis(250));
        let _ = transport.request(cmd::HANDSHAKE, vec![], Duration::from_secs(3));
        let _ = transport.request(cmd::PRODUCT_ID, vec![], Duration::from_secs(2));

        // Subscribe to notifications
        let mut offered = Vec::new();
        if let Ok(raw) = transport.request(cmd::BROADCAST_QUERY, vec![], Duration::from_secs(2)) {
            if let Some(Decoded::OfferedCodes(codes)) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x8200,
                seq: 0,
                payload: raw,
            }) {
                offered = codes;
            }
        }
        let wanted = [
            push::BATTERY,
            push::WEARING,
            push::ANC,
            push::FIT_TEST,
            push::DUAL_DEVICES,
        ];
        let subs: Vec<u8> = if offered.is_empty() {
            wanted.to_vec()
        } else {
            wanted.into_iter().filter(|c| offered.contains(c)).collect()
        };
        if !subs.is_empty() {
            let mut p = vec![subs.len() as u8];
            p.extend_from_slice(&subs);
            if transport
                .request(cmd::SUBSCRIBE, p, Duration::from_secs(2))
                .is_err()
            {
                for code in subs {
                    let _ =
                        transport.request(cmd::REGISTER_ONE, vec![code], Duration::from_secs(2));
                }
            }
        }

        state.lock().unwrap().connection_status = "Connected".into();
        refresh_live(transport, state, proxy);

        // Also read touch-and-hold noise control cycle mask
        if let Ok(raw) = transport.request(cmd::ANC_READ, vec![0x02, 0x01], Duration::from_secs(2))
        {
            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x810C,
                seq: 0,
                payload: raw,
            }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }

        // Read features, EQ, dual devices, gestures, firmware
        let ids = [
            feature::LEGACY_PLACEHOLDER,
            feature::GAME_MODE,
            feature::VOCAL_ENHANCE,
            feature::DUAL_CONNECTION,
            feature::SPATIAL_AUDIO,
            feature::DYNAMIC_AUDIO,
            feature::WIND_NOISE,
        ];
        let mut f_req = vec![ids.len() as u8];
        f_req.extend_from_slice(&ids);
        if let Ok(raw) = transport.request(cmd::FEATURES_READ, f_req, Duration::from_secs(2)) {
            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x810D,
                seq: 0,
                payload: raw,
            }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        for (c, rsp) in [
            (cmd::EQ_CURRENT, 0x810F),
            (cmd::BASS_BANDS_READ, 0x812C),
            (cmd::DEVICES_READ, 0x8112),
            (cmd::GESTURES, 0x8108),
            (cmd::FIRMWARE, 0x8105),
        ] {
            if let Ok(raw) = transport.request(c, vec![], Duration::from_secs(2)) {
                if let Some(d) = protocol::decode_packet(&protocol::Packet {
                    cmd: rsp,
                    seq: 0,
                    payload: raw,
                }) {
                    let mut dummy = false;
                    apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
                }
            }
        }
        let _ = transport.request(cmd::SPATIAL_SOURCE, vec![0x00], Duration::from_secs(2));
        let _ = proxy.send_event(UserEvent::SyncUi);
    }

    fn refresh_live(
        transport: &Arc<RfcommTransport>,
        state: &Arc<Mutex<AppState>>,
        proxy: &tao::event_loop::EventLoopProxy<UserEvent>,
    ) {
        if !transport.is_open() {
            return;
        }
        if let Ok(raw) = transport.request(cmd::BATTERY, vec![], Duration::from_secs(2)) {
            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x8106,
                seq: 0,
                payload: raw,
            }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        if let Ok(raw) = transport.request(cmd::WEARING, vec![], Duration::from_secs(2)) {
            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x8109,
                seq: 0,
                payload: raw,
            }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        if let Ok(raw) = transport.request(cmd::ANC_READ, vec![0x01, 0x01], Duration::from_secs(2))
        {
            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                cmd: 0x810C,
                seq: 0,
                payload: raw,
            }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        let _ = proxy.send_event(UserEvent::SyncUi);
    }

    fn apply_decoded(s: &mut AppState, decoded: Decoded, need_battery: &mut bool) {
        match decoded {
            Decoded::Firmware(fw) => s.firmware = Some(fw),
            Decoded::Battery(cells) => s.apply_battery(&cells),
            Decoded::Wearing(entries) => {
                s.apply_wearing(entries);
                *need_battery = true;
            }
            Decoded::Anc(val) => match val {
                protocol::AncValue::Mode(mask) => {
                    let (mode, depth) = decode_anc_mask(mask);
                    s.noise_mode = mode.into();
                    if mode == "ANC" {
                        s.anc_depth = depth.into();
                    }
                }
                protocol::AncValue::HoldCycle { mask, .. } => s.hold_cycle_mask = mask,
            },
            Decoded::Features(pairs) => {
                for (id, v) in pairs {
                    let on = v != 0;
                    match id {
                        feature::GAME_MODE | feature::GAME_MODE_MAIN => s.game_mode = on,
                        feature::DUAL_CONNECTION => s.dual_device = on,
                        feature::SPATIAL_AUDIO => s.spatial_audio = on,
                        feature::DYNAMIC_AUDIO => s.dynamic_audio = on,
                        feature::WIND_NOISE => s.wind_noise = on,
                        _ => {}
                    }
                }
            }
            Decoded::EqCurrent(id) => s.eq_preset_id = id,
            Decoded::EqCustom(list) => s.custom_eq_presets = list,
            Decoded::BassBands(bands) => {
                for (b, lvl) in bands {
                    if (1..=3).contains(&b) {
                        s.bass_bands[(b - 1) as usize] = lvl;
                    }
                }
            }
            Decoded::Spatial(v) => s.spatial_audio = v != 0,
            Decoded::GameMode(on) => s.game_mode = on,
            Decoded::DualDevices(list) => s.dual_devices = list,
            Decoded::FitTest { left, right } => {
                s.fit_state = "completed".into();
                s.fit_left = left;
                s.fit_right = right;
            }
            Decoded::Gestures(list) => s.gestures = list,
            _ => {}
        }
    }

    fn handle_ipc(
        raw: &str,
        transport: &Arc<RfcommTransport>,
        state: &Arc<Mutex<AppState>>,
        tx_evt: &mpsc::Sender<TransportEvent>,
        proxy: &tao::event_loop::EventLoopProxy<UserEvent>,
    ) {
        let Ok(cmd_msg) = serde_json::from_str::<IpcCmd>(raw) else {
            return;
        };

        let tr = Arc::clone(transport);
        let st = Arc::clone(state);
        let tx = tx_evt.clone();
        let pr = proxy.clone();

        std::thread::spawn(move || {
            let preview = st.lock().unwrap().is_preview;
            match cmd_msg {
                IpcCmd::Ready => {}
                IpcCmd::Reconnect => {
                    st.lock().unwrap().is_preview = false;
                    connect_and_sync(&tr, &st, &tx, &pr);
                    return;
                }
                IpcCmd::Preview => {
                    st.lock().unwrap().enter_preview();
                }
                IpcCmd::DismissBanner => {
                    st.lock().unwrap().banner = None;
                }
                IpcCmd::SetAnc { mode, depth } => {
                    let target_depth = {
                        let mut s = st.lock().unwrap();
                        s.noise_mode = mode.clone();
                        if let Some(d) = depth {
                            s.anc_depth = d;
                        }
                        s.anc_depth.clone()
                    };
                    if !preview {
                        let mask = anc_mask_for(&mode, &target_depth);
                        let payload = vec![0x01, 0x01, (mask & 0xFF) as u8];
                        if let Err(e) = tr.request(cmd::ANC_WRITE, payload, Duration::from_secs(2))
                        {
                            st.lock().unwrap().banner = Some(e);
                        } else {
                            std::thread::sleep(Duration::from_millis(120));
                            refresh_live(&tr, &st, &pr);
                        }
                    }
                }
                IpcCmd::SetHoldCycle { mask } => {
                    if mask == 0 {
                        return;
                    }
                    st.lock().unwrap().hold_cycle_mask = mask;
                    if !preview {
                        let payload = hold_cycle_payload(mask);
                        if let Err(e) = tr.request(cmd::ANC_WRITE, payload, Duration::from_secs(2))
                        {
                            st.lock().unwrap().banner = Some(e);
                        }
                    }
                }
                IpcCmd::ToggleFeature { id } => {
                    let (fid, next) = {
                        let mut s = st.lock().unwrap();
                        match id.as_str() {
                            "dynamic" => {
                                s.dynamic_audio = !s.dynamic_audio;
                                (feature::DYNAMIC_AUDIO, s.dynamic_audio)
                            }
                            "wind" => {
                                s.wind_noise = !s.wind_noise;
                                (feature::WIND_NOISE, s.wind_noise)
                            }
                            "game" => {
                                s.game_mode = !s.game_mode;
                                (feature::GAME_MODE, s.game_mode)
                            }
                            "dual" => {
                                s.dual_device = !s.dual_device;
                                (feature::DUAL_CONNECTION, s.dual_device)
                            }
                            "volume" => {
                                s.volume_enhancer = !s.volume_enhancer;
                                let next = s.volume_enhancer;
                                drop(s);
                                if !preview {
                                    if let Err(e) = tr.request(
                                        cmd::VOLUME_ENHANCER,
                                        vec![u8::from(next)],
                                        Duration::from_secs(2),
                                    ) {
                                        st.lock().unwrap().banner = Some(e);
                                    }
                                }
                                let _ = pr.send_event(UserEvent::SyncUi);
                                return;
                            }
                            _ => return,
                        }
                    };
                    if !preview {
                        if let Err(e) = tr.request(
                            cmd::FEATURE_WRITE,
                            vec![fid, u8::from(next)],
                            Duration::from_secs(2),
                        ) {
                            st.lock().unwrap().banner = Some(e);
                        } else if fid == feature::GAME_MODE {
                            std::thread::sleep(Duration::from_millis(600));
                            if let Ok(raw) = tr.request(
                                cmd::FEATURES_READ,
                                vec![1, fid],
                                Duration::from_secs(2),
                            ) {
                                if let Some(d) = protocol::decode_packet(&protocol::Packet {
                                    cmd: 0x810D,
                                    seq: 0,
                                    payload: raw,
                                }) {
                                    let mut dummy = false;
                                    apply_decoded(&mut st.lock().unwrap(), d, &mut dummy);
                                }
                            }
                        } else if fid == feature::DUAL_CONNECTION {
                            let _ = tr.request(
                                cmd::DUAL_FOLLOWUP,
                                vec![0x08, 0x00, u8::from(!next)],
                                Duration::from_secs(2),
                            );
                        }
                    }
                }
                IpcCmd::SetEq { id } => {
                    st.lock().unwrap().eq_preset_id = id;
                    if !preview {
                        let _ = tr.request(cmd::EQ_SELECT, vec![id], Duration::from_secs(2));
                    }
                }
                IpcCmd::SetBassBand { band, level } => {
                    if (1..=3).contains(&band) {
                        st.lock().unwrap().bass_bands[(band - 1) as usize] = level;
                        if !preview {
                            let _ = tr.request(
                                cmd::BASS_SET,
                                vec![0xFB, 0x05, level as u8, band],
                                Duration::from_secs(2),
                            );
                        }
                    }
                }
                IpcCmd::SetSpatial { on } => {
                    st.lock().unwrap().spatial_audio = on;
                    if !preview {
                        let _ = tr.request(
                            cmd::FEATURE_WRITE,
                            vec![feature::SPATIAL_AUDIO, u8::from(on)],
                            Duration::from_secs(2),
                        );
                    }
                }
                IpcCmd::DualAction { mac, op } => {
                    if !preview {
                        let mut p = vec![0x01];
                        p.extend(mac.iter().take(6));
                        p.push(op);
                        if tr
                            .request(cmd::DEVICE_ACTION, p, Duration::from_secs(2))
                            .is_err()
                        {
                            let mut rev: Vec<u8> = mac.into_iter().take(6).collect();
                            rev.reverse();
                            let code = if op == 1 {
                                0x01
                            } else if op == 0 {
                                0x02
                            } else {
                                0x03
                            };
                            let mut p2 = vec![code];
                            p2.extend(rev);
                            let _ = tr.request(cmd::DEVICE_MANAGER, p2, Duration::from_secs(2));
                        }
                        std::thread::sleep(Duration::from_millis(300));
                        if let Ok(raw) =
                            tr.request(cmd::DEVICES_READ, vec![], Duration::from_secs(2))
                        {
                            if let Some(d) = protocol::decode_packet(&protocol::Packet {
                                cmd: 0x8112,
                                seq: 0,
                                payload: raw,
                            }) {
                                let mut dummy = false;
                                apply_decoded(&mut st.lock().unwrap(), d, &mut dummy);
                            }
                        }
                    } else if op == 2 {
                        let mut s = st.lock().unwrap();
                        s.dual_devices.retain(|d| d.raw_mac != mac);
                    }
                }
                IpcCmd::FitTest => {
                    let cur = st.lock().unwrap().fit_state.clone();
                    if cur == "running" {
                        st.lock().unwrap().fit_state = "idle".into();
                        if !preview {
                            let _ = tr.request(cmd::FIT_TEST, vec![0x00], Duration::from_secs(2));
                        }
                    } else {
                        st.lock().unwrap().fit_state = "running".into();
                        let _ = pr.send_event(UserEvent::SyncUi);
                        if preview {
                            std::thread::sleep(Duration::from_secs(2));
                            let mut s = st.lock().unwrap();
                            if s.fit_state == "running" {
                                s.fit_state = "completed".into();
                                s.fit_left = Some(1);
                                s.fit_right = Some(1);
                            }
                        } else if let Err(e) =
                            tr.request(cmd::FIT_TEST, vec![0x01], Duration::from_secs(2))
                        {
                            let mut s = st.lock().unwrap();
                            s.fit_state = "idle".into();
                            s.banner = Some(e);
                        }
                    }
                }
                IpcCmd::FindBuds => {
                    let next = {
                        let mut s = st.lock().unwrap();
                        s.ringing = !s.ringing;
                        s.ringing
                    };
                    if !preview {
                        let _ = tr.request(
                            cmd::FIND_BUDS,
                            vec![u8::from(next)],
                            Duration::from_secs(2),
                        );
                    }
                }
                IpcCmd::SetGesture {
                    side,
                    act,
                    fn_code,
                } => {
                    let table = {
                        let mut s = st.lock().unwrap();
                        for b in &mut s.gestures {
                            if b.device == side && b.button == 1 && b.action == act {
                                b.function = fn_code;
                            }
                        }
                        s.gestures.clone()
                    };
                    if !preview {
                        let mut payload = vec![table.len() as u8];
                        for b in table {
                            payload.extend_from_slice(&[b.device, b.button, b.action, b.function]);
                        }
                        let _ =
                            tr.request(cmd::GESTURES_WRITE, payload, Duration::from_secs(2));
                    }
                }
                IpcCmd::ToggleStartup => {
                    let next = !win_os::is_startup_enabled();
                    win_os::mark_startup_prompted();
                    if let Err(err) = win_os::set_startup_enabled(next) {
                        st.lock().unwrap().banner = Some(err);
                    } else {
                        let _ = pr.send_event(UserEvent::StartupChanged(next));
                        return;
                    }
                }
                IpcCmd::Resize { .. } | IpcCmd::Close => {}
            }
            let _ = pr.send_event(UserEvent::SyncUi);
        });
    }

    fn base64_encode(input: &[u8]) -> String {
        const TBL: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut out = String::with_capacity((input.len() + 2) / 3 * 4);
        for chunk in input.chunks(3) {
            let b0 = chunk[0] as u32;
            let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
            let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
            let n = (b0 << 16) | (b1 << 8) | b2;
            out.push(TBL[((n >> 18) & 63) as usize] as char);
            out.push(TBL[((n >> 12) & 63) as usize] as char);
            out.push(if chunk.len() > 1 {
                TBL[((n >> 6) & 63) as usize] as char
            } else {
                '='
            });
            out.push(if chunk.len() > 2 {
                TBL[(n & 63) as usize] as char
            } else {
                '='
            });
        }
        out
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn flyout_origin_ignores_empty_tray_rect() {
            let work = RECT {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1032,
            };
            let empty_rect = tray_icon::Rect::default();
            let layout =
                compute_flyout_layout(work, 1.0, 392.0, 280.0, Some(empty_rect));
            assert_eq!(layout.x, 1920.0 - 392.0 - 12.0);
            assert_eq!(layout.y, 1032.0 - 280.0 - 12.0);
            assert_eq!(layout.height, 280.0);
        }

        #[test]
        fn flyout_origin_centers_over_tray_icon_and_clamps() {
            let work = RECT {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1032,
            };
            let mut icon_rect = tray_icon::Rect::default();
            icon_rect.position.x = 1780.0;
            icon_rect.position.y = 1040.0;
            icon_rect.size.width = 24;
            icon_rect.size.height = 24;
            let layout =
                compute_flyout_layout(work, 1.0, 392.0, 760.0, Some(icon_rect));
            assert_eq!(layout.x, 1920.0 - 392.0 - 12.0);
            assert_eq!(layout.y, 1032.0 - 760.0 - 12.0);
            assert_eq!(layout.height, 760.0);
        }

        #[test]
        fn flyout_clamps_tall_expanded_panel_on_high_dpi_laptop() {
            // 1920x1080 @ 150% DPI -> logical work height 688
            let work = RECT {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1032,
            };
            let layout = compute_flyout_layout(work, 1.5, 392.0, 780.0, None);
            assert!((layout.max_height - 664.0).abs() < 0.01);
            assert!((layout.height - 664.0).abs() < 0.01);
            assert!((layout.y - 12.0).abs() < 0.01);
        }
    }
}
