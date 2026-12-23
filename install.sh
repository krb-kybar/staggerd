#!/usr/bin/env bash
# Builds staggerd and installs it as ~/Applications/staggerd.app (or elsewhere, see --here)
#
#   ./install.sh                     build + install
#   ./install.sh --here              install staggerd.app into the current directory instead
#   ./install.sh --launch-at-login   also start staggerd automatically when you log in
#   ./install.sh --test              run the unit and fuzz tests first; stop if they fail
#
# Permissions. staggerd asks for exactly one, and it is a broad one:
#   Accessibility   macOS has no narrower permission for moving other apps' windows.
#                   The grant itself lets an app read and control every other app and
#                   see and send keystrokes; macOS says so when it asks. staggerd uses it
#                   to move, resize, focus and close windows and to match your hotkeys.
# It never asks for Automation, Input Monitoring, Screen Recording, Full Disk Access or
# anything else, and the commands it starts do not get to use its Accessibility grant.
#
# The config is compiled in: edit Sources/staggerd/BuiltinConfig.swift and run this again.
# staggerd reads no config file and opens no socket.
#
# Environment overrides: APP_DIR (default ~/Applications), BIN_DIR (default ~/.local/bin)
set -euo pipefail

START_DIR="$PWD" # where the user ran this from, for --here
cd "$(dirname "$0")"

if [[ $(id -u) -eq 0 ]]; then
  echo "Do not run install.sh as root or with sudo: staggerd is a per-user app, and the" >&2
  echo "permissions it needs belong to your own account." >&2
  exit 2
fi

APP_DIR="${APP_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LABEL="io.github.staggerd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/staggerd.log"
LAUNCH_AT_LOGIN=0
RUN_TESTS=0

for arg in "$@"; do
  case "$arg" in
    --here) APP_DIR="$START_DIR" ;;
    --launch-at-login) LAUNCH_AT_LOGIN=1 ;;
    --test) RUN_TESTS=1 ;;
    -h|--help) sed -n '2,20p' "$(basename "$0")"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
APP="$APP_DIR/staggerd.app"

# Text that goes into a property list must not be able to change its structure.
xml_escape() {
  local s=$1
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "The Swift toolchain is missing. Installing the Xcode Command Line Tools..."
  xcode-select --install || true
  echo
  echo "Finish the installer dialog, then run ./install.sh again."
  exit 1
fi

if [[ $RUN_TESTS -eq 1 ]]; then
  echo "==> Running the tests"
  swift test
fi

echo "==> Building (release)"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/staggerd"

# The config is part of the binary, so a mistake in it is caught here, not at the next login.
if ! "$BIN" --check-config; then
  echo "The built-in config (Sources/staggerd/BuiltinConfig.swift) has errors; not installing." >&2
  exit 1
fi

echo "==> Permissions this build will ask for"
echo "    Accessibility, and nothing else."
echo "    Accessibility is broad: macOS will warn that staggerd can control this computer"
echo "    and other apps. That is what the permission allows, and there is no narrower one"
echo "    for a window manager. staggerd uses it to move, resize, focus and close windows"
echo "    and to match your hotkeys. The app is signed with no entitlements."

# Stop a running instance (it restores all windows on exit). Only this user's.
if pgrep -U "$(id -u)" -x staggerd >/dev/null; then
  echo "==> Stopping running staggerd"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  pkill -TERM -U "$(id -u)" -x staggerd 2>/dev/null || true
  sleep 1
fi

# Remember the old build's code hash: macOS ties the grants of an ad-hoc signed app to it,
# so a changed binary needs fresh grants.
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
</dict>
</plist>
PLISTEOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Nobody but you may change the app that holds the Accessibility grant.
chmod -R go-w "$APP"

# Ad-hoc signature so macOS can remember the Accessibility permission, with the hardened
# runtime: macOS then refuses to load foreign code into staggerd (DYLD_INSERT_LIBRARIES,
# unsigned libraries) and refuses to let other processes attach to it. Without that, any
# program running as you could borrow staggerd's Accessibility grant.
# No entitlements: the app is allowed nothing beyond what you grant it in System Settings.
codesign --force --sign - --identifier "$LABEL" --options runtime "$APP"
codesign --verify --strict "$APP"

NEW_CDHASH="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CDHash=//p' || true)"
if [[ "$OLD_CDHASH" != "$NEW_CDHASH" ]]; then
  # The old grants no longer match this binary but would still show as "on" in
  # System Settings. Drop them so macOS asks again and the toggles tell the truth.
  echo "==> Resetting the stale permission entries"
  tccutil reset Accessibility "$LABEL" >/dev/null 2>&1 || true
  # Earlier builds could be given Automation; this one cannot use it, so hand it back.
  tccutil reset AppleEvents "$LABEL" >/dev/null 2>&1 || true
fi

echo "==> Linking staggerd into $BIN_DIR"
mkdir -p "$BIN_DIR"
ln -sfh "$APP/Contents/MacOS/staggerd" "$BIN_DIR/staggerd"
# Left over from versions that had an IPC socket: the client link and the socket itself.
if [[ -L "$BIN_DIR/staggerd-msg" ]]; then rm -f "$BIN_DIR/staggerd-msg"; fi
RUN_DIR="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
if [[ -n "$RUN_DIR" ]]; then rm -f "${RUN_DIR}$LABEL/staggerd.sock"; fi

# staggerd writes "started" to its log once it has Accessibility access. Only lines written
# from here on count.
log_lines() {
  if [[ -r "$LOG" ]]; then wc -l < "$LOG" | tr -d ' '; else echo 0; fi
}
LOG_BEFORE="$(log_lines)"
has_started() {
  [[ -r "$LOG" ]] || return 1
  local from=$((LOG_BEFORE + 1))
  # staggerd starts its log over when it grows large.
  if (( $(log_lines) < LOG_BEFORE )); then from=1; fi
  # Not "grep -q": it stops reading early, and pipefail would report tail's SIGPIPE.
  [[ -n "$(tail -n "+$from" "$LOG" | grep ' started: ' || true)" ]]
}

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
    <array><string>$(xml_escape "$APP/Contents/MacOS/staggerd")</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key>
    <dict><key>SuccessfulExit</key><false/></dict>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
AGENTEOF
  chmod 644 "$PLIST"
  plutil -lint "$PLIST" >/dev/null
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
else
  open "$APP"
fi

# ---------------------------------------------------------------- asking for Accessibility
# The grant itself cannot be scripted: macOS only accepts it from a person clicking in
# System Settings. What can be scripted is the asking: staggerd raises the system prompt
# when it starts, and this opens the right pane and waits for the switch.
if ! has_started; then
  sleep 2
fi
if ! has_started; then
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
    if has_started; then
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

  * App:      $APP
  * Config:   Sources/staggerd/BuiltinConfig.swift, compiled in (rerun ./install.sh after editing)
  * Log:      ~/Library/Logs/staggerd.log
  * Quit:     the menu bar item, or Cmd+Shift+E
DONE
