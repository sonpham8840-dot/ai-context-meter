//! Floating HUD drawn with egui (port of HUDView.swift): collapsed pill and expanded card.

#![allow(deprecated)] // egui 0.38 deprecates Id::new for IdSalt; ids here are stable string salts.

use crate::engine::Cmd;
use crate::models::*;
use egui::{
    pos2, vec2, Align, Color32, CornerRadius, CursorIcon, FontFamily, FontId, Id, Layout, Margin, Painter, Pos2, Rect,
    Response, RichText, Sense, Shape, Stroke, StrokeKind, TextEdit, Ui,
};
use std::sync::Arc;

pub const EXPANDED_WIDTH: f32 = 300.0;
const FONT_SCALE: f32 = 1.06;

// MARK: - UI state persisted between runs (same file/keys as the Python build)

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Tab {
    Context,
    Usage,
}

pub struct UiState {
    pub theme: ThemeMode,
    pub collapsed: bool,
    pub locked: bool,
    pub on_top: bool,
    pub only_ai: bool,
    pub inc_claude: bool,
    pub inc_codex: bool,
    pub inc_terminal: bool,
    pub tray_style: String,
    pub top_right: Option<(i32, i32)>,
    pub tab: Tab,
    pub show_compare: bool,
    pub show_sessions: bool,
    pub show_settings: bool,
    pub vnd_text: String,
    pub vnd_dirty: bool,
}

impl UiState {
    pub fn load() -> Self {
        let v: serde_json::Value = std::fs::read(&crate::paths::get().ui_state)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or(serde_json::Value::Null);
        let b = |k: &str, d: bool| v.get(k).and_then(|x| x.as_bool()).unwrap_or(d);
        let tr = match (v.get("topRightX").and_then(|x| x.as_i64()), v.get("topRightY").and_then(|x| x.as_i64())) {
            (Some(x), Some(y)) => Some((x as i32, y as i32)),
            _ => None,
        };
        UiState {
            theme: ThemeMode::from_key(v.get("themeMode").and_then(|x| x.as_str()).unwrap_or("auto")),
            collapsed: b("isCollapsed", false),
            locked: b("isPositionLocked", false),
            on_top: true,
            only_ai: b("onlyOverAIApps", true),
            inc_claude: b("includeClaudeDesktop", true),
            inc_codex: b("includeCodexDesktop", true),
            inc_terminal: b("includeTerminalAndEditor", true),
            tray_style: v.get("trayStyle").and_then(|x| x.as_str()).unwrap_or("ring").to_string(),
            top_right: tr,
            tab: Tab::Context,
            show_compare: false,
            show_sessions: false,
            show_settings: false,
            vnd_text: String::new(),
            vnd_dirty: false,
        }
    }

    pub fn save(&self) {
        let p = crate::paths::get();
        let _ = std::fs::create_dir_all(&p.app_support);
        let v = serde_json::json!({
            "themeMode": self.theme.key(),
            "isCollapsed": self.collapsed,
            "isPositionLocked": self.locked,
            "onlyOverAIApps": self.only_ai,
            "includeClaudeDesktop": self.inc_claude,
            "includeCodexDesktop": self.inc_codex,
            "includeTerminalAndEditor": self.inc_terminal,
            "trayStyle": self.tray_style,
            "topRightX": self.top_right.map(|t| t.0),
            "topRightY": self.top_right.map(|t| t.1),
        });
        let tmp = p.ui_state.with_extension("json.tmp");
        if std::fs::write(&tmp, serde_json::to_string_pretty(&v).unwrap_or_default()).is_ok() {
            let _ = std::fs::rename(&tmp, &p.ui_state);
        }
    }
}

pub enum Action {
    Cmd(Cmd),
    ToggleCollapse,
    Hide,
    Drag,
    ToggleLock,
    SetTheme(ThemeMode),
    OpenPricing,
}

/// Everything one frame needs from the engine, copied out under the lock.
pub struct ViewData {
    pub snapshot: Option<Arc<Snapshot>>,
    pub settings: MeterSettings,
    pub quota: QuotaStatus,
    pub mode: Mode,
    pub pinned: bool,
    pub previewing: bool,
    pub fetching_rate: bool,
    pub syncing_pricing: bool,
    pub pricing_status: String,
    pub saved: bool,
}

// MARK: - Palette

fn rgb(r: f32, g: f32, b: f32) -> Color32 {
    Color32::from_rgb((r * 255.0).round() as u8, (g * 255.0).round() as u8, (b * 255.0).round() as u8)
}
fn alpha(c: Color32, a: f32) -> Color32 {
    let [r, g, b, _] = c.to_array();
    Color32::from_rgba_unmultiplied(r, g, b, (a * 255.0).round() as u8)
}

const LEVEL_RED: Color32 = Color32::from_rgb(237, 74, 74);
const LEVEL_ORANGE: Color32 = Color32::from_rgb(240, 153, 36);
const LEVEL_GREEN: Color32 = Color32::from_rgb(31, 191, 125);
const ACCENT_BLUE: Color32 = Color32::from_rgb(59, 130, 245);
const TICK_CW: Color32 = Color32::from_rgb(240, 140, 46);
const TICK_CR: Color32 = Color32::from_rgb(15, 186, 130);
const TICK_OUT: Color32 = Color32::from_rgb(140, 92, 245);

pub struct Theme {
    pub dark: bool,
    pub panel: Color32,
    surface: Color32,
    footer: Color32,
    active_tab: Color32,
    pub border: Color32,
    hairline: Color32,
    vnd: Color32,
    claude: Color32,
    codex: Color32,
    primary: Color32,
    secondary: Color32,
    tertiary: Color32,
    neutral_tick: Color32,
    track: Color32,
    is_claude: bool,
    is_codex: bool,
    accent: Color32,
}

impl Theme {
    pub fn new(dark: bool, mode: Mode, source: &str) -> Self {
        let base = if dark { Color32::from_rgb(240, 241, 245) } else { Color32::from_rgb(22, 24, 30) };
        let is_claude = mode == Mode::ClaudeDesktop || source == "Claude" || source == "Claude Code";
        let is_codex = mode == Mode::CodexDesktop || source == "Codex";
        let claude = if dark { rgb(0.89, 0.52, 0.36) } else { rgb(0.82, 0.42, 0.26) };
        let codex = if dark { rgb(0.14, 0.78, 0.58) } else { rgb(0.04, 0.56, 0.40) };
        Theme {
            dark,
            panel: if dark { rgb(0.075, 0.080, 0.092) } else { rgb(0.985, 0.986, 0.992) },
            surface: if dark { rgb(0.115, 0.122, 0.140) } else { rgb(0.942, 0.946, 0.958) },
            footer: if dark { rgb(0.095, 0.100, 0.116) } else { rgb(0.956, 0.960, 0.970) },
            active_tab: if dark { rgb(0.180, 0.190, 0.218) } else { Color32::WHITE },
            border: if dark { alpha(Color32::WHITE, 0.13) } else { alpha(Color32::BLACK, 0.12) },
            hairline: if dark { alpha(Color32::WHITE, 0.08) } else { alpha(Color32::BLACK, 0.075) },
            vnd: if dark { rgb(0.20, 0.85, 0.58) } else { rgb(0.04, 0.56, 0.36) },
            claude,
            codex,
            primary: base,
            secondary: alpha(base, if dark { 0.62 } else { 0.60 }),
            tertiary: alpha(base, if dark { 0.40 } else { 0.38 }),
            neutral_tick: alpha(base, if dark { 0.10 } else { 0.085 }),
            track: alpha(base, 0.09),
            is_claude,
            is_codex,
            accent: if is_claude { claude } else if is_codex { codex } else { ACCENT_BLUE },
        }
    }

    fn model_color(&self, id: &str, i: usize) -> Color32 {
        let m = id.to_lowercase();
        if m.contains("neon") {
            rgb(0.39, 0.40, 0.95)
        } else if m.contains("hydrogen") {
            rgb(0.22, 0.74, 0.97)
        } else if m.contains("carbon") || m.contains("argon") {
            rgb(0.96, 0.62, 0.04)
        } else if m.contains("opus") {
            self.claude
        } else if m.contains("sonnet") || m.contains("sol") {
            rgb(0.55, 0.36, 0.96)
        } else if m.contains("haiku") || m.contains("flash") {
            rgb(0.06, 0.73, 0.51)
        } else if m.contains("astra") {
            self.codex
        } else if m.contains("gpt-5") {
            ACCENT_BLUE
        } else if m.contains("gpt") || m.contains("codex") {
            rgb(0.66, 0.33, 0.97)
        } else {
            [self.accent, rgb(0.22, 0.74, 0.97), rgb(0.06, 0.73, 0.51), rgb(0.96, 0.62, 0.04), rgb(0.55, 0.36, 0.96)][i % 5]
        }
    }
}

fn level_color(p: f64) -> Color32 {
    if p >= 80.0 {
        LEVEL_RED
    } else if p >= 55.0 {
        LEVEL_ORANGE
    } else {
        LEVEL_GREEN
    }
}
fn quota_color(r: f64) -> Color32 {
    if r <= 20.0 {
        LEVEL_RED
    } else if r <= 45.0 {
        LEVEL_ORANGE
    } else {
        LEVEL_GREEN
    }
}

// MARK: - Fonts & text

pub fn install_fonts(ctx: &egui::Context) {
    let mut defs = egui::FontDefinitions::default();
    let fonts_dir = std::path::Path::new(&std::env::var("WINDIR").unwrap_or_else(|_| "C:\\Windows".into())).join("Fonts");
    let mut load = |key: &str, file: &str| -> bool {
        match std::fs::read(fonts_dir.join(file)) {
            Ok(bytes) => {
                defs.font_data.insert(key.into(), Arc::new(egui::FontData::from_owned(bytes)));
                true
            }
            Err(_) => false,
        }
    };
    let ui = load("ui", "segoeui.ttf");
    let sb = load("ui-sb", "seguisb.ttf");
    let b = load("ui-b", "segoeuib.ttf");
    let mono = load("mono", "consola.ttf");
    let mono_b = load("mono-b", "consolab.ttf");
    let mut fam = |name: FontFamily, keys: Vec<(&str, bool)>| {
        let mut list: Vec<String> = keys.into_iter().filter(|(_, ok)| *ok).map(|(k, _)| k.to_string()).collect();
        let existing = defs.families.get(&FontFamily::Proportional).cloned().unwrap_or_default();
        list.extend(existing);
        defs.families.insert(name, list);
    };
    fam(FontFamily::Name("sb".into()), vec![("ui-sb", sb), ("ui", ui)]);
    fam(FontFamily::Name("b".into()), vec![("ui-b", b), ("ui", ui)]);
    fam(FontFamily::Name("mono-b".into()), vec![("mono-b", mono_b), ("mono", mono), ("ui-b", b)]);
    fam(FontFamily::Monospace, vec![("mono", mono), ("ui", ui)]);
    fam(FontFamily::Proportional, vec![("ui", ui)]);
    ctx.set_fonts(defs);
}

#[derive(Clone, Copy)]
enum W {
    R,
    M,
    SB,
    B,
}

fn font(size: f32, w: W, mono: bool) -> FontId {
    let fam = match (mono, w) {
        (true, W::SB | W::B) => FontFamily::Name("mono-b".into()),
        (true, _) => FontFamily::Monospace,
        (false, W::SB) => FontFamily::Name("sb".into()),
        (false, W::B) => FontFamily::Name("b".into()),
        (false, _) => FontFamily::Proportional,
    };
    FontId::new(size * FONT_SCALE, fam)
}

fn rt(s: impl Into<String>, size: f32, color: Color32, w: W) -> RichText {
    RichText::new(s).font(font(size, w, false)).color(color)
}
fn mono(s: impl Into<String>, size: f32, color: Color32, w: W) -> RichText {
    RichText::new(s).font(font(size, w, true)).color(color)
}
fn caps(s: &str, size: f32, color: Color32, tracking: f32) -> RichText {
    rt(s, size, color, W::B).extra_letter_spacing(tracking)
}

fn label(ui: &mut Ui, t: RichText) -> Response {
    ui.add(egui::Label::new(t).selectable(false))
}
fn label_trunc(ui: &mut Ui, t: RichText) -> Response {
    ui.add(egui::Label::new(t).selectable(false).truncate())
}

fn tip(r: Response, title: &str, detail: &str) -> Response {
    let (title, detail) = (title.to_string(), detail.to_string());
    r.on_hover_ui(move |ui| {
        ui.set_max_width(230.0);
        let col = ui.visuals().text_color();
        ui.label(RichText::new(title).font(font(9.5, W::SB, false)).color(col));
        ui.label(RichText::new(detail).font(font(9.0, W::R, false)).color(alpha(col, 0.65)));
    })
}

// MARK: - Shapes

fn dot(ui: &mut Ui, c: Color32, size: f32, square: bool) -> Response {
    let (r, resp) = ui.allocate_exact_size(vec2(size, size), Sense::hover());
    if square {
        ui.painter().rect_filled(r, CornerRadius::same(2), c);
    } else {
        ui.painter().circle_filled(r.center(), size / 2.0, c);
    }
    resp
}

fn hairline(ui: &mut Ui, t: &Theme) {
    let w = ui.available_width();
    let (r, _) = ui.allocate_exact_size(vec2(w, 1.0), Sense::hover());
    ui.painter().rect_filled(r, CornerRadius::ZERO, t.hairline);
}

fn glyph(p: &Painter, kind: &str, c: Pos2, g: f32, col: Color32) {
    let s = Stroke::new(1.35, col);
    let h = g / 2.0;
    let pt = |dx: f32, dy: f32| pos2(c.x + dx * h, c.y + dy * h);
    match kind {
        "chevron.down" => {
            p.line_segment([pt(-0.75, -0.3), pt(0.0, 0.4)], s);
            p.line_segment([pt(0.0, 0.4), pt(0.75, -0.3)], s);
        }
        "chevron.right" => {
            p.line_segment([pt(-0.3, -0.75), pt(0.4, 0.0)], s);
            p.line_segment([pt(0.4, 0.0), pt(-0.3, 0.75)], s);
        }
        "minus" => {
            p.line_segment([pt(-0.8, 0.0), pt(0.8, 0.0)], s);
        }
        "xmark" => {
            p.line_segment([pt(-0.65, -0.65), pt(0.65, 0.65)], s);
            p.line_segment([pt(0.65, -0.65), pt(-0.65, 0.65)], s);
        }
        "pin" | "pin.fill" => {
            if kind == "pin.fill" {
                p.circle_filled(pt(0.0, -0.5), h * 0.45, col);
            } else {
                p.circle_stroke(pt(0.0, -0.5), h * 0.45, s);
            }
            p.line_segment([pt(0.0, -0.05), pt(0.0, 0.95)], s);
        }
        "refresh" => {
            let n = 14;
            let pts: Vec<Pos2> = (0..=n)
                .map(|i| {
                    let a = (60.0 + 290.0 * i as f32 / n as f32).to_radians();
                    pos2(c.x + a.cos() * h * 0.75, c.y - a.sin() * h * 0.75)
                })
                .collect();
            p.add(Shape::line(pts, s));
            p.line_segment([pt(0.55, -0.75), pt(0.55, -0.25)], s);
            p.line_segment([pt(0.55, -0.75), pt(0.05, -0.75)], s);
        }
        "back" => {
            let n = 10;
            let pts: Vec<Pos2> = (0..=n)
                .map(|i| {
                    let a = (-90.0 + 180.0 * i as f32 / n as f32).to_radians();
                    pos2(c.x + 0.15 * h + a.cos() * h * 0.6, c.y - a.sin() * h * 0.6)
                })
                .collect();
            p.add(Shape::line(pts, s));
            p.line_segment([pt(-0.7, -0.6), pt(0.15, -0.6)], s);
            p.line_segment([pt(-0.35, -0.95), pt(-0.7, -0.6)], s);
            p.line_segment([pt(-0.7, -0.6), pt(-0.35, -0.25)], s);
        }
        "clock" => {
            p.circle_stroke(c, h * 0.8, s);
            p.line_segment([c, pt(0.0, -0.5)], s);
            p.line_segment([c, pt(0.4, 0.0)], s);
        }
        _ => {}
    }
}

fn icon(ui: &mut Ui, kind: &str, col: Color32, size: f32, g: f32) -> Response {
    let (r, resp) = ui.allocate_exact_size(vec2(size, size), Sense::hover());
    glyph(ui.painter(), kind, r.center(), g, col);
    resp
}

/// A plain clickable region with optional background / hover fill painted behind its contents.
fn clickable(ui: &mut Ui, id: Id, bg: Option<Color32>, hover: Option<Color32>, radius: f32, pad: Margin, border: Option<Color32>,
             add: impl FnOnce(&mut Ui)) -> Response {
    let bg_idx = ui.painter().add(Shape::Noop);
    let inner = egui::Frame::NONE.inner_margin(pad).show(ui, add);
    let rect = inner.response.rect;
    let resp = ui.interact(rect, id, Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
    let fill = if resp.hovered() { hover.or(bg) } else { bg };
    let cr = CornerRadius::same(radius.round() as u8);
    let mut shapes = vec![];
    if let Some(f) = fill {
        shapes.push(Shape::rect_filled(rect, cr, f));
    }
    if let Some(b) = border {
        shapes.push(Shape::rect_stroke(rect, cr, Stroke::new(1.0, b), StrokeKind::Inside));
    }
    ui.painter().set(bg_idx, Shape::Vec(shapes));
    resp
}

fn right<R>(ui: &mut Ui, add: impl FnOnce(&mut Ui) -> R) -> R {
    ui.with_layout(Layout::right_to_left(Align::Center), add).inner
}

fn fixed_right(ui: &mut Ui, w: f32, t: RichText) {
    ui.allocate_ui_with_layout(vec2(w, 14.0), Layout::right_to_left(Align::Center), |ui| {
        label(ui, t);
    });
}

// MARK: - View

pub struct Hud<'a> {
    d: &'a ViewData,
    st: &'a mut UiState,
    t: Theme,
    pub actions: Vec<Action>,
}

impl<'a> Hud<'a> {
    pub fn new(d: &'a ViewData, st: &'a mut UiState, dark: bool) -> Self {
        let (mode, src) = match &d.snapshot {
            Some(s) => (s.mode, s.source.clone()),
            None => (d.mode, String::new()),
        };
        Hud { d, st, t: Theme::new(dark, mode, &src), actions: vec![] }
    }

    pub fn theme(&self) -> &Theme {
        &self.t
    }

    /// Draws the HUD at the origin and returns the size it needs (in points).
    pub fn show(&mut self, ctx: &egui::Context) -> egui::Vec2 {
        let mut size = egui::Vec2::ZERO;
        egui::Area::new(Id::new("hud")).fixed_pos(Pos2::ZERO).show(ctx, |ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 0.0);
            let r = if self.st.collapsed { self.collapsed(ui) } else { self.expanded(ui) };
            size = r.size();
        });
        size
    }

    fn active_quota(&self, s: &Snapshot) -> Option<QuotaBucket> {
        if s.mode == Mode::Antigravity || s.source == "AGY CLI" {
            if let QuotaStatus::Loaded(b) = &self.d.quota {
                if !b.is_empty() {
                    let group = if s.pricing.provider == "Anthropic" { "Claude / GPT" } else { "Gemini" };
                    let gb: Vec<&QuotaBucket> = b.iter().filter(|x| x.group == group).collect();
                    return gb.iter().find(|x| x.window == "5 giờ").or(gb.first()).cloned().cloned().or_else(|| b.first().cloned());
                }
            }
        }
        s.codex_quota.iter().find(|x| x.window == "5 giờ").or(s.codex_quota.first()).cloned()
    }

    // MARK: collapsed pill

    fn collapsed(&mut self, ui: &mut Ui) -> Rect {
        let t = &self.t;
        let locked = self.st.locked;
        let mut pending: Vec<Action> = vec![];
        let s = self.d.snapshot.clone();
        let outer = egui::Frame::NONE.inner_margin(Margin { left: 10, right: 6, top: 6, bottom: 6 }).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                let start = ui.cursor().min;
                let q = s.as_ref().and_then(|s| self.active_quota(s));
                dot(ui, q.as_ref().map(|q| quota_color(q.remaining)).unwrap_or(t.accent), 6.0, false);
                let sep = |ui: &mut Ui| label(ui, rt("·", 11.0, t.tertiary, W::R));
                if let Some(s) = &s {
                    let agent = if s.source == "Antigravity" { "AGY".to_string() } else { s.source.clone() };
                    let mut model = s.pricing.label.clone();
                    if agent.starts_with("Claude") {
                        if let Some(m) = model.strip_prefix("Claude ") {
                            model = m.to_string();
                        }
                    }
                    egui::Frame::NONE
                        .fill(alpha(t.accent, if t.dark { 0.16 } else { 0.11 }))
                        .corner_radius(CornerRadius::same(4))
                        .inner_margin(Margin::symmetric(4, 1))
                        .show(ui, |ui| label(ui, rt(agent, 9.5, t.accent, W::B)));
                    label(ui, rt(model, 10.5, t.primary, W::SB));
                    sep(ui);
                    match &q {
                        Some(q) => {
                            label(ui, mono(format!("5h {}%", q.remaining.round()), 11.0, quota_color(q.remaining), W::B));
                            let raw = q.reset_text.split(" (").next().unwrap_or("").trim().to_string();
                            let cd = countdown(q.reset_at, &raw, false);
                            if !cd.is_empty() {
                                sep(ui);
                                label(ui, mono(cd, 10.5, t.secondary, W::M));
                            }
                        }
                        None => {
                            label(ui, mono(format!("5h {}", fmt_usd(s.usage.last5h.usd)), 11.0, t.accent, W::B));
                            if let Some(r) = s.usage.window5h_reset_at {
                                sep(ui);
                                label(ui, mono(countdown(Some(r), "", false), 10.5, t.secondary, W::M));
                            }
                        }
                    }
                    sep(ui);
                    label(ui, mono(fmt_usd(s.total_usd), 11.0, t.primary, W::B));
                } else {
                    label(ui, rt("AI Context Meter", 11.5, t.primary, W::SB));
                }
                let drag_rect = Rect::from_min_max(start, pos2(ui.cursor().min.x, start.y + 18.0));
                let resp = ui.interact(drag_rect, Id::new("pill-drag"), Sense::click_and_drag());
                let resp = match &s {
                    Some(s) => tip(resp, &format!("{} · {}", s.source, s.title),
                                   &format!("Context {} ({}/{}) · {} ({}) · Nhấp đúp để mở rộng", fmt_pct(s.context_percent),
                                            fmt_tokens(s.context_tokens), fmt_tokens(s.context_window), fmt_usd(s.total_usd),
                                            fmt_vnd(s.total_usd * s.usd_to_vnd, false))),
                    None => resp,
                };
                drag_behaviour(locked, &resp, &mut pending);
                let b = clickable(ui, Id::new("pill-expand"), None, Some(t.surface), 4.0, Margin::ZERO, None, |ui| {
                    icon(ui, "chevron.down", t.secondary, 18.0, 9.5);
                });
                if tip(b, "Mở rộng", "Mở rộng bảng Context").clicked() {
                    pending.push(Action::ToggleCollapse);
                }
            });
        });
        self.actions.extend(pending);
        outer.response.rect
    }


    // MARK: expanded card

    fn expanded(&mut self, ui: &mut Ui) -> Rect {
        let s = self.d.snapshot.clone();
        let resp = ui.vertical(|ui| {
            ui.set_width(EXPANDED_WIDTH);
            self.title_row(ui, s.as_deref());
            match &s {
                None => {
                    egui::Frame::NONE.inner_margin(Margin { left: 13, right: 13, top: 4, bottom: 12 }).show(ui, |ui| {
                        ui.add(egui::Label::new(rt("Chưa có dữ liệu phiên chat từ app đang mở.", 11.5, self.t.secondary, W::R)).wrap());
                    });
                }
                Some(s) => {
                    self.tabs_row(ui, s);
                    egui::Frame::NONE.inner_margin(Margin::symmetric(13, 10)).show(ui, |ui| {
                        ui.spacing_mut().item_spacing = vec2(0.0, 10.0);
                        ui.set_width(EXPANDED_WIDTH - 26.0);
                        match self.st.tab {
                            Tab::Usage => self.usage_tab(ui, s),
                            Tab::Context => self.context_tab(ui, s),
                        }
                    });
                    self.footer(ui, s);
                }
            }
        });
        resp.response.rect
    }

    fn title_row(&mut self, ui: &mut Ui, s: Option<&Snapshot>) {
        let t = &self.t;
        let (locked, sim) = (self.st.locked, s.map(|s| s.is_simulating).unwrap_or(false));
        let mut pending: Vec<Action> = vec![];
        egui::Frame::NONE.inner_margin(Margin { left: 13, right: 9, top: 10, bottom: 6 }).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.set_height(20.0);
                ui.spacing_mut().item_spacing = vec2(7.0, 0.0);
                let start = ui.cursor().min;
                dot(ui, level_color(s.map(|s| s.context_percent).unwrap_or(0.0)), 6.0, false);
                let title = s.map(|s| s.title.clone()).unwrap_or_else(|| "AI Context Meter".into());
                let btn_w = if sim { 4.0 * 19.0 } else { 3.0 * 19.0 };
                ui.allocate_ui_with_layout(vec2(ui.available_width() - btn_w, 20.0), Layout::left_to_right(Align::Center), |ui| {
                    label_trunc(ui, rt(title, 12.0, t.primary, W::SB));
                    ui.add_space(ui.available_width());
                });
                let drag_rect = Rect::from_min_max(start, pos2(ui.cursor().min.x, start.y + 20.0));
                let resp = ui.interact(drag_rect, Id::new("title-drag"), Sense::click_and_drag());
                drag_behaviour(locked, &resp, &mut pending);
                ui.spacing_mut().item_spacing = vec2(2.0, 0.0);
                right(ui, |ui| {
                    let btn = |ui: &mut Ui, id: &str, kind: &str, col: Color32, title: &str, detail: &str| -> bool {
                        let b = clickable(ui, Id::new(id), None, Some(t.surface), 4.0, Margin::ZERO, None, |ui| {
                            icon(ui, kind, col, 17.0, 9.5);
                        });
                        tip(b, title, detail).clicked()
                    };
                    let mut acts = vec![];
                    if btn(ui, "b-hide", "xmark", t.secondary, "Ẩn xuống khay hệ thống", "Bấm icon ở khay hệ thống (system tray) để mở lại.") {
                        acts.push(Action::Hide);
                    }
                    if btn(ui, "b-collapse", "minus", t.secondary, "Thu gọn", "Thu thành thanh capsule 1 dòng.") {
                        acts.push(Action::ToggleCollapse);
                    }
                    if btn(ui, "b-lock", if locked { "pin.fill" } else { "pin" }, if locked { t.accent } else { t.secondary },
                           if locked { "Đã ghim vị trí" } else { "Khóa vị trí" },
                           if locked { "Bấm để mở khóa kéo thả." } else { "Cố định vị trí hộp nổi." }) {
                        acts.push(Action::ToggleLock);
                    }
                    if sim && btn(ui, "b-sim", "back", t.accent, "Thoát mô phỏng", "Quay lại tính giá theo model thực tế.") {
                        acts.push(Action::Cmd(Cmd::ResetSim));
                    }
                    pending.extend(acts);
                });
            });
        });
        self.actions.extend(pending);
    }

    fn tabs_row(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        egui::Frame::NONE.inner_margin(Margin { left: 13, right: 13, top: 0, bottom: 0 }).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(14.0, 0.0);
                for (tab, name) in [(Tab::Context, "Context"), (Tab::Usage, "Usage")] {
                    let active = self.st.tab == tab;
                    let r = ui.vertical(|ui| {
                        ui.spacing_mut().item_spacing = vec2(0.0, 5.0);
                        let l = label(ui, rt(name, 11.0, if active { t.primary } else { t.secondary }, if active { W::SB } else { W::M }));
                        let (ul, _) = ui.allocate_exact_size(vec2(l.rect.width(), 2.0), Sense::hover());
                        if active {
                            ui.painter().rect_filled(ul, CornerRadius::same(1), t.accent);
                        }
                    });
                    if ui.interact(r.response.rect, Id::new(("tab", name)), Sense::click()).on_hover_cursor(CursorIcon::PointingHand).clicked() {
                        self.st.tab = tab;
                        if tab == Tab::Usage && s.mode == Mode::Antigravity {
                            self.actions.push(Action::Cmd(Cmd::RefreshQuota));
                        }
                    }
                }
                right(ui, |ui| {
                    let low = s.source.to_lowercase();
                    let badge = if low.contains("claude") { "CLAUDE" } else if low.contains("codex") { "CODEX" } else if low.contains("cli") { "CLI" } else { "AGY" };
                    let col = if t.is_claude { t.claude } else if t.is_codex { t.codex } else { t.secondary };
                    let r = egui::Frame::NONE
                        .fill(t.surface)
                        .stroke(Stroke::new(1.0, t.hairline))
                        .corner_radius(CornerRadius::same(4))
                        .inner_margin(Margin::symmetric(5, 1))
                        .show(ui, |ui| label(ui, mono(badge, 8.5, col, W::B).extra_letter_spacing(0.5)));
                    tip(ui.interact(r.response.rect, Id::new("badge"), Sense::hover()), &format!("Nguồn: {}", s.source),
                        "Tự bắt phiên theo app đang mở (Antigravity / Claude / Codex / Terminal / VS Code).");
                });
            });
        });
        hairline(ui, t);
    }

    // MARK: context tab

    fn context_tab(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        // Hero row
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 7.0);
            ui.horizontal(|ui| {
                let l = ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
                    label(ui, caps("CONTEXT", 8.5, t.tertiary, 0.8));
                    label(ui, mono(fmt_pct(s.context_percent), 22.0, level_color(s.context_percent), W::B));
                    label(ui, mono(format!("{} / {}", fmt_tokens(s.context_tokens), fmt_tokens(s.context_window)), 10.0, t.secondary, W::M));
                });
                tip(ui.interact(l.response.rect, Id::new("hero-l"), Sense::hover()), "Ngữ cảnh (Context)",
                    &format!("{} / {} · Compact khi gần 80–100%.", fmt_tokens(s.context_tokens), fmt_tokens(s.context_window)));
                right(ui, |ui| {
                    let r = ui.with_layout(Layout::top_down(Align::Max), |ui| {
                        ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
                        label(ui, caps(if s.is_simulating { "SIMULATED" } else { "SESSION COST" }, 8.5,
                                       if s.is_simulating { t.accent } else { alpha(t.secondary, 0.65 * t.secondary.a() as f32 / 255.0) }, 0.8));
                        label(ui, mono(fmt_usd(s.total_usd), 19.0, t.primary, W::B));
                        label(ui, mono(fmt_vnd(s.total_usd * s.usd_to_vnd, false), 11.5, t.vnd, W::SB));
                    });
                    let detail = if s.cache_write_usd > 0.0 {
                        format!("In {} · CW {} · CR {} · Out {}.", fmt_usd(s.input_usd), fmt_usd(s.cache_write_usd), fmt_usd(s.cache_usd), fmt_usd(s.output_usd))
                    } else {
                        format!("In {} · Cache {} · Out {}.", fmt_usd(s.input_usd), fmt_usd(s.cache_usd), fmt_usd(s.output_usd))
                    };
                    tip(ui.interact(r.response.rect, Id::new("hero-r"), Sense::hover()),
                        if s.is_simulating { "Chi phí giả lập" } else { "Chi phí phiên (API)" }, &detail);
                });
            });
            let bar = tick_bar(ui, s, t);
            let bd = if s.last_cache_write > 0 {
                format!("Xanh: Input ({}) · Cam: CW ({}) · Lá: CR ({}) · Tím: Out ({}).", fmt_tokens(s.last_input),
                        fmt_tokens(s.last_cache_write), fmt_tokens(s.last_cache_read), fmt_tokens(s.last_output))
            } else {
                format!("Xanh dương: Input ({}) · Lá: Cache ({}) · Tím: Out ({}).", fmt_tokens(s.last_input),
                        fmt_tokens(s.last_cache_read), fmt_tokens(s.last_output))
            };
            tip(bar, "Phân bổ lượt gần nhất", &bd);
            ui.horizontal(|ui| {
                let a = label(ui, mono(format!("Next ~{}", fmt_usd(s.one_turn_cached_usd)), 9.5, t.secondary, W::R));
                tip(a, "Ước tính lượt kế tiếp", &format!("Có Cache: ~{} · Không Cache: ~{}.", fmt_usd(s.one_turn_cached_usd), fmt_usd(s.one_turn_uncached_usd)));
                right(ui, |ui| {
                    let b = label(ui, mono(format!("Output {}", fmt_tokens(s.total_output)), 9.5, t.secondary, W::R));
                    tip(b, "Tổng Output phiên", &format!("{} tokens · {} ({}).", fmt_tokens(s.total_output), fmt_usd(s.output_usd), fmt_vnd(s.output_usd * s.usd_to_vnd, true)));
                });
            });
        });

        if !s.session_by_model.is_empty() {
            hairline(ui, t);
            self.model_breakdown(ui, s);
        }
        self.telemetry(ui, s);
        hairline(ui, &self.t);

        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 6.0);
            let badge = if self.d.previewing { "Mô phỏng".to_string() } else { s.comparisons.len().to_string() };
            let open = self.st.show_compare;
            if tip(self.disclosure(ui, "d-compare", "So sánh model", &badge, open), "So sánh chi phí giữa các model",
                   "Ước tính nếu chạy phiên này bằng model khác. Bấm để mô phỏng thử.").clicked() {
                self.st.show_compare = !open;
            }
            if self.st.show_compare {
                let t = &self.t;
                ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
                    for c in &s.comparisons {
                        let bg = c.is_selected.then(|| alpha(t.accent, 0.14));
                        let r = clickable(ui, Id::new(("cmp", &c.id)), bg, Some(t.surface), 5.0, Margin::symmetric(6, 3), None, |ui| {
                            ui.horizontal(|ui| {
                                ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                                label(ui, rt(&c.label, 11.0, if c.is_selected { t.accent } else { t.primary }, if c.is_selected { W::SB } else { W::R }));
                                if c.is_auto {
                                    egui::Frame::NONE.fill(alpha(t.accent, 0.14)).corner_radius(CornerRadius::same(3)).inner_margin(Margin::symmetric(4, 0))
                                        .show(ui, |ui| label(ui, mono("auto", 8.5, t.accent, W::B)));
                                }
                                right(ui, |ui| {
                                    fixed_right(ui, 60.0, mono(fmt_vnd(c.total_usd * s.usd_to_vnd, true), 10.0, t.secondary, W::R));
                                    label(ui, mono(fmt_usd(c.total_usd), 10.5, t.primary, W::M));
                                });
                            });
                        });
                        if r.clicked() {
                            self.actions.push(Action::Cmd(Cmd::ToggleCompare(c.id.clone())));
                        }
                    }
                });
            }

            let open = self.st.show_sessions;
            let title = if self.d.pinned { "Phiên: Đang ghim" } else { "Phiên: Tự động" };
            if tip(self.disclosure(ui, "d-sessions", title, &s.recent.len().to_string(), open), "Chọn phiên đang theo dõi",
                   "Tự động theo tab đang xem hoặc ghim cứng vào 1 phiên cụ thể.").clicked() {
                self.st.show_sessions = !open;
            }
            if self.st.show_sessions {
                let t = &self.t;
                ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
                    let auto_on = !self.d.pinned;
                    let r = clickable(ui, Id::new("sess-auto"), None, Some(t.surface), 4.0, Margin::symmetric(6, 2), None, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                            icon(ui, "refresh", if auto_on { t.accent } else { t.primary }, 12.0, 9.0);
                            label(ui, rt("Tự động theo phiên đang xem", 10.5, if auto_on { t.accent } else { t.primary }, if auto_on { W::SB } else { W::R }));
                            ui.add_space(ui.available_width());
                        });
                    });
                    if r.clicked() {
                        self.actions.push(Action::Cmd(Cmd::Select(None)));
                    }
                    for c in s.recent.iter().take(8) {
                        let cur = c.id == s.conversation_id;
                        let r = clickable(ui, Id::new(("sess", &c.id)), cur.then_some(t.surface), Some(t.surface), 4.0, Margin::symmetric(6, 2), None, |ui| {
                            ui.horizontal(|ui| {
                                ui.allocate_ui_with_layout(vec2(ui.available_width() - 50.0, 14.0), Layout::left_to_right(Align::Center), |ui| {
                                    label_trunc(ui, rt(&c.title, 10.5, t.primary, if cur { W::SB } else { W::R }));
                                    ui.add_space(ui.available_width());
                                });
                                right(ui, |ui| label(ui, mono(fmt_tokens(c.context_tokens), 10.0, t.secondary, W::R)));
                            });
                        });
                        if r.clicked() {
                            self.actions.push(Action::Cmd(Cmd::Select(Some(c.id.clone()))));
                        }
                    }
                });
            }

            let open = self.st.show_settings;
            let badge = if self.d.settings.auto_vnd_rate { format!("Auto · {}₫", s.usd_to_vnd as i64) } else { format!("{}₫", s.usd_to_vnd as i64) };
            if tip(self.disclosure(ui, "d-settings", "Tỷ giá & Cài đặt", &badge, open), "Tỷ giá & Giao diện",
                   "Chỉnh Sáng/Tối/Tự động, làm mới tỷ giá live hoặc nhập tay.").clicked() {
                self.st.show_settings = !open;
                if !open {
                    self.st.vnd_text = (self.d.settings.usd_to_vnd as i64).to_string();
                    self.st.vnd_dirty = false;
                }
            }
            if self.st.show_settings {
                self.settings_panel(ui);
            }
        });
    }

    fn disclosure(&self, ui: &mut Ui, id: &str, title: &str, badge: &str, open: bool) -> Response {
        let t = &self.t;
        clickable(ui, Id::new(id), None, None, 0.0, Margin::ZERO, None, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                icon(ui, if open { "chevron.down" } else { "chevron.right" }, t.tertiary, 10.0, 8.5);
                label(ui, rt(title, 11.0, t.secondary, W::M));
                right(ui, |ui| label(ui, mono(badge, 10.0, t.tertiary, W::R)));
            });
        })
    }

    fn segmented<T: PartialEq + Copy>(&self, ui: &mut Ui, id: &str, opts: &[(T, &str)], cur: T) -> Option<T> {
        let t = &self.t;
        let mut picked = None;
        // Always placed inside a right-to-left row: add items in reverse so they read left-to-right.
        egui::Frame::NONE.fill(t.surface).corner_radius(CornerRadius::same(6)).inner_margin(Margin::same(2)).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(2.0, 0.0);
                for (i, (v, text)) in opts.iter().enumerate().rev() {
                    let sel = *v == cur;
                    let r = clickable(ui, Id::new((id, i)), sel.then_some(t.active_tab), None, 4.5, Margin::symmetric(7, 2), None, |ui| {
                        label(ui, rt(*text, 10.0, if sel { t.primary } else { t.secondary }, if sel { W::SB } else { W::R }));
                    });
                    if r.clicked() {
                        picked = Some(*v);
                    }
                }
            });
        });
        picked
    }

    fn pill_button(&self, ui: &mut Ui, id: &str, text: &str, active: bool) -> Response {
        let t = &self.t;
        let col = if active { t.accent } else { t.secondary };
        clickable(ui, Id::new(id), Some(t.surface), Some(t.active_tab), 5.0, Margin::symmetric(6, 2), None, |ui| {
            // Inside a right-to-left row: text first, then the icon, reads "↻ Auto".
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(3.0, 0.0);
                label(ui, rt(text, 10.0, col, W::M));
                icon(ui, "refresh", col, 11.0, 8.5);
            });
        })
    }

    fn settings_panel(&mut self, ui: &mut Ui) {
        let d = self.d;
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 7.0);
            ui.horizontal(|ui| {
                label(ui, rt("Giao diện", 11.0, self.t.secondary, W::R));
                right(ui, |ui| {
                    let opts = [(ThemeMode::Auto, ThemeMode::Auto.label()), (ThemeMode::Light, ThemeMode::Light.label()), (ThemeMode::Dark, ThemeMode::Dark.label())];
                    if let Some(m) = self.segmented(ui, "seg-theme", &opts, self.st.theme) {
                        self.actions.push(Action::SetTheme(m));
                    }
                });
            });
            if let Some(s) = &d.snapshot {
                // The limit is detected (Claude settings.json / model / Codex log), not chosen by hand.
                let r = ui.horizontal(|ui| {
                    label(ui, rt("Giới hạn", 11.0, self.t.secondary, W::R));
                    right(ui, |ui| {
                        ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                        label(ui, rt(format!("tự nhận · {}", s.window_source), 9.5, self.t.tertiary, W::R));
                        label(ui, mono(fmt_tokens(s.context_window), 10.5, self.t.primary, W::SB));
                    });
                });
                tip(ui.interact(r.response.rect, Id::new("auto-window"), Sense::hover()), "Giới hạn context tự nhận",
                    "Claude: autoCompactWindow trong ~/.claude/settings.json, hậu tố [1m] của model, hoặc mặc định model; tự nâng mức nếu context hiện tại đã vượt. Codex: lấy từ log phiên.");
            }
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                label(ui, rt("Tỷ giá", 11.0, self.t.secondary, W::R));
                label(ui, rt(if d.settings.auto_vnd_rate { "Auto" } else { "Thủ công" }, 9.5,
                             if d.settings.auto_vnd_rate { self.t.vnd } else { self.t.secondary }, W::SB));
                right(ui, |ui| {
                    let b = self.pill_button(ui, "p-rate", if d.fetching_rate { "..." } else { "Auto" }, d.settings.auto_vnd_rate);
                    if tip(b, "Tỷ giá", "Lấy tỷ giá USD→VND mới nhất").clicked() {
                        self.actions.push(Action::Cmd(Cmd::RefreshRate));
                    }
                });
            });
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                label(ui, rt("1 USD =", 11.0, self.t.secondary, W::R));
                if !self.st.vnd_dirty {
                    self.st.vnd_text = (d.settings.usd_to_vnd as i64).to_string();
                }
                let te = ui.add(TextEdit::singleline(&mut self.st.vnd_text).desired_width(78.0).font(font(11.0, W::R, true))
                    .text_color(self.t.primary).margin(Margin::symmetric(5, 2)));
                if te.changed() {
                    self.st.vnd_dirty = true;
                }
                let enter = te.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                label(ui, rt("₫", 11.0, self.t.secondary, W::R));
                let t = &self.t;
                let mut save = enter;
                right(ui, |ui| {
                    let b = clickable(ui, Id::new("save-vnd"), Some(t.active_tab), Some(t.surface), 5.0, Margin::symmetric(10, 3), Some(t.border), |ui| {
                        label(ui, rt(if d.saved { "Đã lưu" } else { "Lưu" }, 11.0, t.primary, W::SB));
                    });
                    save |= b.clicked();
                });
                if save {
                    let cleaned: String = self.st.vnd_text.chars().filter(|c| c.is_ascii_digit()).collect();
                    if let Ok(v) = cleaned.parse::<f64>() {
                        if v > 0.0 {
                            self.st.vnd_dirty = false;
                            self.actions.push(Action::Cmd(Cmd::SaveVnd(v)));
                        }
                    }
                }
            });
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                label(ui, rt("Bảng giá", 11.0, self.t.secondary, W::R));
                right(ui, |ui| {
                    let t = &self.t;
                    let pj = clickable(ui, Id::new("pricing-json"), Some(t.active_tab), Some(t.surface), 5.0, Margin::symmetric(7, 2), Some(t.border), |ui| {
                        label(ui, rt("pricing.json", 10.5, t.primary, W::M));
                    });
                    if pj.clicked() {
                        self.actions.push(Action::OpenPricing);
                    }
                    let b = self.pill_button(ui, "p-pricing", if d.syncing_pricing { "..." } else { "Auto" }, d.settings.auto_pricing_sync);
                    if tip(b, "Bảng giá", "Đồng bộ bảng giá model mới nhất từ OpenRouter / LiteLLM").clicked() {
                        self.actions.push(Action::Cmd(Cmd::RefreshPricing));
                    }
                    if !d.pricing_status.is_empty() {
                        ui.allocate_ui_with_layout(vec2(ui.available_width(), 14.0), Layout::left_to_right(Align::Center), |ui| {
                            label_trunc(ui, rt(&d.pricing_status, 9.5, self.t.tertiary, W::R));
                        });
                    }
                });
            });
        });
    }

    fn model_breakdown(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        let rows: Vec<&SessionModelRow> = s.session_by_model.iter().take(5).collect();
        let multi = s.session_by_model.len() > 1;
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 6.0);
            let h = ui.horizontal(|ui| {
                let head = if multi {
                    format!("{} · {} MODELS", if s.mode == Mode::Antigravity { "ORCHESTRATOR" } else { "MULTI-MODEL" }, s.session_by_model.len())
                } else {
                    "MODEL TRONG PHIÊN".into()
                };
                label(ui, caps(&head, 8.5, t.secondary, 0.6));
                right(ui, |ui| label(ui, mono(format!("{} calls", s.calls), 9.5, t.tertiary, W::R)));
            });
            tip(ui.interact(h.response.rect, Id::new("mb-head"), Sense::hover()),
                &if multi { format!("Phân bổ {} models", s.session_by_model.len()) } else { "Model trong phiên".into() },
                &if multi { format!("{} calls phân bổ qua {} dòng model.", s.calls, s.session_by_model.len()) } else { format!("Tổng {} lượt gọi trong phiên.", s.calls) });
            if multi {
                let w = ui.available_width();
                let (r, _) = ui.allocate_exact_size(vec2(w, 4.0), Sense::hover());
                let gap = 1.5;
                let usable = (w - gap * (rows.len().saturating_sub(1)) as f32).max(1.0);
                let mut x = r.min.x;
                for (i, row) in rows.iter().enumerate() {
                    let ww = (usable * (row.share / 100.0).max(0.03) as f32).max(3.0);
                    ui.painter().rect_filled(Rect::from_min_size(pos2(x, r.min.y), vec2(ww, 4.0)), CornerRadius::same(2), t.model_color(&row.id, i));
                    x += ww + gap;
                }
            }
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = vec2(0.0, 4.0);
                for (i, row) in rows.iter().enumerate() {
                    let r = ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                        dot(ui, t.model_color(&row.id, i), 6.0, true);
                        label(ui, rt(&row.label, 11.0, t.primary, W::M));
                        label(ui, mono(format!("{}×", row.calls), 9.5, t.tertiary, W::R));
                        right(ui, |ui| {
                            fixed_right(ui, 60.0, mono(fmt_vnd(row.usd * s.usd_to_vnd, true), 10.0, if i == 0 { t.vnd } else { t.secondary }, W::R));
                            label(ui, mono(fmt_usd(row.usd), 11.0, t.primary, W::SB));
                            if multi {
                                label(ui, mono(format!("{}%", row.share.round()), 9.5, t.secondary, W::R));
                            }
                        });
                    });
                    tip(ui.interact(r.response.rect, Id::new(("mb", &row.id)), Sense::hover()),
                        &if multi { format!("{} ({}%)", row.label, row.share.round()) } else { row.label.clone() },
                        &format!("{} calls · {} tok · {} ({}).", row.calls, fmt_tokens(row.tokens), fmt_usd(row.usd), fmt_vnd(row.usd * s.usd_to_vnd, true)));
                }
            });
        });
    }

    fn telemetry(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        let prompt = (s.total_input + s.total_cache_write + s.total_cache_read).max(1);
        let hit = s.total_cache_read as f64 / prompt as f64 * 100.0;
        let cache_col = if hit >= 70.0 { t.vnd } else if hit >= 40.0 { LEVEL_ORANGE } else { t.secondary };
        let free = (s.context_window - s.context_tokens).max(0);
        let free_pct = (100.0 - s.context_percent).max(0.0);
        let mut go_usage = false;
        egui::Frame::NONE.fill(t.surface).stroke(Stroke::new(1.0, t.hairline)).corner_radius(CornerRadius::same(7)).show(ui, |ui| {
            let total_w = ui.available_width();
            ui.horizontal(|ui| {
                let cw = (total_w - 2.0) / 3.0;
                let cell = |ui: &mut Ui, id: &str, head: &str, big: String, big_col: Color32, small: String, small_col: Color32, sw: W| -> Response {
                    let r = ui.allocate_ui_with_layout(vec2(cw, 44.0), Layout::top_down(Align::Min), |ui| {
                        egui::Frame::NONE.inner_margin(Margin::symmetric(8, 6)).show(ui, |ui| {
                            ui.set_width(cw - 16.0);
                            ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
                            label(ui, caps(head, 8.0, t.tertiary, 0.5));
                            label(ui, mono(big, 12.0, big_col, W::B));
                            label(ui, mono(small, 9.0, small_col, sw));
                        });
                    });
                    ui.interact(r.response.rect, Id::new(id), Sense::click())
                };
                let vline = |ui: &mut Ui| {
                    let (r, _) = ui.allocate_exact_size(vec2(1.0, 44.0), Sense::hover());
                    ui.painter().rect_filled(r, CornerRadius::ZERO, t.hairline);
                };
                let c1 = cell(ui, "t-cache", "CACHE HIT", format!("{}%", hit.round()), cache_col,
                              if s.cache_savings_usd > 0.001 { format!("-{}", fmt_usd(s.cache_savings_usd)) } else { fmt_tokens(s.total_cache_read) }, t.secondary, W::R);
                tip(c1, "Tỷ lệ Prompt Cache", &format!("{}% đọc từ cache · Tiết kiệm {}.", hit.round(), fmt_usd(s.cache_savings_usd)));
                vline(ui);
                let c2 = cell(ui, "t-free", "TRỐNG", fmt_tokens(free), t.primary, format!("{free_pct:.0}% còn"), t.secondary, W::R);
                tip(c2, "Context còn trống", &format!("Còn {} tokens ({free_pct:.1}%) trước giới hạn.", fmt_tokens(free)));
                vline(ui);
                let c3 = cell(ui, "t-today", "HÔM NAY", fmt_usd(s.usage.today.usd), t.primary, fmt_vnd(s.usage.today.usd * s.usd_to_vnd, true), t.vnd, W::SB);
                let c3 = tip(c3.on_hover_cursor(CursorIcon::PointingHand), "Chi tiêu hôm nay",
                             &format!("{} calls · {} tok · Bấm mở Usage.", s.usage.today.calls, fmt_tokens(s.usage.today.tokens)));
                go_usage = c3.clicked();
            });
        });
        if go_usage {
            self.st.tab = Tab::Usage;
        }
    }

    // MARK: footer

    fn footer(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        hairline(ui, t);
        let mut go_usage = false;
        egui::Frame::NONE.fill(t.footer).inner_margin(Margin::symmetric(12, 7)).show(ui, |ui| {
            ui.set_width(EXPANDED_WIDTH - 24.0);
            ui.horizontal(|ui| {
                let q = self.active_quota(s).filter(|_| s.mode == Mode::Antigravity || !s.codex_quota.is_empty());
                let rate_w = 90.0;
                let left = ui.allocate_ui_with_layout(vec2(ui.available_width() - rate_w, 14.0), Layout::left_to_right(Align::Center), |ui| {
                    ui.spacing_mut().item_spacing = vec2(5.0, 0.0);
                    let (title, detail);
                    match &q {
                        Some(q) => {
                            dot(ui, quota_color(q.remaining), 6.0, false);
                            label(ui, mono(format!("5h {}%", q.remaining.round()), 10.0, quota_color(q.remaining), W::SB));
                            let reset = countdown(q.reset_at, &q.reset_text, true);
                            if !reset.is_empty() {
                                label_trunc(ui, rt(format!("· {reset}"), 9.5, t.secondary, W::R));
                            }
                            title = "Hạn mức Quota";
                            detail = format!("{} ({}) còn {}% · Bấm mở Usage.", q.group, q.window, q.remaining.round());
                        }
                        None => {
                            dot(ui, t.accent, 5.5, false);
                            label(ui, mono(format!("5h {}", fmt_usd(s.usage.last5h.usd)), 10.0, t.primary, W::SB));
                            title = "Chu kỳ 5 giờ gần đây";
                            match s.usage.window5h_reset_at {
                                Some(r) => {
                                    label_trunc(ui, mono(format!("· {}", countdown(Some(r), "", true)), 9.5, t.secondary, W::R));
                                    detail = format!("5h qua: {} · Reset 5h: {} · Hôm nay: {}.", fmt_usd(s.usage.last5h.usd), countdown(Some(r), "", true), fmt_usd(s.usage.today.usd));
                                }
                                None => {
                                    label_trunc(ui, mono(format!("· Hôm nay {}", fmt_usd(s.usage.today.usd)), 9.5, t.secondary, W::R));
                                    detail = format!("5h qua: {} · Hôm nay: {}. Bấm mở tab Usage.", fmt_usd(s.usage.last5h.usd), fmt_usd(s.usage.today.usd));
                                }
                            }
                        }
                    }
                    ui.add_space(ui.available_width());
                    (title, detail)
                });
                let (title, detail) = left.inner;
                let r = ui.interact(left.response.rect, Id::new("footer-l"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
                go_usage = tip(r, title, &detail).clicked();
                right(ui, |ui| {
                    ui.spacing_mut().item_spacing = vec2(4.0, 0.0);
                    let l = label(ui, mono(format!("$1 = {}₫", s.usd_to_vnd as i64), 9.5, t.tertiary, W::M));
                    if self.d.settings.auto_vnd_rate {
                        dot(ui, t.vnd, 5.0, false);
                    }
                    tip(l, "Tỷ giá USD → VND", &format!("1 USD = {} ({}).", fmt_vnd(s.usd_to_vnd, false), if self.d.settings.auto_vnd_rate { "Tự động" } else { "Thủ công" }));
                });
            });
        });
        if go_usage {
            self.st.tab = Tab::Usage;
        }
    }

    // MARK: usage tab

    fn quota_list(&self, ui: &mut Ui, buckets: &[QuotaBucket]) {
        let t = &self.t;
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 7.0);
            for b in buckets {
                let r = ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing = vec2(0.0, 4.0);
                    ui.horizontal(|ui| {
                        label(ui, rt(format!("{} · {}", b.group, b.window), 11.0, t.primary, W::M));
                        right(ui, |ui| label(ui, mono(format!("{}% còn", b.remaining.round()), 10.5, quota_color(b.remaining), W::B)));
                    });
                    let w = ui.available_width();
                    let (r, _) = ui.allocate_exact_size(vec2(w, 4.0), Sense::hover());
                    ui.painter().rect_filled(r, CornerRadius::same(2), t.track);
                    let fw = (w * (b.remaining / 100.0) as f32).max(3.0);
                    ui.painter().rect_filled(Rect::from_min_size(r.min, vec2(fw, 4.0)), CornerRadius::same(2), quota_color(b.remaining));
                    let reset = countdown(b.reset_at, &b.reset_text, true);
                    if !reset.is_empty() {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing = vec2(3.0, 0.0);
                            icon(ui, "clock", t.tertiary, 11.0, 8.5);
                            label(ui, mono(format!("Reset: {reset}"), 9.5, t.tertiary, W::R));
                        });
                    }
                    reset
                });
                tip(ui.interact(r.response.rect, Id::new(("q", &b.id)), Sense::hover()), &format!("Quota {} · {}", b.group, b.window),
                    &format!("Còn lại {}% · Reset: {}.", b.remaining.round(), r.inner));
            }
        });
    }

    fn usage_tab(&mut self, ui: &mut Ui, s: &Snapshot) {
        let t = &self.t;
        if s.mode == Mode::Antigravity {
            let mut refresh = false;
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = vec2(0.0, 6.0);
                ui.horizontal(|ui| {
                    label(ui, caps("QUOTA TÀI KHOẢN", 8.5, t.secondary, 0.8));
                    right(ui, |ui| {
                        let b = clickable(ui, Id::new("q-refresh"), None, Some(t.surface), 4.0, Margin::ZERO, None, |ui| {
                            icon(ui, "refresh", t.secondary, 18.0, 9.5);
                        });
                        refresh = tip(b, "Quota", "Đồng bộ lại Quota").clicked();
                    });
                });
                match &self.d.quota {
                    QuotaStatus::Idle | QuotaStatus::Loading => {
                        label(ui, rt("Đang kiểm tra Quota...", 11.0, t.tertiary, W::R));
                    }
                    QuotaStatus::Loaded(b) => self.quota_list(ui, b),
                    QuotaStatus::CliNotInstalled => {
                        ui.add(egui::Label::new(rt("Để kéo % Quota 5h & Tuần tự động, cài CLI chính thức `agy` (Antigravity CLI) và đảm bảo `agy` nằm trong PATH.", 10.5, t.secondary, W::R)).wrap());
                    }
                    QuotaStatus::Error(m) => {
                        ui.add(egui::Label::new(rt(m, 10.5, t.secondary, W::R)).wrap());
                    }
                }
            });
            if refresh {
                self.actions.push(Action::Cmd(Cmd::RefreshQuota));
            }
            hairline(ui, t);
        } else if !s.codex_quota.is_empty() {
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = vec2(0.0, 6.0);
                label(ui, caps("QUOTA TÀI KHOẢN (CODEX)", 8.5, t.secondary, 0.8));
                self.quota_list(ui, &s.codex_quota);
            });
            hairline(ui, t);
        } else if let Some(r) = s.usage.window5h_reset_at {
            egui::Frame::NONE.fill(t.surface).corner_radius(CornerRadius::same(6)).inner_margin(Margin::symmetric(8, 6)).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                    icon(ui, "clock", t.accent, 12.0, 10.0);
                    label(ui, rt("Reset 5h:", 10.5, t.secondary, W::M));
                    label(ui, mono(countdown(Some(r), "", true), 10.5, t.primary, W::SB));
                });
            });
            hairline(ui, t);
        }

        let u = &s.usage;
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = vec2(0.0, 5.0);
            ui.horizontal(|ui| {
                label(ui, caps(&format!("CHI TIÊU THỰC TẾ ({} PHIÊN)", u.session_count), 8.5, t.secondary, 0.8));
                right(ui, |ui| label(ui, mono("USD · VND", 9.0, t.tertiary, W::R)));
            });
            for (name, b, hl, title) in [("5 giờ qua", u.last5h, false, "Chi tiêu 5 giờ qua"), ("Hôm nay", u.today, true, "Chi tiêu hôm nay"),
                                         ("7 ngày qua", u.last7d, false, "Chi tiêu 7 ngày qua"), ("30 ngày qua", u.last30d, false, "Chi tiêu 30 ngày qua"),
                                         ("Tất cả", u.all_time, false, "Tổng chi tiêu")] {
                let mut fr = egui::Frame::NONE.inner_margin(if hl { Margin::symmetric(7, 4) } else { Margin::symmetric(2, 1) }).corner_radius(CornerRadius::same(5));
                if hl {
                    fr = fr.fill(t.surface).stroke(Stroke::new(1.0, t.hairline));
                }
                let r = fr.show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    ui.horizontal(|ui| {
                        label(ui, rt(name, 11.0, if hl { t.primary } else { t.secondary }, if hl { W::SB } else { W::R }));
                        right(ui, |ui| {
                            ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                            fixed_right(ui, 60.0, mono(fmt_vnd(b.usd * s.usd_to_vnd, true), 10.5, if hl { t.vnd } else { t.secondary }, if hl { W::SB } else { W::R }));
                            fixed_right(ui, 52.0, mono(fmt_usd(b.usd), 11.0, t.primary, if hl { W::B } else { W::M }));
                            label(ui, mono(fmt_tokens(b.tokens), 10.0, t.tertiary, W::R));
                        });
                    });
                });
                let extra = if name == "Tất cả" { format!(" qua {} phiên", u.session_count) } else { String::new() };
                tip(ui.interact(r.response.rect, Id::new(("u", name)), Sense::hover()), title,
                    &format!("{} calls · {} tok{} · {} ({}).", b.calls, fmt_tokens(b.tokens), extra, fmt_usd(b.usd), fmt_vnd(b.usd * s.usd_to_vnd, false)));
            }
        });

        if !u.by_model7d.is_empty() {
            hairline(ui, t);
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = vec2(0.0, 5.0);
                label(ui, caps("THEO MODEL (7 NGÀY)", 8.5, t.secondary, 0.8));
                for (i, row) in u.by_model7d.iter().take(4).enumerate() {
                    let r = ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing = vec2(6.0, 0.0);
                        dot(ui, t.model_color(&row.id, i), 6.0, true);
                        label(ui, rt(&row.label, 11.0, t.primary, W::R));
                        right(ui, |ui| {
                            fixed_right(ui, 60.0, mono(fmt_vnd(row.usd * s.usd_to_vnd, true), 10.0, t.secondary, W::R));
                            label(ui, mono(fmt_usd(row.usd), 10.5, t.primary, W::SB));
                        });
                    });
                    tip(ui.interact(r.response.rect, Id::new(("m7", &row.id)), Sense::hover()), &format!("{} (7 ngày)", row.label),
                        &format!("{} tok · {} ({}).", fmt_tokens(row.tokens), fmt_usd(row.usd), fmt_vnd(row.usd * s.usd_to_vnd, false)));
                }
            });
        }
    }
}

fn drag_behaviour(locked: bool, resp: &Response, out: &mut Vec<Action>) {
    if !locked {
        if resp.hovered() {
            resp.ctx.set_cursor_icon(CursorIcon::Grab);
        }
        if resp.drag_started() {
            out.push(Action::Drag);
        }
    }
    if resp.double_clicked() {
        out.push(Action::ToggleCollapse);
    }
}

fn tick_bar(ui: &mut Ui, s: &Snapshot, t: &Theme) -> Response {
    let total = 28usize;
    let win = s.context_window.max(1) as f64;
    let pct = (s.context_tokens as f64 / win).min(1.0);
    let active = if s.context_tokens > 0 { ((pct * total as f64).round() as usize).max(1) } else { 0 };
    let lt = (s.last_input + s.last_cache_write + s.last_cache_read + s.last_output).max(1) as f64;
    let share = |v: i64| ((active as f64) * v as f64 / lt).round() as usize;
    let (mut i, mut cw, mut cr) = (share(s.last_input), share(s.last_cache_write), share(s.last_cache_read));
    let mut out = active.saturating_sub(i + cw + cr);
    if active > 0 && i + cw + cr + out > active {
        let mut excess = i + cw + cr + out - active;
        while excess > 0 {
            if cr > 0 {
                cr -= 1
            } else if cw > 0 {
                cw -= 1
            } else if i > 0 {
                i -= 1
            } else if out > 0 {
                out -= 1
            }
            excess -= 1;
        }
    }
    // Keep at least one purple (output) tick visible when the last turn produced output.
    if active > 0 && s.last_output > 0 && out == 0 && cr > 1 {
        cr -= 1;
    }
    let w = ui.available_width();
    let (r, resp) = ui.allocate_exact_size(vec2(w, 6.0), Sense::hover());
    let gap = 2.0;
    let tw = (w - gap * (total - 1) as f32) / total as f32;
    for k in 0..total {
        let c = if k < i {
            ACCENT_BLUE
        } else if k < i + cw {
            TICK_CW
        } else if k < i + cw + cr {
            TICK_CR
        } else if k < active {
            TICK_OUT
        } else {
            t.neutral_tick
        };
        let x = r.min.x + k as f32 * (tw + gap);
        ui.painter().rect_filled(Rect::from_min_size(pos2(x, r.min.y), vec2(tw, 6.0)), CornerRadius::same(2), c);
    }
    resp
}

/// Style shared by every frame: tooltip colours, selection, text edit look.
pub fn apply_style(ctx: &egui::Context, t: &Theme) {
    ctx.all_styles_mut(|s| {
        s.interaction.tooltip_delay = 0.38;
        s.interaction.show_tooltips_only_when_still = false;
        s.visuals = if t.dark { egui::Visuals::dark() } else { egui::Visuals::light() };
        s.visuals.window_fill = if t.dark { rgb(0.135, 0.143, 0.168) } else { Color32::WHITE };
        s.visuals.window_stroke = Stroke::new(1.0, t.border);
        s.visuals.window_corner_radius = CornerRadius::same(7);
        s.visuals.popup_shadow = egui::Shadow { offset: [0, 2], blur: 6, spread: 0, color: alpha(Color32::BLACK, if t.dark { 0.32 } else { 0.12 }) };
        s.visuals.override_text_color = None;
        s.visuals.extreme_bg_color = t.surface;
        s.visuals.selection.stroke = Stroke::new(1.0, t.accent);
        s.visuals.widgets.inactive.bg_stroke = Stroke::new(1.0, t.border);
        s.visuals.widgets.hovered.bg_stroke = Stroke::new(1.0, t.border);
        s.visuals.widgets.active.bg_stroke = Stroke::new(1.0, t.accent);
        s.visuals.text_cursor.stroke = Stroke::new(1.5, t.primary);
        s.spacing.tooltip_width = 230.0;
    });
}
