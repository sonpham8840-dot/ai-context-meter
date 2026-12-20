//! Data models, unified pricing catalog and formatting helpers.
//! Ported 1:1 from Sources/Models.swift so every build prices sessions identically.

use chrono::{DateTime, Datelike, Local, Utc};
use serde::{Deserialize, Serialize};
use std::sync::{Arc, RwLock};

pub type Time = DateTime<Utc>;

// MARK: - Pricing & settings

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelPricing {
    pub id: String,
    pub label: String,
    pub provider: String,
    #[serde(default)]
    pub matchers: Vec<String>,
    pub context_window: i64,
    pub input: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cache_write5m: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cache_write1h: Option<f64>,
    pub cache_read: f64,
    pub output: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub long_context_threshold: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub long_input: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub long_cache_read: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub long_output: Option<f64>,
}

impl ModelPricing {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        id: &str, label: &str, provider: &str, matchers: &[&str], ctx: i64, input: f64, cw5: f64, cw1: f64,
        cr: f64, out: f64, long: Option<(i64, f64, f64, f64)>,
    ) -> Self {
        ModelPricing {
            id: id.into(),
            label: label.into(),
            provider: provider.into(),
            matchers: matchers.iter().map(|s| s.to_string()).collect(),
            context_window: ctx,
            input,
            cache_write5m: Some(cw5),
            cache_write1h: Some(cw1),
            cache_read: cr,
            output: out,
            long_context_threshold: long.map(|l| l.0),
            long_input: long.map(|l| l.1),
            long_cache_read: long.map(|l| l.2),
            long_output: long.map(|l| l.3),
        }
    }
    /// Cache writes default to the input rate when a pricing.json entry leaves them out.
    pub fn cw5(&self) -> f64 {
        self.cache_write5m.unwrap_or(self.input)
    }
    pub fn cw1(&self) -> f64 {
        self.cache_write1h.unwrap_or(self.input)
    }
    pub fn with_rates(mut self, cw5: f64, cw1: f64) -> Self {
        self.cache_write5m = Some(cw5);
        self.cache_write1h = Some(cw1);
        self
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct CustomRates {
    pub input: f64,
    pub cache_read: f64,
    pub output: f64,
    pub context_window: i64,
}
impl Default for CustomRates {
    fn default() -> Self {
        CustomRates { input: 3.0, cache_read: 0.15, output: 15.0, context_window: 1_000_000 }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct MeterSettings {
    pub usd_to_vnd: f64,
    pub auto_vnd_rate: bool,
    pub auto_pricing_sync: bool,
    pub pricing_mode: String,
    pub custom_rates: CustomRates,
}
impl Default for MeterSettings {
    fn default() -> Self {
        MeterSettings {
            usd_to_vnd: 26200.0,
            auto_vnd_rate: true,
            auto_pricing_sync: true,
            pricing_mode: "auto".into(),
            custom_rates: CustomRates::default(),
        }
    }
}

// MARK: - Session data

#[derive(Clone, Debug, PartialEq)]
pub struct Step {
    pub created_at: Option<Time>,
    pub model: Arc<str>,
    pub input: i64,
    pub cw5m: i64,
    pub cw1h: i64,
    pub cache_read: i64,
    pub output: i64,
}
impl Step {
    pub fn cache_write(&self) -> i64 {
        self.cw5m + self.cw1h
    }
    pub fn total(&self) -> i64 {
        self.input + self.cache_write() + self.cache_read + self.output
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub struct Bucket {
    pub calls: i64,
    pub tokens: i64,
    pub usd: f64,
}
impl Bucket {
    pub fn add(&mut self, tok: i64, usd: f64) {
        self.calls += 1;
        self.tokens += tok;
        self.usd += usd;
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModelUsageRow {
    pub id: String,
    pub label: String,
    pub tokens: i64,
    pub usd: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SessionModelRow {
    pub id: String,
    pub label: String,
    pub calls: i64,
    pub tokens: i64,
    pub usd: f64,
    pub share: f64,
}

#[derive(Clone, Debug, PartialEq, Default)]
pub struct UsageSummary {
    pub last5h: Bucket,
    pub today: Bucket,
    pub last7d: Bucket,
    pub last30d: Bucket,
    pub all_time: Bucket,
    pub session_count: usize,
    pub by_model7d: Vec<ModelUsageRow>,
    pub window5h_reset_at: Option<Time>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct QuotaBucket {
    pub id: String,
    pub group: String,
    pub window: String,
    pub remaining: f64,
    pub reset_text: String,
    pub reset_at: Option<Time>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum QuotaStatus {
    Idle,
    Loading,
    CliNotInstalled,
    Loaded(Vec<QuotaBucket>),
    Error(String),
}

#[derive(Clone, Debug, PartialEq)]
pub struct ConversationSummary {
    pub id: String,
    pub source: String,
    pub title: String,
    pub path: String,
    pub context_tokens: i64,
    pub calls: usize,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModelComparison {
    pub id: String,
    pub label: String,
    pub total_usd: f64,
    pub is_auto: bool,
    pub is_selected: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Mode {
    Antigravity,
    ClaudeDesktop,
    CodexDesktop,
    Terminal,
}
impl Mode {
    pub const ALL: [Mode; 4] = [Mode::Antigravity, Mode::ClaudeDesktop, Mode::CodexDesktop, Mode::Terminal];
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ThemeMode {
    Auto,
    Light,
    Dark,
}
impl ThemeMode {
    pub fn label(self) -> &'static str {
        match self {
            ThemeMode::Auto => "Tự động",
            ThemeMode::Light => "Sáng",
            ThemeMode::Dark => "Tối",
        }
    }
    pub fn key(self) -> &'static str {
        match self {
            ThemeMode::Auto => "auto",
            ThemeMode::Light => "light",
            ThemeMode::Dark => "dark",
        }
    }
    pub fn from_key(s: &str) -> Self {
        match s {
            "light" => ThemeMode::Light,
            "dark" => ThemeMode::Dark,
            _ => ThemeMode::Auto,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Snapshot {
    pub conversation_id: String,
    pub mode: Mode,
    pub source: String,
    pub title: String,
    pub pricing: ModelPricing,
    pub is_simulating: bool,
    pub usd_to_vnd: f64,
    pub context_tokens: i64,
    pub context_window: i64,
    /// Where `context_window` came from (shown in the HUD next to the limit).
    pub window_source: String,
    pub context_percent: f64,
    pub last_input: i64,
    pub last_cache_write: i64,
    pub last_cache_read: i64,
    pub last_output: i64,
    pub total_input: i64,
    pub total_cache_write: i64,
    pub total_cache_read: i64,
    pub total_output: i64,
    pub calls: usize,
    pub input_usd: f64,
    pub cache_write_usd: f64,
    pub cache_usd: f64,
    pub output_usd: f64,
    pub total_usd: f64,
    pub cache_savings_usd: f64,
    pub one_turn_cached_usd: f64,
    pub one_turn_uncached_usd: f64,
    pub comparisons: Vec<ModelComparison>,
    pub session_by_model: Vec<SessionModelRow>,
    pub codex_quota: Vec<QuotaBucket>,
    pub recent: Vec<ConversationSummary>,
    pub usage: Arc<UsageSummary>,
}

// MARK: - Pricing catalog

pub struct Catalog {
    remote: Vec<ModelPricing>,
    local: Vec<ModelPricing>,
    active: Arc<Vec<ModelPricing>>,
    revision: u64,
}

static CATALOG: RwLock<Option<Catalog>> = RwLock::new(None);

pub fn built_in() -> Vec<ModelPricing> {
    use ModelPricing as M;
    vec![
        M::new("gemini-4-neon", "Gemini 4 Neon", "Google", &["gemini-4-neon", "neon"], 1_000_000, 3.0, 3.0, 3.0, 0.15, 15.0, Some((200_000, 6.0, 0.30, 22.5))),
        M::new("gemini-4-carbon", "Gemini 4 Carbon", "Google", &["gemini-4-carbon", "gemini-4-argon", "carbon", "argon"], 1_000_000, 4.0, 4.0, 4.0, 0.20, 20.0, Some((200_000, 8.0, 0.40, 30.0))),
        M::new("gemini-4-hydrogen", "Gemini 4 Hydrogen", "Google", &["gemini-4-hydrogen", "hydrogen"], 1_000_000, 1.5, 1.5, 1.5, 0.075, 7.5, None),
        M::new("gemini-3.1-pro", "Gemini 3.1 Pro", "Google", &["gemini-3.1-pro", "gemini-3-pro", "gemini-2.5-pro", "pro"], 1_000_000, 2.0, 2.0, 2.0, 0.20, 12.0, Some((200_000, 4.0, 0.40, 18.0))),
        M::new("gemini-3.8-flash", "Gemini 3.8 Flash", "Google", &["gemini-3.8-flash", "gemini-3-flash", "gemini-2.5-flash", "flash"], 1_000_000, 0.75, 0.75, 0.75, 0.075, 3.75, None),
        M::new("gemini-3.5-flash-lite", "Gemini Flash-Lite", "Google", &["flash-lite", "flash_lite"], 1_000_000, 0.25, 0.25, 0.25, 0.025, 1.5, None),
        M::new("claude-opus-5.5", "Claude Opus 5.5", "Anthropic", &["opus-5-5", "opus-5.5", "claude-opus-5", "opus-5"], 400_000, 4.0, 5.0, 8.0, 0.40, 20.0, None),
        M::new("claude-sonnet-5.5", "Claude Sonnet 5.5", "Anthropic", &["sonnet-5-5", "sonnet-5.5", "claude-sonnet-5", "sonnet-5"], 400_000, 2.0, 2.5, 4.0, 0.20, 10.0, None),
        M::new("claude-haiku-5.5", "Claude Haiku 5.5", "Anthropic", &["haiku-5-5", "haiku-5.5", "claude-haiku-5", "haiku-5"], 200_000, 0.10, 0.125, 0.20, 0.01, 0.50, None),
        M::new("claude-opus-4.6", "Claude Opus 4.6", "Anthropic", &["opus-4-6", "opus-4-5", "claude-opus-4", "opus-4", "opus"], 200_000, 5.0, 6.25, 10.0, 0.50, 25.0, None),
        M::new("claude-sonnet-4.6", "Claude Sonnet 4.6", "Anthropic", &["sonnet-4-6", "sonnet-4-5", "claude-sonnet-4", "sonnet-4", "sonnet"], 200_000, 3.0, 3.75, 6.0, 0.30, 15.0, None),
        M::new("claude-haiku-4.5", "Claude Haiku 4.5", "Anthropic", &["haiku-4-5", "haiku-4", "haiku"], 200_000, 1.0, 1.25, 2.0, 0.10, 5.0, None),
        M::new("gpt-6.3-astra", "GPT-6.3 Astra", "OpenAI", &["gpt-6.3-astra"], 1_050_000, 8.0, 10.0, 10.0, 0.40, 40.0, Some((272_000, 16.0, 0.80, 60.0))),
        M::new("gpt-6.2-astra", "GPT-6.2 Astra", "OpenAI", &["gpt-6.2-astra", "astra"], 1_050_000, 8.0, 10.0, 10.0, 0.40, 40.0, Some((272_000, 16.0, 0.80, 60.0))),
        M::new("gpt-6.2-sol", "GPT-6.2 Sol", "OpenAI", &["gpt-6.2-sol", "sol"], 475_000, 2.5, 2.5, 2.5, 0.25, 12.5, None),
        M::new("gpt-5-codex", "GPT-5 Codex", "OpenAI", &["gpt-5-codex", "gpt-5.3-codex", "gpt-5.4", "gpt-5"], 400_000, 2.0, 2.0, 2.0, 0.20, 10.0, None),
        M::new("gpt-mini", "GPT Mini", "OpenAI", &["mini", "o4-mini"], 400_000, 0.50, 0.50, 0.50, 0.05, 2.0, None),
        M::new("gpt-codex", "Codex / GPT", "OpenAI", &["gpt-6", "codex", "o3"], 400_000, 2.50, 2.50, 2.50, 0.25, 15.0, None),
    ]
}

pub const AGY_COMPARE: [&str; 6] = ["gemini-4-neon", "gemini-3.1-pro", "gemini-3.8-flash", "claude-opus-5.5", "claude-sonnet-5.5", "claude-haiku-5.5"];
pub const CLAUDE_COMPARE: [&str; 6] = ["claude-opus-5.5", "claude-sonnet-5.5", "claude-haiku-5.5", "claude-opus-4.6", "claude-sonnet-4.6", "gemini-4-neon"];
pub const CODEX_COMPARE: [&str; 6] = ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-5-codex", "gpt-mini", "claude-opus-5.5", "gemini-4-neon"];

fn with_catalog<R>(f: impl FnOnce(&mut Catalog) -> R) -> R {
    let mut g = CATALOG.write().unwrap();
    let c = g.get_or_insert_with(|| Catalog {
        remote: vec![],
        local: vec![],
        active: Arc::new(built_in()),
        revision: 0,
    });
    f(c)
}

fn rebuild(c: &mut Catalog) {
    let mut merged = built_in();
    for layer in [&c.remote, &c.local] {
        for e in layer.iter() {
            match merged.iter().position(|m| m.id == e.id) {
                Some(i) => merged[i] = e.clone(),
                None => merged.push(e.clone()),
            }
        }
    }
    c.active = Arc::new(merged);
    c.revision += 1;
}

pub fn catalog() -> Arc<Vec<ModelPricing>> {
    with_catalog(|c| c.active.clone())
}
pub fn catalog_revision() -> u64 {
    with_catalog(|c| c.revision)
}
pub fn apply_remote_overrides(v: Vec<ModelPricing>) {
    with_catalog(|c| {
        c.remote = v;
        rebuild(c)
    })
}
pub fn apply_local_overrides(v: Vec<ModelPricing>) {
    with_catalog(|c| {
        c.local = v;
        rebuild(c)
    })
}

pub fn by_id(cat: &[ModelPricing], id: &str) -> Option<ModelPricing> {
    cat.iter().find(|m| m.id == id).cloned()
}

pub fn resolve(cat: &[ModelPricing], raw: &str, mode: &str, custom: &CustomRates, fallback: &str) -> ModelPricing {
    if mode == "custom" {
        let ci = custom.input.max(0.0);
        return ModelPricing::new("custom", "Custom", "Custom", &[], custom.context_window.max(1000), ci, ci, ci,
                                 custom.cache_read.max(0.0), custom.output.max(0.0), None);
    }
    if mode != "auto" {
        if let Some(m) = by_id(cat, mode) {
            return m;
        }
    }
    let lower = raw.to_lowercase();
    if lower.contains("flash-lite") || lower.contains("flash_lite") {
        if let Some(m) = by_id(cat, "gemini-3.5-flash-lite") {
            return m;
        }
    }
    for m in cat {
        if m.matchers.iter().any(|mt| lower.contains(mt.as_str())) {
            return m.clone();
        }
    }
    by_id(cat, fallback).unwrap_or_else(|| cat[0].clone())
}

pub struct Rates {
    pub input: f64,
    pub cw5: f64,
    pub cw1: f64,
    pub cache_read: f64,
    pub output: f64,
}

pub fn step_rates(p: &ModelPricing, prompt: i64) -> Rates {
    if let (Some(th), Some(li)) = (p.long_context_threshold, p.long_input) {
        if prompt > th {
            return Rates {
                input: li,
                cw5: li,
                cw1: li,
                cache_read: p.long_cache_read.unwrap_or(p.cache_read),
                output: p.long_output.unwrap_or(p.output),
            };
        }
    }
    Rates { input: p.input, cw5: p.cw5(), cw1: p.cw1(), cache_read: p.cache_read, output: p.output }
}

/// (input, cache write, cache read, output, saved by cache) in USD
#[derive(Clone, Copy, Default, Debug)]
pub struct Cost {
    pub input: f64,
    pub cw: f64,
    pub cr: f64,
    pub out: f64,
    pub saved: f64,
}
impl Cost {
    pub fn total(&self) -> f64 {
        self.input + self.cw + self.cr + self.out
    }
    pub fn add(&mut self, o: Cost) {
        self.input += o.input;
        self.cw += o.cw;
        self.cr += o.cr;
        self.out += o.out;
        self.saved += o.saved;
    }
}

pub fn step_cost(s: &Step, p: &ModelPricing) -> Cost {
    let r = step_rates(p, s.input + s.cache_write() + s.cache_read);
    let m = 1_000_000.0;
    Cost {
        input: s.input as f64 / m * r.input,
        cw: s.cw5m as f64 / m * r.cw5 + s.cw1h as f64 / m * r.cw1,
        cr: s.cache_read as f64 / m * r.cache_read,
        out: s.output as f64 / m * r.output,
        saved: s.cache_read as f64 / m * (r.input - r.cache_read).max(0.0),
    }
}

/// Resolves each distinct model name once instead of once per step.
pub struct Resolver<'a> {
    cat: &'a [ModelPricing],
    custom: &'a CustomRates,
    fallback: &'a str,
    cache: Vec<(Arc<str>, ModelPricing)>,
}
impl<'a> Resolver<'a> {
    pub fn new(cat: &'a [ModelPricing], custom: &'a CustomRates, fallback: &'a str) -> Self {
        Resolver { cat, custom, fallback, cache: Vec::new() }
    }
    pub fn get(&mut self, model: &Arc<str>) -> &ModelPricing {
        if let Some(i) = self.cache.iter().position(|(k, _)| Arc::ptr_eq(k, model) || **k == **model) {
            return &self.cache[i].1;
        }
        let p = resolve(self.cat, model, "auto", self.custom, self.fallback);
        self.cache.push((model.clone(), p));
        &self.cache.last().unwrap().1
    }
}

// MARK: - Formatting

pub fn fmt_tokens(n: i64) -> String {
    if n >= 1_000_000 {
        format!("{:.2}M", n as f64 / 1e6)
    } else if n >= 1_000 {
        format!("{:.1}K", n as f64 / 1e3)
    } else {
        n.to_string()
    }
}

fn group_thousands(n: i64, sep: char) -> String {
    let s = n.abs().to_string();
    let mut out = String::new();
    for (i, ch) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push(sep);
        }
        out.push(ch);
    }
    if n < 0 {
        format!("-{out}")
    } else {
        out
    }
}

pub fn fmt_usd(v: f64) -> String {
    if v <= 0.0 {
        "$0.00".into()
    } else if v < 0.001 {
        format!("${v:.5}")
    } else if v < 0.01 {
        format!("${v:.4}")
    } else if v < 1.0 {
        format!("${v:.3}")
    } else {
        let whole = v.trunc() as i64;
        let cents = ((v - whole as f64) * 100.0).round() as i64;
        let (whole, cents) = if cents >= 100 { (whole + 1, 0) } else { (whole, cents) };
        format!("${}.{:02}", group_thousands(whole, ','), cents)
    }
}

pub fn fmt_vnd(v: f64, compact: bool) -> String {
    let r = v.round() as i64;
    if compact {
        if r >= 1_000_000 {
            return format!("{:.2}M₫", r as f64 / 1e6);
        }
        if r >= 1_000 {
            return format!("{:.1}K₫", r as f64 / 1e3);
        }
        return format!("{r}₫");
    }
    format!("{}₫", group_thousands(r, '.'))
}

pub fn fmt_pct(p: f64) -> String {
    if p < 10.0 {
        format!("{p:.1}%")
    } else {
        format!("{p:.0}%")
    }
}

const VI_WEEKDAYS: [&str; 7] = ["Th 2", "Th 3", "Th 4", "Th 5", "Th 6", "Th 7", "CN"];

pub fn countdown(to: Option<Time>, fallback: &str, clock: bool) -> String {
    let Some(to) = to else { return fallback.to_string() };
    let diff = (to - Utc::now()).num_seconds();
    if diff <= 0 {
        return "sắp reset".into();
    }
    let total_mins = diff / 60;
    let (hours, mins) = (total_mins / 60, total_mins % 60);
    let local = to.with_timezone(&Local);
    if hours < 24 {
        let base = if hours > 0 { format!("còn {hours}g{mins}p") } else { format!("còn {}p", mins.max(1)) };
        return if clock { format!("{base} ({})", local.format("%H:%M")) } else { base };
    }
    let (days, rem) = (hours / 24, hours % 24);
    let base = if rem > 0 { format!("còn {days}n{rem}g") } else { format!("còn {days}n") };
    if !clock {
        return base;
    }
    let wd = VI_WEEKDAYS[local.weekday().num_days_from_monday() as usize];
    format!("{base} ({wd} {})", local.format("%H:%M"))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn formatting() {
        assert_eq!(fmt_tokens(255_400), "255.4K");
        assert_eq!(fmt_usd(46.234), "$46.23");
        assert_eq!(fmt_usd(1234.5), "$1,234.50");
        assert_eq!(fmt_usd(0.0391), "$0.039");
        assert_eq!(fmt_vnd(1_202_929.4, false), "1.202.929₫");
        assert_eq!(fmt_vnd(387_500.0, true), "387.5K₫");
        assert_eq!(fmt_pct(6.61), "6.6%");
    }
    #[test]
    fn resolving() {
        let cat = built_in();
        let c = CustomRates::default();
        assert_eq!(resolve(&cat, "claude-opus-5-5", "auto", &c, "x").id, "claude-opus-5.5");
        assert_eq!(resolve(&cat, "gemini-2.5-flash-lite", "auto", &c, "x").id, "gemini-3.5-flash-lite");
        assert_eq!(resolve(&cat, "???", "auto", &c, "gpt-6.2-sol").id, "gpt-6.2-sol");
    }
}
