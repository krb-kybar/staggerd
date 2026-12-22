import AppKit

enum CommandParser {
    /// Splits on whitespace, honouring "double" and 'single' quotes. Each token comes with the
    /// index just past its end in the source string.
    static func tokenizeWithEnds(_ s: String) -> [(String, String.Index)] {
        var result: [(String, String.Index)] = []
        var current = ""
        var inToken = false
        var quote: Character?
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if let q = quote {
                if ch == q {
                    quote = nil
                } else if ch == "\\", s.index(after: i) < s.endIndex {
                    i = s.index(after: i)
                    current.append(s[i])
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                inToken = true
            } else if ch == " " || ch == "\t" {
                if inToken {
                    result.append((current, i))
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
            i = s.index(after: i)
        }
        if inToken { result.append((current, s.endIndex)) }
        return result
    }

    static func tokenize(_ s: String) -> [String] {
        tokenizeWithEnds(s).map { $0.0 }
    }

    /// The raw (unparsed, quotes kept) text that follows the first `n` tokens.
    static func remainder(_ s: String, after n: Int) -> String {
        let toks = tokenizeWithEnds(s)
        if n <= 0 { return s.trimmingCharacters(in: .whitespaces) }
        guard n < toks.count else { return "" }
        return String(s[toks[n - 1].1...]).trimmingCharacters(in: .whitespaces)
    }

    /// Splits a command chain on ';' and ',' outside quotes ("move container to workspace 2; workspace 2").
    static func splitChain(_ s: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for ch in s {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == ";" || ch == "," {
                parts.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

enum KeyMap {
    static let relevantModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    static let modifierNames: [String: CGEventFlags] = [
        "mod1": .maskAlternate, "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate,
        "mod4": .maskCommand, "cmd": .maskCommand, "command": .maskCommand, "super": .maskCommand,
        "ctrl": .maskControl, "control": .maskControl,
        "shift": .maskShift,
    ]

    /// macOS virtual key codes (physical ANSI positions).
    static let keyCodes: [String: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
        "7": 0x1A, "8": 0x1C, "0": 0x1D, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25,
        "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E,
        "equal": 0x18, "=": 0x18, "minus": 0x1B, "-": 0x1B,
        "bracketright": 0x1E, "]": 0x1E, "bracketleft": 0x21, "[": 0x21,
        "apostrophe": 0x27, "quote": 0x27, "'": 0x27,
        "semicolon": 0x29, ";": 0x29, "backslash": 0x2A, "\\": 0x2A,
        "comma": 0x2B, ",": 0x2B, "slash": 0x2C, "/": 0x2C, "period": 0x2F, ".": 0x2F,
        "grave": 0x32, "`": 0x32,
        "return": 0x24, "enter": 0x24, "kp_enter": 0x4C, "tab": 0x30, "space": 0x31,
        "backspace": 0x33, "escape": 0x35, "esc": 0x35, "delete": 0x75,
        "home": 0x73, "end": 0x77, "prior": 0x74, "page_up": 0x74, "pageup": 0x74,
        "next": 0x79, "page_down": 0x79, "pagedown": 0x79,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
        "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    ]

    static func parseCombo(_ combo: String) -> (CGEventFlags, UInt16)? {
        var parts = combo.components(separatedBy: "+")
        guard let keyName = parts.popLast(), !keyName.isEmpty else { return nil }
        var mods: CGEventFlags = []
        for p in parts {
            guard let m = modifierNames[p.lowercased()] else { return nil }
            mods.insert(m)
        }
        guard let code = keyCodes[keyName.lowercased()] else { return nil }
        return (mods, code)
    }
}

struct KeyBinding {
    let modifiers: CGEventFlags
    let keyCode: UInt16
    let command: String
}

/// i3-style criteria: [app="regex" title="regex" app_id="regex"]
struct WindowCriteria {
    var app: NSRegularExpression?
    var title: NSRegularExpression?
    var bundleID: NSRegularExpression?

    /// Titles come from other apps (a web page sets its own), and a pattern with nested
    /// quantifiers such as "(a+)+$" takes exponential time on the wrong title. Matching runs
    /// on the main thread, so it is bounded twice: only the start of the text is looked at,
    /// and a match that runs out of time counts as "no match".
    static let maxSubjectLength = 512
    static let matchTimeLimit: TimeInterval = 0.05

    static func bounded(_ re: NSRegularExpression, matches subject: String) -> Bool {
        let s = String(subject.prefix(maxSubjectLength))
        let deadline = Date().addingTimeInterval(matchTimeLimit)
        var matched = false
        re.enumerateMatches(in: s, options: .reportProgress, range: NSRange(s.startIndex..., in: s)) { result, _, stop in
            if result != nil {
                matched = true
                stop.pointee = true
            } else if Date() > deadline {
                stop.pointee = true
            }
        }
        return matched
    }

    func matches(_ w: ManagedWindow) -> Bool {
        matches(app: w.appName, title: w.title, bundleID: w.bundleID)
    }

    func matches(app appName: String, title windowTitle: String, bundleID id: String) -> Bool {
        func test(_ re: NSRegularExpression?, _ subject: String) -> Bool {
            guard let re else { return true }
            return WindowCriteria.bounded(re, matches: subject)
        }
        return test(app, appName) && test(title, windowTitle) && test(bundleID, id)
    }

    static func parse(_ s: String) -> WindowCriteria? {
        guard let re = try? NSRegularExpression(pattern: #"(\w+)\s*=\s*"([^"]*)""#) else { return nil }
        var c = WindowCriteria()
        var any = false
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let kr = Range(m.range(at: 1), in: s), let vr = Range(m.range(at: 2), in: s) else { continue }
            let key = s[kr].lowercased()
            guard ["app", "class", "instance", "app_name", "title", "app_id", "bundle", "bundle_id"].contains(key) else { continue }
            // A pattern that is refused (too long, or not a valid regex) refuses the whole
            // rule. Dropping just that criterion would leave a rule that matches more
            // windows than the one that was written.
            guard vr.upperBound.utf16Offset(in: s) - vr.lowerBound.utf16Offset(in: s) <= 512,
                  let rx = try? NSRegularExpression(pattern: String(s[vr])) else { return nil }
            switch key {
            case "title": c.title = rx
            case "app_id", "bundle", "bundle_id": c.bundleID = rx
            default: c.app = rx
            }
            any = true
        }
        return any ? c : nil
    }

    /// Parses "[criteria] rest-of-line" and returns both parts.
    static func parseBracketed(_ line: String) -> (WindowCriteria, String)? {
        guard let open = line.firstIndex(of: "[") else { return nil }
        // The closing bracket is the first one outside quotes: patterns may hold "[a-z]".
        var inQuotes = false
        var found: String.Index?
        for i in line[open...].indices {
            if line[i] == "\"" { inQuotes.toggle() } else if line[i] == "]" && !inQuotes { found = i; break }
        }
        guard let close = found else { return nil }
        let inside = String(line[line.index(after: open)..<close])
        let rest = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        guard let crit = parse(inside) else { return nil }
        return (crit, rest)
    }
}
