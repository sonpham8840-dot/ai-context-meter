//! AI Context Meter for Windows: tray icon + floating HUD (port of AppDelegate.swift).
#![windows_subsystem = "windows"]

use ai_context_meter::engine::{self, Cmd, Shared};
use ai_context_meter::hud::{self, Action, Hud, Theme, UiState, ViewData};
use ai_context_meter::models::*;
use ai_context_meter::reader::Reader;
use ai_context_meter::render::Renderer;
use ai_context_meter::apps::{classify, SHELL_CLASSES, SHELL_EXES};
use ai_context_meter::{paths, tray, win};
use std::num::NonZeroU32;
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuId, MenuItem, PredefinedMenuItem, Submenu};
use tray_icon::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use winit::application::ApplicationHandler;
use winit::dpi::{PhysicalPosition, PhysicalSize};
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::platform::windows::{CornerPreference, WindowAttributesExtWindows};
use winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
use winit::window::{Window, WindowId, WindowLevel};

enum UserEvent {
    Engine,
    Foreground,
    Tray(TrayIconEvent),
    Menu(MenuEvent),
}


struct Gfx {
    window: Arc<Window>,
    hwnd: isize,
    surface: softbuffer::Surface<Arc<Window>, Arc<Window>>,
    egui: egui_winit::State,
}

struct App {
    proxy: EventLoopProxy<UserEvent>,
    tx: Sender<Cmd>,
    shared: Arc<Mutex<Shared>>,
    ui: UiState,
    ctx: egui::Context,
    gfx: Option<Gfx>,
    renderer: Renderer,
    tray: Option<TrayIcon>,
    user_hid: bool,
    visible: bool,
    last_fg: Option<(u32, String, String)>,
    tray_key: Option<(String, i64, bool, String, bool)>,
    system_dark: bool,
    taskbar_dark: bool,
    seen_version: u64,
    last_minute: i64,
    next_tick: Instant,
    adjusting: bool,
    ui_dirty_at: Option<Instant>,
    styled_dark: Option<(bool, bool)>,
}

impl App {
    fn dark(&self) -> bool {
        match self.ui.theme {
            ThemeMode::Dark => true,
            ThemeMode::Light => false,
            ThemeMode::Auto => self.system_dark,
        }
    }

    fn view_data(&self) -> ViewData {
        let s = self.shared.lock().unwrap();
        ViewData {
            snapshot: s.snapshot.clone(),
            settings: s.settings.clone(),
            quota: s.quota.clone(),
            mode: s.mode,
            pinned: s.pinned.is_some(),
            previewing: s.preview.is_some(),
            fetching_rate: s.fetching_rate,
            syncing_pricing: s.syncing_pricing,
            pricing_status: s.pricing_status.clone(),
            saved: s.saved_until.map(|u| u > Instant::now()).unwrap_or(false),
        }
    }

    fn redraw(&self) {
        if let Some(g) = &self.gfx {
            if self.visible {
                g.window.request_redraw();
            }
        }
    }

    // MARK: visibility

    fn show_panel(&mut self) {
        let Some(g) = &self.gfx else { return };
        if !self.visible {
            win::show_no_activate(g.hwnd, self.ui.on_top);
            self.visible = true;
            self.ensure_on_screen();
        }
        self.redraw();
    }

    fn hide_panel(&mut self) {
        if let Some(g) = &self.gfx {
            win::hide(g.hwnd);
        }
        self.visible = false;
    }

    fn toggle_panel(&mut self) {
        if self.visible {
            self.user_hid = true;
            self.hide_panel();
        } else {
            self.user_hid = false;
            let _ = self.tx.send(Cmd::Refresh);
            self.show_panel();
        }
        self.rebuild_menu();
    }

    fn sync_visibility(&mut self, force: bool) {
        if self.user_hid {
            if self.visible {
                self.hide_panel();
            }
            return;
        }
        let Some(fg) = win::foreground() else { return };
        let key = (fg.pid, fg.class.clone(), fg.title.clone());
        if !force && self.last_fg.as_ref() == Some(&key) {
            return;
        }
        self.last_fg = Some(key);
        if fg.pid == std::process::id() {
            self.show_panel();
            return;
        }
        if SHELL_CLASSES.contains(&fg.class.as_str()) || SHELL_EXES.contains(&fg.name.as_str()) {
            return;
        }
        let enabled = |m: Mode| match m {
            Mode::Antigravity => true,
            Mode::ClaudeDesktop => self.ui.inc_claude,
            Mode::CodexDesktop => self.ui.inc_codex,
            Mode::Terminal => self.ui.inc_terminal,
        };
        match classify(&fg) {
            Some(m) if enabled(m) => {
                let _ = self.tx.send(Cmd::SetFocus(m, fg.title.clone()));
                self.show_panel();
            }
            _ if !self.ui.only_ai => self.show_panel(),
            _ => self.hide_panel(),
        }
    }

    // MARK: position (top-right anchored, physical pixels)

    fn anchor(&self) -> (i32, i32) {
        match self.ui.top_right {
            Some(tr) => tr,
            None => {
                let (_, top, right, _) = win::work_area_at(0, 0);
                (right - 8, top + 8)
            }
        }
    }

    fn place(&mut self, size: PhysicalSize<u32>) {
        let Some(g) = &self.gfx else { return };
        let (right, top) = self.anchor();
        let (l, t, r, b) = win::work_area_at(right - 20, top + 10);
        let (w, h) = (size.width as i32, size.height as i32);
        let x = (right - w).min(r - w - 4).max(l + 4);
        let y = top.min(b - h - 4).max(t + 4);
        self.adjusting = true;
        g.window.set_outer_position(PhysicalPosition::new(x, y));
        self.adjusting = false;
    }

    fn ensure_on_screen(&mut self) {
        if let Some(g) = &self.gfx {
            let size = g.window.inner_size();
            self.place(size);
        }
    }

    fn reset_position(&mut self) {
        self.ui.top_right = None;
        self.ui.save();
        self.user_hid = false;
        self.ensure_on_screen();
        self.show_panel();
    }

    // MARK: tray

    fn update_tray(&mut self) {
        let snap = self.shared.lock().unwrap().snapshot.clone();
        let key = snap.as_ref().map(|s| (s.conversation_id.clone(), (s.context_percent * 10.0) as i64, self.taskbar_dark, self.ui.tray_style.clone(), true))
            .unwrap_or((String::new(), -1, self.taskbar_dark, self.ui.tray_style.clone(), false));
        let tip = tray::tooltip(snap.as_deref());
        if let Some(t) = &self.tray {
            if self.tray_key.as_ref() != Some(&key) {
                let rgba = tray::icon_rgba(snap.as_deref(), &self.ui.tray_style, self.taskbar_dark);
                if let Ok(icon) = tray_icon::Icon::from_rgba(rgba, 32, 32) {
                    let _ = t.set_icon(Some(icon));
                }
                self.tray_key = Some(key);
            }
            let _ = t.set_tooltip(Some(tip));
        }
    }

    fn rebuild_menu(&mut self) {
        let Some(t) = &self.tray else { return };
        let m = Menu::new();
        let item = |id: &str, text: &str| MenuItem::with_id(MenuId::new(id), text, true, None);
        let check = |id: &str, text: &str, on: bool| CheckMenuItem::with_id(MenuId::new(id), text, true, on, None);
        let sep = PredefinedMenuItem::separator();
        let _ = m.append_items(&[
            &item("toggle", if self.visible { "Ẩn hộp nổi" } else { "Hiện hộp nổi" }),
            &item("mini", if self.ui.collapsed { "Mở rộng chi tiết" } else { "Thu gọn thành 1 dòng" }),
            &sep,
            &check("only_ai", "Chỉ hiện trên AI Apps", self.ui.only_ai),
            &check("inc_claude", "Theo dõi Claude Desktop", self.ui.inc_claude),
            &check("inc_codex", "Theo dõi Codex Desktop", self.ui.inc_codex),
            &check("inc_term", "Theo dõi Terminal & VS Code", self.ui.inc_terminal),
            &check("lock", "Khóa vị trí hộp nổi", self.ui.locked),
            &check("on_top", "Luôn nằm trên cùng", self.ui.on_top),
        ]);
        let theme = Submenu::with_items("Giao diện", true, &[
            &check("theme_auto", "Tự động theo hệ thống", self.ui.theme == ThemeMode::Auto),
            &check("theme_light", "Sáng (Light)", self.ui.theme == ThemeMode::Light),
            &check("theme_dark", "Tối (Dark)", self.ui.theme == ThemeMode::Dark),
        ]);
        let icon = Submenu::with_items("Biểu tượng khay hệ thống", true, &[
            &check("tray_ring", "Vòng tiến độ", self.ui.tray_style != "number"),
            &check("tray_number", "Vòng + số %", self.ui.tray_style == "number"),
        ]);
        let _ = m.append_items(&[
            &theme.unwrap(),
            &icon.unwrap(),
            &PredefinedMenuItem::separator(),
            &check("autostart", "Khởi động cùng Windows", win::is_start_on_login()),
            &item("sync_pricing", "Cập nhật bảng giá model ngay"),
            &item("edit_pricing", "Sửa bảng giá model (pricing.json)..."),
            &item("open_data", "Mở thư mục dữ liệu"),
            &item("reset_pos", "Đặt lại vị trí góc trên phải"),
            &PredefinedMenuItem::separator(),
            &item("quit", "Thoát AI Context Meter"),
        ]);
        t.set_menu(Some(Box::new(m)));
    }

    fn on_menu(&mut self, id: &str, el: &ActiveEventLoop) {
        match id {
            "toggle" => self.toggle_panel(),
            "mini" => {
                self.ui.collapsed = !self.ui.collapsed;
                self.ui.save();
                self.user_hid = false;
                self.show_panel();
            }
            "only_ai" => self.ui.only_ai = !self.ui.only_ai,
            "inc_claude" => self.ui.inc_claude = !self.ui.inc_claude,
            "inc_codex" => self.ui.inc_codex = !self.ui.inc_codex,
            "inc_term" => self.ui.inc_terminal = !self.ui.inc_terminal,
            "lock" => self.ui.locked = !self.ui.locked,
            "on_top" => {
                self.ui.on_top = !self.ui.on_top;
                if let Some(g) = &self.gfx {
                    g.window.set_window_level(if self.ui.on_top { WindowLevel::AlwaysOnTop } else { WindowLevel::Normal });
                }
            }
            "theme_auto" => self.ui.theme = ThemeMode::Auto,
            "theme_light" => self.ui.theme = ThemeMode::Light,
            "theme_dark" => self.ui.theme = ThemeMode::Dark,
            "tray_ring" => self.ui.tray_style = "ring".into(),
            "tray_number" => self.ui.tray_style = "number".into(),
            "autostart" => win::set_start_on_login(!win::is_start_on_login()),
            "sync_pricing" => {
                let _ = self.tx.send(Cmd::RefreshPricing);
            }
            "edit_pricing" => win::open_path(&Reader::new().ensure_pricing_file()),
            "open_data" => win::open_path(&paths::get().app_support),
            "reset_pos" => self.reset_position(),
            "quit" => {
                self.tray = None;
                el.exit();
                return;
            }
            _ => {}
        }
        self.ui.save();
        self.update_tray();
        self.sync_visibility(true);
        self.rebuild_menu();
        self.redraw();
    }

    // MARK: frame

    fn paint(&mut self) {
        let dark = self.dark();
        let data = self.view_data();
        let Some(g) = self.gfx.as_mut() else { return };
        let raw = g.egui.take_egui_input(&g.window);
        let mut size = egui::Vec2::ZERO;
        let mut actions = vec![];
        let ui = &mut self.ui;
        let mut theme_panel = egui::Color32::BLACK;
        let mut theme_border = egui::Color32::BLACK;
        let out = self.ctx.run_pass(raw, |ctx| {
            let mut h = Hud::new(&data, ui, dark);
            hud::apply_style(ctx, h.theme());
            size = h.show(ctx);
            theme_panel = h.theme().panel;
            theme_border = h.theme().border;
            actions = std::mem::take(&mut h.actions);
        });
        g.egui.handle_platform_output(&g.window, out.platform_output);
        self.renderer.update_textures(&out.textures_delta);
        let ppp = out.pixels_per_point;
        let prims = self.ctx.tessellate(out.shapes, ppp);

        let want = PhysicalSize::new(((size.x * ppp).ceil() as u32).max(40), ((size.y * ppp).ceil() as u32).max(20));
        let cur = g.window.inner_size();
        if want != cur {
            let _ = g.window.request_inner_size(want);
        }
        let (w, h) = (want.width.max(1), want.height.max(1));
        if let (Some(nw), Some(nh)) = (NonZeroU32::new(w), NonZeroU32::new(h)) {
            let _ = g.surface.resize(nw, nh);
            if let Ok(mut buf) = g.surface.buffer_mut() {
                self.renderer.paint(&prims, ppp, &mut buf, w as usize, h as usize, theme_panel);
                let _ = buf.present();
            }
        }
        // DWM border colour = panel blended with the hairline border.
        if self.styled_dark != Some((dark, self.ui.collapsed)) {
            let a = theme_border.a() as f32 / 255.0;
            let mix = |x: u8, y: u8| (x as f32 * a + y as f32 * (1.0 - a)) as u8;
            let [br, bg, bb, _] = theme_border.to_srgba_unmultiplied();
            win::style_hud_window(g.hwnd, dark, self.ui.collapsed, (mix(br, theme_panel.r()), mix(bg, theme_panel.g()), mix(bb, theme_panel.b())));
            self.styled_dark = Some((dark, self.ui.collapsed));
        }
        let delay = out.viewport_output.get(&egui::ViewportId::ROOT).map(|v| v.repaint_delay).unwrap_or(Duration::MAX);
        let window = g.window.clone();
        if want != cur {
            self.place(want);
            window.request_redraw();
        } else if delay.is_zero() {
            window.request_redraw();
        } else if delay < Duration::from_secs(5) {
            self.next_tick = self.next_tick.min(Instant::now() + delay);
        }
        for a in actions {
            self.act(a);
        }
    }

    fn act(&mut self, a: Action) {
        match a {
            Action::Cmd(c) => {
                let _ = self.tx.send(c);
            }
            Action::ToggleCollapse => {
                self.ui.collapsed = !self.ui.collapsed;
                self.ui.save();
                self.rebuild_menu();
            }
            Action::Hide => {
                self.user_hid = true;
                self.hide_panel();
                self.rebuild_menu();
            }
            Action::Drag => {
                if let Some(g) = &self.gfx {
                    let _ = g.window.drag_window();
                }
            }
            Action::ToggleLock => {
                self.ui.locked = !self.ui.locked;
                self.ui.save();
                self.rebuild_menu();
            }
            Action::SetTheme(t) => {
                self.ui.theme = t;
                self.ui.save();
                self.rebuild_menu();
            }
            Action::OpenPricing => win::open_path(&Reader::new().ensure_pricing_file()),
        }
        self.redraw();
    }
}

impl ApplicationHandler<UserEvent> for App {
    fn resumed(&mut self, el: &ActiveEventLoop) {
        if self.gfx.is_some() {
            return;
        }
        let attrs = Window::default_attributes()
            .with_title("AI Context Meter")
            .with_decorations(false)
            .with_resizable(false)
            .with_visible(false)
            .with_window_level(WindowLevel::AlwaysOnTop)
            .with_inner_size(winit::dpi::LogicalSize::new(hud::EXPANDED_WIDTH as f64, 400.0))
            .with_skip_taskbar(true)
            .with_undecorated_shadow(true)
            .with_corner_preference(CornerPreference::Round);
        let window = Arc::new(el.create_window(attrs).expect("create window"));
        let hwnd = match window.window_handle().map(|h| h.as_raw()) {
            Ok(RawWindowHandle::Win32(h)) => h.hwnd.get(),
            _ => 0,
        };
        let context = softbuffer::Context::new(window.clone()).expect("softbuffer context");
        let surface = softbuffer::Surface::new(&context, window.clone()).expect("softbuffer surface");
        let egui = egui_winit::State::new(self.ctx.clone(), egui::ViewportId::ROOT, &window, Some(window.scale_factor() as f32), None, None);
        self.gfx = Some(Gfx { window, hwnd, surface, egui });

        let rgba = tray::icon_rgba(None, &self.ui.tray_style, self.taskbar_dark);
        self.tray = TrayIconBuilder::new()
            .with_tooltip("AI Context Meter")
            .with_icon(tray_icon::Icon::from_rgba(rgba, 32, 32).expect("icon"))
            .with_menu_on_left_click(false)
            .build()
            .ok();
        self.rebuild_menu();
        self.update_tray();
        self.sync_visibility(true);
        el.set_control_flow(ControlFlow::WaitUntil(self.next_tick));
    }

    fn new_events(&mut self, el: &ActiveEventLoop, cause: StartCause) {
        if let StartCause::ResumeTimeReached { .. } = cause {
            let now = Instant::now();
            self.next_tick = now + Duration::from_secs(1);
            let (dark, tb) = (win::apps_use_dark_theme(), win::taskbar_dark());
            if dark != self.system_dark || tb != self.taskbar_dark {
                self.system_dark = dark;
                self.taskbar_dark = tb;
                self.update_tray();
                self.redraw();
            }
            let minute = chrono::Utc::now().timestamp() / 60;
            if minute != self.last_minute {
                self.last_minute = minute;
                self.redraw();
            }
            if let Some(at) = self.ui_dirty_at {
                if now.duration_since(at) > Duration::from_millis(400) {
                    self.ui.save();
                    self.ui_dirty_at = None;
                }
            }
            self.sync_visibility(false); // safety net for missed WinEvents
            self.redraw_if_hover_tooltip();
        }
        el.set_control_flow(ControlFlow::WaitUntil(self.next_tick));
    }

    fn user_event(&mut self, el: &ActiveEventLoop, ev: UserEvent) {
        match ev {
            UserEvent::Engine => {
                let v = self.shared.lock().unwrap().version;
                if v != self.seen_version {
                    self.seen_version = v;
                    self.update_tray();
                    self.redraw();
                }
            }
            UserEvent::Foreground => self.sync_visibility(false),
            UserEvent::Tray(TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. }) => self.toggle_panel(),
            UserEvent::Tray(_) => {}
            UserEvent::Menu(m) => self.on_menu(&m.id.0.clone(), el),
        }
    }

    fn window_event(&mut self, el: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        let Some(g) = self.gfx.as_mut() else { return };
        let resp = g.egui.on_window_event(&g.window, &event);
        match event {
            WindowEvent::RedrawRequested => self.paint(),
            WindowEvent::CloseRequested => {
                self.user_hid = true;
                self.hide_panel();
            }
            WindowEvent::Moved(pos) => {
                if !self.adjusting && self.visible {
                    let w = g.window.outer_size().width as i32;
                    self.ui.top_right = Some((pos.x + w, pos.y));
                    self.ui_dirty_at = Some(Instant::now());
                }
            }
            WindowEvent::ScaleFactorChanged { .. } => g.window.request_redraw(),
            _ => {
                if resp.repaint {
                    g.window.request_redraw();
                }
            }
        }
        el.set_control_flow(ControlFlow::WaitUntil(self.next_tick));
    }
}

impl App {
    /// egui shows tooltips after a delay without new input; give it a frame when one may be pending.
    fn redraw_if_hover_tooltip(&self) {
        if self.visible && self.ctx.is_pointer_over_egui() {
            self.redraw();
        }
    }
}

fn main() {
    if !win::single_instance() {
        return;
    }
    let event_loop = EventLoop::<UserEvent>::with_user_event().build().expect("event loop");
    let proxy = event_loop.create_proxy();

    let p = Arc::new(Mutex::new(proxy.clone()));
    let (tx, shared) = engine::spawn(move || {
        let _ = p.lock().unwrap().send_event(UserEvent::Engine);
    });
    let p = Arc::new(Mutex::new(proxy.clone()));
    win::spawn_foreground_hook(move || {
        let _ = p.lock().unwrap().send_event(UserEvent::Foreground);
    });
    let p = Mutex::new(proxy.clone());
    TrayIconEvent::set_event_handler(Some(move |e| {
        let _ = p.lock().unwrap().send_event(UserEvent::Tray(e));
    }));
    let p = Mutex::new(proxy.clone());
    MenuEvent::set_event_handler(Some(Arc::new(move |e: MenuEvent| {
        let _ = p.lock().unwrap().send_event(UserEvent::Menu(e));
    })));

    let ctx = egui::Context::default();
    hud::install_fonts(&ctx);
    let mut ui = UiState::load();
    ui.vnd_text = (shared.lock().unwrap().settings.usd_to_vnd as i64).to_string();
    let mut app = App {
        proxy,
        tx,
        shared,
        ui,
        ctx,
        gfx: None,
        renderer: Renderer::default(),
        tray: None,
        user_hid: false,
        visible: false,
        last_fg: None,
        tray_key: None,
        system_dark: win::apps_use_dark_theme(),
        taskbar_dark: win::taskbar_dark(),
        seen_version: 0,
        last_minute: 0,
        next_tick: Instant::now() + Duration::from_secs(1),
        adjusting: false,
        ui_dirty_at: None,
        styled_dark: None,
    };
    let _ = &app.proxy;
    let _ = Theme::new(false, Mode::ClaudeDesktop, "");
    event_loop.run_app(&mut app).expect("run");
}
