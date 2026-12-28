#!/usr/bin/env bash
set -euo pipefail

UID_NUM="$(id -u)"
PLIST_PATH="$HOME/Library/LaunchAgents/com.bves.kb-brightness-hotkey.plist"

launchctl bootout "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || true
rm -f "$PLIST_PATH"
rm -f "$HOME/.local/bin/kb-brightness"
rm -rf "$HOME/.local/share/kb-brightness"
rm -rf "$HOME/.local/share/kbl-src"
uv tool uninstall kbl 2>/dev/null || true

echo "Uninstalled kbl, kb-brightness, and LaunchAgent."
