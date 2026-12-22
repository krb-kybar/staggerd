# staggerd

An i3-style tiling window manager for macOS, written in Swift with no third-party dependencies.

It uses i3's tree model (split, tabbed and stacked containers), i3 commands and an i3-like
config file, and it offers an `i3-msg` equivalent called `staggerd-msg`.

## Features

- Automatic tiling with nested **horizontal/vertical splits** (`split h`, `split v`, `layout toggle split`)
- **Tabbed** and **stacked** layouts, with clickable title bars
- **Workspaces** (`workspace number N`, `move container to workspace N`, `back_and_forth`, `next` / `prev`)
- **Multiple monitors**: each monitor shows its own workspace, and you can use `focus output` and `move workspace to output`
- Directional **focus** and **move** that work the way i3's do, including `focus parent` / `focus child`
- **Floating** windows: dialogs, fixed-size windows and windows that match `for_window` rules float automatically
- **Fullscreen**, **resize mode**, `balance`, and inner and outer **gaps**
- A **border** around the focused window
- **Mouse support**:
  - Drag a window edge to change the split ratio.
  - Drop a window onto another window to swap them.
  - Optional `focus_follows_mouse` and `mouse_warping`.
- A menu bar indicator (`1 [2] (3) 4`) that colors workspaces by monitor, red, green, blue left to right, and also shows the current binding mode
- A dmenu-style **launcher** (`$mod+d`) for applications and `$PATH` commands
- `assign` rules, plus `exec` / `exec_always` to run commands
- An IPC socket for scripting: `staggerd-msg <command>`
- When staggerd quits or crashes, your windows come back on screen

## Installation

Requirements: macOS 13 or later, on Apple Silicon or Intel.

1. **Install the Swift toolchain.** You need the Xcode Command Line Tools or Xcode:

   ```sh
   xcode-select --install
   ```

   Accept the dialog and wait for the install to finish. If you already have Xcode, you can skip this step.

2. **Build and install**. Run this from this directory:

   ```sh
   ./install.sh                    # installs ~/Applications/staggerd.app and starts it
   # or
   ./install.sh --launch-at-login  # same, and starts staggerd each time you log in
   ```

   The script does the following:
   - builds a release binary (`--test` runs the unit and fuzz tests first)
   - wraps it in `~/Applications/staggerd.app` (a menu bar app without a Dock icon)
   - signs the app ad hoc with the hardened runtime
   - links `staggerd-msg` into `~/.local/bin`
   - prints which permissions this build asks for, then asks for them (next step)

   Run it as yourself, not with `sudo`.

3. **Grant Accessibility permission.** staggerd moves other apps' windows and reads your hotkeys,
   and macOS only allows that for apps you approve by hand. No script can do this for you.
   `install.sh` opens **System Settings → Privacy & Security → Accessibility** and waits:
   turn on the switch next to **staggerd** in that list. If staggerd is not listed, click **+**,
   press Cmd+Shift+G, enter `~/Applications/staggerd.app` and click **Open**. macOS may ask
   for your password or Touch ID. staggerd starts tiling a second or two later, without a restart.

   Accessibility is the only permission staggerd ever asks for. See
   [Security and permissions](#security-and-permissions).

4. Put `~/.local/bin` on your `PATH` so that `staggerd-msg` works from the shell:

   ```sh
   echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
   ```

5. **Recommended macOS settings** (System Settings → Desktop & Dock):
   - Turn off **"Drag windows to screen edges to tile"** and **"Drag windows to menu bar to fill screen"**.
     On older macOS versions these may not exist.
   - Turn off **"Automatically rearrange Spaces based on most recent use"**.
   - Under Mission Control, turn on **"Group windows by application"**. This keeps parked windows
     from cluttering Mission Control.
   - Use a single macOS Space per display. staggerd manages its own workspaces.

### Updating

Run `./install.sh` again. The rebuilt binary has a new ad-hoc signature, so macOS ignores the old
Accessibility grant even though the switch still looks on. When the binary has changed, `install.sh`
removes the stale entries (`tccutil reset Accessibility io.github.staggerd`, and the same for
`AppleEvents`) and asks again, so you only need to turn the switch back on.

### Uninstalling

```sh
./uninstall.sh
```

Your windows are restored and the app, the LaunchAgent, the symlinks and staggerd's permission
entries are removed. `~/.config/staggerd` is kept.

### Starting and stopping

```sh
open ~/Applications/staggerd.app     # start
staggerd-msg exit                    # quit (or use the menu bar item → Quit, or Alt+Shift+E)
```

If you installed with `--launch-at-login`, launchd restarts staggerd if it crashes. `exit` stops
it for real until you next log in.

## Default key bindings

`$mod` is **Option (Alt)**. To change it, edit `set $mod alt` in your config, for example to `cmd` or `ctrl+alt`.

| Keys | Action |
|---|---|
| `$mod+Return` | New Terminal window (`open -a Terminal ~`; needs no extra permission) |
| `$mod+d` | Launcher: type to filter, Tab/arrows to select, Return to open, Shift+Return to run the typed text as a shell command, Esc to cancel |
| `$mod+Shift+q` | Close the focused window (or container) |
| `$mod+h/j/k/l` or arrows | Move focus left/down/up/right |
| `$mod+Shift+h/j/k/l` or arrows | Move the window |
| `$mod+b` / `$mod+v` | Make the next window open to the right / below |
| `$mod+e` | Toggle split orientation |
| `$mod+w` / `$mod+s` | Tabbed / stacked layout |
| `$mod+f` | Fullscreen toggle |
| `$mod+Shift+space` | Floating toggle |
| `$mod+space` | Switch focus between tiling and floating windows |
| `$mod+a` / `$mod+Shift+a` | Focus parent / child container |
| `$mod+Shift+b` | Make all windows on the workspace the same size |
| `$mod+1..0` | Switch to workspace 1..10 |
| `$mod+Shift+1..0` | Move the window to workspace 1..10 |
| `$mod+Tab` | Go back to the previous workspace |
| `$mod+Ctrl+Left/Right` | Previous / next workspace |
| `$mod+period` | Focus the next monitor |
| `$mod+Shift+period` | Move the workspace to the next monitor |
| `$mod+r` | Resize mode (h/j/k/l or arrows; Esc/Return to leave) |
| `$mod+Shift+c` | Reload the config |
| `$mod+Shift+r` | Restart (reload and rescan windows) |
| `$mod+Shift+e` | Quit staggerd and restore all windows |
| `$mod+Shift+x` | Lock the screen |

Note: Option+letter normally types special characters such as `ˆ` and `∆`. staggerd only captures
the combinations you bind, so all other Option shortcuts still work.

## Configuration

The config file is `~/.config/staggerd/config`. It is created with the defaults on first run. You can
also see the defaults with `staggerd --print-default-config`, and check your file with
`staggerd --check-config`. To use another file, set `STAGGERD_CONFIG=/path/to/config`.

Supported directives:

```
set $var value
bindsym [--release] Mod+Key <command>[; <command>...]
mode "name" { bindsym ... }
gaps inner|outer N
default_border pixel N | none        # width of the focus border
border_radius N                      # match macOS's rounded window corners
tab_height N
client.focused   <border> <bg> <text> <indicator> <child_border>
client.unfocused <border> <bg> <text> <indicator> <child_border>
focus_follows_mouse yes|no
mouse_warping output|none
workspace_auto_back_and_forth yes|no
workspace_layout default|stacking|tabbed
for_window [app="regex" title="regex" app_id="regex"] floating enable|disable
assign [app="Slack"] 9
remap <from-key> <to-key>       # e.g. remap capslock f10
exec <shell command>            # once, at startup
exec_always <shell command>     # at startup and on every reload
```

Numbers are clamped to sane ranges (gaps 0–500, border 0–100, radius 0–200, tab height 12–200);
`nan` and `inf` are rejected. The config file must belong to you and must not be writable by
your group or by others, and may be at most 1 MB; otherwise staggerd reports the problem
under **Show Config Errors** and runs on the built-in defaults.

Criteria: `app` (also `class`) matches the application name, `title` matches the window title,
and `app_id` matches the bundle identifier, for example `com.apple.Safari`. All criteria are
regular expressions.

Modifier names: `alt`/`option`/`Mod1`, `cmd`/`command`/`super`/`Mod4`, `ctrl`/`control`, `shift`.
Key names: letters, digits, `Return`, `space`, `Tab`, `Escape`, `BackSpace`, `Delete`,
`Left`/`Right`/`Up`/`Down`, `minus`, `equal`, `bracketleft`, `bracketright`, `semicolon`,
`apostrophe`, `grave`, `backslash`, `comma`, `period`, `slash`, `Home`, `End`, `Prior`, `Next`, `F1`–`F12`.
Keys refer to physical positions on a US (ANSI) layout.

`remap` changes what a physical key sends, for every app, using the same HID key mapping as
`hidutil property --set UserKeyMapping`. It needs no extra permission and works for keys that a
hotkey can't capture well, such as Caps Lock. staggerd applies the remaps at startup and on reload,
and clears them when it exits. If it crashes, they stay until you reboot or start it again. When
the config has no `remap` lines, staggerd leaves the system's key mapping alone. A later `remap` for
the same key replaces an earlier one. Remap key names are the bindsym names, plus `capslock`, `fn`,
`F13`–`F24`, `insert`, `menu`, `section` (the key left of 1 on ISO keyboards) and modifier keys:
`ctrl`, `shift`, `alt`/`option`, `cmd` (left side) and `rctrl`, `rshift`, `ralt`, `rcmd`.
You can also give a raw HID usage, such as `0x700000039`.

## Commands

You can use commands in `bindsym` lines or send them with `staggerd-msg`:

```
focus left|right|up|down|parent|child|mode_toggle|floating|tiling
focus output left|right|up|down|next|prev|<n>
move left|right|up|down [N px]
move [container|window] [to] workspace [number] <name>|next|prev|back_and_forth
move [container|window] [to] output left|right|next|prev
move workspace to output left|right|next|prev|<n>
move position center
workspace [number] <name> | next | prev | back_and_forth
split h|v|toggle
layout splith|splitv|stacking|tabbed|default|toggle|toggle split|toggle all
fullscreen [enable|disable|toggle]
floating enable|disable|toggle
resize grow|shrink width|height [N px] [or N ppt]
balance
kill
mode "<name>"
exec <shell command>
lock                      # lock the screen now, like Ctrl+Cmd+Q
launcher [apps|commands|all]
reload | restart | exit
get_workspaces | get_tree | get_version
```

Separate commands with `;` or `,` to run them in a chain, for example
`staggerd-msg 'move container to workspace 3; workspace 3'`.

## Security and permissions

staggerd holds the Accessibility permission, which lets a program read and control every app.
The design goal is that nothing else on the machine can borrow it.

**What it asks for**

Accessibility, and nothing else: no Automation, Input Monitoring, Screen Recording, Full Disk
Access, network access or root. The app is signed with no entitlements.

Accessibility is a broad permission, and macOS says so when it asks: an app that holds it
can read and control every other app and see and send keystrokes. macOS offers nothing
narrower for moving another app's windows, so every window manager needs it. What staggerd
does with it is narrower than what it allows: it moves, resizes, focuses and closes windows
and compares key presses with your bindings. That difference is a matter of trusting this
code, which is why the rest of this section is about keeping the grant from anything else.

**How the grant is kept to staggerd**

- **Commands run without it.** Programs started by `exec`, by the launcher or through
  `staggerd-msg` are started with staggerd's "responsibility" disclaimed, so macOS judges
  them by their own identity. They do not get to send keystrokes or read windows just
  because staggerd may. There is no flag to turn this off, in the config or anywhere else.
  A consequence: `osascript` lines that drive another app no longer work from the config.
  For the common cases there are permission-free replacements: `exec open -a Terminal ~`
  for a terminal window and the built-in `lock` command for locking the screen.
- **Hardened runtime.** macOS refuses to load foreign libraries into staggerd
  (`DYLD_INSERT_LIBRARIES`) or let other processes attach to it.
- **Private IPC socket.** The socket lives in your per-user temporary directory
  (`$(getconf DARWIN_USER_TEMP_DIR)io.github.staggerd/`, mode 0700), not in `/tmp`. The
  socket is created 0600, and both ends check that the other end runs as you. Commands are
  limited to 64 KB, and a stalled or vanished client cannot block or kill the server.
- **Keys.** The event tap gets key-down events only, compares them with your bindings and
  stores or logs nothing. Mouse movement is tapped only while `focus_follows_mouse` is on.
- **Untrusted text.** Window titles and app names come from other programs. They are stripped
  of control characters before they reach the log or `staggerd-msg` output (no terminal
  escape sequences), window titles are not logged at all, and the log file is created 0600.
  `for_window` patterns are matched against at most 512 characters and with a time limit.
- **Shell.** Program names picked in the launcher are quoted before they reach `/bin/sh`.

**What it does not protect against**

- Your config file is trusted: whoever can edit it can bind keys and run commands as you
  (though never with staggerd's Accessibility grant). staggerd refuses a config that someone
  else owns or may write to, but a program already running as you can edit it, as it can
  your shell profile.
- `exec` over the socket is by design (it is what `staggerd-msg exec …` does). It is limited
  to processes running as you and never carries staggerd's permissions.
- staggerd uses a few private system calls: `_AXUIElementGetWindow` and two SkyLight focus
  calls, as other macOS window managers do; the call that starts commands without
  permissions; and the loginwindow call behind `lock`. Apple may change them in a macOS
  update. All but the first are looked up at runtime, and if the permission-dropping call
  is missing, `exec` refuses to run commands instead of running them with the grant.
- The app is signed ad hoc, not with a Developer ID, so its identity is its exact binary:
  every rebuild needs the Accessibility switch turned on again.

## Testing

```sh
swift test                                   # unit tests and fuzz tests, a few seconds
STAGGERD_FUZZ_SCALE=20 swift test            # 20 times as many fuzz cases
STAGGERD_FUZZ_SEED=12345 swift test          # another deterministic seed
```

The tests need only the Command Line Tools (they use Swift Testing, not XCTest). They run
headless: no window is moved, your config and key mapping are not touched, and the IPC tests
use a scratch socket, so they are safe to run while staggerd is running.

The fuzz tests cover the command tokenizer, the config parser, key and color parsing, window
criteria, the text sanitizers, shell quoting, the launcher's matching, raw bytes sent to the
IPC socket, and random command sequences against a window manager with invented windows,
checking after every step that the window tree is still consistent. Apple's toolchain has no
libFuzzer, so these are seeded random and mutation-based tests rather than coverage-guided.

## How it works

macOS offers no public API for managing windows or Spaces, so staggerd does the following:

- It uses the **Accessibility API** to discover, move, resize, focus and close windows. This is why it
  needs the Accessibility permission.
- It keeps an i3-style **tree** (workspaces → split/tabbed/stacked containers → windows) and
  lays it out again after every change.
- It **emulates workspaces** by parking the windows of hidden workspaces in a screen corner, with
  1 px still on screen. This is the approach AeroSpace uses. Real macOS Spaces cannot be
  controlled without disabling SIP.
- It captures **global hotkeys** with a `CGEventTap`. Only the combinations you bind are swallowed.
- It **focuses windows** through the private SkyLight calls that yabai and AeroSpace also use,
  because `NSRunningApplication.activate` is unreliable on recent macOS versions. If those calls
  are missing, it falls back to the public API.

## Troubleshooting

- **A key binding with `osascript` stopped working.** Commands do not get staggerd's
  permissions, so scripting another app (`tell application …`) is likely to be blocked by
  macOS. staggerd lists such lines under **Show Config Errors**. Use a
  command that needs no permission: `exec open -a Terminal ~` opens a Terminal window, and the
  built-in `lock` locks the screen. See [Security and permissions](#security-and-permissions).
- **Nothing happens.** Check the log: `tail -f ~/Library/Logs/staggerd.log`. If it says it is waiting
  for Accessibility permission, enable staggerd in Privacy & Security → Accessibility. If you just
  rebuilt staggerd, remove the old entry and add it again.
- **Hotkeys don't work.** Make sure Accessibility is granted, and that "Secure Keyboard Entry" in
  Terminal or iTerm is off, because it blocks event taps. Another app (Raycast, Alfred, BetterTouchTool)
  may also be using the same shortcut.
- **A window should float.** Add a rule, then reload. For example: `for_window [app="Zoom"] floating enable`.
  Run `staggerd-msg get_tree` to see the application names and titles that staggerd sees.
- **A window is lost off-screen.** Run `staggerd-msg exit`. All parked windows are moved back to
  the main screen. Restart staggerd afterwards.
- **Some apps don't fill their tile.** Some apps (System Settings, some Electron apps) enforce
  minimum or fixed sizes. Make them float with a `for_window` rule.
- **Mission Control / native fullscreen.** Windows in native macOS fullscreen (the green button)
  live in their own Space and are not managed while they are fullscreen. Use `$mod+f` instead.

## Project layout

```
Package.swift            Swift package manifest
Sources/staggerd/
  main.swift             entry point, CLI (msg / --check-config / ...), app delegate
  WindowManager.swift    state, window discovery, focus, workspaces, mouse handling
  Layout.swift           tiling layout, hiding/showing workspaces
  Commands.swift         i3 command interpreter, move/split/resize algorithms
  Tree.swift             tree model: Workspace / Container / WindowNode / ManagedWindow
  Config.swift           config parser and default config
  Parsing.swift          tokenizer, key map, window criteria
  Keyboard.swift         CGEventTap hotkeys
  KeyRemap.swift         HID-level key remapping (remap directive)
  AX.swift               Accessibility API helpers and observers
  SkyLight.swift         reliable window focusing
  Overlays.swift         focus border and tab bars
  Launcher.swift         dmenu-style application runner
  StatusBar.swift        menu bar item
  IPC.swift              Unix socket server and staggerd-msg client
  Spawn.swift            starts exec commands without staggerd's permissions
  Lock.swift             the lock command
  Util.swift             logging, text sanitizers, coordinate helpers
Tests/staggerdTests/     unit and fuzz tests (swift test)
install.sh / uninstall.sh
```
