#!/usr/bin/env bash
# Removes staggerd, its LaunchAgent, its permission entries and the staggerd link.
set -uo pipefail

if [[ $(id -u) -eq 0 ]]; then
  echo "Do not run uninstall.sh as root or with sudo." >&2
  exit 2
fi

APP_DIR="${APP_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LABEL="io.github.staggerd"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
pkill -TERM -U "$(id -u)" -x staggerd 2>/dev/null && sleep 1
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$APP_DIR/staggerd.app"
rm -f "$BIN_DIR/staggerd-msg" "$BIN_DIR/staggerd"

# Hand back every permission staggerd was given.
tccutil reset Accessibility "$LABEL" >/dev/null 2>&1
tccutil reset AppleEvents "$LABEL" >/dev/null 2>&1

# The lock file (and the socket of versions that had one).
RUN_DIR="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"
if [[ -n "$RUN_DIR" && -d "${RUN_DIR}$LABEL" ]]; then
  rm -rf "${RUN_DIR}$LABEL"
fi
rm -f "/tmp/staggerd-$(id -u).sock" # location used by the earliest versions

echo "staggerd removed."
if [[ -e "$HOME/.config/staggerd" ]]; then
  echo "~/.config/staggerd is left over from versions that read a config file; staggerd no longer uses it."
fi
