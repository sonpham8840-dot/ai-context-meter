//! Background engine (port of MeterStore.swift): owns the reader, refresh loop and network fetches.
//! The UI thread reads `Shared` and sends `Cmd`s; the engine calls `notify` after every change.

use crate::models::*;
use crate::reader::{self, normalize_title, Reader};
use std::collections::HashMap;
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub enum Cmd {
    Watch,
    Refresh,
    SetFocus(Mode, String),
    Select(Option<String>),
    ToggleCompare(String),
    ResetSim,
    SaveVnd(f64),
    RefreshRate,
    RefreshPricing,
    RefreshQuota,
    QuotaDone(QuotaStatus),
    RateDone(Option<f64>),
    PricingDone(Option<(String, Time, usize)>, bool),
}

pub struct Shared {
    pub version: u64,
    pub snapshot: Option<Arc<Snapshot>>,
    pub settings: MeterSettings,
    pub quota: QuotaStatus,
    pub mode: Mode,
    pub pinned: Option<String>,
    pub preview: Option<String>,
    pub fetching_rate: bool,
    pub syncing_pricing: bool,
    pub pricing_status: String,
    pub saved_until: Option<Instant>,
}

pub struct Engine {
    rx: Receiver<Cmd>,
    tx: Sender<Cmd>,
    shared: Arc<Mutex<Shared>>,
    notify: Arc<dyn Fn() + Send + Sync>,
    reader: Reader,
    focus_title: String,
    by_mode: HashMap<Mode, Arc<Snapshot>>,
    by_session: HashMap<Mode, HashMap<String, Arc<Snapshot>>>,
    fetching_quota: bool,
}

pub fn spawn(notify: impl Fn() + Send + Sync + 'static) -> (Sender<Cmd>, Arc<Mutex<Shared>>) {
    let (tx, rx) = channel();
    let mut reader = Reader::new();
    let settings = reader.load_settings();
    let pricing_status = Reader::remote_pricing_meta().map(|m| format!("{} · {} model", m.0, m.2)).unwrap_or_default();
    let shared = Arc::new(Mutex::new(Shared {
        version: 1,
        snapshot: None,
        settings,
        quota: QuotaStatus::Idle,
        mode: Mode::ClaudeDesktop,
        pinned: None,
        preview: None,
        fetching_rate: false,
        syncing_pricing: false,
        pricing_status,
        saved_until: None,
    }));
    let engine = Engine {
        rx,
        tx: tx.clone(),
        shared: shared.clone(),
        notify: Arc::new(notify),
        reader,
        focus_title: String::new(),
        by_mode: HashMap::new(),
        by_session: HashMap::new(),
        fetching_quota: false,
    };
    std::thread::Builder::new().name("engine".into()).spawn(move || engine.run()).expect("engine thread");
    (tx, shared)
}

impl Engine {
    fn bump(&self, f: impl FnOnce(&mut Shared)) {
        {
            let mut s = self.shared.lock().unwrap();
            f(&mut s);
            s.version += 1;
        }
        (self.notify)();
    }

    fn run(mut self) {
        let watch_tx = self.tx.clone();
        crate::win::spawn_watchers(Reader::watch_roots(), move || {
            let _ = watch_tx.send(Cmd::Watch);
        });
        self.refresh();
        self.refresh_quota();
        let auto_rate = self.shared.lock().unwrap().settings.auto_vnd_rate;
        if auto_rate {
            self.refresh_rate(false);
        }
        self.refresh_pricing(false);
        self.warm_up();

        let (mut last_quota, mut last_slow) = (Instant::now(), Instant::now());
        loop {
            match self.rx.recv_timeout(Duration::from_millis(500)) {
                Ok(Cmd::Watch) => {
                    // Coalesce bursts of file events (a turn writes several lines at once).
                    let until = Instant::now() + Duration::from_millis(35);
                    while let Some(left) = until.checked_duration_since(Instant::now()) {
                        match self.rx.recv_timeout(left) {
                            Ok(Cmd::Watch) => continue,
                            Ok(other) => {
                                self.handle(other);
                                break;
                            }
                            Err(_) => break,
                        }
                    }
                    self.refresh();
                }
                Ok(cmd) => self.handle(cmd),
                Err(RecvTimeoutError::Timeout) => self.refresh(),
                Err(RecvTimeoutError::Disconnected) => return,
            }
            if last_quota.elapsed() > Duration::from_secs(180) {
                last_quota = Instant::now();
                self.refresh_quota();
            }
            if last_slow.elapsed() > Duration::from_secs(21_600) {
                last_slow = Instant::now();
                self.refresh_rate(false);
                self.refresh_pricing(false);
            }
        }
    }

    fn handle(&mut self, cmd: Cmd) {
        match cmd {
            Cmd::Watch | Cmd::Refresh => self.refresh(),
            Cmd::SetFocus(mode, title) => self.set_focus(mode, title),
            Cmd::Select(id) => {
                self.shared.lock().unwrap().pinned = id.clone();
                let mode = self.shared.lock().unwrap().mode;
                if let Some(c) = id.and_then(|i| self.by_session.get(&mode).and_then(|m| m.get(&i)).cloned()) {
                    self.bump(|s| s.snapshot = Some(c));
                }
                self.refresh();
            }
            Cmd::ToggleCompare(id) => {
                {
                    let mut s = self.shared.lock().unwrap();
                    s.preview = if s.preview.as_deref() == Some(&id) { None } else { Some(id) };
                }
                self.refresh();
            }
            Cmd::ResetSim => {
                self.shared.lock().unwrap().preview = None;
                self.refresh();
            }
            Cmd::SaveVnd(v) => {
                let st = {
                    let mut s = self.shared.lock().unwrap();
                    s.settings.usd_to_vnd = v;
                    s.settings.auto_vnd_rate = false;
                    s.saved_until = Some(Instant::now() + Duration::from_millis(1500));
                    s.settings.clone()
                };
                reader::save_settings(&st);
                self.refresh();
                let tx = self.tx.clone();
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(1600));
                    let _ = tx.send(Cmd::Refresh);
                });
            }
            Cmd::RefreshRate => self.refresh_rate(true),
            Cmd::RefreshPricing => self.refresh_pricing(true),
            Cmd::RefreshQuota => self.refresh_quota(),
            Cmd::QuotaDone(q) => {
                self.fetching_quota = false;
                let changed = self.shared.lock().unwrap().quota != q;
                if changed {
                    self.bump(|s| s.quota = q);
                }
            }
            Cmd::RateDone(rate) => {
                let st = {
                    let mut s = self.shared.lock().unwrap();
                    s.fetching_rate = false;
                    if let Some(r) = rate {
                        s.settings.usd_to_vnd = r;
                        s.settings.auto_vnd_rate = true;
                    }
                    rate.map(|_| s.settings.clone())
                };
                if let Some(st) = st {
                    reader::save_settings(&st);
                }
                self.bump(|_| {});
                self.refresh();
            }
            Cmd::PricingDone(meta, force) => {
                let st = {
                    let mut s = self.shared.lock().unwrap();
                    s.syncing_pricing = false;
                    match &meta {
                        Some(m) => {
                            s.pricing_status = format!("{} · {} model", m.0, m.2);
                            if force {
                                s.settings.auto_pricing_sync = true;
                            }
                        }
                        None if force && s.pricing_status.is_empty() => s.pricing_status = "Offline".into(),
                        None => {}
                    }
                    (meta.is_some() && force).then(|| s.settings.clone())
                };
                if let Some(st) = st {
                    reader::save_settings(&st);
                }
                self.bump(|_| {});
                self.refresh();
            }
        }
    }

    fn set_focus(&mut self, mode: Mode, title: String) {
        let title_changed = title != self.focus_title;
        self.focus_title = title;
        let (cur_mode, pinned) = {
            let s = self.shared.lock().unwrap();
            (s.mode, s.pinned.clone())
        };
        if mode != cur_mode {
            let cached = self.by_mode.get(&mode).cloned();
            self.bump(|s| {
                s.mode = mode;
                s.pinned = None;
                if cached.is_some() {
                    s.snapshot = cached;
                }
            });
            if mode == Mode::Antigravity || (mode == Mode::Terminal && self.shared.lock().unwrap().quota == QuotaStatus::Idle) {
                self.refresh_quota();
            }
        } else if title_changed && pinned.is_none() {
            // Session switch inside the same app: show the cached snapshot for that title at once.
            let want = normalize_title(&self.focus_title);
            if !want.is_empty() {
                let hit = self.by_session.get(&mode).and_then(|m| m.values().find(|sn| normalize_title(&sn.title) == want)).cloned();
                if let Some(c) = hit {
                    self.bump(|s| s.snapshot = Some(c));
                }
            }
        } else {
            return;
        }
        self.refresh();
    }

    fn refresh(&mut self) {
        let settings = self.reader.load_settings();
        let (mode, pinned, preview) = {
            let s = self.shared.lock().unwrap();
            (s.mode, s.pinned.clone(), s.preview.clone())
        };
        let snap = self.reader.build(mode, pinned.as_deref(), preview.as_deref(), &settings, &self.focus_title).map(Arc::new);
        if let Some(sn) = &snap {
            self.by_mode.insert(mode, sn.clone());
            self.by_session.entry(mode).or_default().insert(sn.conversation_id.clone(), sn.clone());
        }
        let changed = {
            let s = self.shared.lock().unwrap();
            s.settings != settings || s.snapshot.as_deref() != snap.as_deref() || s.saved_until.map(|u| u < Instant::now()).unwrap_or(false)
        };
        if changed {
            self.bump(|s| {
                s.settings = settings;
                s.snapshot = snap;
                if s.saved_until.map(|u| u < Instant::now()).unwrap_or(false) {
                    s.saved_until = None;
                }
            });
        }
    }

    fn warm_up(&mut self) {
        let settings = self.shared.lock().unwrap().settings.clone();
        for m in Mode::ALL {
            if let Some(sn) = self.reader.build(m, None, None, &settings, "") {
                let sn = Arc::new(sn);
                self.by_session.entry(m).or_default().insert(sn.conversation_id.clone(), sn.clone());
                self.by_mode.entry(m).or_insert(sn);
            }
        }
    }

    fn refresh_quota(&mut self) {
        if self.fetching_quota {
            return;
        }
        self.fetching_quota = true;
        if self.shared.lock().unwrap().quota == QuotaStatus::Idle {
            self.bump(|s| s.quota = QuotaStatus::Loading);
        }
        let tx = self.tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(Cmd::QuotaDone(reader::fetch_account_quota()));
        });
    }

    fn refresh_rate(&mut self, force: bool) {
        {
            let s = self.shared.lock().unwrap();
            if s.fetching_rate || (!force && !s.settings.auto_vnd_rate) {
                return;
            }
        }
        self.bump(|s| s.fetching_rate = true);
        let tx = self.tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(Cmd::RateDone(reader::fetch_usd_to_vnd()));
        });
    }

    fn refresh_pricing(&mut self, force: bool) {
        {
            let s = self.shared.lock().unwrap();
            if s.syncing_pricing {
                return;
            }
            if !force {
                if !s.settings.auto_pricing_sync {
                    return;
                }
                if let Some(m) = Reader::remote_pricing_meta() {
                    if (chrono::Utc::now() - m.1).num_seconds() < 86_400 {
                        return;
                    }
                }
            }
        }
        self.bump(|s| s.syncing_pricing = true);
        let tx = self.tx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(Cmd::PricingDone(reader::fetch_remote_pricing(), force));
        });
    }
}
