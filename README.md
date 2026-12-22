# AI Context Meter (macOS & Windows)

[![Build](https://github.com/sonpham8840-dot/ai-context-meter/actions/workflows/build.yml/badge.svg)](https://github.com/sonpham8840-dot/ai-context-meter/actions/workflows/build.yml)
[![Latest Release](https://img.shields.io/github/v/release/sonpham8840-dot/ai-context-meter)](https://github.com/sonpham8840-dot/ai-context-meter/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **Windows:** a Rust build (6 MB single exe, ~28 MB RAM) lives in [`windows/`](windows/README.md): `powershell -ExecutionPolicy Bypass -File windows\scripts\install.ps1`.

A lightweight native SwiftUI/AppKit macOS Menu Bar & floating HUD that tracks **real-time Context Window usage** and **API cost (USD & VND)** across your local AI coding tools from a single unified app.

<p align="center">
  <img src="docs/hud-preview.png" alt="AI Context Meter HUD Preview" width="320" />
</p>

## Download (Prebuilt Releases)

Download the latest unsigned builds directly from **[GitHub Releases](https://github.com/sonpham8840-dot/ai-context-meter/releases/latest)**:

- **macOS (`AIContextMeter-macOS.zip`)**: Unzip, move `AIContextMeter.app` to `~/Applications` or `/Applications`, and if macOS Gatekeeper warns about an unsigned app, run:
  ```bash
  xattr -dr com.apple.quarantine /Applications/AIContextMeter.app
  ```
- **Windows (`AIContextMeter-Windows.exe`)**: Standalone single executable (~6 MB), run directly.

## Features

- **Single App, Auto-Switching by Active Window**
  - **Antigravity**: Tracks the currently viewed conversation via `~/.gemini/antigravity/annotations` & `brain`, shows per-model **Orchestrator breakdown** (calls, token share, USD/VND), and syncs official 5h/Weekly quota via `agy usage --json`.
  - **Claude Desktop**: Tracks the focused session via `claude-code-sessions` & `~/.claude/projects`, deduplicates streaming chunks by `message.id`, and accurately prices 5m/1h cache writes + cache reads with automatic context window detection (`~/.claude/settings.json` `autoCompactWindow`, `[1m]` suffix, model default, and live current-context overflow bump).
  - **Codex Desktop (`com.openai.codex`)**: Tracks Codex Desktop (`ChatGPT.app`) sessions via `desktop-last-route-v1` (`.codex-global-state.sqlite`), `thread-writer-locks`, `~/.codex/sessions`, and `~/.codex/session_index.jsonl`, prices `GPT-6.2 Astra`, `GPT-6.2 Sol`, and `GPT-5 Codex` separately, and parses live 5h & Weekly `rate_limits` quota plus fixed 5h usage blocks.
  - **Terminal & Editors** (`VS Code`, `Cursor`, `Windsurf`, `Terminal`, `iTerm2`, `Warp`, `Ghostty`, `Kitty`, `Alacritty`, `WezTerm`): Automatically surfaces the latest active session across **AGY CLI**, **Claude Code**, and **Codex CLI**.
- **4 Selectable Apple HIG HUD Styles**
  - Switch instantaneously from **Tỷ giá & Cài đặt → Kiểu** or right-clicking Menu Bar → **Kiểu giao diện**: **Liquid Glass** (default — native AppKit `NSGlassEffectView` on macOS 26+, `.ultraThinMaterial` fallback on macOS 13–15), **Classic Pro** (Linear / Matte), **Control Center** (Bento tiles & circular Ring Gauge), and **Pro Studio HUD** (compact always-dark translucent precision meter).
  - Native Light/Dark auto-sync with macOS WindowServer shadow, draggable & pinnable (`📌`), collapsible capsule pill, tabs (`Context` / `Usage`), 28-tick token bar, 3-column actionable strip (`CACHE HIT`, `TRỐNG`, `HÔM NAY`), and hover descriptions.
- **Retina Vector Menu Bar**
  - Progress ring + tabular numbers with right-click density modes (`Full`, `Compact`, `Minimal`).
- **Live USD → VND Exchange Rate**
  - Auto-updates live market rates (with manual override support).
- **Custom & Auto-Synced Model Pricing (`pricing.json`)**
  - **24h Auto-Sync**: Fetches updated provider rates from **OpenRouter** (with **LiteLLM** fallback) into `pricing-remote.json`, or trigger an immediate update via **Tỷ giá & Cài đặt → Bảng giá (`Auto`)** or right-clicking Menu Bar → **Cập nhật bảng giá model ngay**.
  - **3-Tier Priority**: `built-in defaults` → `pricing-remote.json` (auto-synced) → local `pricing.json` (`~/Library/Application Support/AIContextMeter/pricing.json`, highest priority — manual edits are never overwritten).
  - Supports either `{"models": [...]}` or a plain JSON array `[...]`; entries match by `id` (override existing or append new models, `cacheWrite5m`/`cacheWrite1h` default to `input` if omitted).

## Requirements

- macOS 13.0+
- Xcode Command Line Tools (`swiftc`)
- Optional for Antigravity official quota bars: `brew install --cask antigravity-cli`

## Quick Install

```bash
git clone <your-repo-url> ai-context-meter
cd ai-context-meter
chmod +x scripts/*.sh
./scripts/install.sh
```

`install.sh` compiles `AIContextMeter.app`, copies it to `~/Applications/AIContextMeter.app`, installs the lightweight VS Code bridge extension (`scripts/install-vscode-extension.sh` into `~/.vscode/extensions` for instant active terminal tab detection), and registers a `LaunchAgent` (`~/Library/LaunchAgents/local.ai.context-meter.plist`) so it starts automatically on login.

## Build Only

```bash
./scripts/build.sh
open dist/AIContextMeter.app
```

## Uninstall

```bash
./scripts/uninstall.sh
```

## License

[MIT](LICENSE)

