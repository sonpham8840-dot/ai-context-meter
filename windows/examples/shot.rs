//! Renders HUD states to BMP files with the real CPU renderer: `cargo run --release --example shot -- <outdir>`.
use ai_context_meter::hud::{self, Hud, Tab, UiState, ViewData};
use ai_context_meter::models::*;
use ai_context_meter::reader::Reader;
use ai_context_meter::render::Renderer;
use std::sync::Arc;

fn write_bmp(path: &str, w: usize, h: usize, px: &[u32]) {
    let mut f = Vec::with_capacity(54 + w * h * 4);
    let size = (54 + w * h * 4) as u32;
    f.extend_from_slice(b"BM");
    f.extend_from_slice(&size.to_le_bytes());
    f.extend_from_slice(&[0; 4]);
    f.extend_from_slice(&54u32.to_le_bytes());
    f.extend_from_slice(&40u32.to_le_bytes());
    f.extend_from_slice(&(w as i32).to_le_bytes());
    f.extend_from_slice(&(-(h as i32)).to_le_bytes());
    f.extend_from_slice(&1u16.to_le_bytes());
    f.extend_from_slice(&32u16.to_le_bytes());
    f.extend_from_slice(&[0; 24]);
    for p in px {
        f.extend_from_slice(&p.to_le_bytes());
    }
    std::fs::write(path, f).unwrap();
}

fn main() {
    let out = std::env::args().nth(1).unwrap_or_else(|| ".".into());
    let mut r = Reader::new();
    let settings = r.load_settings();
    let snap = |r: &mut Reader, m| r.build(m, None, None, &settings, "").map(Arc::new);
    let claude = snap(&mut r, Mode::ClaudeDesktop);
    let codex = snap(&mut r, Mode::CodexDesktop);
    let ctx = egui::Context::default();
    hud::install_fonts(&ctx);
    let mut renderer = Renderer::default();
    let cases: Vec<(&str, Option<Arc<Snapshot>>, bool, Box<dyn Fn(&mut UiState)>)> = vec![
        ("ctx_dark", claude.clone(), true, Box::new(|u| u.show_compare = true)),
        ("ctx_light_settings", claude.clone(), false, Box::new(|u| { u.show_settings = true; u.vnd_text = "26200".into(); })),
        ("codex_settings_dark", codex.clone(), true, Box::new(|u| { u.show_settings = true; u.show_compare = true; })),
        ("usage_codex_dark", codex.clone(), true, Box::new(|u| u.tab = Tab::Usage)),
        ("sessions_light", claude.clone(), false, Box::new(|u| u.show_sessions = true)),
        ("pill_dark", codex.clone(), true, Box::new(|u| u.collapsed = true)),
        ("pill_light", claude.clone(), false, Box::new(|u| u.collapsed = true)),
    ];
    for (name, s, dark, tweak) in cases {
        let mut ui = UiState::load();
        ui.collapsed = false;
        tweak(&mut ui);
        let data = ViewData {
            mode: s.as_ref().map(|s| s.mode).unwrap_or(Mode::ClaudeDesktop),
            snapshot: s,
            settings: settings.clone(),
            quota: QuotaStatus::Idle,
            pinned: false,
            previewing: false,
            fetching_rate: false,
            syncing_pricing: false,
            pricing_status: "OpenRouter · 17 model".into(),
            saved: false,
        };
        // A few passes so egui's sizing pass settles, like the real event loop.
        let mut last = None;
        for _ in 0..3 {
            let mut size = egui::Vec2::ZERO;
            let mut panel = egui::Color32::BLACK;
            let raw = egui::RawInput {
                screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(800.0, 1200.0))),
                ..Default::default()
            };
            let t0 = std::time::Instant::now();
            let o = ctx.run_pass(raw, |ctx| {
                let mut h = Hud::new(&data, &mut ui, dark);
                hud::apply_style(ctx, h.theme());
                size = h.show(ctx);
                panel = h.theme().panel;
            });
            renderer.update_textures(&o.textures_delta);
            let prims = ctx.tessellate(o.shapes, 1.0);
            let (w, h) = (size.x.ceil() as usize, size.y.ceil() as usize);
            let mut buf = vec![0u32; w * h];
            let t1 = std::time::Instant::now();
            renderer.paint(&prims, 1.0, &mut buf, w, h, panel);
            last = Some((w, h, buf, t1 - t0, t1.elapsed()));
        }
        let (w, h, buf, layout, paint) = last.unwrap();
        write_bmp(&format!("{out}/{name}.bmp"), w, h, &buf);
        println!("{name}: {w}x{h}  layout {:.1}ms  paint {:.1}ms", layout.as_secs_f64() * 1e3, paint.as_secs_f64() * 1e3);
    }
}
