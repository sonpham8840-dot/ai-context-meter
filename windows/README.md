# AI Context Meter for Windows

The Windows app, written in Rust: a tray icon plus a floating HUD that shows the context window usage and API cost (USD & VND) of your Antigravity, Claude and Codex sessions. It prices sessions with the same catalog as the macOS app.

## Footprint

Measured with 182 MB of Claude session logs:

| | |
|---|---|
| What you ship | 6 MB single .exe |
| RAM | ~28 MB (11.5 MB private) |
| Idle CPU | ~0.02% |
| First full read of all sessions | ~100 ms |
| Refresh when a session grows | 0.6–2.5 ms |
| One HUD frame (layout + paint) | ~2 ms |

How it stays small:
- egui does layout and input, but frames are rasterized on the CPU (`src/render.rs`) and shown with softbuffer, so no GPU driver is loaded. A graphics driver alone would add 40–60 MB.
- Codex's thread index is read through `winsqlite3.dll`, which ships with Windows. HTTP goes through the `curl.exe` that also ships with Windows. Neither SQLite nor TLS is compiled into the binary.
- Session logs are parsed incrementally: each file keeps its parser state, and only bytes appended since the last read are parsed. Lines are decoded into typed, borrowed structs, so message bodies are skipped without allocating.

## Features

- **Follows what you are looking at.** A WinEvent hook watches the foreground window and its title. The Claude window title is the session name, so switching sessions in Claude updates the HUD at once, without waiting for Claude to write `lastFocusedAt`. Terminals work the same way: Claude Code and Codex CLI put the session name in the tab title. The VS Code bridge extension narrows it down to the active terminal tab.
- **Sources**: Claude Desktop, Claude Code, Codex Desktop and CLI (with the live 5h and weekly quota), and Antigravity (with the official `agy usage --json` quota when `agy` is on `PATH`).
- **HUD**: same layout as the macOS app: collapsible pill, Context and Usage tabs, 28-tick token bar, cache / free / today tiles, model cost comparison and simulation, session picker, exchange rate and pricing settings, and tooltips. Light, Dark or Auto theme (follows Windows). It is non-activating, so it never steals focus from the AI app. It can be dragged or pinned, and has rounded corners and the native Windows 11 shadow.
- **Tray icon**: a progress ring coloured by context level, optionally with the % inside. The tooltip shows the details. Left-click shows or hides the HUD; right-click opens the full menu (tracked apps, theme, start with Windows, pricing sync, …).

## Build

```powershell
powershell -ExecutionPolicy Bypass -File windows\scripts\build.ps1
windows\dist\AIContextMeter.exe
```

`build.ps1` uses MSVC if Visual Studio Build Tools (C++) are installed. Otherwise it falls back to [llvm-mingw](https://github.com/mstorsjo/llvm-mingw/releases) (the `ucrt-x86_64` zip, unpacked under `%USERPROFILE%\.llvm-mingw` or pointed to by `LLVM_MINGW`) together with the gnullvm toolchain:

```powershell
rustup toolchain install stable-x86_64-pc-windows-gnullvm --profile minimal
```

Don't use the plain `x86_64-pc-windows-gnu` toolchain: `windows-sys` 0.61 links through `raw-dylib`, which that toolchain cannot build reliably without a full binutils install.

## Install / uninstall

```powershell
powershell -ExecutionPolicy Bypass -File windows\scripts\install.ps1      # build if needed, install, start with Windows
powershell -ExecutionPolicy Bypass -File windows\scripts\uninstall.ps1    # add -Purge to delete settings too
```

The app is installed to `%LOCALAPPDATA%\Programs\AIContextMeter\AIContextMeter.exe`. The VS Code / Cursor / Windsurf bridge extension is copied into each editor that is installed.

## Development

```powershell
cargo test --lib                            # formatting, pricing, title matching
cargo run --release --example dump          # what each source sees, with timings (--sync: refresh model prices first)
cargo run --release --example shot -- out   # render HUD states to BMP with the real renderer
```

| Module | Role |
|---|---|
| `models.rs` | pricing catalog, data types, formatting (port of `Models.swift`) |
| `reader.rs` | incremental parsers, snapshots, quota, rate & pricing sync (`DataReader.swift`) |
| `engine.rs` | background thread: refresh loop, per-session cache, fetches (`MeterStore.swift`) |
| `hud.rs` | egui HUD (`HUDView.swift`) |
| `render.rs` | CPU rasterizer for egui meshes |
| `tray.rs` | tray icon artwork and tooltip |
| `win.rs` | Win32: foreground hook, theme, Run key, `ReadDirectoryChangesW`, process tree, DWM |
| `main.rs` | winit event loop, window, tray menu, show/hide logic (`AppDelegate.swift`) |
