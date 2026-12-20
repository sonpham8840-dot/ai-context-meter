const vscode = require('vscode');
const fs = require('fs');
const path = require('path');
const os = require('os');

function resolveOutDir() {
  if (process.platform === 'win32') {
    const appData = process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming');
    return path.join(appData, 'AIContextMeter');
  }
  return path.join(os.homedir(), 'Library', 'Application Support', 'AIContextMeter');
}

const OUT_DIR = resolveOutDir();
const OUT_FILE = path.join(OUT_DIR, 'active-terminal.json');

let pendingTimer = null;
let writeSeq = 0;

function resolveWorkspacePath() {
  const folders = vscode.workspace.workspaceFolders;
  if (folders && folders.length > 0 && folders[0].uri && folders[0].uri.fsPath) {
    return folders[0].uri.fsPath;
  }
  return null;
}

function resolveTerminalCwd(terminal) {
  try {
    if (terminal.shellIntegration && terminal.shellIntegration.cwd && terminal.shellIntegration.cwd.fsPath) {
      return terminal.shellIntegration.cwd.fsPath;
    }
    const opts = terminal.creationOptions;
    if (opts && opts.cwd) {
      if (typeof opts.cwd === 'string') return opts.cwd;
      if (opts.cwd.fsPath) return opts.cwd.fsPath;
    }
  } catch (_) {}
  return resolveWorkspacePath();
}

async function writeActiveTerminal(terminal) {
  const seq = ++writeSeq;
  const target = terminal || vscode.window.activeTerminal;
  const workspace = resolveWorkspacePath();
  let pid = null;
  let name = null;
  let cwd = workspace;

  if (target) {
    name = target.name || null;
    cwd = resolveTerminalCwd(target);
    try {
      pid = await Promise.race([
        target.processId,
        new Promise((resolve) => setTimeout(() => resolve(null), 400)),
      ]);
    } catch (_) {
      pid = null;
    }
  }

  if (seq !== writeSeq) return;

  const payload = {
    pid: typeof pid === 'number' ? pid : null,
    name,
    cwd,
    workspace,
    updatedAt: Date.now() / 1000,
  };

  try {
    fs.mkdirSync(OUT_DIR, { recursive: true });
    const tmpFile = `${OUT_FILE}.tmp.${process.pid}`;
    fs.writeFileSync(tmpFile, JSON.stringify(payload), 'utf8');
    try {
      fs.renameSync(tmpFile, OUT_FILE);
    } catch (_) {
      // Windows refuses to rename over a file another process has open; fall back to a direct write.
      fs.writeFileSync(OUT_FILE, JSON.stringify(payload), 'utf8');
      try { fs.unlinkSync(tmpFile); } catch (_) {}
    }
  } catch (_) {}
}

function scheduleWrite(terminal) {
  if (pendingTimer) clearTimeout(pendingTimer);
  pendingTimer = setTimeout(() => {
    pendingTimer = null;
    void writeActiveTerminal(terminal);
  }, 20);
}

function activate(context) {
  void writeActiveTerminal(vscode.window.activeTerminal);

  context.subscriptions.push(
    vscode.window.onDidChangeActiveTerminal((t) => scheduleWrite(t)),
    vscode.window.onDidOpenTerminal((t) => {
      if (t === vscode.window.activeTerminal) scheduleWrite(t);
    }),
    vscode.window.onDidCloseTerminal(() => scheduleWrite(vscode.window.activeTerminal)),
    vscode.window.onDidChangeTerminalShellIntegration((e) => {
      if (e.terminal === vscode.window.activeTerminal) scheduleWrite(e.terminal);
    }),
    vscode.window.onDidChangeWindowState((state) => {
      if (state.focused) scheduleWrite(vscode.window.activeTerminal);
    })
  );
}

function deactivate() {}

module.exports = { activate, deactivate };
