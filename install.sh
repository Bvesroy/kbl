#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${KBL_REPO_URL:-https://github.com/Bvesroy/kbl.git}"
SRC_DIR="${KBL_SRC_DIR:-$HOME/.local/share/kbl-src}"
BIN_DIR="$HOME/.local/bin"
SHARE_DIR="$HOME/.local/share/kb-brightness"
APP_BUNDLE="$SHARE_DIR/KB Brightness Hotkey.app"
CONFIG_DIR="$HOME/.config/kb-brightness"
CONFIG_FILE="$CONFIG_DIR/config.json"
PLIST_PATH="$HOME/Library/LaunchAgents/com.bves.kb-brightness-hotkey.plist"
LOG_PATH="$HOME/Library/Logs/kb-brightness-hotkey.log"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: kbl requires macOS (CoreBrightness.framework)." >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

if ! command -v uv >/dev/null 2>&1; then
  echo "Installing uv..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi

if [[ -f "./swift/kb_brightness.swift" && -f "./pyproject.toml" ]]; then
  WORK_DIR="$(pwd)"
else
  echo "Fetching kbl from $REPO_URL..."
  rm -rf "$SRC_DIR"
  git clone --depth 1 "$REPO_URL" "$SRC_DIR"
  WORK_DIR="$SRC_DIR"
fi

mkdir -p "$BIN_DIR" "$SHARE_DIR" "$CONFIG_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

echo "1/5 Compiling kb-brightness CLI..."
swiftc -O "$WORK_DIR/swift/kb_brightness.swift" -o "$BIN_DIR/kb-brightness"

echo "2/5 Building KB Brightness Hotkey.app..."
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>kb-brightness-hotkey</string>
	<key>CFBundleIdentifier</key>
	<string>com.bves.kb-brightness-hotkey</string>
	<key>CFBundleName</key>
	<string>KB Brightness Hotkey</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>LSUIElement</key>
	<true/>
</dict>
</plist>
EOF
swiftc -O "$WORK_DIR/swift/kb_brightness_hotkey.swift" -o "$APP_BUNDLE/Contents/MacOS/kb-brightness-hotkey"

SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk 'NR==1 && $2 ~ /^[0-9A-F]{40}$/ {print $2}')"
if [[ -n "${SIGN_ID:-}" ]]; then
  codesign --force --sign "$SIGN_ID" "$APP_BUNDLE"
else
  codesign --force --sign - "$APP_BUNDLE"
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE"

echo "3/5 Installing kbl TUI..."
uv tool install --force "$WORK_DIR"

echo "4/5 Writing default configuration..."
if [[ ! -f "$CONFIG_FILE" ]]; then
  cat > "$CONFIG_FILE" << 'EOF'
{
  "step": 0.005,
  "keys_only_wake": true
}
EOF
fi
"$BIN_DIR/kb-brightness" idle 3 >/dev/null 2>&1 || true

echo "5/5 Installing LaunchAgent (starts at login)..."
cat > "$PLIST_PATH" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.bves.kb-brightness-hotkey</string>
	<key>ProgramArguments</key>
	<array>
		<string>$APP_BUNDLE/Contents/MacOS/kb-brightness-hotkey</string>
	</array>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>StandardOutPath</key>
	<string>$LOG_PATH</string>
	<key>StandardErrorPath</key>
	<string>$LOG_PATH</string>
</dict>
</plist>
EOF

UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
launchctl enable "gui/$UID_NUM/com.bves.kb-brightness-hotkey"
sleep 1

echo ""
echo "Installed kbl and kb-brightness!"
echo "  TUI:     kbl"
echo "  CLI:     kb-brightness [get|status|set|up|down|toggle|auto|idle|suspend]"
echo "  Hotkeys: Cmd+F1 (down 0.5%) / Cmd+F2 (up 0.5%)"

if [[ -f "$LOG_PATH" ]] && grep -q "Waiting for Accessibility permission" "$LOG_PATH" 2>/dev/null; then
  echo ""
  echo "Action required: Grant Accessibility permission to KB Brightness Hotkey.app"
  echo "Opening System Settings -> Accessibility and Finder..."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
  open -R "$APP_BUNDLE" || true
fi
