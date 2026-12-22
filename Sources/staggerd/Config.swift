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

    /// The config is compiled in (BuiltinConfig.swift). No file is read and nothing in the
    /// environment selects one, so there is no file another program can edit to give a
    /// running staggerd new bindings or `exec` lines. Changing the config takes a rebuild.
    static func load() -> Config {
        let c = Config()
        c.parse(builtIn)
        for e in c.errors { logMsg("config:", e) }
        return c
    }

    static let maxVariableLength = 4096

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

    /// An osascript line that drives another app fails without a word, because commands run
    /// without staggerd's permissions. Say so where it will be seen (Show Config Errors,
    /// --check-config) instead of staying silent.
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
}
