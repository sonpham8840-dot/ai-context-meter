//! Prints what the reader sees for each source, with timings: `cargo run --release --example dump`.
use ai_context_meter::models::*;
use ai_context_meter::reader::Reader;
use std::time::Instant;

fn main() {
    if std::env::args().any(|a| a == "--sync") {
        println!("pricing sync: {:?}", ai_context_meter::reader::fetch_remote_pricing().map(|m| (m.0, m.2)));
    }
    let mut r = Reader::new();
    let s = r.load_settings();
    for m in Mode::ALL {
        let t = Instant::now();
        let snap = r.build(m, None, None, &s, "");
        let cold = t.elapsed();
        let t = Instant::now();
        let _ = r.build(m, None, None, &s, "");
        let warm = t.elapsed();
        match snap {
            None => println!("{m:?}: none ({cold:?})"),
            Some(x) => println!(
                "{m:?} | {} | {} | {} | {} of {} ({}) | {} | today {} | quota {:?} | cold {:.1}ms warm {:.2}ms | recent {}",
                x.source, x.title.chars().take(30).collect::<String>(), x.pricing.label, fmt_pct(x.context_percent), fmt_tokens(x.context_window), x.window_source,
                fmt_usd(x.total_usd), fmt_usd(x.usage.today.usd),
                x.codex_quota.iter().map(|q| (q.window.clone(), q.remaining.round())).collect::<Vec<_>>(),
                cold.as_secs_f64() * 1e3, warm.as_secs_f64() * 1e3, x.recent.len()
            ),
        }
    }
}
