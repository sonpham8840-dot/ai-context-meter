//! Filesystem locations. AI tools keep data under the user profile; our own files live in %APPDATA%.

use std::path::PathBuf;
use std::sync::OnceLock;

pub struct Paths {
    pub app_support: PathBuf,
    pub settings: PathBuf,
    pub ui_state: PathBuf,
    pub pricing: PathBuf,
    pub remote_pricing: PathBuf,
    pub active_terminal: PathBuf,
    pub claude_settings: PathBuf,
    pub claude_projects: PathBuf,
    pub claude_cli_sessions: PathBuf,
    pub claude_desktop_sessions: PathBuf,
    pub codex_home: PathBuf,
    pub codex_sessions: PathBuf,
    pub codex_index: PathBuf,
    pub codex_db: PathBuf,
    pub codex_wal: PathBuf,
    pub codex_global_state: PathBuf,
    pub annotation_roots: Vec<PathBuf>,
    pub brain_roots: Vec<PathBuf>,
    pub agy_cli_brain: PathBuf,
    pub legacy_settings: PathBuf,
    pub agy_candidates: Vec<PathBuf>,
}

fn env_path(k: &str) -> Option<PathBuf> {
    std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from)
}

pub fn get() -> &'static Paths {
    static P: OnceLock<Paths> = OnceLock::new();
    P.get_or_init(|| {
        let home = env_path("USERPROFILE").unwrap_or_else(|| PathBuf::from("C:\\"));
        let appdata = env_path("APPDATA").unwrap_or_else(|| home.join("AppData").join("Roaming"));
        let local = env_path("LOCALAPPDATA").unwrap_or_else(|| home.join("AppData").join("Local"));
        let app = appdata.join("AIContextMeter");
        let claude = env_path("CLAUDE_CONFIG_DIR").unwrap_or_else(|| home.join(".claude"));
        let codex = env_path("CODEX_HOME").unwrap_or_else(|| home.join(".codex"));
        let gemini = home.join(".gemini");
        Paths {
            settings: app.join("settings.json"),
            ui_state: app.join("ui-state.json"),
            pricing: app.join("pricing.json"),
            remote_pricing: app.join("pricing-remote.json"),
            active_terminal: app.join("active-terminal.json"),
            app_support: app,
            claude_settings: claude.join("settings.json"),
            claude_projects: claude.join("projects"),
            claude_cli_sessions: claude.join("sessions"),
            claude_desktop_sessions: appdata.join("Claude").join("claude-code-sessions"),
            codex_sessions: codex.join("sessions"),
            codex_index: codex.join("session_index.jsonl"),
            codex_db: codex.join("state_5.sqlite"),
            codex_wal: codex.join("state_5.sqlite-wal"),
            codex_global_state: codex.join(".codex-global-state.sqlite"),
            codex_home: codex,
            annotation_roots: ["antigravity", "antigravity-ide", "antigravity-cli"]
                .iter()
                .map(|d| gemini.join(d).join("annotations"))
                .collect(),
            brain_roots: ["antigravity", "antigravity-ide", "antigravity-cli"]
                .iter()
                .map(|d| gemini.join(d).join("brain"))
                .collect(),
            agy_cli_brain: gemini.join("antigravity-cli").join("brain"),
            legacy_settings: gemini.join("antigravity").join("plugin_data").join("context-meter").join("settings.json"),
            agy_candidates: vec![
                home.join(".local").join("bin").join("agy.exe"),
                home.join(".local").join("bin").join("agy.cmd"),
                gemini.join("antigravity").join("bin").join("agy.exe"),
                gemini.join("antigravity-cli").join("bin").join("agy.exe"),
                local.join("Programs").join("Antigravity").join("bin").join("agy.cmd"),
                local.join("Programs").join("Antigravity").join("bin").join("agy.exe"),
            ],
        }
    })
}
