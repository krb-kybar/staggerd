import AppKit

final class Config {
    var modes: [String: [KeyBinding]] = ["default": []]
    var innerGap: CGFloat = 8
    var outerGap: CGFloat = 8
    var borderWidth: CGFloat = 3
    var borderRadius: CGFloat = 10
    var tabHeight: CGFloat = 24
    var focusedBorderColor = NSColor(hex: "#5294e2")!
    var tabActiveColor = NSColor(hex: "#285577")!
    var tabActiveTextColor = NSColor(hex: "#ffffff")!
    var tabInactiveColor = NSColor(hex: "#222222")!
    var tabInactiveTextColor = NSColor(hex: "#888888")!
    var focusFollowsMouse = false
    var mouseFollowsFocus = false
    var autoBackAndForth = false
    var defaultLayout: Layout = .splith
    var floatingRules: [(WindowCriteria, Bool)] = []
    var assignRules: [(WindowCriteria, String)] = []
    var startupExecs: [String] = []
    var alwaysExecs: [String] = []
    var keyRemaps: [KeyRemap] = []
    var errors: [String] = []

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/staggerd")
    }

    static var path: URL {
        if let custom = ProcessInfo.processInfo.environment["STAGGERD_CONFIG"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return directory.appendingPathComponent("config")
    }

    /// Loads ~/.config/staggerd/config, writing the default config there on first run.
    static func load() -> Config {
        let fm = FileManager.default
        let url = path
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try defaultConfig.write(to: url, atomically: true, encoding: .utf8)
                // Not left to the umask: read() below refuses a group- or world-writable file.
                chmod(url.path, 0o644)
                logMsg("wrote default config to", url.path)
            } catch {
                logMsg("could not write default config:", error)
            }
        }
        let c = Config()
        switch read(url) {
        case .success(let text):
            c.parse(text)
        case .failure(let problem):
            // The config can run shell commands, so a file that someone else can change is
            // not loaded at all. The built-in defaults keep the keyboard usable meanwhile.
            c.parse(defaultConfig)
            c.errors.insert("\(url.path): \(problem.reason) Using the built-in defaults instead.", at: 0)
        }
        for e in c.errors { logMsg("config:", e) }
        return c
    }

    struct Refused: Error {
        let reason: String
    }

    static let maxFileBytes = 1 << 20
    static let maxVariableLength = 4096

    /// Reads the config, refusing a file that another user owns or may write to (symlinks
    /// are followed; what counts is the file that would actually be read).
    static func read(_ url: URL) -> Result<String, Refused> {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return .failure(Refused(reason: "cannot be opened.")) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return .failure(Refused(reason: "is not a regular file."))
        }
        // Root may own it (a read-only file managed by Nix, for example): root needs no
        // config file to do harm.
        guard st.st_uid == getuid() || st.st_uid == 0 else {
            return .failure(Refused(reason: "belongs to another user."))
        }
        guard st.st_mode & 0o022 == 0 else {
            return .failure(Refused(reason: "is writable by other users (fix with: chmod go-w)."))
        }
        guard st.st_size <= off_t(maxFileBytes) else {
            return .failure(Refused(reason: "is larger than 1 MB."))
        }
        guard let bytes = IPCPaths.readAll(fd, limit: maxFileBytes) else {
            return .failure(Refused(reason: "cannot be read."))
        }
        return .success(String(decoding: bytes, as: UTF8.self))
    }

    func floatingRule(for w: ManagedWindow) -> Bool? {
        floatingRules.first { $0.0.matches(w) }?.1
    }

    func assignment(for w: ManagedWindow) -> String? {
        assignRules.first { $0.0.matches(w) }?.1
    }

    private static func boolValue(_ s: String?) -> Bool {
        guard let s = s?.lowercased() else { return false }
        return ["yes", "true", "on", "enable", "1"].contains(s)
    }

    /// Configs written by earlier versions open the terminal with osascript, and that fails
    /// without a word now that commands run without staggerd's permissions. Say so where
    /// the user will see it (Show Config Errors, --check-config) instead of staying silent.
    private func noteAppScripting(_ command: String, _ lineNo: Int) {
        guard command.contains("osascript"),
              command.range(of: #"tell\s+app"#, options: .regularExpression) != nil else { return }
        errors.append("line \(lineNo): this osascript command scripts another app. Commands run without "
            + "staggerd's permissions, so macOS is likely to block it. Use 'exec open -a Terminal ~' for a "
            + "terminal or the built-in 'lock' to lock the screen.")
    }

    func parse(_ text: String) {
        var vars: [(String, String)] = []
        var currentMode = "default"
        var skippingBlock = false
        var lineNo = 0

        func substitute(_ s: String) -> String {
            var out = s
            for (k, v) in vars { out = out.replacingOccurrences(of: k, with: v) }
            return out
        }

        for rawLine in text.components(separatedBy: .newlines) {
            lineNo += 1
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            if skippingBlock {
                if trimmed == "}" { skippingBlock = false }
                continue
            }

            // "set $name value" – substitute only in the value.
            if trimmed.hasPrefix("set ") {
                let toks = CommandParser.tokenize(trimmed)
                guard toks.count >= 3, toks[1].hasPrefix("$") else {
                    errors.append("line \(lineNo): expected 'set $name value'")
                    continue
                }
                let value = substitute(CommandParser.remainder(trimmed, after: 2))
                // Variables that refer to variables could otherwise grow without bound.
                guard value.utf8.count <= Config.maxVariableLength, toks[1].count > 1 else {
                    errors.append("line \(lineNo): variable \(toks[1]) is empty-named or its value is too long")
                    continue
                }
                vars.removeAll { $0.0 == toks[1] }
                vars.append((toks[1], value))
                vars.sort { $0.0.count > $1.0.count }
                continue
            }

            let line = substitute(trimmed)
            guard line.utf8.count <= 4 * Config.maxVariableLength else {
                errors.append("line \(lineNo): line too long")
                continue
            }
            let tokens = CommandParser.tokenize(line)
            guard let head = tokens.first else { continue }
            let arg1 = tokens.count > 1 ? tokens[1].lowercased() : nil

            switch head.lowercased() {
            case "bindsym":
                var idx = 1
                while idx < tokens.count, tokens[idx].hasPrefix("--") { idx += 1 }
                guard idx + 1 < tokens.count else {
                    errors.append("line \(lineNo): bindsym needs a key and a command")
                    continue
                }
                guard let parsed = KeyMap.parseCombo(tokens[idx]) else {
                    errors.append("line \(lineNo): unknown key or modifier in '\(tokens[idx])'")
                    continue
                }
                let command = CommandParser.remainder(line, after: idx + 1)
                modes[currentMode, default: []].append(KeyBinding(modifiers: parsed.0, keyCode: parsed.1, command: command))
                noteAppScripting(command, lineNo)

            case "mode":
                let rest = tokens.dropFirst().filter { !$0.hasPrefix("--") }
                guard rest.count >= 2, rest.last == "{" else {
                    errors.append("line \(lineNo): expected 'mode \"name\" {'")
                    continue
                }
                currentMode = rest.first!
                if modes[currentMode] == nil { modes[currentMode] = [] }

            case "}":
                currentMode = "default"

            case "bar":
                if tokens.last == "{" { skippingBlock = true }

            case "gaps":
                guard tokens.count >= 2 else { continue }
                if let v = Sanitize.number(tokens[1], in: 0...500) {
                    innerGap = v; outerGap = v
                } else if tokens.count >= 3, let v = Sanitize.number(tokens[2], in: 0...500) {
                    switch arg1 ?? "" {
                    case "inner": innerGap = v
                    case "outer", "horizontal", "vertical", "top", "bottom", "left", "right": outerGap = v
                    default: errors.append("line \(lineNo): unknown gaps type")
                    }
                } else {
                    errors.append("line \(lineNo): gaps needs a number")
                }

            case "default_border", "new_window":
                if arg1 == "none" {
                    borderWidth = 0
                } else if tokens.count >= 3, let v = Sanitize.number(tokens[2], in: 0...100) {
                    borderWidth = v
                }

            case "border_radius":
                if let a = arg1, let v = Sanitize.number(a, in: 0...200) { borderRadius = v }

            case "tab_height":
                if let a = arg1, let v = Sanitize.number(a, in: 12...200) { tabHeight = v }

            case "client.focused":
                // border background text indicator child_border
                if tokens.count >= 2, let c = NSColor(hex: tokens[tokens.count >= 6 ? 5 : 1]) { focusedBorderColor = c }
                if tokens.count >= 3, let c = NSColor(hex: tokens[2]) { tabActiveColor = c }
                if tokens.count >= 4, let c = NSColor(hex: tokens[3]) { tabActiveTextColor = c }

            case "client.unfocused":
                if tokens.count >= 3, let c = NSColor(hex: tokens[2]) { tabInactiveColor = c }
                if tokens.count >= 4, let c = NSColor(hex: tokens[3]) { tabInactiveTextColor = c }

            case "focus_follows_mouse":
                focusFollowsMouse = Config.boolValue(arg1)

            case "mouse_warping":
                mouseFollowsFocus = (arg1 ?? "none") != "none"

            case "workspace_auto_back_and_forth":
                autoBackAndForth = Config.boolValue(arg1)

            case "workspace_layout":
                switch arg1 ?? "" {
                case "stacking", "stacked": defaultLayout = .stacked
                case "tabbed": defaultLayout = .tabbed
                case "splitv": defaultLayout = .splitv
                default: defaultLayout = .splith
                }

            case "for_window":
                guard let parsed = WindowCriteria.parseBracketed(line) else {
                    errors.append("line \(lineNo): could not parse criteria")
                    continue
                }
                let cmd = parsed.1.lowercased()
                if cmd.contains("floating enable") {
                    floatingRules.append((parsed.0, true))
                } else if cmd.contains("floating disable") {
                    floatingRules.append((parsed.0, false))
                } else {
                    errors.append("line \(lineNo): for_window only supports 'floating enable|disable'")
                }

            case "assign":
                guard let parsed = WindowCriteria.parseBracketed(line) else {
                    errors.append("line \(lineNo): could not parse criteria")
                    continue
                }
                let target = CommandParser.tokenize(parsed.1.replacingOccurrences(of: "→", with: " "))
                    .filter { !["workspace", "number", "→"].contains($0.lowercased()) }
                    .joined(separator: " ")
                if let name = Sanitize.workspaceName(target) {
                    assignRules.append((parsed.0, name))
                } else {
                    errors.append("line \(lineNo): assign needs a workspace")
                }

            case "exec", "exec_always":
                let cmd = Spawner.command(fromExecArguments: CommandParser.remainder(line, after: 1))
                noteAppScripting(cmd, lineNo)
                if head.lowercased() == "exec" { startupExecs.append(cmd) } else { alwaysExecs.append(cmd) }

            case "remap":
                guard tokens.count == 3 else {
                    errors.append("line \(lineNo): expected 'remap <from-key> <to-key>'")
                    continue
                }
                guard let from = KeyRemap.usage(named: tokens[1]), let to = KeyRemap.usage(named: tokens[2]) else {
                    let bad = KeyRemap.usage(named: tokens[1]) == nil ? tokens[1] : tokens[2]
                    errors.append("line \(lineNo): unknown key '\(bad)' in remap")
                    continue
                }
                keyRemaps.removeAll { $0.from == from }
                keyRemaps.append(KeyRemap(from: from, to: to))

            case "font", "floating_modifier", "focus_wrapping", "hide_edge_borders", "force_focus_wrapping",
                 "default_floating_border", "client.focused_inactive", "client.urgent", "client.placeholder",
                 "client.background", "title_align", "focus_on_window_activation", "smart_gaps", "smart_borders",
                 "popup_during_fullscreen", "workspace":
                break // accepted for i3 compatibility, not used

            default:
                errors.append("line \(lineNo): unknown directive '\(head)'")
            }
        }
    }

    static let defaultConfig = """
# staggerd configuration (a subset of the i3 config format)
# Location: ~/.config/staggerd/config
# Reload after editing with $mod+Shift+c  (or: staggerd-msg reload)
#
# Modifiers: alt / option / Mod1,  cmd / command / super / Mod4,  ctrl / control,  shift

set $mod alt

# Terminal opened by $mod+Return.
#   iTerm2:    set $term open -na iTerm
#   Alacritty: set $term open -na Alacritty
#   Kitty:     set $term open -na kitty
# The default opens a new Terminal window without scripting Terminal, so no Automation
# permission is involved.
set $term open -a Terminal ~

# ------------------------------------------------------------------ appearance
gaps inner 8
gaps outer 8

# Border drawn around the focused window: "default_border pixel N" or "default_border none"
default_border pixel 3
border_radius 10
tab_height 24

#                 border  background text    indicator child_border
client.focused    #4c7899 #285577    #ffffff #2e9ef4   #5294e2
client.unfocused  #333333 #222222    #888888 #292d2e   #222222

# ------------------------------------------------------------------ behaviour
focus_follows_mouse no
# "output" moves the mouse pointer to the window that gets focus via the keyboard
mouse_warping none
workspace_auto_back_and_forth no
# default | stacking | tabbed
workspace_layout default

# ------------------------------------------------------------------ window rules
# Criteria: app="regex" (application name), title="regex", app_id="regex" (bundle identifier)
for_window [app="System Settings"] floating enable
for_window [app="System Information"] floating enable
for_window [app="Calculator"] floating enable
for_window [app="Archive Utility"] floating enable
for_window [app="Installer"] floating enable
for_window [title="Picture[- ]in[- ]Picture"] floating enable

# Always open an application on a given workspace
# assign [app="Slack"] 9
# assign [app="Spotify"] 10

# Remap keys system-wide while staggerd runs (cleared when it exits), e.g.
# remap capslock escape
# remap capslock f10

# Commands run once at startup (exec) or on every reload (exec_always)
# exec open -a "Safari"
#
# Commands are started WITHOUT staggerd's Accessibility permission, so they cannot send
# keystrokes or control other apps on staggerd's behalf (osascript "System Events" tricks
# will not work here). To lock the screen, use the built-in command below.

# ------------------------------------------------------------------ key bindings
bindsym $mod+Return exec $term

# dmenu-style runner: type to filter, Tab/arrows to select, Return to launch,
# Shift+Return to run the typed text as a shell command, Escape to cancel.
# "launcher apps" lists applications, "launcher commands" lists programs on $PATH
# (like dmenu_run), "launcher all" lists both.
bindsym $mod+d launcher apps
bindsym $mod+Shift+q kill

# change focus
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right

# move the focused window
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

# where the next window opens
bindsym $mod+b split h
bindsym $mod+v split v

bindsym $mod+f fullscreen toggle

# container layout
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split

# floating
bindsym $mod+Shift+space floating toggle
bindsym $mod+space focus mode_toggle

# containers
bindsym $mod+a focus parent
bindsym $mod+Shift+a focus child
bindsym $mod+Shift+b balance

# workspaces
bindsym $mod+1 workspace number 1
bindsym $mod+2 workspace number 2
bindsym $mod+3 workspace number 3
bindsym $mod+4 workspace number 4
bindsym $mod+5 workspace number 5
bindsym $mod+6 workspace number 6
bindsym $mod+7 workspace number 7
bindsym $mod+8 workspace number 8
bindsym $mod+9 workspace number 9
bindsym $mod+0 workspace number 10

bindsym $mod+Shift+1 move container to workspace number 1
bindsym $mod+Shift+2 move container to workspace number 2
bindsym $mod+Shift+3 move container to workspace number 3
bindsym $mod+Shift+4 move container to workspace number 4
bindsym $mod+Shift+5 move container to workspace number 5
bindsym $mod+Shift+6 move container to workspace number 6
bindsym $mod+Shift+7 move container to workspace number 7
bindsym $mod+Shift+8 move container to workspace number 8
bindsym $mod+Shift+9 move container to workspace number 9
bindsym $mod+Shift+0 move container to workspace number 10

bindsym $mod+Tab workspace back_and_forth
bindsym $mod+Ctrl+Right workspace next
bindsym $mod+Ctrl+Left workspace prev

# multiple monitors
bindsym $mod+period focus output next
bindsym $mod+Shift+period move workspace to output next

# staggerd itself
bindsym $mod+Shift+c reload
bindsym $mod+Shift+r restart
bindsym $mod+Shift+e exit
# lock the screen now (like Ctrl+Cmd+Q); needs no extra permission
bindsym $mod+Shift+x lock

# resize mode
bindsym $mod+r mode "resize"
mode "resize" {
    bindsym h resize shrink width 10 px or 5 ppt
    bindsym j resize grow height 10 px or 5 ppt
    bindsym k resize shrink height 10 px or 5 ppt
    bindsym l resize grow width 10 px or 5 ppt
    bindsym Left resize shrink width 10 px or 5 ppt
    bindsym Down resize grow height 10 px or 5 ppt
    bindsym Up resize shrink height 10 px or 5 ppt
    bindsym Right resize grow width 10 px or 5 ppt

    bindsym Return mode "default"
    bindsym Escape mode "default"
    bindsym $mod+r mode "default"
}
"""
}
