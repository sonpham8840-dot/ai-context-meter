#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT_DIR/vscode-extension"
EXT_DIR_NAME="local.ai-context-meter-bridge-1.1.0"
INSTALLED_ANY=0

install_into() {
  local base="$1"
  local label="$2"
  mkdir -p "$base"
  rm -rf "$base"/local.ai-context-meter-bridge-*
  cp -R "$SRC_DIR" "$base/$EXT_DIR_NAME"
  echo "Installed $label extension: $base/$EXT_DIR_NAME"
  INSTALLED_ANY=1
}

if [[ -d "$HOME/.vscode" || -d "/Applications/Visual Studio Code.app" ]]; then
  install_into "$HOME/.vscode/extensions" "VS Code"
fi

if [[ -d "$HOME/.cursor/extensions" ]]; then
  install_into "$HOME/.cursor/extensions" "Cursor"
fi

if [[ -d "$HOME/.windsurf/extensions" ]]; then
  install_into "$HOME/.windsurf/extensions" "Windsurf"
fi

if [[ "$INSTALLED_ANY" -eq 0 ]]; then
  echo "No VS Code / Cursor / Windsurf installation detected; skipped companion extension."
fi
