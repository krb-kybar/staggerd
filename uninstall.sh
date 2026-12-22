#!/usr/bin/env bash
# Removes staggerd, its LaunchAgent and the staggerd-msg links. Your config is kept.
set -uo pipefail

APP_DIR="${APP_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LABEL="io.github.staggerd"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
pkill -TERM -x staggerd 2>/dev/null && sleep 1
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$APP_DIR/staggerd.app"
rm -f "$BIN_DIR/staggerd-msg" "$BIN_DIR/staggerd"
tccutil reset Accessibility "$LABEL" >/dev/null 2>&1

echo "staggerd removed. Your config is still in ~/.config/staggerd (delete it by hand if you like)."
