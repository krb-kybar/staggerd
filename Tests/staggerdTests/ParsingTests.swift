import AppKit
import Foundation
import Testing
@testable import staggerd

@Suite struct TokenizerTests {
    init() { _ = headless }

    @Test func splitsOnWhitespaceAndHonoursQuotes() {
        #expect(CommandParser.tokenize("move  container\tto workspace 2") == ["move", "container", "to", "workspace", "2"])
        #expect(CommandParser.tokenize(#"mode "resize mode" x"#) == ["mode", "resize mode", "x"])
        #expect(CommandParser.tokenize(#"a 'b c' "d \" e""#) == ["a", "b c", "d \" e"])
        #expect(CommandParser.tokenize("") == [])
        #expect(CommandParser.tokenize(#""unterminated"#) == ["unterminated"])
        #expect(CommandParser.tokenize(#""trailing backslash\"#) == ["trailing backslash\\"])
    }

    @Test func remainderKeepsTheRestVerbatim() {
        #expect(CommandParser.remainder(#"bindsym alt+x exec echo "a  b"; true"#, after: 2) == #"exec echo "a  b"; true"#)
        #expect(CommandParser.remainder("one", after: 1) == "")
        #expect(CommandParser.remainder("one two", after: 5) == "")
        #expect(CommandParser.remainder("  one two ", after: 0) == "one two")
    }

    @Test func chainsSplitOutsideQuotesOnly() {
        #expect(CommandParser.splitChain("workspace 2; focus left , kill") == ["workspace 2", "focus left", "kill"])
        #expect(CommandParser.splitChain(#"exec echo "a;b,c"; kill"#) == [#"exec echo "a;b,c""#, "kill"])
        #expect(CommandParser.splitChain(";;,, ;") == [])
    }

    @Test func fuzzTokenizer() {
        var rng = Fuzz.rng(1)
        for _ in 0..<(20_000 * Fuzz.scale) {
            let s = Fuzz.string(&rng)
            let tokens = CommandParser.tokenizeWithEnds(s)
            var previous = s.startIndex
            for (_, end) in tokens {
                #expect(end > previous || (end == previous && end == s.startIndex) || end == s.endIndex)
                #expect(end <= s.endIndex)
                previous = end
            }
            // Every suffix asked for is a real suffix of the input.
            for n in 0...(tokens.count + 1) {
                let rest = CommandParser.remainder(s, after: n)
                // Compared as bytes: trimming can leave a combining mark without its base.
                #expect(rest.isEmpty || Data(s.utf8).range(of: Data(rest.utf8)) != nil)
            }
            for part in CommandParser.splitChain(s) {
                #expect(!part.isEmpty)
                #expect(part == part.trimmingCharacters(in: .whitespaces))
            }
        }
    }
}

@Suite struct KeyTests {
    init() { _ = headless }

    @Test func combos() {
        let c = KeyMap.parseCombo("Mod1+Shift+q")
        #expect(c?.0 == [.maskAlternate, .maskShift])
        #expect(c?.1 == 0x0C)
        #expect(KeyMap.parseCombo("alt+") == nil)
        #expect(KeyMap.parseCombo("") == nil)
        #expect(KeyMap.parseCombo("bogus+q") == nil)
        #expect(KeyMap.parseCombo("alt+nosuchkey") == nil)
        #expect(KeyMap.parseCombo("+") == nil)
    }

    @Test func remapUsages() {
        #expect(KeyRemap.usage(named: "CapsLock") == 0x7_0000_0039)
        #expect(KeyRemap.usage(named: "0x700000039") == 0x7_0000_0039)
        #expect(KeyRemap.usage(named: "0x") == nil)
        #expect(KeyRemap.usage(named: "0x-1") == nil)
        #expect(KeyRemap.usage(named: "0xffffffffffffffffff") == nil)
        #expect(KeyRemap.usage(named: "nosuchkey") == nil)
    }

    @Test func fuzzKeysAndColors() {
        var rng = Fuzz.rng(2)
        for _ in 0..<(20_000 * Fuzz.scale) {
            let s = Fuzz.string(&rng, maxPieces: 4)
            _ = KeyMap.parseCombo(s)
            _ = KeyRemap.usage(named: s)
            if let color = NSColor(hex: s) {
                for v in [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent] {
                    #expect(v >= 0 && v <= 1)
                }
            }
        }
        #expect(NSColor(hex: "#12345") == nil)
        #expect(NSColor(hex: "#gggggg") == nil)
        #expect(NSColor(hex: "#11223344")?.alphaComponent == CGFloat(0x44) / 255)
    }
}

@Suite struct CriteriaTests {
    init() { _ = headless }

    @Test func parsesAndMatches() throws {
        let (c, rest) = try #require(WindowCriteria.parseBracketed(#"for_window [app="^Calc" title="x"] floating enable"#))
        #expect(rest == "floating enable")
        #expect(c.matches(app: "Calculator", title: "x", bundleID: ""))
        #expect(!c.matches(app: "Calculator", title: "y", bundleID: ""))
        #expect(!c.matches(app: "A Calculator", title: "x", bundleID: ""))
        #expect(WindowCriteria.parseBracketed("for_window app=x floating enable") == nil)
        #expect(WindowCriteria.parseBracketed(#"for_window [nosuch="x"] floating enable"#) == nil)
        #expect(WindowCriteria.parseBracketed(#"for_window [app="("] floating enable"#) == nil) // invalid regex
        #expect(WindowCriteria.parseBracketed(#"for_window [app="unterminated] floating enable"#) == nil)
        // One refused criterion refuses the rule; it must not quietly become "every Firefox window".
        let long = String(repeating: "a|", count: 300)
        #expect(WindowCriteria.parseBracketed("for_window [app=\"Firefox\" title=\"\(long)\"] floating enable") == nil)
        #expect(WindowCriteria.parseBracketed(#"for_window [app="Firefox" title="("] floating enable"#) == nil)
        #expect(WindowCriteria.parseBracketed(#"for_window [app="Firefox" nosuch="("] floating enable"#) != nil)
    }

    /// A character class inside the pattern used to end the criteria early, so this rule
    /// from the default config was silently rejected.
    @Test func bracketsInsideThePatternDoNotEndTheCriteria() throws {
        let (c, rest) = try #require(WindowCriteria.parseBracketed(#"for_window [title="Picture[- ]in[- ]Picture"] floating enable"#))
        #expect(rest == "floating enable")
        #expect(c.matches(app: "", title: "Picture-in-Picture", bundleID: ""))
        #expect(c.matches(app: "", title: "Picture in Picture", bundleID: ""))
        #expect(!c.matches(app: "", title: "Pictures", bundleID: ""))
    }

    @Test func longHostileTitlesAreCutBeforeMatching() throws {
        // A quadratic pattern: on the full 2 MB title this would take hours.
        let c = try #require(WindowCriteria.parse(#"title=".*.*=""#))
        let title = String(repeating: "x", count: 2_000_000)
        let start = Date()
        #expect(!c.matches(app: "", title: title, bundleID: ""))
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// Exponential backtracking: without the time limit this never returns.
    @Test func catastrophicPatternsGiveUpInsteadOfHanging() throws {
        let c = try #require(WindowCriteria.parse(#"title="(a+)+$""#))
        let start = Date()
        #expect(!c.matches(app: "", title: String(repeating: "a", count: 60) + "!", bundleID: ""))
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(c.matches(app: "", title: "aaaa", bundleID: ""))
    }

    @Test func fuzzCriteria() {
        var rng = Fuzz.rng(3)
        for _ in 0..<(5_000 * Fuzz.scale) {
            let line = "for_window [" + Fuzz.string(&rng) + "] " + Fuzz.string(&rng, maxPieces: 2)
            if let (c, _) = WindowCriteria.parseBracketed(Bool.random(using: &rng) ? line : Fuzz.mutate(line, &rng)) {
                _ = c.matches(app: Fuzz.string(&rng, maxPieces: 3), title: Fuzz.string(&rng, maxPieces: 3), bundleID: "a.b")
            }
        }
    }
}

@Suite struct SanitizeTests {
    init() { _ = headless }

    @Test func stripsEscapesAndNewlines() {
        #expect(Sanitize.line("ok\u{1B}[2J\u{7}\nFAKE LOG LINE\r\u{202E}x") == "ok[2JFAKE LOG LINEx")
        #expect(Sanitize.line("a\tb") == "a b")
        #expect(Sanitize.line(String(repeating: "x", count: 500)).count == 200)
        #expect(Sanitize.line("née 日本 👩‍💻") == "née 日本 👩‍💻")
        #expect(Sanitize.text("a\tb\r\nc\u{1B}[0m\n\t\u{301}d") == "a\tb\nc[0m\n\t\u{301}d")
    }

    @Test func numbersAreFiniteAndClamped() {
        #expect(Sanitize.number("nan", in: 0...10) == nil)
        #expect(Sanitize.number("inf", in: 0...10) == nil)
        #expect(Sanitize.number("-infinity", in: 0...10) == nil)
        #expect(Sanitize.number("1e999", in: 0...10) == nil)
        #expect(Sanitize.number("1e308", in: 0...10) == 10)
        #expect(Sanitize.number("-5", in: 0...10) == 0)
        #expect(Sanitize.number("2.5", in: 0...10) == 2.5)
        #expect(Sanitize.number("", in: 0...10) == nil)
        #expect(Sanitize.number("0x10", in: 0...100) == 16 || Sanitize.number("0x10", in: 0...100) == nil)
        #expect(Sanitize.number(String(repeating: "9", count: 400), in: 0...10) == nil)
    }

    @Test func workspaceNames() {
        #expect(Sanitize.workspaceName("  3: web ") == "3: web")
        #expect(Sanitize.workspaceName("\u{1B}\n\u{7}") == nil)
        #expect(Sanitize.workspaceName(String(repeating: "w", count: 10_000))?.count == 64)
    }

    @Test func fuzzSanitizers() {
        var rng = Fuzz.rng(4)
        for _ in 0..<(20_000 * Fuzz.scale) {
            let s = Fuzz.string(&rng)
            let line = Sanitize.line(s, maxLength: 50)
            #expect(!Fuzz.hasControlCharacters(line))
            #expect(line.unicodeScalars.filter { $0 != "\u{200D}" }.count <= 50)
            if let n = Sanitize.number(s, in: -3...7) { #expect(n.isFinite && n >= -3 && n <= 7) }
            if let name = Sanitize.workspaceName(s) { #expect(!name.isEmpty && name.count <= 64) }
        }
    }

    /// What /bin/sh would read back from a quoted string, by the rules of POSIX single
    /// quoting, or nil if the text is anything other than one fully quoted word. The fuzz
    /// test uses this model instead of a real shell: if quoting were broken, random input
    /// must not get the chance to run.
    static func shellReads(_ quoted: String) -> [UInt8]? {
        let bytes = Array(quoted.utf8)
        var out: [UInt8] = []
        var i = 0
        var inQuotes = false
        while i < bytes.count {
            let b = bytes[i]
            if inQuotes {
                if b == UInt8(ascii: "'") { inQuotes = false } else { out.append(b) }
                i += 1
            } else if b == UInt8(ascii: "'") {
                inQuotes = true
                i += 1
            } else if b == UInt8(ascii: "\\"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "'") {
                out.append(UInt8(ascii: "'"))
                i += 2
            } else {
                return nil // something outside quotes that the shell would interpret
            }
        }
        return inQuotes || bytes.isEmpty ? nil : out
    }

    @Test func fuzzShellQuoting() {
        #expect(Self.shellReads("'a'\\''b'") == Array("a'b".utf8))
        #expect(Self.shellReads("'a'; echo x") == nil)
        #expect(Self.shellReads("'open") == nil)
        var rng = Fuzz.rng(5)
        for _ in 0..<(20_000 * Fuzz.scale) {
            let input = Fuzz.string(&rng)
            #expect(Self.shellReads(Sanitize.shellQuote(input)) == Array(input.utf8),
                    "quoting changed \(input.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    /// The same through the real /bin/sh and the real spawner, for a fixed list whose worst
    /// case, were quoting broken, is a harmless echo.
    @Test func shellQuotingSurvivesTheShell() {
        // An apostrophe followed by a combining accent is one character to Swift but a quote
        // to sh: a character-based search-and-replace leaves it unescaped.
        let inputs = ["a'\u{301}; echo INJECTED; '\u{301}", "'\u{200D}'", "", "'", "''", "a'b", "$(echo INJECTED)",
                      "`echo INJECTED`", "x; echo INJECTED", "a\nb", "\\", "\\'", "-n", "*", "$HOME", "!!", "a b", "é e\u{301}"]
        let dir = makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for (i, input) in inputs.enumerated() {
            #expect(Self.shellReads(Sanitize.shellQuote(input)) == Array(input.utf8))
            let out = "\(dir)/\(i)"
            let done = DispatchSemaphore(value: 0)
            let pid = Spawner.run("printf '%s' \(Sanitize.shellQuote(input)) > \(Sanitize.shellQuote(out))") { _ in done.signal() }
            #expect(pid != nil)
            #expect(done.wait(timeout: .now() + 20) == .success)
            #expect(FileManager.default.contents(atPath: out) == Data(input.utf8),
                    "quoting changed \(input.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }
}

@Suite struct LauncherTests {
    init() { _ = headless }

    @Test func ranking() {
        #expect(Launcher.score("safari", "safari") == 0)
        #expect(Launcher.score("safari", "saf") == 1)
        #expect(Launcher.score("app store", "store") == 2)
        #expect(Launcher.score("xsafari", "saf") == 3)
        #expect(Launcher.score("safari", "sfr") == 4)
        #expect(Launcher.score("safari", "zz") == nil)
    }

    /// File names on disk are often stored decomposed ("e" + combining accent).
    @Test func combiningMarksDoNotCrash() {
        _ = Launcher.score("e\u{301}clair", "e")
        #expect(Launcher.score("e\u{301}clair", "e\u{301}") == 1)
        #expect(Launcher.score("\u{301}", "\u{301}") == 0)
        _ = Launcher.score("a\u{1F469}\u{200D}\u{1F4BB}", "\u{200D}")
    }

    @Test func fuzzScore() {
        var rng = Fuzz.rng(6)
        for _ in 0..<(20_000 * Fuzz.scale) {
            let name = Fuzz.string(&rng, maxPieces: 4).lowercased()
            let query = Fuzz.string(&rng, maxPieces: 2).lowercased()
            if let s = Launcher.score(name, query) { #expect((0...4).contains(s)) }
        }
    }

    @Test func programNamesAreQuotedForTheShell() {
        #expect(Launcher.commandLine(for: "ls", typed: "l") == "'ls'")
        #expect(Launcher.commandLine(for: "ls", typed: "ls -la /tmp") == "'ls' -la /tmp")
        #expect(Launcher.commandLine(for: "x; echo INJECTED", typed: "x") == "'x; echo INJECTED'")
        #expect(Launcher.commandLine(for: "$(id)", typed: "$(id) arg") == "'$(id)' arg")
        #expect(Launcher.commandLine(for: "it's", typed: "it") == "'it'\\''s'")
    }
}
