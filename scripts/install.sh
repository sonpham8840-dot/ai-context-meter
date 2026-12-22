#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT_DIR/scripts/build.sh"

INSTALL_DIR="$HOME/Applications"
TARGET_APP="$INSTALL_DIR/AIContextMeter.app"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/local.ai.context-meter.plist"
UID_NUM="$(id -u)"

mkdir -p "$INSTALL_DIR" "$PLIST_DIR"
rm -rf "$TARGET_APP"
cp -R "$ROOT_DIR/dist/AIContextMeter.app" "$TARGET_APP"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>local.ai.context-meter</string>
	<key>ProgramArguments</key>
	<array>
		<string>$TARGET_APP/Contents/MacOS/AIContextMeter</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID_NUM/local.antigravity.context-meter" >/dev/null 2>&1 || true
launchctl bootout "gui/$UID_NUM/local.claude.context-meter" >/dev/null 2>&1 || true
rm -f "$PLIST_DIR/local.antigravity.context-meter.plist" "$PLIST_DIR/local.claude.context-meter.plist"

launchctl bootout "gui/$UID_NUM/local.ai.context-meter" >/dev/null 2>&1 || true
sleep 0.4
if ! launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null; then
  sleep 0.8
  launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
fi
launchctl kickstart -k "gui/$UID_NUM/local.ai.context-meter"

"$ROOT_DIR/scripts/install-vscode-extension.sh" || true

echo "Installed & started: $TARGET_APP"
echo "LaunchAgent: $PLIST_PATH"
