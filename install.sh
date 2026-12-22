#!/usr/bin/env bash
# Builds staggerd and installs it as ~/Applications/staggerd.app
#
#   ./install.sh                     build + install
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
# Environment overrides: APP_DIR (default ~/Applications), BIN_DIR (default ~/.local/bin)
set -euo pipefail

cd "$(dirname "$0")"

if [[ $(id -u) -eq 0 ]]; then
  echo "Do not run install.sh as root or with sudo: staggerd is a per-user app, and the" >&2
  echo "permissions it needs belong to your own account." >&2
  exit 2
fi

APP_DIR="${APP_DIR:-$HOME/Applications}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
APP="$APP_DIR/staggerd.app"
LABEL="io.github.staggerd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
CONFIG="${STAGGERD_CONFIG:-$HOME/.config/staggerd/config}"
LAUNCH_AT_LOGIN=0
RUN_TESTS=0

for arg in "$@"; do
  case "$arg" in
    --launch-at-login) LAUNCH_AT_LOGIN=1 ;;
    --test) RUN_TESTS=1 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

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

# Config lines that script another app with osascript. Commands run without staggerd's
# permissions and staggerd requests no Automation, so macOS is likely to block these.
scripting_lines() {
  [[ -r "$CONFIG" ]] || return 0
  grep -nE '^[[:space:]]*[^#[:space:]].*osascript.*tell[[:space:]]+app' "$CONFIG" || true
}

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

echo "==> Linking staggerd-msg into $BIN_DIR"
mkdir -p "$BIN_DIR"
ln -sfh "$APP/Contents/MacOS/staggerd" "$BIN_DIR/staggerd-msg"
ln -sfh "$APP/Contents/MacOS/staggerd" "$BIN_DIR/staggerd"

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

# ---------------------------------------------------------------- config check
NEEDS_CHANGE="$(scripting_lines)"
if [[ -n "$NEEDS_CHANGE" ]]; then
  cat <<WARN

==> These lines in $CONFIG will probably no longer work
$NEEDS_CHANGE

    They script another app with osascript. Commands run without staggerd's permissions,
    and staggerd does not request Automation, so macOS is likely to block them. Replacements that
    need no permission:
      * a new Terminal window:   exec open -a Terminal ~
      * locking the screen:      lock          (built into staggerd)
      * opening an app or file:  exec open -a "App Name"
WARN
fi

cat <<DONE

staggerd is installed.

  * Config:   ~/.config/staggerd/config   (reload with Alt+Shift+C)
  * Log:      ~/Library/Logs/staggerd.log
  * Control:  staggerd-msg workspace 2     (make sure $BIN_DIR is on your PATH)
DONE
