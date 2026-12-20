//! Which AI app a foreground window belongs to.

use crate::models::Mode;
use crate::win::Foreground;

pub const TERMINAL_EXES: &[&str] = &[
    "code.exe", "code - insiders.exe", "vscodium.exe", "cursor.exe", "windsurf.exe", "zed.exe", "windowsterminal.exe",
    "openconsole.exe", "conhost.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "wezterm-gui.exe", "alacritty.exe", "warp.exe",
    "mintty.exe", "tabby.exe", "hyper.exe", "ghostty.exe", "kitty.exe", "conemu64.exe", "conemu.exe",
];
// Focus targets that say nothing about which AI app is in use (taskbar, tray, Start, alt-tab): keep state.
pub const SHELL_CLASSES: &[&str] = &[
    "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland",
    "Windows.UI.Core.CoreWindow", "XamlExplorerHostIslandWindow", "ForegroundStaging", "MultitaskingViewFrame",
    "TaskListThumbnailWnd", "#32768",
];
pub const SHELL_EXES: &[&str] = &["searchhost.exe", "startmenuexperiencehost.exe", "shellexperiencehost.exe", "lockapp.exe"];

pub fn classify(fg: &Foreground) -> Option<Mode> {
    let (n, exe) = (fg.name.as_str(), fg.exe.as_str());
    if n.contains("antigravity") {
        return Some(Mode::Antigravity);
    }
    if n == "claude.exe" {
        // The desktop app lives in AnthropicClaude / WindowsApps; the Claude Code CLI is also claude.exe.
        let desktop = exe.contains("anthropicclaude") || exe.contains("\\windowsapps\\") || exe.contains("\\programs\\claude");
        return Some(if desktop { Mode::ClaudeDesktop } else { Mode::Terminal });
    }
    if n.contains("codex") {
        let desktop = exe.contains("\\windowsapps\\") || exe.contains("\\programs\\") || exe.contains("chatgpt");
        return Some(if desktop { Mode::CodexDesktop } else { Mode::Terminal });
    }
    // On Windows the Codex app ships as the "OpenAI.Codex" Store package but its window is ChatGPT.exe
    // titled "ChatGPT"; the plain ChatGPT app (a different package) is not Codex.
    if n == "chatgpt.exe" && (exe.contains("\\openai.codex_") || fg.title.to_lowercase().contains("codex")) {
        return Some(Mode::CodexDesktop);
    }
    TERMINAL_EXES.contains(&n).then_some(Mode::Terminal)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fg(exe: &str, title: &str) -> Foreground {
        let exe = exe.to_lowercase();
        let name = exe.rsplit('\\').next().unwrap().to_string();
        Foreground { pid: 1, exe, name, title: title.into(), class: "Chrome_WidgetWin_1".into() }
    }

    #[test]
    fn codex_desktop_is_chatgpt_exe_in_codex_package() {
        let codex = fg(r"C:\Program Files\WindowsApps\OpenAI.Codex_26.1215.5372.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe", "ChatGPT");
        assert_eq!(classify(&codex), Some(Mode::CodexDesktop));
        let chatgpt = fg(r"C:\Program Files\WindowsApps\OpenAI.ChatGPT-Desktop_1.0.0.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe", "ChatGPT");
        assert_eq!(classify(&chatgpt), None);
    }

    #[test]
    fn claude_desktop_vs_cli() {
        let desk = fg(r"C:\Users\a\AppData\Local\AnthropicClaude\app-19.39161.4\claude.exe", "X — Claude");
        assert_eq!(classify(&desk), Some(Mode::ClaudeDesktop));
        let cli = fg(r"C:\Users\a\.local\bin\claude.exe", "✳ fix bug");
        assert_eq!(classify(&cli), Some(Mode::Terminal));
        assert_eq!(classify(&fg(r"C:\Program Files\WindowsApps\Microsoft.WindowsTerminal_1\WindowsTerminal.exe", "pwsh")), Some(Mode::Terminal));
    }
}
