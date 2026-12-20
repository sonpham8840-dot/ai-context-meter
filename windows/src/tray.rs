//! Tray icon artwork: an anti-aliased progress ring (optionally with the % inside) drawn into RGBA.

use crate::models::{fmt_pct, fmt_tokens, fmt_usd, fmt_vnd, Mode, Snapshot};

fn ring_color(s: Option<&Snapshot>) -> [u8; 3] {
    let Some(s) = s else { return [150, 150, 150] };
    let p = s.context_percent;
    if p >= 80.0 {
        [237, 74, 74]
    } else if p >= 55.0 {
        [240, 153, 36]
    } else if s.mode == Mode::ClaudeDesktop || s.source == "Claude Code" {
        [217, 115, 74]
    } else if s.mode == Mode::CodexDesktop || s.source == "Codex" {
        [20, 184, 133]
    } else {
        [31, 191, 125]
    }
}

// 3×5 digit glyphs, one bit per pixel, rows top→bottom.
const DIGITS: [[u8; 5]; 10] = [
    [0b111, 0b101, 0b101, 0b101, 0b111],
    [0b010, 0b110, 0b010, 0b010, 0b111],
    [0b111, 0b001, 0b111, 0b100, 0b111],
    [0b111, 0b001, 0b111, 0b001, 0b111],
    [0b101, 0b101, 0b111, 0b001, 0b001],
    [0b111, 0b100, 0b111, 0b001, 0b111],
    [0b111, 0b100, 0b111, 0b101, 0b111],
    [0b111, 0b001, 0b010, 0b010, 0b010],
    [0b111, 0b101, 0b111, 0b101, 0b111],
    [0b111, 0b101, 0b111, 0b001, 0b111],
];

/// Returns a 32×32 RGBA icon.
pub fn icon_rgba(s: Option<&Snapshot>, style: &str, dark_taskbar: bool) -> Vec<u8> {
    const N: usize = 32;
    let mut px = vec![0u8; N * N * 4];
    let fg: [u8; 3] = if dark_taskbar { [255, 255, 255] } else { [20, 20, 24] };
    let col = ring_color(s);
    let pct = s.map(|s| s.context_percent.clamp(0.0, 100.0)).unwrap_or(0.0);
    let sweep = if s.is_some() && pct > 0.0 { (pct / 100.0 * 360.0).max(10.0) } else { 0.0 };
    let (cx, cy) = (N as f64 / 2.0, N as f64 / 2.0);
    let lw = 4.0;
    let radius = N as f64 / 2.0 - lw / 2.0 - 1.3;
    let mut blend = |x: usize, y: usize, c: [u8; 3], a: f64| {
        if a <= 0.0 {
            return;
        }
        let i = (y * N + x) * 4;
        let da = px[i + 3] as f64 / 255.0;
        let oa = a + da * (1.0 - a);
        for k in 0..3 {
            let d = px[i + k] as f64;
            px[i + k] = ((c[k] as f64 * a + d * da * (1.0 - a)) / oa.max(1e-6)).round() as u8;
        }
        px[i + 3] = (oa * 255.0).round() as u8;
    };
    for y in 0..N {
        for x in 0..N {
            let (dx, dy) = (x as f64 + 0.5 - cx, y as f64 + 0.5 - cy);
            let d = (dx * dx + dy * dy).sqrt();
            let cov = (lw / 2.0 + 0.5 - (d - radius).abs()).clamp(0.0, 1.0);
            if cov <= 0.0 {
                continue;
            }
            blend(x, y, fg, cov * 0.28);
            // Angle measured clockwise from 12 o'clock.
            let ang = (dx.atan2(-dy).to_degrees() + 360.0) % 360.0;
            if ang <= sweep {
                blend(x, y, col, cov);
            }
        }
    }
    let number = style == "number" && s.is_some();
    if number {
        let n = (pct.round() as u32).min(99);
        let digits: Vec<usize> = if n >= 10 { vec![(n / 10) as usize, (n % 10) as usize] } else { vec![n as usize] };
        let scale = 3usize;
        let gw = 3 * scale;
        let total_w = digits.len() * gw + (digits.len() - 1) * 2;
        let x0 = (N - total_w) / 2;
        let y0 = (N - 5 * scale) / 2;
        for (di, d) in digits.iter().enumerate() {
            for (row, bits) in DIGITS[*d].iter().enumerate() {
                for col_i in 0..3 {
                    if bits & (0b100 >> col_i) != 0 {
                        for yy in 0..scale {
                            for xx in 0..scale {
                                blend(x0 + di * (gw + 2) + col_i * scale + xx, y0 + row * scale + yy, fg, 1.0);
                            }
                        }
                    }
                }
            }
        }
    } else {
        for y in 0..N {
            for x in 0..N {
                let (dx, dy) = (x as f64 + 0.5 - cx, y as f64 + 0.5 - cy);
                let cov = (3.9 + 0.5 - (dx * dx + dy * dy).sqrt()).clamp(0.0, 1.0);
                blend(x, y, col, cov);
            }
        }
    }
    px
}

pub fn tooltip(s: Option<&Snapshot>) -> String {
    let Some(s) = s else { return "AI Context Meter".into() };
    let t = format!(
        "{} · Context {} ({}/{})\n{} · {} · Hôm nay {}\n{}",
        s.source, fmt_pct(s.context_percent), fmt_tokens(s.context_tokens), fmt_tokens(s.context_window),
        fmt_usd(s.total_usd), fmt_vnd(s.total_usd * s.usd_to_vnd, true), fmt_usd(s.usage.today.usd), s.title
    );
    // Windows caps tray tooltips at 127 UTF-16 units.
    let mut out = String::new();
    let mut units = 0;
    for ch in t.chars() {
        units += ch.len_utf16();
        if units > 127 {
            break;
        }
        out.push(ch);
    }
    out
}
