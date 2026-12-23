# staggerd

An i3-style tiling window manager for macOS, written in Swift with no third-party dependencies.

It uses i3's tree model (split, tabbed and stacked containers), i3 commands and an i3-like
config. The config is compiled into the binary: staggerd reads no config file and opens no
socket, so no other program can give it commands.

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
- A dmenu-style **launcher** (`$mod+i`) for applications and `$PATH` commands
- `assign` rules, plus `exec` / `exec_always` to run commands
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
   # or
   ./install.sh --here             # installs staggerd.app into the current directory instead
   ```

   `--here` means the directory you run the command from, so `cd ~/Tools && /path/to/install.sh --here`
   creates `~/Tools/staggerd.app`. It can be combined with `--launch-at-login`. Use that path
   wherever this README says `~/Applications/staggerd.app`, and don't move the app afterwards:
   the `~/.local/bin` link and the LaunchAgent point to it.

   The script does the following:
   - builds a release binary (`--test` runs the unit and fuzz tests first)
   - wraps it in `~/Applications/staggerd.app` (a menu bar app without a Dock icon)
   - signs the app ad hoc with the hardened runtime
   - checks the built-in config and links `staggerd` into `~/.local/bin`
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

4. **Recommended macOS settings** (System Settings → Desktop & Dock):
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
./uninstall.sh          # add --here if you installed with --here; run it from the same directory
```

Your windows are restored and the app, the LaunchAgent, the symlink and staggerd's permission
entries are removed.

### Starting and stopping

```sh
open ~/Applications/staggerd.app     # start
pkill -TERM -x staggerd              # quit (or use the menu bar item → Quit, or Cmd+Shift+E)
```

Quitting any of these ways restores your windows first. If you installed with
`--launch-at-login`, launchd restarts staggerd if it crashes; quitting stops it for real until
you next log in.

## Key bindings

`$mod` is **Command**. The bindings follow i3's defaults, with a few moved so that Cmd+V,
Cmd+F, Cmd+W and Cmd+R keep their usual meaning. `focus parent` is not bound, so Cmd+A does too.

| Keys | Action |
|---|---|
| `$mod+i` | Launcher: type to filter, Tab/arrows to select, Return to open (a program name may be followed by arguments; nothing happens without a match), Shift+Return to run the typed text as a shell command, Esc to cancel |
| `$mod+Shift+q` | Close the focused window (or container) |
| `$mod+h/j/k/l` or arrows | Move focus left/down/up/right |
| `$mod+Shift+h/j/k/l` or arrows | Move the window |
| `$mod+d` | Make the next window open below |
| `$mod+e` | Toggle split orientation |
| `$mod+s` | Stacked layout |
| `$mod+Shift+d` | Fullscreen toggle |
| `$mod+Shift+space` | Floating toggle |
| `$mod+space` | Switch focus between tiling and floating windows (takes Cmd+Space from Spotlight) |
| `$mod+1..0` | Switch to workspace 1..10 |
| `$mod+Shift+1..0` | Move the window to workspace 1..10 |
| `Option+Shift+1..3` | Move the workspace to monitor 1..3 (numbered left to right) |
| `$mod+u` | Lock the screen |
| `$mod+Shift+c` | Re-apply the config (`exec_always` lines and key remaps) |
| `$mod+Shift+r` | Restart (re-apply the config and rescan windows) |
| `$mod+Shift+e` | Quit staggerd after a confirmation dialog, restoring all windows |

Caps Lock is remapped to F10 while staggerd runs. There is no resize mode: drag the edge
between two windows instead.

**Known conflicts.** staggerd takes over every key it binds, so these macOS shortcuts do not
work while it runs:

- `cmd+space`: Spotlight. Give Spotlight another shortcut in System Settings → Keyboard →
  Keyboard Shortcuts.
- `cmd+s` (save), `cmd+e`, `cmd+i` (italic, Get Info), `cmd+h` (hide),
  `cmd+d`, `cmd+u`, `cmd+1–0` (switch tabs).

## Configuration

The config lives in `Sources/staggerd/BuiltinConfig.swift` and is compiled into the binary.
To change a binding, edit that file and run `./install.sh` again (it refuses to install a
config with errors), then turn the Accessibility switch back on, as after any rebuild.
`staggerd --print-config` prints the config of the installed build and `staggerd --check-config`
checks it.

There is deliberately no config file: `~/.config/staggerd/config` and `STAGGERD_CONFIG` are
not read. A file would let any program that runs as you add key bindings and `exec` lines.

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
exec_always <shell command>     # at startup and on every `reload`
```

Numbers are clamped to sane ranges (gaps 0–500, border 0–100, radius 0–200, tab height 12–200);
`nan` and `inf` are rejected. Errors are listed by `staggerd --check-config` and under
**Show Config Errors** in the menu bar.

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

Holding a key down repeats only `focus` and `move` in a direction and `resize`; every other
command runs once per key press.

Commands are used in `bindsym` lines. Nothing outside staggerd can send one:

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
lock                      # lock the screen now, like Ctrl+Cmd+Q; warns if it did not lock
launcher [apps|commands|all]
reload | restart | exit
```

Separate commands with `;` or `,` to run them in a chain, for example
`bindsym $mod+Shift+3 move container to workspace 3; workspace 3`. This also applies to
`exec`: quote a shell command that contains `;` or `,`.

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

- **No way in from outside.** staggerd has no IPC socket and reads no config file. Commands
  come only from the key bindings compiled into the binary, the launcher and the menu bar,
  so a program running as you cannot ask staggerd to move or close windows, list window
  titles or run a command. Its only file besides the log is a lock file that keeps a second
  instance from starting (`$(getconf DARWIN_USER_TEMP_DIR)io.github.staggerd/`, mode 0700).
- **Commands run without it.** Programs started by `exec` or by the launcher are started
  with staggerd's "responsibility" disclaimed, so macOS judges them by their own identity.
  They do not get to send keystrokes or read windows just because staggerd may. There is no
  flag to turn this off. A consequence: `osascript` lines that drive another app do not work
  from the config. For the common cases there are permission-free replacements:
  `exec open -a Terminal ~` for a terminal window and the built-in `lock` command.
- **Hardened runtime.** macOS refuses to load foreign libraries into staggerd
  (`DYLD_INSERT_LIBRARIES`) or let other processes attach to it.
- **Keys.** The event tap gets key-down events only, compares them with your bindings and
  logs nothing. Keys typed between pressing the launcher key and the launcher opening are held
  in memory, for at most 3 seconds, so that they reach the launcher and not the app behind it. Mouse movement is tapped only while `focus_follows_mouse` is on.
- **Untrusted text.** Window titles and app names come from other programs. They are stripped
  of control characters before they are shown or used.
  `for_window` patterns are matched against at most 512 characters and with a time limit.
- **Log.** Window titles, app names, file paths, typed text and command lines are never logged.
  Windows appear by number only ("managing window #123"), and the log file is created 0600.
- **Shell.** Program names picked in the launcher are quoted before they reach `/bin/sh`.

**What it does not protect against**

- Programs that already run as you can still change what is on disk: they can edit the
  source before you rebuild, or replace the app in `~/Applications`. A replaced binary
  loses the Accessibility grant (macOS ties it to the exact binary), so you would be asked
  to grant it again; treat an unexpected request as a warning.
- Programs you start from the launcher or a binding run as you, with your files, as if
  started from a shell. They only lack staggerd's Accessibility grant.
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
headless: no window is moved, your key mapping is not touched, and the lock tests use a
scratch directory, so they are safe to run while staggerd is running.

The fuzz tests cover the command tokenizer, the config parser, key and color parsing, window
criteria, the text sanitizers, shell quoting, the launcher's matching, and random command sequences against a window manager with invented windows,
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
- **A window should float.** Add a rule to the config and reinstall. For example:
  `for_window [app="Zoom"] floating enable`. The application's name is the one shown in
  bold next to the Apple menu while it is in front.
- **A window is lost off-screen.** Quit staggerd (menu bar item → Quit). All parked windows are
  moved back to the main screen. Start staggerd again afterwards.
- **Some apps don't fill their tile.** Some apps (System Settings, some Electron apps) enforce
  minimum or fixed sizes. Make them float with a `for_window` rule.
- **Mission Control / native fullscreen.** Windows in native macOS fullscreen (the green button)
  live in their own Space and are not managed while they are fullscreen. Use `$mod+Shift+d` instead.

## Project layout

```
Package.swift            Swift package manifest
Sources/staggerd/
  main.swift             entry point, CLI (--check-config / ...), app delegate
  WindowManager.swift    state, window discovery, focus, workspaces, mouse handling
  Layout.swift           tiling layout, hiding/showing workspaces
  Commands.swift         i3 command interpreter, move/split/resize algorithms
  Tree.swift             tree model: Workspace / Container / WindowNode / ManagedWindow
  Config.swift           config parser
  BuiltinConfig.swift    the config itself, compiled in
  Parsing.swift          tokenizer, key map, window criteria
  Keyboard.swift         CGEventTap hotkeys
  KeyRemap.swift         HID-level key remapping (remap directive)
  AX.swift               Accessibility API helpers and observers
  SkyLight.swift         reliable window focusing
  Overlays.swift         focus border and tab bars
  Launcher.swift         dmenu-style application runner
  StatusBar.swift        menu bar item
  InstanceLock.swift     single-instance lock file
  Spawn.swift            starts exec commands without staggerd's permissions
  Lock.swift             the lock command
  Util.swift             logging, text sanitizers, coordinate helpers
Tests/staggerdTests/     unit and fuzz tests (swift test)
install.sh / uninstall.sh
```
