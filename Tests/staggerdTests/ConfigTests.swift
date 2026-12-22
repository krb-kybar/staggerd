import AppKit
import Testing
@testable import staggerd

@Suite struct ConfigTests {
    init() { _ = headless }

    private func parsed(_ text: String) -> Config {
        let c = Config()
        c.parse(text)
        return c
    }

    private func checkSane(_ c: Config, _ context: @autoclosure () -> String = "") {
        #expect((0...500).contains(c.innerGap), "innerGap \(c.innerGap) \(context())")
        #expect((0...500).contains(c.outerGap), "outerGap \(c.outerGap) \(context())")
        #expect((0...100).contains(c.borderWidth), "borderWidth \(c.borderWidth) \(context())")
        #expect((0...200).contains(c.borderRadius), "borderRadius \(c.borderRadius) \(context())")
        #expect((12...200).contains(c.tabHeight), "tabHeight \(c.tabHeight) \(context())")
        for (_, name) in c.assignRules { #expect(!name.isEmpty && name.count <= 64) }
        #expect(c.modes["default"] != nil)
    }

    @Test func builtInConfigIsValidAndNeedsNothingExtra() {
        let c = parsed(Config.builtIn)
        // No errors also means no osascript line that scripts another app (needs Automation).
        #expect(c.errors.isEmpty, "\(c.errors)")
        checkSane(c)
        #expect((c.modes["default"]?.count ?? 0) > 40)
        let commands = c.modes.values.flatMap { $0 }.map { $0.command }
        #expect(commands.contains("lock"))
        #expect(commands.contains { $0.hasPrefix("launcher") })
        // Nothing may depend on the socket that no longer exists.
        #expect(!(commands + c.startupExecs + c.alwaysExecs).contains { $0.contains("staggerd-msg") })
        // Every binding is a command the interpreter knows.
        let h = HeadlessWM()
        h.addWindow()
        for cmd in commands where !cmd.hasPrefix("exec") {
            #expect(!h.wm.run(cmd).hasPrefix("unknown"), "\(cmd)")
        }
    }

    /// The config is compiled in: no file and no environment variable may change it.
    @Test func loadIgnoresFilesAndTheEnvironment() {
        setenv("STAGGERD_CONFIG", "/nonexistent/config", 1)
        defer { unsetenv("STAGGERD_CONFIG") }
        let loaded = Config.load()
        let builtIn = parsed(Config.builtIn)
        #expect(loaded.errors == builtIn.errors)
        #expect(loaded.modes["default"]?.map { $0.command } == builtIn.modes["default"]?.map { $0.command })
        #expect(loaded.keyRemaps == builtIn.keyRemaps)
    }

    @Test func notANumberNeverReachesTheLayout() {
        let c = parsed("""
        gaps inner nan
        gaps outer inf
        gaps -infinity
        default_border pixel nan
        border_radius 1e999
        tab_height nan
        gaps inner 1e300
        default_border pixel -4
        """)
        checkSane(c)
        #expect(c.innerGap == 500)
        #expect(c.borderWidth == 0)
    }

    @Test func variablesCannotGrowWithoutBound() {
        // Each line multiplies the length by ten: 10^30 bytes if nothing stopped it.
        var text = "set $v0 xxxxxxxxxx\n"
        for i in 1...30 { text += "set $v\(i) " + String(repeating: "$v\(i - 1)", count: 10) + "\n" }
        text += "exec echo $v30\n"
        let c = parsed(text)
        #expect(!c.errors.isEmpty)
        #expect(c.startupExecs.allSatisfy { $0.utf8.count <= 4 * Config.maxVariableLength })
    }

    @Test func execLinesKeepTheCommandVerbatim() {
        let c = parsed("""
        exec open -a Safari
        exec --no-startup-id  echo "a  b"; true
        exec_always --no-startup-id-not-a-flag
        bindsym alt+u lock
        """)
        #expect(c.startupExecs == ["open -a Safari", #"echo "a  b"; true"#])
        #expect(c.alwaysExecs == ["--no-startup-id-not-a-flag"])
        #expect(c.modes["default"]?.first?.command == "lock")
        #expect(Spawner.command(fromExecArguments: "  ls -l ") == "ls -l")
        #expect(Spawner.command(fromExecArguments: "--no-startup-id --no-startup-id\tx y") == "x y")
        #expect(Spawner.command(fromExecArguments: "echo --no-startup-id") == "echo --no-startup-id")
        #expect(Spawner.command(fromExecArguments: "--no-startup-id") == "")
    }

    /// Such lines are blocked by macOS; that must not fail silently.
    @Test func osascriptThatScriptsAnotherAppIsReported() {
        let c = parsed("""
        set $term osascript -e 'tell application "Terminal" to do script ""'
        bindsym alt+Return exec $term
        exec osascript -e 'tell  app "Music" to play'
        bindsym alt+x exec osascript -e 'display dialog "hi"'
          # exec osascript -e 'tell application "Music" to play'
        """)
        #expect(c.errors.count == 2)
        #expect(c.errors.first?.hasPrefix("line 2:") == true)
        #expect(c.modes["default"]?.count == 2) // still bound; only reported
    }

    @Test func fuzzConfigParser() {
        var rng = Fuzz.rng(7)
        let directives = ["set", "bindsym", "mode", "}", "bar", "gaps", "default_border", "new_window", "border_radius",
                          "tab_height", "client.focused", "client.unfocused", "focus_follows_mouse", "mouse_warping",
                          "workspace_auto_back_and_forth", "workspace_layout", "for_window", "assign", "exec",
                          "exec_always", "remap", "font"]
        let defaultLines = Config.builtIn.components(separatedBy: "\n")
        for round in 0..<(3_000 * Fuzz.scale) {
            var lines: [String] = []
            for _ in 0..<Int.random(in: 1...25, using: &rng) {
                switch Int.random(in: 0..<4, using: &rng) {
                case 0: lines.append(directives.randomElement(using: &rng)! + " " + Fuzz.string(&rng))
                case 1: lines.append(Fuzz.mutate(defaultLines.randomElement(using: &rng)!, &rng))
                case 2: lines.append(defaultLines.randomElement(using: &rng)!)
                default: lines.append(Fuzz.string(&rng))
                }
            }
            let c = parsed(lines.joined(separator: Bool.random(using: &rng) ? "\n" : "\r\n"))
            checkSane(c, "round \(round)")
            for e in c.errors { #expect(e.hasPrefix("line ")) }
        }
    }
}
