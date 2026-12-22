#!/usr/bin/env bash
# Builds staggerd and installs it as ~/Applications/staggerd.app
#
#   ./install.sh                     build + install
#   ./install.sh --launch-at-login   also start staggerd automatically when you log in
#
# Environment overrides: APP_DIR (default ~/Applications), BIN_DIR (default ~/.local/bin)
set -euo pipefail

cd "$(dirname "$0")"

APP_DIR="${APP_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
APP="$APP_DIR/staggerd.app"
LABEL="io.github.staggerd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LAUNCH_AT_LOGIN=0

for arg in "$@"; do
  case "$arg" in
    --launch-at-login) LAUNCH_AT_LOGIN=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "The Swift toolchain is missing. Installing the Xcode Command Line Tools..."
  xcode-select --install || true
  echo
  echo "Finish the installer dialog, then run ./install.sh again."
  exit 1
fi

echo "==> Building (release)"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/staggerd"

# Stop a running instance (it restores all windows on exit).
if pgrep -x staggerd >/dev/null; then
  echo "==> Stopping running staggerd"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  pkill -TERM -x staggerd 2>/dev/null || true
  sleep 1
fi

# Remember the old build's code hash: macOS ties the Accessibility grant of an
# ad-hoc signed app to it, so a changed binary needs a fresh grant.
OLD_CDHASH=""
if [[ -d "$APP" ]]; then
  OLD_CDHASH="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CDHash=//p' || true)"
fi

echo "==> Installing $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/staggerd"
cat > "$APP/Contents/Info.plist" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>staggerd</string>
    <key>CFBundleIdentifier</key><string>$LABEL</string>
    <key>CFBundleName</key><string>staggerd</string>
    <key>CFBundleDisplayName</key><string>staggerd</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>staggerd runs the commands from your config (for example opening a Terminal window).</string>
</dict>
</plist>
PLISTEOF

# Ad-hoc signature so macOS can remember the Accessibility permission.
codesign --force --sign - --identifier "$LABEL" "$APP"

NEW_CDHASH="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CDHash=//p' || true)"
if [[ "$OLD_CDHASH" != "$NEW_CDHASH" ]]; then
  # The old grant no longer matches this binary but would still show as "on" in
  # System Settings. Drop it so macOS asks again and the toggle tells the truth.
  echo "==> Resetting the stale Accessibility entry"
  tccutil reset Accessibility "$LABEL" >/dev/null 2>&1 || true
fi

echo "==> Linking staggerd-msg into $BIN_DIR"
mkdir -p "$BIN_DIR"
ln -sf "$APP/Contents/MacOS/staggerd" "$BIN_DIR/staggerd-msg"
ln -sf "$APP/Contents/MacOS/staggerd" "$BIN_DIR/staggerd"

if [[ $LAUNCH_AT_LOGIN -eq 1 ]]; then
  echo "==> Installing LaunchAgent $PLIST"
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$PLIST" <<AGENTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>$APP/Contents/MacOS/staggerd</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key>
    <dict><key>SuccessfulExit</key><false/></dict>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
AGENTEOF
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
else
  open "$APP"
fi

# The grant itself cannot be scripted: macOS only accepts it from a person
# clicking in System Settings. Open the right pane and wait for it.
# staggerd opens its IPC socket only once it has access, so a reply means it's granted.
if ! "$BIN_DIR/staggerd-msg" get_version >/dev/null 2>&1; then
  sleep 2
fi
if ! "$BIN_DIR/staggerd-msg" get_version >/dev/null 2>&1; then
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
  cat <<GRANT

==> Accessibility access needed
    In the System Settings window that just opened (Privacy & Security > Accessibility),
    turn on the switch next to "staggerd". If staggerd is not in the list, click +,
    press Cmd+Shift+G, type $APP and click Open.
    Waiting for access (Ctrl+C to stop waiting; staggerd keeps waiting on its own)...
GRANT
  granted=0
  for _ in $(seq 1 180); do
    if "$BIN_DIR/staggerd-msg" get_version >/dev/null 2>&1; then
      granted=1
      echo "==> Access granted, staggerd is running"
      break
    fi
    sleep 1
  done
  if [[ $granted -eq 0 ]]; then
    echo "==> Stopped waiting. staggerd starts on its own once you turn on the switch."
  fi
fi

cat <<DONE

staggerd is installed.

  * Config:   ~/.config/staggerd/config   (reload with Alt+Shift+C)
  * Log:      ~/Library/Logs/staggerd.log
  * Control:  staggerd-msg workspace 2     (make sure $BIN_DIR is on your PATH)
DONE
