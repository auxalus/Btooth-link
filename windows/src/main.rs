#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

#[cfg(windows)]
mod bluetooth;
mod protocol;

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

    use protocol::{anc_mask_for, cmd, decode_anc_mask, feature, push, AppState, Decoded};
    use serde::Deserialize;

    use bluetooth::{find_preferred_connected_device, RfcommTransport, TransportEvent};
    use tao::dpi::{LogicalPosition, LogicalSize};
    use tao::event::{Event, StartCause, WindowEvent};
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tao::platform::windows::{WindowBuilderExtWindows, WindowExtWindows};
    use tao::window::{Window, WindowBuilder};
    use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
    use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::Graphics::Dwm::{DwmExtendFrameIntoClientArea, DwmSetWindowAttribute};
    use windows_sys::Win32::UI::Controls::MARGINS;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetAncestor, GetForegroundWindow, GetWindow, GetWindowLongPtrW, IsChild,
        SetForegroundWindow, SetWindowLongPtrW, SystemParametersInfoW, GA_ROOTOWNER, GWL_EXSTYLE,
        GW_OWNER, SPI_GETWORKAREA, WS_EX_TOOLWINDOW,
    };
    use wry::{WebView, WebViewBuilder};

    const PANEL_WIDTH: f64 = 392.0;

    #[derive(Debug)]
    enum UserEvent {
        Tray(TrayIconEvent),
        Menu(MenuEvent),
        Ipc(String),
        SyncUi,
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
    }

    pub fn run() {
        let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
        let proxy = event_loop.create_proxy();

        let tray_proxy = proxy.clone();
        TrayIconEvent::set_event_handler(Some(move |ev| {
            let _ = tray_proxy.send_event(UserEvent::Tray(ev));
        }));
        let menu_proxy = proxy.clone();
        MenuEvent::set_event_handler(Some(move |ev| {
            let _ = menu_proxy.send_event(UserEvent::Menu(ev));
        }));

        let menu_reconnect = MenuItem::new("Reconnect Earbuds", true, None);
        let menu_preview = MenuItem::new("Preview UI Mode", true, None);
        let menu_find = MenuItem::new("Find My Earbuds", true, None);
        let menu_quit = MenuItem::new("Quit MacLink", true, None);

        let tray_menu = Menu::new();
        let _ = tray_menu.append_items(&[
            &menu_reconnect,
            &menu_preview,
            &menu_find,
            &PredefinedMenuItem::separator(),
            &menu_quit,
        ]);

        let tray_icon: TrayIcon = TrayIconBuilder::new()
            .with_menu(Box::new(tray_menu))
            .with_menu_on_left_click(false)
            .with_tooltip("MacLink — realme Buds T310")
            .with_icon(build_tray_icon())
            .build()
            .expect("tray icon");

        let window = WindowBuilder::new()
            .with_title("MacLink")
            .with_inner_size(LogicalSize::new(PANEL_WIDTH, 250.0))
            .with_decorations(false)
            .with_transparent(true)
            .with_always_on_top(true)
            .with_visible(false)
            .with_skip_taskbar(true)
            .build(&event_loop)
            .expect("flyout window");

        configure_windows_acrylic(&window);

        let html = build_html();
        let ipc_proxy = proxy.clone();
        let webview = WebViewBuilder::new()
            .with_transparent(true)
            .with_focused(false)
            .with_html(html)
            .with_ipc_handler(move |req| {
                let _ = ipc_proxy.send_event(UserEvent::Ipc(req.body().to_string()));
            })
            .build(&window)
            .expect("webview");

        let state = Arc::new(Mutex::new(AppState::default()));
        let transport = Arc::new(RfcommTransport::new());
        let (tx_evt, rx_evt) = mpsc::channel::<TransportEvent>();

        // Background Bluetooth event dispatcher
        let st_bg = Arc::clone(&state);
        let tr_bg = Arc::clone(&transport);
        let ui_proxy = proxy.clone();
        let tx_bg = tx_evt.clone();
        std::thread::spawn(move || {
            loop {
                match rx_evt.recv_timeout(Duration::from_secs(30)) {
                    Ok(TransportEvent::Packet(decoded)) => {
                        let mut need_battery_refresh = false;
                        {
                            let mut s = st_bg.lock().unwrap();
                            apply_decoded(&mut s, decoded, &mut need_battery_refresh);
                        }
                        let _ = ui_proxy.send_event(UserEvent::SyncUi);
                        if need_battery_refresh {
                            std::thread::sleep(Duration::from_millis(350));
                            if let Ok(raw) = tr_bg.request(cmd::BATTERY, vec![], Duration::from_secs(2)) {
                                if let Some(Decoded::Battery(cells)) = protocol::decode_packet(&protocol::Packet {
                                    cmd: 0x8106,
                                    seq: 0,
                                    payload: raw,
                                }) {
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
                            if let Ok(raw) = tr_bg.request(cmd::BATTERY, vec![], Duration::from_secs(2)) {
                                if let Some(Decoded::Battery(cells)) = protocol::decode_packet(&protocol::Packet {
                                    cmd: 0x8106,
                                    seq: 0,
                                    payload: raw,
                                }) {
                                    st_bg.lock().unwrap().apply_battery(&cells);
                                    let _ = ui_proxy.send_event(UserEvent::SyncUi);
                                }
                            }
                        }
                    }
                    Err(mpsc::RecvTimeoutError::Disconnected) => break,
                }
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
        let mut current_height: f64 = 250.0;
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
                    // Hide on press if already open so the matching release doesn't reopen it.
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
                        show_flyout(
                            &window,
                            &webview,
                            hwnd,
                            current_height,
                            last_tray_rect,
                            &mut is_visible,
                            &mut opened_at,
                        );

                        let tr = Arc::clone(&transport);
                        let st = Arc::clone(&state);
                        let pr = proxy.clone();
                        std::thread::spawn(move || refresh_live(&tr, &st, &pr));
                    }
                }
                Event::UserEvent(UserEvent::Menu(ev)) => {
                    if ev.id == menu_quit.id() {
                        transport.close();
                        should_exit = true;
                        *control_flow = ControlFlow::Exit;
                    } else if ev.id == menu_reconnect.id() {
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
                        } else {
                            s.enter_preview();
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
                    }
                }
                Event::UserEvent(UserEvent::Ipc(raw)) => {
                    match serde_json::from_str::<IpcCmd>(&raw) {
                        Ok(IpcCmd::Resize { height }) => {
                            let clamped = height.clamp(160.0, 740.0);
                            if (clamped - current_height).abs() > 1.0 {
                                current_height = clamped;
                                position_above_tray(
                                    &window,
                                    PANEL_WIDTH,
                                    current_height,
                                    last_tray_rect,
                                );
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

    fn show_flyout(
        window: &Window,
        webview: &WebView,
        hwnd: HWND,
        current_height: f64,
        last_tray_rect: Option<tray_icon::Rect>,
        is_visible: &mut bool,
        opened_at: &mut Option<Instant>,
    ) {
        let _ = webview.evaluate_script(
            "if (window.resetToMainCollapsed) window.resetToMainCollapsed()",
        );
        position_above_tray(window, PANEL_WIDTH, current_height, last_tray_rect);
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

    fn configure_windows_acrylic(window: &Window) {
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

            let dark: u32 = 1;
            let corner_round: u32 = 2; // DWMWCP_ROUND
            let acrylic: u32 = 3; // DWMSBT_TRANSIENTWINDOW
            let _ = DwmSetWindowAttribute(hwnd, 20, (&dark as *const u32).cast(), 4);
            let _ = DwmSetWindowAttribute(hwnd, 33, (&corner_round as *const u32).cast(), 4);
            let _ = DwmSetWindowAttribute(hwnd, 38, (&acrylic as *const u32).cast(), 4);
        }
    }

    fn compute_flyout_origin(
        work: RECT,
        scale: f64,
        logical_w: f64,
        logical_h: f64,
        tray_rect: Option<tray_icon::Rect>,
    ) -> (f64, f64) {
        let work_left = work.left as f64 / scale;
        let work_right = work.right as f64 / scale;
        let work_bottom = work.bottom as f64 / scale;
        let margin = 12.0;

        let valid_rect = tray_rect.filter(|r| {
            r.size.width > 0
                && r.size.height > 0
                && r.position.x >= work.left as f64
                && r.position.x <= work.right as f64
        });

        let ideal_x = if let Some(r) = valid_rect {
            let center_px = r.position.x + (r.size.width as f64 / 2.0);
            (center_px / scale) - (logical_w / 2.0)
        } else {
            work_right - logical_w - margin
        };
        let x = ideal_x
            .max(work_left + margin)
            .min(work_right - logical_w - margin);
        let y = (work_bottom - logical_h - margin).max(8.0);
        (x, y)
    }

    fn position_above_tray(
        window: &Window,
        logical_w: f64,
        logical_h: f64,
        tray_rect: Option<tray_icon::Rect>,
    ) {
        let scale = window.scale_factor();
        let mut work: RECT = unsafe { std::mem::zeroed() };
        let ok = unsafe { SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut work as *mut RECT).cast(), 0) };
        if ok == 0 {
            work = RECT {
                left: 0,
                top: 0,
                right: (1920.0 * scale) as i32,
                bottom: (1032.0 * scale) as i32,
            };
        }
        let (x, y) = compute_flyout_origin(work, scale, logical_w, logical_h, tray_rect);
        window.set_inner_size(LogicalSize::new(logical_w, logical_h));
        window.set_outer_position(LogicalPosition::new(x, y));
    }

    fn build_tray_icon() -> Icon {
        // Draw a crisp 32x32 white/accent wireless earbuds glyph for the Windows taskbar tray
        let mut rgba = vec![0u8; 32 * 32 * 4];
        let mut set_px = |x: i32, y: i32, r: u8, g: u8, b: u8, a: u8| {
            if (0..32).contains(&x) && (0..32).contains(&y) {
                let idx = ((y as usize * 32) + x as usize) * 4;
                rgba[idx] = r;
                rgba[idx + 1] = g;
                rgba[idx + 2] = b;
                rgba[idx + 3] = a;
            }
        };
        let draw_bud = |cx: i32, cy: i32, stem_dx: i32, set: &mut dyn FnMut(i32, i32, u8, u8, u8, u8)| {
            // Rounded earbud head
            for dy in -5..=5 {
                for dx in -5..=5 {
                    let d2 = dx * dx + dy * dy;
                    if d2 <= 25 {
                        set(cx + dx, cy + dy, 240, 244, 252, 255);
                    }
                }
            }
            // Ear tip nub pointing inward
            for dy in -2..=2 {
                for dx in 0..=3 {
                    let tip_x = cx - stem_dx.signum() * (4 + dx);
                    set(tip_x, cy + dy, 156, 194, 255, 255);
                }
            }
            // Stem extending downward
            for sy in 3..=14 {
                for sx in -1..=2 {
                    set(cx + stem_dx + sx, cy + sy, 232, 238, 248, 255);
                }
            }
        };
        draw_bud(9, 10, -1, &mut set_px);
        draw_bud(23, 10, 1, &mut set_px);

        if let Ok(icon) = Icon::from_rgba(rgba, 32, 32) {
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
            if transport.request(cmd::SUBSCRIBE, p, Duration::from_secs(2)).is_err() {
                for code in subs {
                    let _ = transport.request(cmd::REGISTER_ONE, vec![code], Duration::from_secs(2));
                }
            }
        }

        state.lock().unwrap().connection_status = "Connected".into();
        refresh_live(transport, state, proxy);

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
            if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x810D, seq: 0, payload: raw }) {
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
                if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: rsp, seq: 0, payload: raw }) {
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
            if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x8106, seq: 0, payload: raw }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        if let Ok(raw) = transport.request(cmd::WEARING, vec![], Duration::from_secs(2)) {
            if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x8109, seq: 0, payload: raw }) {
                let mut dummy = false;
                apply_decoded(&mut state.lock().unwrap(), d, &mut dummy);
            }
        }
        if let Ok(raw) = transport.request(cmd::ANC_READ, vec![0x01, 0x01], Duration::from_secs(2)) {
            if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x810C, seq: 0, payload: raw }) {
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
                        if let Err(e) = tr.request(cmd::ANC_WRITE, payload, Duration::from_secs(2)) {
                            st.lock().unwrap().banner = Some(e);
                        } else {
                            std::thread::sleep(Duration::from_millis(120));
                            refresh_live(&tr, &st, &pr);
                        }
                    }
                }
                IpcCmd::ToggleFeature { id } => {
                    let (fid, next) = {
                        let mut s = st.lock().unwrap();
                        match id.as_str() {
                            "dynamic" => { s.dynamic_audio = !s.dynamic_audio; (feature::DYNAMIC_AUDIO, s.dynamic_audio) }
                            "wind" => { s.wind_noise = !s.wind_noise; (feature::WIND_NOISE, s.wind_noise) }
                            "game" => { s.game_mode = !s.game_mode; (feature::GAME_MODE, s.game_mode) }
                            "dual" => { s.dual_device = !s.dual_device; (feature::DUAL_CONNECTION, s.dual_device) }
                            "volume" => {
                                s.volume_enhancer = !s.volume_enhancer;
                                let next = s.volume_enhancer;
                                drop(s);
                                if !preview {
                                    if let Err(e) = tr.request(cmd::VOLUME_ENHANCER, vec![u8::from(next)], Duration::from_secs(2)) {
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
                        if let Err(e) = tr.request(cmd::FEATURE_WRITE, vec![fid, u8::from(next)], Duration::from_secs(2)) {
                            st.lock().unwrap().banner = Some(e);
                        } else if fid == feature::GAME_MODE {
                            std::thread::sleep(Duration::from_millis(600));
                            if let Ok(raw) = tr.request(cmd::FEATURES_READ, vec![1, fid], Duration::from_secs(2)) {
                                if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x810D, seq: 0, payload: raw }) {
                                    let mut dummy = false;
                                    apply_decoded(&mut st.lock().unwrap(), d, &mut dummy);
                                }
                            }
                        } else if fid == feature::DUAL_CONNECTION {
                            let _ = tr.request(cmd::DUAL_FOLLOWUP, vec![0x08, 0x00, u8::from(!next)], Duration::from_secs(2));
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
                            let _ = tr.request(cmd::BASS_SET, vec![0xFB, 0x05, level as u8, band], Duration::from_secs(2));
                        }
                    }
                }
                IpcCmd::SetSpatial { on } => {
                    st.lock().unwrap().spatial_audio = on;
                    if !preview {
                        let _ = tr.request(cmd::FEATURE_WRITE, vec![feature::SPATIAL_AUDIO, u8::from(on)], Duration::from_secs(2));
                    }
                }
                IpcCmd::DualAction { mac, op } => {
                    if !preview {
                        let mut p = vec![0x01];
                        p.extend(mac.iter().take(6));
                        p.push(op);
                        if tr.request(cmd::DEVICE_ACTION, p, Duration::from_secs(2)).is_err() {
                            let mut rev: Vec<u8> = mac.into_iter().take(6).collect();
                            rev.reverse();
                            let code = if op == 1 { 0x01 } else if op == 0 { 0x02 } else { 0x03 };
                            let mut p2 = vec![code];
                            p2.extend(rev);
                            let _ = tr.request(cmd::DEVICE_MANAGER, p2, Duration::from_secs(2));
                        }
                        std::thread::sleep(Duration::from_millis(300));
                        if let Ok(raw) = tr.request(cmd::DEVICES_READ, vec![], Duration::from_secs(2)) {
                            if let Some(d) = protocol::decode_packet(&protocol::Packet { cmd: 0x8112, seq: 0, payload: raw }) {
                                let mut dummy = false;
                                apply_decoded(&mut st.lock().unwrap(), d, &mut dummy);
                            }
                        }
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
                        } else if let Err(e) = tr.request(cmd::FIT_TEST, vec![0x01], Duration::from_secs(2)) {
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
                        let _ = tr.request(cmd::FIND_BUDS, vec![u8::from(next)], Duration::from_secs(2));
                    }
                }
                IpcCmd::SetGesture { side, act, fn_code } => {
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
                        let _ = tr.request(cmd::GESTURES_WRITE, payload, Duration::from_secs(2));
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
            out.push(if chunk.len() > 1 { TBL[((n >> 6) & 63) as usize] as char } else { '=' });
            out.push(if chunk.len() > 2 { TBL[(n & 63) as usize] as char } else { '=' });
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
            let (x, y) = compute_flyout_origin(work, 1.0, 392.0, 250.0, Some(empty_rect));
            assert_eq!(x, 1920.0 - 392.0 - 12.0);
            assert_eq!(y, 1032.0 - 250.0 - 12.0);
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
            let (x, y) = compute_flyout_origin(work, 1.0, 392.0, 250.0, Some(icon_rect));
            assert_eq!(x, 1920.0 - 392.0 - 12.0);
            assert_eq!(y, 1032.0 - 250.0 - 12.0);
        }
    }
}
