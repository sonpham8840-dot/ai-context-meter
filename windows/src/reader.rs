//! Session readers for Antigravity, Claude Desktop/Code and Codex (port of DataReader.swift).
//!
//! Transcripts are parsed incrementally: each file keeps its parser state and byte offset,
//! so a refresh only reads what was appended since the previous one.

use crate::models::*;
use crate::paths;
use crate::sqlite;
use chrono::{DateTime, Local, NaiveDateTime, TimeZone, Utc};
use serde_json::Value;
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

// MARK: - helpers

pub fn parse_iso(v: Option<&Value>) -> Option<Time> {
    parse_iso_str(v?.as_str()?)
}

pub fn parse_iso_str(s: &str) -> Option<Time> {
    let s = s.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(d) = DateTime::parse_from_rfc3339(s) {
        return Some(d.with_timezone(&Utc));
    }
    // Codex writes 7 fractional digits; trim to 9 max handled above, try without offset too.
    let t = s.trim_end_matches(['Z', 'z']);
    for f in ["%Y-%m-%dT%H:%M:%S%.f", "%Y-%m-%dT%H:%M:%S"] {
        if let Ok(n) = NaiveDateTime::parse_from_str(t, f) {
            return Some(Utc.from_utc_datetime(&n));
        }
    }
    None
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Stat {
    pub mtime: u128,
    pub size: u64,
}

pub fn stat(p: &Path) -> Option<Stat> {
    let m = fs::metadata(p).ok()?;
    let mtime = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_nanos();
    Some(Stat { mtime, size: m.len() })
}

fn extract_title(raw: &str) -> String {
    let mut text = raw;
    if let (Some(a), Some(b)) = (raw.find("<USER_REQUEST>"), raw.find("</USER_REQUEST>")) {
        let start = a + "<USER_REQUEST>".len();
        if start < b {
            text = &raw[start..b];
        }
    }
    let cleaned = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if cleaned.chars().count() > 44 {
        let mut s: String = cleaned.chars().take(42).collect();
        s.push('…');
        s
    } else {
        cleaned
    }
}

fn int(v: Option<&Value>) -> i64 {
    match v {
        Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().map(|f| f as i64)).unwrap_or(0),
        _ => 0,
    }
}

fn s<'a>(v: Option<&'a Value>) -> &'a str {
    v.and_then(|x| x.as_str()).unwrap_or("")
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    memchr::memmem::find(hay, needle).is_some()
}

fn norm_path(p: &str) -> String {
    let p = p.trim().trim_start_matches(r"\\?\");
    p.replace('/', "\\").trim_end_matches('\\').to_lowercase()
}

/// Claude Code names project folders by replacing every non-alphanumeric char with '-'.
pub fn claude_project_slug(path: &str) -> String {
    path.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect()
}

/// Thread id in a Codex desktop route: "/local/<id>" (optionally followed by "/…", "?…" or "#…").
fn route_thread_id(route: &str) -> Option<String> {
    let rest = route.strip_prefix("/local/")?;
    let id = rest.split(|c| c == '/' || c == '?' || c == '#').next()?;
    (!id.is_empty()).then(|| id.to_string())
}

/// Window titles look like "<session> — Claude" (desktop) or "✳ <session>" (CLI in a terminal).
pub fn normalize_title(t: &str) -> String {
    let mut t = t.trim();
    for suffix in [" — Claude", " – Claude", " - Claude", " — Codex", " - Codex", " — ChatGPT", " - ChatGPT"] {
        if let Some(stripped) = t.strip_suffix(suffix) {
            t = stripped;
            break;
        }
    }
    let t = t.trim_start_matches(|c: char| !(c.is_alphanumeric() || c == '[' || c == '(' || c == '"' || c == '\''));
    t.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase()
}

fn file_stem(p: &Path) -> String {
    p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()
}

fn list_dir(p: &Path) -> Vec<PathBuf> {
    fs::read_dir(p).map(|rd| rd.filter_map(|e| e.ok().map(|e| e.path())).collect()).unwrap_or_default()
}

fn walk_files(root: &Path, ext: &str, out: &mut Vec<PathBuf>) {
    let Ok(rd) = fs::read_dir(root) else { return };
    for e in rd.flatten() {
        let name = e.file_name();
        let name = name.to_string_lossy();
        if name.starts_with('.') {
            continue;
        }
        let Ok(ft) = e.file_type() else { continue };
        if ft.is_dir() {
            walk_files(&e.path(), ext, out);
        } else if name.ends_with(ext) {
            out.push(e.path());
        }
    }
}

fn read_json(p: &Path) -> Option<Value> {
    let data = fs::read(p).ok()?;
    let data = data.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(&data);
    serde_json::from_slice(data).ok()
}

// MARK: - Transcript & parsers

#[derive(Debug)]
pub struct Transcript {
    pub stat: Stat,
    pub title: String,
    pub latest_model: Arc<str>,
    pub steps: Arc<Vec<Step>>,
    pub context_window_override: Option<i64>,
    pub window_source: &'static str,
    pub last_context: Option<Step>,
    pub codex_quota: Vec<QuotaBucket>,
}

impl Transcript {
    fn last_step(&self) -> Option<&Step> {
        self.last_context.as_ref().or_else(|| self.steps.last())
    }
    fn context_tokens(&self) -> i64 {
        self.last_step().map(|s| s.total()).unwrap_or(0)
    }
}

trait Parser: Send {
    fn wants(&self, line: &[u8]) -> bool;
    fn feed(&mut self, line: &[u8]);
    fn result(&self, stat: Stat) -> Transcript;
}

fn intern(cur: &mut Arc<str>, m: &str) {
    if &**cur != m {
        *cur = Arc::from(m);
    }
}

#[derive(Default)]
struct AgyParser {
    steps: Vec<Step>,
    title: String,
    model: Arc<str>,
}

impl Parser for AgyParser {
    fn wants(&self, l: &[u8]) -> bool {
        contains(l, b"\"PLANNER_RESPONSE\"")
            || (self.title.is_empty() && contains(l, b"\"USER_INPUT\"") && contains(l, b"\"USER_EXPLICIT\""))
    }
    fn feed(&mut self, l: &[u8]) {
        let Ok(o) = serde_json::from_slice::<Value>(l) else { return };
        let typ = s(o.get("type"));
        if typ == "USER_INPUT" && s(o.get("source")) == "USER_EXPLICIT" && self.title.is_empty() {
            if let Some(c) = o.get("content").and_then(|v| v.as_str()) {
                self.title = extract_title(c);
            }
        }
        if typ == "PLANNER_RESPONSE" {
            let (i, c, out) = (int(o.get("input_tokens")), int(o.get("cache_read_tokens")), int(o.get("output_tokens")));
            let m = s(o.get("model"));
            if !m.is_empty() {
                intern(&mut self.model, m);
            }
            if i > 0 || c > 0 || out > 0 {
                self.steps.push(Step {
                    created_at: parse_iso(o.get("created_at")),
                    model: self.model.clone(),
                    input: i,
                    cw5m: 0,
                    cw1h: 0,
                    cache_read: c,
                    output: out,
                });
            }
        }
    }
    fn result(&self, stat: Stat) -> Transcript {
        Transcript {
            stat,
            title: self.title.clone(),
            latest_model: self.model.clone(),
            steps: Arc::new(self.steps.clone()),
            context_window_override: None,
            window_source: "",
            last_context: None,
            codex_quota: vec![],
        }
    }
}

#[derive(serde::Deserialize)]
struct ClaudeLine<'a> {
    #[serde(rename = "type", borrow)]
    typ: Option<std::borrow::Cow<'a, str>>,
    #[serde(rename = "customTitle")]
    custom_title: Option<String>,
    summary: Option<String>,
    #[serde(borrow)]
    timestamp: Option<std::borrow::Cow<'a, str>>,
    #[serde(borrow)]
    message: Option<ClaudeMsg<'a>>,
}

#[derive(serde::Deserialize)]
struct ClaudeMsg<'a> {
    #[serde(borrow)]
    id: Option<std::borrow::Cow<'a, str>>,
    #[serde(borrow)]
    model: Option<std::borrow::Cow<'a, str>>,
    usage: Option<ClaudeUsage>,
    #[serde(borrow)]
    content: Option<&'a serde_json::value::RawValue>,
}

#[derive(serde::Deserialize)]
struct ClaudeUsage {
    input_tokens: Option<i64>,
    cache_read_input_tokens: Option<i64>,
    output_tokens: Option<i64>,
    cache_creation_input_tokens: Option<i64>,
    cache_creation: Option<ClaudeCacheCreation>,
}

#[derive(serde::Deserialize)]
struct ClaudeCacheCreation {
    ephemeral_5m_input_tokens: Option<i64>,
    ephemeral_1h_input_tokens: Option<i64>,
}

#[derive(Default)]
struct ClaudeParser {
    title: String,
    model: Arc<str>,
    order: Vec<String>,
    by_id: HashMap<String, Step>,
    fallback: u64,
}

impl Parser for ClaudeParser {
    fn wants(&self, l: &[u8]) -> bool {
        contains(l, b"\"usage\"")
            || contains(l, b"\"custom-title\"")
            || (self.title.is_empty() && (contains(l, b"\"summary\"") || contains(l, b"\"user\"")))
    }
    fn feed(&mut self, l: &[u8]) {
        // Typed + borrowed: skips message bodies (tool output, code) without allocating them.
        let Ok(o) = serde_json::from_slice::<ClaudeLine>(l) else { return };
        let typ = o.typ.as_deref().unwrap_or("");
        if typ == "custom-title" && o.custom_title.as_deref().map(|t| !t.is_empty()).unwrap_or(false) {
            self.title = o.custom_title.as_deref().unwrap().trim().to_string();
        } else if typ == "summary" && self.title.is_empty() && o.summary.as_deref().map(|t| !t.is_empty()).unwrap_or(false) {
            self.title = o.summary.as_deref().unwrap().trim().to_string();
        } else if typ == "user" && self.title.is_empty() {
            if let Some(raw) = o.message.as_ref().and_then(|m| m.content) {
                if raw.get().starts_with('"') {
                    if let Ok(c) = serde_json::from_str::<String>(raw.get()) {
                        if !c.is_empty() {
                            self.title = extract_title(&c);
                        }
                    }
                }
            }
        }
        let Some(msg) = o.message else { return };
        let Some(u) = msg.usage else { return };
        let model = msg.model.as_deref().unwrap_or("");
        if model == "<synthetic>" {
            return;
        }
        if !model.is_empty() {
            intern(&mut self.model, model);
        }
        let (i, cr, out) = (u.input_tokens.unwrap_or(0), u.cache_read_input_tokens.unwrap_or(0), u.output_tokens.unwrap_or(0));
        let (mut cw5, cw1) = u.cache_creation.map(|c| (c.ephemeral_5m_input_tokens.unwrap_or(0), c.ephemeral_1h_input_tokens.unwrap_or(0))).unwrap_or((0, 0));
        let cw_total = u.cache_creation_input_tokens.unwrap_or(0);
        if cw5 == 0 && cw1 == 0 && cw_total > 0 {
            cw5 = cw_total;
        }
        if i == 0 && cw5 == 0 && cw1 == 0 && cr == 0 && out == 0 {
            return;
        }
        self.fallback += 1;
        let mid = match msg.id.as_deref() {
            None | Some("") => format!("cc_{}", self.fallback),
            Some(id) => id.to_string(),
        };
        let ts = o.timestamp.as_deref().and_then(parse_iso_str);
        match self.by_id.get_mut(&mid) {
            // Streaming chunks repeat the same message.id: keep the max of every counter.
            Some(p) => {
                if ts.is_some() {
                    p.created_at = ts;
                }
                if !model.is_empty() {
                    p.model = self.model.clone();
                }
                p.input = p.input.max(i);
                p.cw5m = p.cw5m.max(cw5);
                p.cw1h = p.cw1h.max(cw1);
                p.cache_read = p.cache_read.max(cr);
                p.output = p.output.max(out);
            }
            None => {
                self.order.push(mid.clone());
                self.by_id.insert(mid, Step { created_at: ts, model: self.model.clone(), input: i, cw5m: cw5, cw1h: cw1, cache_read: cr, output: out });
            }
        }
    }
    fn result(&self, stat: Stat) -> Transcript {
        Transcript {
            stat,
            title: self.title.clone(),
            latest_model: self.model.clone(),
            steps: Arc::new(self.order.iter().filter_map(|k| self.by_id.get(k).cloned()).collect()),
            context_window_override: None,
            window_source: "",
            last_context: None,
            codex_quota: vec![],
        }
    }
}

pub fn format_reset_time(iso: &str) -> String {
    if iso.is_empty() || iso.starts_with("1970-01-01") {
        return "chưa kích hoạt".into();
    }
    match parse_iso(Some(&Value::String(iso.into()))) {
        Some(d) => countdown(Some(d), "", true),
        None => String::new(),
    }
}

fn parse_codex_rate_limits(rl: &Value) -> Vec<QuotaBucket> {
    let mut out = vec![];
    for slot in ["primary", "secondary"] {
        let Some(d) = rl.get(slot).filter(|d| d.is_object()) else { continue };
        let Some(used) = d.get("used_percent").and_then(|v| v.as_f64()) else { continue };
        let win = d.get("window_minutes").and_then(|v| v.as_f64()).map(|f| f as i64)
            .unwrap_or(if slot == "primary" { 300 } else { 10080 });
        let label = if win <= 360 {
            "5 giờ".to_string()
        } else if win >= 10_000 {
            "Tuần".to_string()
        } else {
            format!("{} giờ", (win / 60).max(1))
        };
        let (mut reset_at, mut reset_text) = (None, String::new());
        match d.get("resets_at") {
            Some(Value::Number(n)) if n.as_f64().unwrap_or(0.0) > 0.0 => {
                reset_at = Utc.timestamp_opt(n.as_f64().unwrap() as i64, 0).single();
                reset_text = countdown(reset_at, "", true);
            }
            Some(v @ Value::String(st)) => {
                reset_at = parse_iso(Some(v));
                reset_text = if reset_at.is_some() { countdown(reset_at, "", true) } else { format_reset_time(st) };
            }
            _ => {}
        }
        out.push(QuotaBucket {
            id: format!("Codex-{slot}"),
            group: "Codex".into(),
            window: label,
            remaining: (100.0 - used).clamp(0.0, 100.0),
            reset_text,
            reset_at,
        });
    }
    out
}

struct CodexParser {
    cwd_title: String,
    user_title: String,
    model: Arc<str>,
    ctx_window: Option<i64>,
    steps: Vec<Step>,
    last_ctx: Option<Step>,
    quota: Vec<QuotaBucket>,
    prev: (i64, i64, i64, i64),
}

impl Default for CodexParser {
    fn default() -> Self {
        CodexParser {
            cwd_title: String::new(),
            user_title: String::new(),
            model: Arc::from("gpt-6.2-sol"),
            ctx_window: None,
            steps: vec![],
            last_ctx: None,
            quota: vec![],
            prev: (0, 0, 0, 0),
        }
    }
}

impl CodexParser {
    fn step(&self, ts: Option<Time>, input: i64, cached: i64, out: i64) -> Step {
        Step { created_at: ts, model: self.model.clone(), input, cw5m: 0, cw1h: 0, cache_read: cached, output: out }
    }
}

impl Parser for CodexParser {
    fn wants(&self, l: &[u8]) -> bool {
        contains(l, b"\"token_count\"")
            || contains(l, b"\"turn_context\"")
            || (self.cwd_title.is_empty() && contains(l, b"\"session_meta\""))
            || (self.user_title.is_empty() && contains(l, b"\"user_message\""))
    }
    fn feed(&mut self, l: &[u8]) {
        let Ok(o) = serde_json::from_slice::<Value>(l) else { return };
        let typ = s(o.get("type"));
        let empty = Value::Null;
        let p = o.get("payload").unwrap_or(&empty);
        match typ {
            "session_meta" if self.cwd_title.is_empty() => {
                let cwd = s(p.get("cwd"));
                if !cwd.is_empty() {
                    self.cwd_title = cwd.replace('\\', "/").trim_end_matches('/').rsplit('/').next().unwrap_or(cwd).to_string();
                }
            }
            "turn_context" => {
                let m = s(p.get("model"));
                if !m.is_empty() {
                    intern(&mut self.model, m);
                }
            }
            "event_msg" => {
                let pt = s(p.get("type"));
                if pt == "user_message" && self.user_title.is_empty() {
                    let m = s(p.get("message"));
                    if !m.is_empty() {
                        self.user_title = extract_title(m);
                    }
                } else if pt == "token_count" {
                    if let Some(rl) = p.get("rate_limits").filter(|v| v.is_object()) {
                        let q = parse_codex_rate_limits(rl);
                        if !q.is_empty() {
                            self.quota = q;
                        }
                    }
                    let Some(info) = p.get("info").filter(|v| v.is_object()) else { return };
                    let cw = int(info.get("model_context_window"));
                    if cw > 0 {
                        self.ctx_window = Some(cw);
                    }
                    let ts = parse_iso(o.get("timestamp"));
                    if let Some(last) = info.get("last_token_usage").filter(|v| v.is_object()) {
                        let (raw_in, cached, out, tot) = (int(last.get("input_tokens")), int(last.get("cached_input_tokens")),
                                                          int(last.get("output_tokens")), int(last.get("total_tokens")));
                        let fresh = (raw_in - cached).max(0);
                        if fresh > 0 || cached > 0 || out > 0 {
                            self.last_ctx = Some(self.step(ts, fresh, cached, out));
                        } else if tot > 0 {
                            self.last_ctx = Some(self.step(ts, tot, 0, 0));
                        }
                    }
                    if let Some(total) = info.get("total_token_usage").filter(|v| v.is_object()) {
                        let (ci, cc, co, ca) = (int(total.get("input_tokens")), int(total.get("cached_input_tokens")),
                                                int(total.get("output_tokens")), int(total.get("total_tokens")));
                        let (pi, pc, po, pa) = self.prev;
                        if ci > 0 || cc > 0 || co > 0 {
                            let cur_fresh = (ci - cc).max(0);
                            let prev_fresh = (pi - pc).max(0);
                            let d_fresh = if ci >= pi { (cur_fresh - prev_fresh).max(0) } else { cur_fresh };
                            let d_cached = if cc >= pc { cc - pc } else { cc };
                            let d_out = if co >= po { co - po } else { co };
                            if d_fresh > 0 || d_cached > 0 || d_out > 0 {
                                let st = self.step(ts, d_fresh, d_cached, d_out);
                                self.steps.push(st);
                            }
                            self.prev = (ci, cc, co, ca);
                        } else if ca > 0 {
                            let d_all = if ca >= pa { ca - pa } else { ca };
                            if d_all > 0 {
                                let st = self.step(ts, d_all, 0, 0);
                                self.steps.push(st);
                            }
                            self.prev.3 = ca;
                        }
                    }
                }
            }
            _ => {}
        }
    }
    fn result(&self, stat: Stat) -> Transcript {
        Transcript {
            stat,
            title: if self.user_title.is_empty() { self.cwd_title.clone() } else { self.user_title.clone() },
            latest_model: self.model.clone(),
            steps: Arc::new(self.steps.clone()),
            context_window_override: self.ctx_window,
            window_source: if self.ctx_window.is_some() { "log Codex" } else { "" },
            last_context: self.last_ctx.clone(),
            codex_quota: self.quota.clone(),
        }
    }
}

struct Entry {
    parser: Box<dyn Parser>,
    offset: u64,
    stat: Stat,
    result: Arc<Transcript>,
}

#[derive(Clone, Copy)]
enum Kind {
    Agy,
    Claude,
    Codex,
}

// MARK: - Metadata

#[derive(Clone)]
struct DesktopMeta {
    mtime: u128,
    title: String,
    model: String,
    last_focused_ms: i64,
}

#[derive(Clone)]
struct CodexThread {
    id: String,
    title: String,
    rollout: String,
    cwd: String,
    updated_at: i64,
    /// "Codex Desktop", "codex_work_desktop", "codex_exec", "codex_cli_rs", …
    originator: String,
    /// Helper threads (e.g. the "Guardian review" sub-agent) the user never opened themselves.
    helper: bool,
}

impl CodexThread {
    fn from_desktop(&self) -> bool {
        self.originator.to_lowercase().contains("desktop")
    }
}

struct Cand {
    id: String,
    path: PathBuf,
    sort: i128,
    title_hint: String,
}

struct Parsed {
    source: &'static str,
    title: String,
    fallback: &'static str,
    t: Arc<Transcript>,
}

// MARK: - Reader

pub struct Reader {
    entries: HashMap<PathBuf, Entry>,
    desktop_meta_cache: HashMap<PathBuf, (u128, Option<(String, DesktopMeta)>)>,
    annotation_cache: HashMap<PathBuf, (Stat, Option<String>, i64)>,
    usage_cache: HashMap<&'static str, (String, Arc<UsageSummary>)>,
    codex_threads: (Option<(Stat, Option<Stat>)>, Vec<CodexThread>),
    pricing_keys: (Option<Stat>, Option<Stat>, bool),
    claude_windows: (Option<Stat>, HashMap<String, i64>),
    codex_route: (Option<Stat>, Option<String>),
}

impl Reader {
    pub fn new() -> Self {
        Reader {
            entries: HashMap::new(),
            desktop_meta_cache: HashMap::new(),
            annotation_cache: HashMap::new(),
            usage_cache: HashMap::new(),
            codex_threads: (None, vec![]),
            pricing_keys: (None, None, false),
            claude_windows: (None, HashMap::new()),
            codex_route: (None, None),
        }
    }

    // MARK: settings & pricing

    pub fn ensure_pricing_file(&self) -> PathBuf {
        let p = paths::get();
        if !p.pricing.exists() {
            let _ = fs::create_dir_all(&p.app_support);
            let data = serde_json::json!({ "models": &*catalog() });
            let _ = fs::write(&p.pricing, serde_json::to_string_pretty(&data).unwrap_or_default());
        }
        p.pricing.clone()
    }

    fn decode_models(v: &Value) -> Vec<ModelPricing> {
        let items = v.get("models").unwrap_or(v);
        items.as_array().map(|a| a.iter().filter_map(|x| serde_json::from_value(x.clone()).ok()).collect()).unwrap_or_default()
    }

    pub fn reload_pricing_if_needed(&mut self) {
        let p = paths::get();
        let (r, l) = (stat(&p.remote_pricing), stat(&p.pricing));
        let first = !self.pricing_keys.2;
        if first || r != self.pricing_keys.0 {
            apply_remote_overrides(read_json(&p.remote_pricing).map(|v| Self::decode_models(&v)).unwrap_or_default());
        }
        if first || l != self.pricing_keys.1 {
            apply_local_overrides(read_json(&p.pricing).map(|v| Self::decode_models(&v)).unwrap_or_default());
        }
        self.pricing_keys = (r, l, true);
    }

    pub fn load_settings(&mut self) -> MeterSettings {
        self.reload_pricing_if_needed();
        let p = paths::get();
        if let Some(s) = read_json(&p.settings).and_then(|v| serde_json::from_value(v).ok()) {
            return s;
        }
        if let Some(s) = read_json(&p.legacy_settings).and_then(|v| serde_json::from_value::<MeterSettings>(v).ok()) {
            save_settings(&s);
            return s;
        }
        MeterSettings::default()
    }

    pub fn remote_pricing_meta() -> Option<(String, Time, usize)> {
        let v = read_json(&paths::get().remote_pricing)?;
        let at = parse_iso(v.get("updatedAt"))?;
        Some((s(v.get("source")).to_string(), at, v.get("models")?.as_array()?.len()))
    }

    // MARK: incremental parsing

    fn parse(&mut self, path: &Path, kind: Kind) -> Option<Arc<Transcript>> {
        let st = stat(path).filter(|s| s.size > 0)?;
        let reuse = match self.entries.get(path) {
            Some(e) if e.stat == st => return Some(e.result.clone()),
            Some(e) => st.size >= e.offset && st.size >= e.stat.size,
            None => false,
        };
        let (mut parser, offset): (Box<dyn Parser>, u64) = if reuse {
            let e = self.entries.remove(path).unwrap();
            (e.parser, e.offset)
        } else {
            let p: Box<dyn Parser> = match kind {
                Kind::Agy => Box::<AgyParser>::default(),
                Kind::Claude => Box::<ClaudeParser>::default(),
                Kind::Codex => Box::<CodexParser>::default(),
            };
            (p, 0)
        };
        let mut data = Vec::new();
        if let Ok(mut f) = fs::File::open(path) {
            if f.seek(SeekFrom::Start(offset)).is_ok() {
                let _ = f.read_to_end(&mut data);
            }
        }
        let mut consumed = 0usize;
        let mut start = 0usize;
        while start < data.len() {
            match memchr::memchr(b'\n', &data[start..]) {
                Some(rel) => {
                    let line = trim(&data[start..start + rel]);
                    if !line.is_empty() && parser.wants(line) {
                        parser.feed(line);
                    }
                    start += rel + 1;
                    consumed = start;
                }
                None => {
                    // Trailing chunk without newline: commit it only if it is already a full JSON record.
                    let tail = trim(&data[start..]);
                    if !tail.is_empty() {
                        if serde_json::from_slice::<serde::de::IgnoredAny>(tail).is_err() {
                            break;
                        }
                        if parser.wants(tail) {
                            parser.feed(tail);
                        }
                    }
                    consumed = data.len();
                    break;
                }
            }
        }
        let result = Arc::new(parser.result(st));
        self.entries.insert(path.to_path_buf(), Entry { parser, offset: offset + consumed as u64, stat: st, result: result.clone() });
        Some(result)
    }

    /// Parses a Claude transcript and stamps it with the context window detected for it.
    fn parse_claude(&mut self, path: &Path) -> Option<Arc<Transcript>> {
        let t = self.parse(path, Kind::Claude)?;
        let (win, src) = self.claude_window(&t);
        if t.context_window_override == Some(win) && t.window_source == src {
            return Some(t);
        }
        let stamped = Arc::new(Transcript {
            stat: t.stat,
            title: t.title.clone(),
            latest_model: t.latest_model.clone(),
            steps: t.steps.clone(),
            context_window_override: Some(win),
            window_source: src,
            last_context: t.last_context.clone(),
            codex_quota: t.codex_quota.clone(),
        });
        // Keep the stamped copy so the next refresh returns it without rebuilding.
        if let Some(e) = self.entries.get_mut(path) {
            if e.stat == stamped.stat {
                e.result = stamped.clone();
            }
        }
        Some(stamped)
    }

    /// Per-model `autoCompactWindow` from ~/.claude/settings.json: the window Claude Code itself uses.
    fn claude_settings_windows(&mut self) -> &HashMap<String, i64> {
        let p = &paths::get().claude_settings;
        let st = stat(p);
        if self.claude_windows.0 != st || (st.is_none() && !self.claude_windows.1.is_empty()) {
            let mut map = HashMap::new();
            if let Some(v) = read_json(p) {
                if let Some(ms) = v.get("modelSettings").and_then(|m| m.as_object()) {
                    for (model, cfg) in ms {
                        let w = int(cfg.get("autoCompactWindow")).max(int(cfg.get("contextWindow")));
                        if w > 0 {
                            map.insert(model.to_lowercase(), w);
                        }
                    }
                }
            }
            self.claude_windows = (st, map);
        }
        &self.claude_windows.1
    }

    /// Context window of a Claude session, detected instead of chosen by hand:
    /// settings.json → "[1m]" model suffix → model default; then bumped if the session already went past it.
    fn claude_window(&mut self, t: &Transcript) -> (i64, &'static str) {
        let model = t.latest_model.to_lowercase();
        let base = model.trim_end_matches("[1m]").trim().to_string();
        let from_settings = {
            let map = self.claude_settings_windows();
            map.get(&base).copied().or_else(|| {
                // Dated ids (claude-opus-5-5-20261101) match their undated key.
                map.iter().filter(|(k, _)| base.starts_with(k.as_str())).max_by_key(|(k, _)| k.len()).map(|(_, w)| *w)
            })
        };
        let (mut win, mut src) = if let Some(w) = from_settings {
            (w, "settings.json")
        } else if model.ends_with("[1m]") || model.contains("-1m") {
            (1_000_000, "model [1m]")
        } else {
            let cat = catalog();
            (resolve(&cat, &model, "auto", &CustomRates::default(), "claude-opus-5.5").context_window, "mặc định model")
        };
        // Only the context in use now counts: a peak from before a compaction, or from before the user
        // lowered the window (e.g. `/autocompact 300000`), must not keep the old, larger window.
        let observed = t.context_tokens();
        if observed > win {
            win = [200_000, 400_000, 1_000_000, 2_000_000].into_iter().find(|w| *w >= observed).unwrap_or(observed);
            src = "theo context thực tế";
        }
        (win, src)
    }

    // MARK: metadata loaders

    fn load_annotations(&mut self) -> HashMap<String, (Option<String>, i64, u128)> {
        let mut out: HashMap<String, (Option<String>, i64, u128)> = HashMap::new();
        for root in &paths::get().annotation_roots {
            for f in list_dir(root) {
                if f.extension().and_then(|e| e.to_str()) != Some("pbtxt") {
                    continue;
                }
                let Some(st) = stat(&f) else { continue };
                let (title, view) = match self.annotation_cache.get(&f) {
                    Some((s0, t, v)) if *s0 == st => (t.clone(), *v),
                    _ => {
                        let parsed = parse_annotation(&f);
                        self.annotation_cache.insert(f.clone(), (st, parsed.0.clone(), parsed.1));
                        parsed
                    }
                };
                let id = file_stem(&f);
                match out.get(&id) {
                    Some(ex) if st.mtime <= ex.2 => {}
                    Some(ex) => {
                        let merged = (title.or(ex.0.clone()), view.max(ex.1), st.mtime);
                        out.insert(id, merged);
                    }
                    None => {
                        out.insert(id, (title, view, st.mtime));
                    }
                }
            }
        }
        out
    }

    fn load_desktop_meta(&mut self) -> HashMap<String, DesktopMeta> {
        let p = paths::get();
        let mut by_cli: HashMap<String, DesktopMeta> = HashMap::new();
        let mut files = vec![];
        walk_files(&p.claude_desktop_sessions, ".json", &mut files);
        for f in files {
            let name = f.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            if !name.starts_with("local_") {
                continue;
            }
            let Some(st) = stat(&f).filter(|s| s.size > 0) else { continue };
            let meta = match self.desktop_meta_cache.get(&f) {
                Some((m, v)) if *m == st.mtime => v.clone(),
                _ => {
                    let v = read_json(&f).and_then(|o| {
                        let cli = s(o.get("cliSessionId"));
                        if cli.is_empty() {
                            return None;
                        }
                        Some((cli.to_string(), DesktopMeta {
                            mtime: st.mtime,
                            title: s(o.get("title")).trim().to_string(),
                            model: s(o.get("model")).to_string(),
                            last_focused_ms: int(o.get("lastFocusedAt")),
                        }))
                    });
                    self.desktop_meta_cache.insert(f.clone(), (st.mtime, v.clone()));
                    v
                }
            };
            if let Some((cli, m)) = meta {
                let better = match by_cli.get(&cli) {
                    None => true,
                    Some(ex) => m.last_focused_ms > ex.last_focused_ms
                        || (m.last_focused_ms == ex.last_focused_ms && m.mtime > ex.mtime),
                };
                if better {
                    by_cli.insert(cli, m);
                }
            }
        }
        for f in list_dir(&p.claude_cli_sessions) {
            if f.extension().and_then(|e| e.to_str()) != Some("json") {
                continue;
            }
            let (Some(st), Some(o)) = (stat(&f), read_json(&f)) else { continue };
            let sid = s(o.get("sessionId"));
            if sid.is_empty() {
                continue;
            }
            let name = s(o.get("name")).trim().to_string();
            let upd = int(o.get("updatedAt"));
            match by_cli.get_mut(sid) {
                Some(ex) => {
                    if ex.title.is_empty() && !name.is_empty() {
                        ex.title = name;
                        ex.mtime = ex.mtime.max(st.mtime);
                        ex.last_focused_ms = ex.last_focused_ms.max(upd);
                    }
                }
                None => {
                    by_cli.insert(sid.to_string(), DesktopMeta { mtime: st.mtime, title: name, model: String::new(), last_focused_ms: upd });
                }
            }
        }
        by_cli
    }

    fn load_codex_threads(&mut self) -> Vec<CodexThread> {
        let p = paths::get();
        let Some(db) = stat(&p.codex_db) else { return vec![] };
        let key = (db, stat(&p.codex_wal));
        if self.codex_threads.0 == Some(key) && !self.codex_threads.1.is_empty() {
            return self.codex_threads.1.clone();
        }
        // The schema differs between Codex versions (macOS builds have `name`, Windows ones `originator`, …):
        // only select columns that exist, otherwise the whole query fails.
        let cols: Vec<String> = sqlite::query(&p.codex_db, "SELECT name FROM pragma_table_info('threads')", 1)
            .unwrap_or_default()
            .into_iter()
            .map(|r| r[0].text())
            .collect();
        let has = |c: &str| cols.iter().any(|x| x == c);
        let or_empty = |c: &str| if has(c) { format!("COALESCE({c}, '')") } else { "''".into() };
        let title = match (has("name"), has("title")) {
            (true, true) => "COALESCE(NULLIF(name, ''), NULLIF(title, ''), '')".to_string(),
            (true, false) => or_empty("name"),
            _ => or_empty("title"),
        };
        let updated = if has("updated_at_ms") { "COALESCE(updated_at_ms, updated_at * 1000, 0)" } else { "COALESCE(updated_at, 0) * 1000" };
        let archived = if has("archived") { "WHERE archived = 0" } else { "" };
        let sql = format!(
            "SELECT id, {title}, {}, {}, {updated}, {}, {} FROM threads {archived} ORDER BY 5 DESC LIMIT 120",
            or_empty("rollout_path"), or_empty("cwd"), or_empty("originator"), or_empty("thread_source"),
        );
        let rows = if cols.is_empty() { vec![] } else { sqlite::query(&p.codex_db, &sql, 7).unwrap_or_default() };
        let threads: Vec<CodexThread> = rows
            .into_iter()
            .map(|r| {
                let source = r[6].text();
                CodexThread {
                    id: r[0].text(),
                    title: r[1].text().trim().to_string(),
                    rollout: r[2].text(),
                    cwd: r[3].text(),
                    updated_at: r[4].int() / 1000,
                    originator: r[5].text(),
                    helper: !source.is_empty() && source != "user",
                }
            })
            .filter(|t| !t.id.is_empty())
            .collect();
        self.codex_threads = (Some(key), threads.clone());
        threads
    }

    fn load_codex_index() -> HashMap<String, (String, i64)> {
        let mut out: HashMap<String, (String, i64)> = HashMap::new();
        let Ok(content) = fs::read_to_string(&paths::get().codex_index) else { return out };
        for line in content.lines() {
            let Ok(o) = serde_json::from_str::<Value>(line) else { continue };
            let (id, name) = (s(o.get("id")), s(o.get("thread_name")).trim());
            if id.is_empty() || name.is_empty() {
                continue;
            }
            let ns = parse_iso(o.get("updated_at")).map(|d| d.timestamp_nanos_opt().unwrap_or(0)).unwrap_or(0);
            if out.get(id).map(|e| ns >= e.1).unwrap_or(true) {
                out.insert(id.to_string(), (name.to_string(), ns));
            }
        }
        out
    }

    fn codex_thread_id(p: &Path) -> String {
        let stem = file_stem(p);
        if stem.starts_with("rollout-") && stem.len() > 36 {
            let cand = &stem[stem.len() - 36..];
            if cand.matches('-').count() == 4 {
                return cand.to_string();
            }
        }
        stem
    }

    fn claude_project_files() -> Vec<(String, PathBuf, Stat)> {
        let mut out = vec![];
        for proj in list_dir(&paths::get().claude_projects) {
            for f in list_dir(&proj) {
                if f.extension().and_then(|e| e.to_str()) == Some("jsonl") {
                    if let Some(st) = stat(&f).filter(|s| s.size > 0) {
                        out.push((file_stem(&f), f, st));
                    }
                }
            }
        }
        out
    }

    // MARK: aggregation

    fn usage_cached(&mut self, id: &'static str, ts: &[Arc<Transcript>], settings: &MeterSettings, fallback: &str) -> Arc<UsageSummary> {
        let (mut x, mut sum) = (0u128, 0u128);
        for t in ts {
            let sig = t.stat.mtime ^ (t.stat.size as u128).wrapping_mul(1_000_003);
            x ^= sig;
            sum = sum.wrapping_add(sig);
        }
        let bucket = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() / 30).unwrap_or(0);
        let key = format!("{}|{x}|{sum}|{bucket}|{}|{}|{fallback}", ts.len(), 0, catalog_revision());
        if let Some((k, v)) = self.usage_cache.get(id) {
            if *k == key {
                return v.clone();
            }
        }
        let v = Arc::new(usage_summary(ts, settings, fallback));
        self.usage_cache.insert(id, (key, v.clone()));
        v
    }

    #[allow(clippy::too_many_arguments)]
    fn finalize(&self, conv: &str, mode: Mode, source: &str, title: &str, raw_model: &str, t: &Transcript,
                summaries: Vec<ConversationSummary>, usage: Arc<UsageSummary>, preview: Option<&str>,
                settings: &MeterSettings, fallback: &str, codex_quota: Option<Vec<QuotaBucket>>) -> Snapshot {
        let cat = catalog();
        let cr = &settings.custom_rates;
        let raw = if raw_model.is_empty() { &*t.latest_model } else { raw_model };
        let auto = resolve(&cat, raw, "auto", cr, fallback);
        let is_sim = preview.is_some();
        let active_mode = preview.unwrap_or(&settings.pricing_mode);
        let pricing = resolve(&cat, raw, active_mode, cr, fallback);
        let per_step = active_mode == "auto";

        let mut resolver = Resolver::new(&cat, cr, fallback);
        let mut totals = Cost::default();
        let mut smap: Vec<(String, String, i64, i64, f64)> = vec![];
        for st in t.steps.iter() {
            let p = resolver.get(&st.model).clone();
            let c_auto = step_cost(st, &p);
            totals.add(if per_step { c_auto } else { step_cost(st, &pricing) });
            match smap.iter_mut().find(|r| r.0 == p.id) {
                Some(r) => {
                    r.2 += 1;
                    r.3 += st.total();
                    r.4 += c_auto.total();
                }
                None => smap.push((p.id.clone(), p.label.clone(), 1, st.total(), c_auto.total())),
            }
        }
        let sum_usd: f64 = smap.iter().map(|r| r.4).sum();
        let sum_calls = t.steps.len().max(1) as f64;
        let mut session_by_model: Vec<SessionModelRow> = smap
            .into_iter()
            .map(|(id, label, calls, tokens, usd)| SessionModelRow {
                share: if sum_usd > 0.0 { usd / sum_usd * 100.0 } else { calls as f64 / sum_calls * 100.0 },
                id,
                label,
                calls,
                tokens,
                usd,
            })
            .collect();
        session_by_model.sort_by(|a, b| b.usd.partial_cmp(&a.usd).unwrap().then(b.calls.cmp(&a.calls)));

        let last = t.last_step();
        let cur = last.map(|s| s.total()).unwrap_or(0);
        let (window, window_source) = if is_sim || active_mode != "auto" {
            (pricing.context_window, "model đang chọn")
        } else {
            match t.context_window_override {
                Some(w) => (w, if t.window_source.is_empty() { "log phiên" } else { t.window_source }),
                None => (pricing.context_window, "mặc định model"),
            }
        };
        let pct = (cur as f64 / window.max(1) as f64 * 100.0).min(100.0);
        let r = step_rates(&pricing, cur);
        let one_uncached = cur as f64 / 1e6 * r.input + 1000.0 / 1e6 * r.output;
        let has_cw = last.map(|s| s.cache_write()).unwrap_or(0) > 0 || pricing.cw1() > pricing.input;
        let miss = if has_cw { r.cw1 } else { r.input };
        let one_cached = cur as f64 * 0.9 / 1e6 * r.cache_read + cur as f64 * 0.1 / 1e6 * miss + 1000.0 / 1e6 * r.output;

        let mut ids: Vec<&str> = match mode {
            Mode::ClaudeDesktop => CLAUDE_COMPARE.to_vec(),
            Mode::CodexDesktop => CODEX_COMPARE.to_vec(),
            _ => AGY_COMPARE.to_vec(),
        };
        if !ids.contains(&auto.id.as_str()) {
            ids.insert(0, &auto.id);
        }
        let comparisons = ids
            .iter()
            .filter_map(|id| by_id(&cat, id))
            .map(|m| {
                let mut c = Cost::default();
                for st in t.steps.iter() {
                    c.add(step_cost(st, &m));
                }
                ModelComparison { is_auto: m.id == auto.id, is_selected: m.id == pricing.id, total_usd: c.total(), id: m.id, label: m.label }
            })
            .collect();

        let now = Utc::now();
        let raw_quota = codex_quota.unwrap_or_else(|| t.codex_quota.clone());
        let quota = raw_quota
            .into_iter()
            .map(|b| {
                let stale = |b: &QuotaBucket| QuotaBucket { remaining: 100.0, reset_text: "chưa kích hoạt".into(), reset_at: None, ..b.clone() };
                match b.reset_at {
                    Some(rd) if b.window == "5 giờ" && rd <= now => match usage.window5h_reset_at {
                        Some(w5) if w5 > now => QuotaBucket {
                            remaining: if usage.last5h.calls == 0 { 100.0 } else { b.remaining },
                            reset_text: countdown(Some(w5), "", true),
                            reset_at: Some(w5),
                            ..b
                        },
                        _ => stale(&b),
                    },
                    Some(rd) if rd <= now && (now - rd).num_seconds() > 3600 => stale(&b),
                    _ => b,
                }
            })
            .collect();

        Snapshot {
            conversation_id: conv.into(),
            mode,
            source: source.into(),
            title: title.into(),
            pricing,
            is_simulating: is_sim,
            usd_to_vnd: settings.usd_to_vnd,
            context_tokens: cur,
            context_window: window,
            window_source: window_source.to_string(),
            context_percent: pct,
            last_input: last.map(|s| s.input).unwrap_or(0),
            last_cache_write: last.map(|s| s.cache_write()).unwrap_or(0),
            last_cache_read: last.map(|s| s.cache_read).unwrap_or(0),
            last_output: last.map(|s| s.output).unwrap_or(0),
            total_input: t.steps.iter().map(|s| s.input).sum(),
            total_cache_write: t.steps.iter().map(|s| s.cache_write()).sum(),
            total_cache_read: t.steps.iter().map(|s| s.cache_read).sum(),
            total_output: t.steps.iter().map(|s| s.output).sum(),
            calls: t.steps.len(),
            input_usd: totals.input,
            cache_write_usd: totals.cw,
            cache_usd: totals.cr,
            output_usd: totals.out,
            total_usd: totals.total(),
            cache_savings_usd: totals.saved,
            one_turn_cached_usd: one_cached,
            one_turn_uncached_usd: one_uncached,
            comparisons,
            session_by_model,
            codex_quota: quota,
            recent: summaries,
            usage,
        }
    }

    // MARK: snapshot builders

    pub fn build(&mut self, mode: Mode, pinned: Option<&str>, preview: Option<&str>, settings: &MeterSettings, hint: &str) -> Option<Snapshot> {
        match mode {
            Mode::Antigravity => self.build_antigravity(pinned, preview, settings),
            Mode::ClaudeDesktop => self.build_claude(pinned, preview, settings, hint),
            Mode::CodexDesktop => self.build_codex(pinned, preview, settings, hint),
            Mode::Terminal => self.build_terminal(pinned, preview, settings, hint),
        }
    }

    fn build_antigravity(&mut self, pinned: Option<&str>, preview: Option<&str>, settings: &MeterSettings) -> Option<Snapshot> {
        let ann = self.load_annotations();
        let mut cands: Vec<Cand> = vec![];
        for root in &paths::get().brain_roots {
            for dir in list_dir(root) {
                let tp = dir.join(".system_generated").join("logs").join("transcript.jsonl");
                if let Some(st) = stat(&tp).filter(|s| s.size > 0) {
                    let id = dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                    let sort = ann.get(&id).map(|a| a.2).unwrap_or(0).max(st.mtime) as i128;
                    cands.push(Cand { id, path: tp, sort, title_hint: String::new() });
                }
            }
        }
        cands.sort_by(|a, b| b.sort.cmp(&a.sort));
        let latest_viewed = ann
            .iter()
            .filter(|(k, _)| cands.iter().any(|c| &c.id == *k))
            .max_by_key(|(_, v)| (v.1, v.2))
            .map(|(k, _)| k.clone());
        let mut summaries = vec![];
        let mut parsed: HashMap<String, (String, Arc<Transcript>)> = HashMap::new();
        for c in cands.iter().take(12) {
            let Some(t) = self.parse(&c.path, Kind::Agy) else { continue };
            let official = ann.get(&c.id).and_then(|a| a.0.clone()).unwrap_or_default();
            let title = if !official.is_empty() { official } else if !t.title.is_empty() { t.title.clone() } else { format!("Phiên {}", prefix(&c.id, 8)) };
            summaries.push(summary(&c.id, "Antigravity", &title, &c.path, &t));
            parsed.insert(c.id.clone(), (title, t));
        }
        let mut all = vec![];
        for c in &cands {
            if let Some(t) = parsed.get(&c.id).map(|p| p.1.clone()).or_else(|| self.parse(&c.path, Kind::Agy)) {
                all.push(t);
            }
        }
        let usage = self.usage_cached("agy", &all, settings, "gemini-3.1-pro");
        let target = pinned.filter(|p| parsed.contains_key(*p)).map(String::from)
            .or_else(|| latest_viewed.filter(|v| parsed.contains_key(v)))
            .or_else(|| summaries.first().map(|s| s.id.clone()))?;
        let (title, t) = parsed.get(&target)?.clone();
        Some(self.finalize(&target, Mode::Antigravity, "Antigravity", &title, &t.latest_model.clone(), &t, summaries, usage, preview, settings, "gemini-3.1-pro", None))
    }

    fn build_claude(&mut self, pinned: Option<&str>, preview: Option<&str>, settings: &MeterSettings, hint: &str) -> Option<Snapshot> {
        let meta = self.load_desktop_meta();
        let mut files: Vec<(String, PathBuf, Stat, i64)> = Self::claude_project_files()
            .into_iter()
            .map(|(sid, p, st)| {
                let focus = meta.get(&sid).map(|m| m.last_focused_ms).unwrap_or((st.mtime / 1_000_000) as i64);
                (sid, p, st, focus)
            })
            .collect();
        files.sort_by(|a, b| b.3.cmp(&a.3).then(b.2.mtime.cmp(&a.2.mtime)));

        let mut summaries = vec![];
        let mut parsed: HashMap<String, (String, Arc<Transcript>)> = HashMap::new();
        for (sid, p, _, _) in files.iter().take(15) {
            let Some(t) = self.parse_claude(p).filter(|t| !t.steps.is_empty()) else { continue };
            let mt = meta.get(sid).map(|m| m.title.clone()).unwrap_or_default();
            let title = if !mt.is_empty() { mt } else if !t.title.is_empty() { t.title.clone() } else { format!("Phiên {}", prefix(sid, 8)) };
            summaries.push(summary(sid, "Claude", &title, p, &t));
            parsed.insert(sid.clone(), (title, t));
        }
        let mut usage_ts = vec![];
        for (sid, p, _, _) in files.iter().take(40) {
            if let Some(t) = parsed.get(sid).map(|x| x.1.clone()).or_else(|| self.parse_claude(p)) {
                usage_ts.push(t);
            }
        }
        let usage = self.usage_cached("claude", &usage_ts, settings, "claude-opus-5.5");

        let mut target = pinned.filter(|p| parsed.contains_key(*p)).map(String::from);
        let want = normalize_title(hint);
        if target.is_none() && !want.is_empty() {
            // The window title names the session on screen right now; lastFocusedAt is written a moment later.
            target = summaries.iter().find(|c| normalize_title(&c.title) == want).map(|c| c.id.clone());
            if target.is_none() {
                for (sid, p, _, _) in files.iter().skip(15) {
                    if meta.get(sid).map(|m| normalize_title(&m.title) == want).unwrap_or(false) {
                        if let Some(t) = self.parse_claude(p).filter(|t| !t.steps.is_empty()) {
                            parsed.insert(sid.clone(), (meta[sid].title.clone(), t));
                            target = Some(sid.clone());
                        }
                        break;
                    }
                }
            }
        }
        let target = target.or_else(|| summaries.first().map(|s| s.id.clone()))?;
        let (title, t) = parsed.get(&target)?.clone();
        let raw = if !t.latest_model.is_empty() {
            t.latest_model.to_string()
        } else {
            meta.get(&target).map(|m| m.model.clone()).filter(|m| !m.is_empty()).unwrap_or_else(|| "claude-opus-5-5".into())
        };
        Some(self.finalize(&target, Mode::ClaudeDesktop, "Claude", &title, &raw, &t, summaries, usage, preview, settings, "claude-opus-5.5", None))
    }

    fn build_codex(&mut self, pinned: Option<&str>, preview: Option<&str>, settings: &MeterSettings, hint: &str) -> Option<Snapshot> {
        let index = Self::load_codex_index();
        let threads = self.load_codex_threads();
        let mut files: Vec<Cand> = vec![];
        for t in &threads {
            if t.rollout.is_empty() {
                continue;
            }
            let rp = PathBuf::from(t.rollout.trim_start_matches(r"\\?\"));
            if let Some(st) = stat(&rp).filter(|s| s.size > 0) {
                files.push(Cand { id: t.id.clone(), path: rp, sort: (t.updated_at as i128 * 1_000_000_000).max(st.mtime as i128), title_hint: t.title.clone() });
            }
        }
        if files.is_empty() {
            let mut all = vec![];
            walk_files(&paths::get().codex_sessions, ".jsonl", &mut all);
            let mut seen = std::collections::HashSet::new();
            for p in all {
                if let Some(st) = stat(&p).filter(|s| s.size > 0) {
                    let id = Self::codex_thread_id(&p);
                    if seen.insert(id.clone()) {
                        files.push(Cand { id, path: p, sort: st.mtime as i128, title_hint: String::new() });
                    }
                }
            }
            files.sort_by(|a, b| b.sort.cmp(&a.sort));
        }
        let mut summaries = vec![];
        let mut parsed: HashMap<String, (String, Arc<Transcript>)> = HashMap::new();
        let mut usage_ts = vec![];
        let mut fallback_quota: Vec<QuotaBucket> = vec![];
        files.sort_by(|a, b| b.sort.cmp(&a.sort));
        let meta: HashMap<&str, &CodexThread> = threads.iter().map(|t| (t.id.as_str(), t)).collect();
        // The thread the Codex window shows right now (it is always parsed, even when it is old).
        let route = self.codex_route();
        let is_route = |id: &str| route.as_deref() == Some(id);
        for c in files.iter().enumerate().filter(|(i, c)| *i < 40 || is_route(&c.id)).map(|(_, c)| c) {
            let Some(t) = self.parse(&c.path, Kind::Codex) else { continue };
            if !t.codex_quota.is_empty() && fallback_quota.is_empty() {
                fallback_quota = t.codex_quota.clone();
            }
            if t.steps.is_empty() {
                continue;
            }
            usage_ts.push(t.clone());
            // Helper threads (Guardian review sub-agents) count towards spend but are not sessions to pick.
            if meta.get(c.id.as_str()).map(|m| m.helper).unwrap_or(false) {
                continue;
            }
            if summaries.len() < 15 || is_route(&c.id) {
                let title = [c.title_hint.clone(), index.get(&c.id).map(|x| x.0.clone()).unwrap_or_default(), t.title.clone()]
                    .into_iter()
                    .find(|x| !x.is_empty())
                    .unwrap_or_else(|| format!("Codex {}", prefix(&c.id, 8)));
                summaries.push(summary(&c.id, "Codex", &title, &c.path, &t));
                parsed.insert(c.id.clone(), (title, t));
            }
        }
        let usage = self.usage_cached("codex", &usage_ts, settings, "gpt-6.2-sol");
        let want = normalize_title(hint);
        // The Codex window title is just "ChatGPT": the thread on screen is the route the app saves
        // (`desktop-last-route-v1`), then the app's per-thread lock files (newest = last written),
        // then the newest thread the desktop app created.
        let open_thread = Self::codex_open_threads().into_iter().find(|id| parsed.contains_key(id));
        let target = pinned.filter(|p| parsed.contains_key(*p)).map(String::from)
            .or_else(|| (!want.is_empty()).then(|| summaries.iter().find(|c| normalize_title(&c.title) == want).map(|c| c.id.clone())).flatten())
            .or_else(|| route.clone().filter(|r| parsed.contains_key(r)))
            .or(open_thread)
            .or_else(|| summaries.iter().find(|c| meta.get(c.id.as_str()).map(|m| m.from_desktop()).unwrap_or(false)).map(|c| c.id.clone()))
            .or_else(|| summaries.first().map(|s| s.id.clone()))?;
        let (title, t) = parsed.get(&target)?.clone();
        let quota = if t.codex_quota.is_empty() { fallback_quota } else { t.codex_quota.clone() };
        Some(self.finalize(&target, Mode::CodexDesktop, "Codex", &title, &t.latest_model.clone(), &t, summaries, usage, preview, settings, "gpt-6.2-sol", Some(quota)))
    }

    /// Thread id of the route the Codex desktop app has on screen (`/local/<thread id>`), read from
    /// `.codex-global-state.sqlite`, which the app rewrites as soon as another thread is opened.
    fn codex_route(&mut self) -> Option<String> {
        let path = &paths::get().codex_global_state;
        let st = stat(path)?;
        if self.codex_route.0 == Some(st) {
            return self.codex_route.1.clone();
        }
        let rows = sqlite::query(
            path,
            "SELECT key, value FROM settings WHERE key IN ('desktop-last-route-v1', 'client-thread-bindings-v1')",
            2,
        )
        .unwrap_or_default();
        let get = |k: &str| rows.iter().find(|r| r[0].text() == k).and_then(|r| serde_json::from_str::<serde_json::Value>(&r[1].text()).ok());
        let id = get("desktop-last-route-v1").and_then(|v| v.get("route").and_then(|r| r.as_str()).and_then(route_thread_id)).map(|id| {
            // A thread opened before its first turn is addressed by its client id until the server id exists.
            get("client-thread-bindings-v1").and_then(|b| b.get(&id).and_then(|x| x.as_str()).map(String::from)).unwrap_or(id)
        });
        self.codex_route = (Some(st), id.clone());
        id
    }

    /// Thread ids the Codex app currently holds open (`thread-writer-locks/<id>.lock`), newest first.
    fn codex_open_threads() -> Vec<String> {
        let mut locks: Vec<(u128, String)> = list_dir(&paths::get().codex_home.join("thread-writer-locks"))
            .into_iter()
            .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("lock"))
            .filter_map(|p| {
                let id = file_stem(&p);
                (!id.starts_with('.')).then(|| (stat(&p).map(|s| s.mtime).unwrap_or(0), id))
            })
            .collect();
        locks.sort_by(|a, b| b.0.cmp(&a.0));
        locks.into_iter().map(|l| l.1).collect()
    }

    fn build_terminal(&mut self, pinned: Option<&str>, preview: Option<&str>, settings: &MeterSettings, hint: &str) -> Option<Snapshot> {
        let p = paths::get();
        let mut agy: Vec<(String, Kind, PathBuf, u128)> = vec![];
        for dir in list_dir(&p.agy_cli_brain) {
            let tp = dir.join(".system_generated").join("logs").join("transcript.jsonl");
            if let Some(st) = stat(&tp).filter(|s| s.size > 0) {
                agy.push((format!("agy:{}", dir.file_name().unwrap_or_default().to_string_lossy()), Kind::Agy, tp, st.mtime));
            }
        }
        let mut claude: Vec<_> = Self::claude_project_files().into_iter().map(|(sid, pth, st)| (format!("cc:{sid}"), Kind::Claude, pth, st.mtime)).collect();
        let mut codex_files = vec![];
        walk_files(&p.codex_sessions, ".jsonl", &mut codex_files);
        let mut codex: Vec<_> = codex_files
            .into_iter()
            .filter_map(|pth| stat(&pth).filter(|s| s.size > 0).map(|st| (format!("codex:{}", Self::codex_thread_id(&pth)), Kind::Codex, pth, st.mtime)))
            .collect();
        for l in [&mut agy, &mut claude, &mut codex] {
            l.sort_by(|a, b| b.3.cmp(&a.3));
            l.truncate(12);
        }
        let mut combined: Vec<_> = agy.into_iter().chain(claude).chain(codex).collect();
        combined.sort_by(|a, b| b.3.cmp(&a.3));

        let meta = self.load_desktop_meta();
        let index = Self::load_codex_index();
        let threads = self.load_codex_threads();
        let mut summaries = vec![];
        let mut parsed: HashMap<String, Parsed> = HashMap::new();
        let mut usage_ts = vec![];
        let mut codex_fallback: Vec<QuotaBucket> = vec![];
        for (id, kind, path, _) in &combined {
            let (t, fb, source, tag) = match kind {
                Kind::Agy => (self.parse(path, Kind::Agy), "gemini-3.1-pro", "AGY CLI", "[AGY CLI]"),
                Kind::Claude => (self.parse_claude(path), "claude-opus-5.5", "Claude Code", "[Claude]"),
                Kind::Codex => (self.parse(path, Kind::Codex), "gpt-6.2-sol", "Codex", "[Codex]"),
            };
            if let (Kind::Codex, Some(t)) = (kind, &t) {
                if !t.codex_quota.is_empty() && codex_fallback.is_empty() {
                    codex_fallback = t.codex_quota.clone();
                }
            }
            let Some(t) = t.filter(|t| !t.steps.is_empty()) else { continue };
            usage_ts.push(t.clone());
            let raw_id = id.split_once(':').map(|x| x.1).unwrap_or(id);
            let base = match kind {
                Kind::Claude if meta.get(raw_id).map(|m| !m.title.is_empty()).unwrap_or(false) => meta[raw_id].title.clone(),
                Kind::Codex if threads.iter().any(|x| x.id == raw_id && !x.title.is_empty()) => threads.iter().find(|x| x.id == raw_id).unwrap().title.clone(),
                Kind::Codex if index.contains_key(raw_id) => index[raw_id].0.clone(),
                _ if !t.title.is_empty() => t.title.clone(),
                _ => format!("Phiên {}", prefix(raw_id, 8)),
            };
            summaries.push(summary(id, source, &format!("{tag} {base}"), path, &t));
            parsed.insert(id.clone(), Parsed { source, title: base, fallback: fb, t });
        }
        let usage = self.usage_cached("terminal", &usage_ts, settings, "gemini-3.1-pro");
        let want = normalize_title(hint);
        let target = pinned.filter(|x| parsed.contains_key(*x)).map(String::from)
            // Claude Code / Codex CLI set the terminal title to the session name.
            .or_else(|| (!want.is_empty()).then(|| parsed.iter().find(|(_, v)| normalize_title(&v.title) == want).map(|(k, _)| k.clone())).flatten())
            .or_else(|| self.resolve_active_terminal(&parsed, &summaries, &threads))
            .or_else(|| summaries.first().map(|s| s.id.clone()))?;
        let e = parsed.get(&target)?;
        let quota = if e.source == "Codex" { Some(if e.t.codex_quota.is_empty() { codex_fallback } else { e.t.codex_quota.clone() }) } else { Some(vec![]) };
        let (source, title, fb, t) = (e.source, e.title.clone(), e.fallback, e.t.clone());
        Some(self.finalize(&target, Mode::Terminal, source, &title, &t.latest_model.clone(), &t, summaries, usage, preview, settings, fb, quota))
    }

    fn resolve_active_terminal(&self, parsed: &HashMap<String, Parsed>, summaries: &[ConversationSummary], threads: &[CodexThread]) -> Option<String> {
        let term = read_json(&paths::get().active_terminal)?;
        let pid = int(term.get("pid")) as u32;
        let desc = if pid > 0 { crate::win::descendants(pid) } else { vec![] };
        if !desc.is_empty() {
            let pid_map = claude_pid_map();
            for (p, _) in desc.iter().rev() {
                if let Some(sid) = pid_map.get(p) {
                    let k = format!("cc:{sid}");
                    if parsed.contains_key(&k) {
                        return Some(k);
                    }
                }
            }
        }
        let names: Vec<String> = desc.iter().map(|(_, n)| n.to_lowercase()).collect();
        let tname = s(term.get("name")).to_lowercase();
        let prefix = if names.iter().any(|n| n.contains("claude")) || tname.contains("claude") {
            Some("cc:")
        } else if names.iter().any(|n| n.contains("codex")) || tname.contains("codex") {
            Some("codex:")
        } else if names.iter().any(|n| n.contains("antigravity") || n.contains("agy")) || tname.contains("agy") || tname.contains("antigravity") {
            Some("agy:")
        } else {
            None
        };
        let dir = [s(term.get("cwd")), s(term.get("workspace"))].into_iter().find(|x| !x.is_empty()).unwrap_or("");
        let filtered: Vec<&ConversationSummary> = summaries.iter().filter(|x| prefix.map(|p| x.id.starts_with(p)).unwrap_or(false)).collect();
        let pool: Vec<&ConversationSummary> = if filtered.is_empty() { summaries.iter().collect() } else { filtered };
        if !dir.is_empty() {
            let slug = claude_project_slug(dir).to_lowercase();
            if let Some(h) = pool.iter().find(|x| x.id.starts_with("cc:") && x.path.to_lowercase().contains(&slug)) {
                return Some(h.id.clone());
            }
            let want = norm_path(dir);
            let ids: Vec<String> = threads.iter().filter(|t| norm_path(&t.cwd) == want).map(|t| format!("codex:{}", t.id)).collect();
            if let Some(h) = pool.iter().find(|x| ids.contains(&x.id)) {
                return Some(h.id.clone());
            }
        }
        if prefix.is_some() {
            return pool.first().map(|x| x.id.clone());
        }
        None
    }

    // MARK: watch roots

    pub fn watch_roots() -> Vec<(PathBuf, bool)> {
        let p = paths::get();
        let _ = fs::create_dir_all(&p.app_support);
        let mut v = vec![(p.app_support.clone(), false)];
        v.extend(p.annotation_roots.iter().map(|r| (r.clone(), false)));
        v.extend(p.brain_roots.iter().map(|r| (r.clone(), true)));
        v.extend([
            // ~/.claude/settings.json holds the per-model window (`/autocompact`, `/model`).
            (p.claude_settings.parent().map(Path::to_path_buf).unwrap_or_default(), false),
            (p.claude_projects.clone(), true),
            (p.claude_cli_sessions.clone(), false),
            (p.claude_desktop_sessions.clone(), true),
            (p.codex_sessions.clone(), true),
            (p.codex_home.clone(), false),
            (p.codex_home.join("thread-writer-locks"), false),
        ]);
        v.into_iter().filter(|(d, _)| d.is_dir()).collect()
    }
}

fn trim(b: &[u8]) -> &[u8] {
    let start = b.iter().position(|c| !c.is_ascii_whitespace()).unwrap_or(b.len());
    let end = b.iter().rposition(|c| !c.is_ascii_whitespace()).map(|i| i + 1).unwrap_or(start);
    &b[start..end.max(start)]
}

fn prefix(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

fn summary(id: &str, source: &str, title: &str, path: &Path, t: &Transcript) -> ConversationSummary {
    ConversationSummary {
        id: id.into(),
        source: source.into(),
        title: title.into(),
        path: path.to_string_lossy().into_owned(),
        context_tokens: t.context_tokens(),
        calls: t.steps.len(),
    }
}

fn parse_annotation(p: &Path) -> (Option<String>, i64) {
    let Ok(text) = fs::read_to_string(p) else { return (None, 0) };
    let mut title = None;
    if let Some(i) = text.find("title:\"") {
        let mut out = String::new();
        let mut esc = false;
        for ch in text[i + 7..].chars() {
            if esc {
                out.push(ch);
                esc = false;
            } else if ch == '\\' {
                esc = true;
            } else if ch == '"' {
                break;
            } else {
                out.push(ch);
            }
        }
        let t = out.trim().to_string();
        if !t.is_empty() {
            title = Some(t);
        }
    }
    let num_after = |key: &str| -> i64 {
        text.find(key)
            .map(|i| text[i + key.len()..].chars().take_while(|c| c.is_ascii_digit()).collect::<String>())
            .and_then(|d| d.parse().ok())
            .unwrap_or(0)
    };
    (title, num_after("seconds:") * 1_000_000_000 + num_after("nanos:"))
}

/// End of the 5-hour block that is open now. Blocks are fixed, not sliding: one starts (at its exact time) at the first message after the previous block ended and lasts 5 hours.
fn block_end(stamps: &mut [Time], now: Time) -> Option<Time> {
    stamps.sort();
    let mut end: Option<Time> = None;
    for &t in stamps.iter() {
        if end.map(|e| t >= e).unwrap_or(true) {
            end = Some(t + chrono::Duration::hours(5));
        }
    }
    end.filter(|e| *e > now)
}

fn usage_summary(ts: &[Arc<Transcript>], settings: &MeterSettings, fallback: &str) -> UsageSummary {
    let now = Utc::now();
    let cut5h = now - chrono::Duration::hours(5);
    let today = Local::now().date_naive().and_hms_opt(0, 0, 0).and_then(|d| Local.from_local_datetime(&d).single()).map(|d| d.with_timezone(&Utc)).unwrap_or(now);
    let cut7d = now - chrono::Duration::days(7);
    let cut30d = now - chrono::Duration::days(30);
    let cat = catalog();
    let mut r = Resolver::new(&cat, &settings.custom_rates, fallback);
    let mut u = UsageSummary { session_count: ts.len(), ..Default::default() };
    let mut stamps: Vec<Time> = vec![];
    let mut models: Vec<ModelUsageRow> = vec![];
    for t in ts {
        for st in t.steps.iter() {
            let p = r.get(&st.model);
            let usd = step_cost(st, p).total();
            let tok = st.total();
            u.all_time.add(tok, usd);
            let Some(dt) = st.created_at else { continue };
            if dt >= cut30d {
                u.last30d.add(tok, usd);
            }
            if dt >= cut7d {
                u.last7d.add(tok, usd);
                match models.iter_mut().find(|m| m.id == p.id) {
                    Some(m) => {
                        m.tokens += tok;
                        m.usd += usd;
                    }
                    None => models.push(ModelUsageRow { id: p.id.clone(), label: p.label.clone(), tokens: tok, usd }),
                }
            }
            if dt >= today {
                u.today.add(tok, usd);
            }
            if dt >= cut5h {
                u.last5h.add(tok, usd);
            }
            if dt >= now - chrono::Duration::hours(48) {
                stamps.push(dt);
            }
        }
    }
    models.sort_by(|a, b| b.usd.partial_cmp(&a.usd).unwrap());
    u.by_model7d = models;
    u.window5h_reset_at = block_end(&mut stamps, now);
    u
}

fn claude_pid_map() -> HashMap<u32, String> {
    let mut m = HashMap::new();
    for f in list_dir(&paths::get().claude_cli_sessions) {
        if f.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        if let Some(o) = read_json(&f) {
            let (pid, sid) = (int(o.get("pid")), s(o.get("sessionId")));
            if pid > 0 && !sid.is_empty() {
                m.insert(pid as u32, sid.to_string());
            }
        }
    }
    m
}

pub fn save_settings(s: &MeterSettings) {
    let p = paths::get();
    let _ = fs::create_dir_all(&p.app_support);
    let tmp = p.settings.with_extension("json.tmp");
    if fs::write(&tmp, serde_json::to_string_pretty(s).unwrap_or_default()).is_ok() {
        let _ = fs::rename(&tmp, &p.settings);
    }
}

// MARK: - external commands (agy, curl)

fn run_with_timeout(mut cmd: Command, timeout: Duration) -> Option<Vec<u8>> {
    let mut child = cmd.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).creation_flags(CREATE_NO_WINDOW).spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = out.read_to_end(&mut buf);
        buf
    });
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(30)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
    reader.join().ok()
}

fn find_in_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        for ext in ["exe", "cmd", "bat"] {
            let c = dir.join(format!("{name}.{ext}"));
            if c.is_file() {
                return Some(c);
            }
        }
    }
    None
}

pub fn fetch_account_quota() -> QuotaStatus {
    let Some(agy) = find_in_path("agy").or_else(|| paths::get().agy_candidates.iter().find(|p| p.is_file()).cloned()) else {
        return QuotaStatus::CliNotInstalled;
    };
    let mut cmd = if agy.extension().map(|e| e != "exe").unwrap_or(false) {
        let mut c = Command::new("cmd");
        c.arg("/C").arg(&agy);
        c
    } else {
        Command::new(&agy)
    };
    cmd.args(["usage", "--json"]);
    let Some(out) = run_with_timeout(cmd, Duration::from_secs(8)) else {
        return QuotaStatus::Error("agy usage timeout".into());
    };
    let Ok(o) = serde_json::from_slice::<Value>(&out) else {
        return QuotaStatus::Error("Cần đăng nhập agy (chạy `agy` trong Terminal)".into());
    };
    let data = o.get("command").and_then(|c| c.get("data")).filter(|d| d.is_object())
        .or_else(|| o.get("data").filter(|d| d.is_object()))
        .unwrap_or(&o);
    let mut buckets = vec![];
    for g in data.get("groups").and_then(|g| g.as_array()).into_iter().flatten() {
        let raw = s(g.get("name"));
        let raw = if raw.is_empty() { "Models" } else { raw };
        let lg = raw.to_lowercase();
        let short = if lg.contains("gemini") { "Gemini".to_string() } else if lg.contains("claude") { "Claude / GPT".to_string() } else { raw.to_string() };
        let mut items = vec![];
        for (i, b) in g.get("buckets").and_then(|b| b.as_array()).into_iter().flatten().enumerate() {
            let bid = match s(b.get("id")) {
                "" => format!("b{i}"),
                x => x.to_string(),
            };
            let win_raw = match s(b.get("window")) {
                "" => bid.clone(),
                x => x.to_string(),
            };
            let up = win_raw.to_uppercase();
            let window = if up.contains("5H") { "5 giờ".into() } else if up.contains("WEEK") { "Tuần".into() } else if up.contains("DAY") { "Ngày".into() } else { win_raw };
            let frac = b.get("remaining_fraction").or_else(|| b.get("remainingFraction")).and_then(|v| v.as_f64()).unwrap_or(0.0);
            let iso = [s(b.get("reset_time")), s(b.get("resetTime"))].into_iter().find(|x| !x.is_empty()).unwrap_or("");
            let reset_at = if iso.is_empty() || iso.starts_with("1970-01-01") { None } else { parse_iso(Some(&Value::String(iso.into()))) };
            items.push(QuotaBucket { id: format!("{short}-{bid}"), group: short.clone(), window, remaining: (frac * 100.0).clamp(0.0, 100.0), reset_text: format_reset_time(iso), reset_at });
        }
        items.sort_by_key(|q| match q.window.as_str() {
            "5 giờ" => 0,
            "Tuần" => 1,
            _ => 2,
        });
        buckets.extend(items);
    }
    if buckets.is_empty() {
        QuotaStatus::Error("Chưa có dữ liệu quota từ agy".into())
    } else {
        QuotaStatus::Loaded(buckets)
    }
}

/// HTTP GET through the curl.exe that ships with Windows 10+ (keeps TLS out of the binary).
fn http_get_json(url: &str, timeout_s: u64) -> Option<Value> {
    let mut cmd = Command::new("curl.exe");
    cmd.args(["-sSfL", "--compressed", "--max-time", &timeout_s.to_string(), "-H", "User-Agent: AIContextMeter/2.0 (+windows)", url]);
    let out = run_with_timeout(cmd, Duration::from_secs(timeout_s + 3))?;
    serde_json::from_slice(&out).ok()
}

pub fn fetch_usd_to_vnd() -> Option<f64> {
    for url in ["https://open.er-api.com/v6/latest/USD", "https://api.exchangerate-api.com/v4/latest/USD"] {
        if let Some(rate) = http_get_json(url, 6).and_then(|v| v.get("rates")?.get("VND")?.as_f64()) {
            if (15_000.0..=40_000.0).contains(&rate) {
                return Some(rate.round());
            }
        }
    }
    None
}

struct Sample {
    input: f64,
    cw: Option<f64>,
    cr: Option<f64>,
    output: f64,
    ctx: Option<i64>,
    long: (Option<f64>, Option<f64>, Option<f64>),
    /// Prompt size above which `long` rates apply (OpenRouter `overrides[].min_prompt_tokens`).
    long_threshold: Option<i64>,
}

fn per_million(v: Option<&Value>) -> Option<f64> {
    let p = match v? {
        Value::Number(n) => n.as_f64()?,
        Value::String(s) => s.trim().parse().ok()?,
        _ => return None,
    };
    (p.is_finite() && p >= 0.0).then(|| (p * 1e6 * 1e4).round() / 1e4)
}

fn r4(v: f64) -> f64 {
    (v * 1e4).round() / 1e4
}

const ALIASES: &[(&str, &[&str])] = &[
    ("gemini-4-neon", &["google/gemini-4-neon", "gemini-4-neon"]),
    ("gemini-4-carbon", &["google/gemini-4-carbon", "gemini-4-carbon"]),
    ("gemini-4-hydrogen", &["google/gemini-4-hydrogen", "gemini-4-hydrogen"]),
    ("gemini-3.1-pro", &["google/gemini-3.1-pro-preview", "google/gemini-3.1-pro", "google/gemini-2.5-pro", "gemini-3.1-pro-preview", "gemini-3.1-pro", "gemini-2.5-pro"]),
    ("gemini-3.8-flash", &["google/gemini-3.8-flash", "google/gemini-3-flash-preview", "google/gemini-2.5-flash", "gemini-3.8-flash", "gemini-3-flash-preview", "gemini-2.5-flash"]),
    ("gemini-3.5-flash-lite", &["google/gemini-2.5-flash-lite", "gemini-2.5-flash-lite"]),
    ("claude-opus-5.5", &["anthropic/claude-opus-5.5", "claude-opus-5-5", "claude-opus-5.5"]),
    ("claude-sonnet-5.5", &["anthropic/claude-sonnet-5.5", "claude-sonnet-5-5", "claude-sonnet-5.5"]),
    ("claude-haiku-5.5", &["anthropic/claude-haiku-5.5", "claude-haiku-5-5", "claude-haiku-5.5"]),
    ("claude-opus-4.6", &["anthropic/claude-opus-4.6", "anthropic/claude-opus-4.5", "claude-opus-4-6", "claude-opus-4-5"]),
    ("claude-sonnet-4.6", &["anthropic/claude-sonnet-4.6", "anthropic/claude-sonnet-4.5", "claude-sonnet-4-6", "claude-sonnet-4-5"]),
    ("claude-haiku-4.5", &["anthropic/claude-haiku-4.5", "claude-haiku-4-5"]),
    ("gpt-6.3-astra", &["openai/gpt-6.3-astra", "gpt-6.3-astra"]),
    ("gpt-6.2-astra", &["openai/gpt-6.2-astra", "gpt-6.2-astra"]),
    ("gpt-6.2-sol", &["openai/gpt-6.2-sol", "gpt-6.2-sol"]),
    ("gpt-5-codex", &["openai/gpt-5-codex", "openai/gpt-5.3-codex", "openai/gpt-5", "gpt-5-codex", "gpt-5.3-codex", "gpt-5"]),
    ("gpt-mini", &["openai/gpt-5-mini", "openai/o4-mini", "gpt-5-mini", "o4-mini"]),
    ("gpt-codex", &["openai/o3", "o3"]),
];

fn build_overrides(samples: &HashMap<String, Sample>) -> Vec<ModelPricing> {
    let mut out = vec![];
    for base in built_in() {
        let Some((_, aliases)) = ALIASES.iter().find(|(id, _)| *id == base.id) else { continue };
        let Some(hit) = aliases.iter().find_map(|a| samples.get(*a)) else { continue };
        if !(hit.input > 0.0 && hit.input <= 200.0 && hit.output > 0.0 && hit.output <= 1000.0) {
            continue;
        }
        let ratio = if base.input > 0.0 { base.cache_read / base.input } else { 0.1 };
        let cr = hit.cr.filter(|r| *r >= 0.0 && *r <= hit.input).unwrap_or_else(|| r4(hit.input * ratio));
        let anthropic = base.provider == "Anthropic";
        let (cw5, cw1) = match hit.cw {
            Some(cw) if cw > hit.input && cw <= hit.input * 3.0 => (cw, if anthropic { (cw * 1.6).max(hit.input * 2.0) } else { cw }),
            _ if anthropic => (r4(hit.input * 1.25), r4(hit.input * 2.0)),
            _ => (hit.input, hit.input),
        };
        let ctx = match hit.ctx {
            Some(c) if (32_000..=2_000_000).contains(&c) => base.context_window.max(c),
            _ => base.context_window,
        };
        let mut m = base.clone().with_rates(cw5, cw1);
        m.context_window = ctx;
        m.input = hit.input;
        m.cache_read = cr;
        m.output = hit.output;
        m.long_context_threshold = hit.long_threshold.filter(|_| hit.long.0.is_some()).or(base.long_context_threshold).or(hit.long.0.map(|_| 200_000));
        m.long_input = hit.long.0.or(base.long_input);
        m.long_cache_read = hit.long.1.or(base.long_cache_read);
        m.long_output = hit.long.2.or(base.long_output);
        out.push(m);
    }
    out
}

fn save_remote(source: &str, models: &[ModelPricing]) -> Time {
    let now = Utc::now();
    let p = paths::get();
    let _ = fs::create_dir_all(&p.app_support);
    let data = serde_json::json!({ "source": source, "updatedAt": now.format("%Y-%m-%dT%H:%M:%SZ").to_string(), "models": models });
    let tmp = p.remote_pricing.with_extension("json.tmp");
    if fs::write(&tmp, serde_json::to_string_pretty(&data).unwrap_or_default()).is_ok() {
        let _ = fs::rename(&tmp, &p.remote_pricing);
    }
    apply_remote_overrides(models.to_vec());
    now
}

pub fn fetch_remote_pricing() -> Option<(String, Time, usize)> {
    if let Some(root) = http_get_json("https://openrouter.ai/api/v1/models", 10) {
        let mut samples = HashMap::new();
        for it in root.get("data").and_then(|d| d.as_array()).into_iter().flatten() {
            let id = s(it.get("id"));
            let pr = it.get("pricing");
            let (Some(i), Some(o)) = (per_million(pr.and_then(|p| p.get("prompt"))), per_million(pr.and_then(|p| p.get("completion")))) else { continue };
            if id.is_empty() {
                continue;
            }
            let tier = pr.and_then(|p| p.get("overrides")).and_then(|o| o.as_array()).and_then(|a| a.iter().filter(|t| t.get("min_prompt_tokens").is_some()).min_by_key(|t| t.get("min_prompt_tokens").and_then(|v| v.as_i64()).unwrap_or(i64::MAX)));
            samples.insert(id.to_lowercase(), Sample {
                input: i,
                cw: per_million(pr.and_then(|p| p.get("input_cache_write"))),
                cr: per_million(pr.and_then(|p| p.get("input_cache_read"))),
                output: o,
                ctx: it.get("context_length").and_then(|v| v.as_i64()),
                // Long-context tier, e.g. {"min_prompt_tokens":272000,"prompt":…,"completion":…,"input_cache_read":…}
                long: (
                    per_million(tier.and_then(|t| t.get("prompt"))),
                    per_million(tier.and_then(|t| t.get("input_cache_read"))),
                    per_million(tier.and_then(|t| t.get("completion"))),
                ),
                long_threshold: tier.and_then(|t| t.get("min_prompt_tokens")).and_then(|v| v.as_i64()),
            });
        }
        let m = build_overrides(&samples);
        if !m.is_empty() {
            return Some(("OpenRouter".into(), save_remote("OpenRouter", &m), m.len()));
        }
    }
    let root = http_get_json("https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json", 12)?;
    let mut samples = HashMap::new();
    for (k, info) in root.as_object()? {
        let (Some(i), Some(o)) = (per_million(info.get("input_cost_per_token")), per_million(info.get("output_cost_per_token"))) else { continue };
        samples.insert(k.to_lowercase(), Sample {
            input: i,
            cw: per_million(info.get("cache_creation_input_token_cost")),
            cr: per_million(info.get("cache_read_input_token_cost")),
            output: o,
            ctx: info.get("max_input_tokens").or_else(|| info.get("max_tokens")).and_then(|v| v.as_i64()),
            long: (
                per_million(info.get("input_cost_per_token_above_200k_tokens")),
                per_million(info.get("cache_read_input_token_cost_above_200k_tokens")),
                per_million(info.get("output_cost_per_token_above_200k_tokens")),
            ),
            long_threshold: None,
        });
    }
    let m = build_overrides(&samples);
    (!m.is_empty()).then(|| ("LiteLLM".into(), save_remote("LiteLLM", &m), m.len()))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn five_hour_blocks() {
        let at = |h: i64, m: i64| Utc.with_ymd_and_hms(2026, 12, 20, 0, 0, 0).unwrap() + chrono::Duration::minutes(h * 60 + m);
        // 06:34 opens 06:34-11:34, so 11:15 stays inside it; 12:23 opens 12:23-17:23.
        let mut s = vec![at(12, 23), at(6, 34), at(11, 15), at(11, 32)];
        assert_eq!(block_end(&mut s, at(15, 9)), Some(at(17, 23)));
        assert_eq!(block_end(&mut s, at(18, 0)), None);
        let mut s = vec![at(6, 34), at(11, 15)];
        assert_eq!(block_end(&mut s, at(11, 20)), Some(at(11, 34)));
    }

    #[test]
    fn codex_routes() {
        assert_eq!(route_thread_id("/local/01a26f46-eb91-78f0-a62b-5a7900aa3a34").as_deref(), Some("01a26f46-eb91-78f0-a62b-5a7900aa3a34"));
        assert_eq!(route_thread_id("/local/client-new-thread:abc?x=1").as_deref(), Some("client-new-thread:abc"));
        assert_eq!(route_thread_id("/work/local-chatgpt:31a7"), None);
        assert_eq!(route_thread_id("/local/"), None);
    }

    #[test]
    fn titles() {
        assert_eq!(normalize_title("Build Capcut MCP cho Win — Claude"), "build capcut mcp cho win");
        assert_eq!(normalize_title("✳ Fix login bug"), "fix login bug");
        assert_eq!(claude_project_slug(r"C:\Users\a.b\Claude"), "C--Users-a-b-Claude");
    }
    #[test]
    fn openrouter_long_tier() {
        let mut samples = HashMap::new();
        samples.insert("openai/gpt-6.3-astra".to_string(), Sample {
            input: 8.0, cw: Some(10.0), cr: Some(0.4), output: 40.0, ctx: Some(1_050_000),
            long: (Some(16.0), Some(0.8), Some(60.0)), long_threshold: Some(272_000),
        });
        let m = build_overrides(&samples);
        let a = m.iter().find(|x| x.id == "gpt-6.3-astra").expect("6.3 astra");
        assert_eq!((a.input, a.output, a.cache_read, a.cw5()), (8.0, 40.0, 0.4, 10.0));
        assert_eq!((a.long_context_threshold, a.long_input, a.long_output), (Some(272_000), Some(16.0), Some(60.0)));
        let cat = built_in();
        assert_eq!(resolve(&cat, "gpt-6.3-astra", "auto", &CustomRates::default(), "x").id, "gpt-6.3-astra");
        assert_eq!(resolve(&cat, "gpt-6.2-astra", "auto", &CustomRates::default(), "x").id, "gpt-6.2-astra");
    }

    #[test]
    fn iso() {
        let v = Value::String("2026-12-13T15:46:25.5732685Z".into());
        assert!(parse_iso(Some(&v)).is_some());
    }
}
