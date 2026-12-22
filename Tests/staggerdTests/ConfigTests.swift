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

    @Test func defaultConfigIsValidAndAsksForNothingExtra() {
        let c = parsed(Config.defaultConfig)
        #expect(c.errors.isEmpty, "\(c.errors)")
        checkSane(c)
        #expect((c.modes["default"]?.count ?? 0) > 40)
        #expect(c.modes["resize"] != nil)
        // The defaults must not script other apps: that would need Automation.
        let commands = c.modes.values.flatMap { $0 }.map { $0.command }
        #expect(!commands.contains { $0.contains("osascript") })
        #expect(commands.contains("lock"))
        #expect(c.startupExecs.isEmpty && c.alwaysExecs.isEmpty)
        #expect(c.keyRemaps.isEmpty)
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

    /// Configs written by earlier versions open the terminal this way; it must not fail silently.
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

    @Test func refusesConfigFilesOthersCanChange() throws {
        let dir = makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let file = dir + "/config"
        try "gaps inner 3\n".write(toFile: file, atomically: true, encoding: .utf8)

        chmod(file, 0o600)
        #expect((try? Config.read(URL(fileURLWithPath: file)).get()) == "gaps inner 3\n")
        chmod(file, 0o644)
        #expect((try? Config.read(URL(fileURLWithPath: file)).get()) != nil)
        for mode: mode_t in [0o664, 0o646, 0o666, 0o622] {
            chmod(file, mode)
            #expect((try? Config.read(URL(fileURLWithPath: file)).get()) == nil, "mode \(String(mode, radix: 8)) was accepted")
        }
        chmod(file, 0o644)

        // A symlink is fine when what it points at is fine, and refused when it is not.
        let link = dir + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: file)
        #expect((try? Config.read(URL(fileURLWithPath: link)).get()) != nil)
        chmod(file, 0o666)
        #expect((try? Config.read(URL(fileURLWithPath: link)).get()) == nil)

        #expect((try? Config.read(URL(fileURLWithPath: dir)).get()) == nil) // a directory
        #expect((try? Config.read(URL(fileURLWithPath: dir + "/missing")).get()) == nil)
        // Root's read-only file is accepted (configs managed by Nix live in such files).
        #expect((try? Config.read(URL(fileURLWithPath: "/etc/hosts")).get()) != nil)

        let fifo = dir + "/fifo"
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect((try? Config.read(URL(fileURLWithPath: fifo)).get()) == nil) // and must not hang

        let big = dir + "/big"
        FileManager.default.createFile(atPath: big, contents: Data(count: Config.maxFileBytes + 1))
        #expect((try? Config.read(URL(fileURLWithPath: big)).get()) == nil)
    }

    @Test func fuzzConfigParser() {
        var rng = Fuzz.rng(7)
        let directives = ["set", "bindsym", "mode", "}", "bar", "gaps", "default_border", "new_window", "border_radius",
                          "tab_height", "client.focused", "client.unfocused", "focus_follows_mouse", "mouse_warping",
                          "workspace_auto_back_and_forth", "workspace_layout", "for_window", "assign", "exec",
                          "exec_always", "remap", "font"]
        let defaultLines = Config.defaultConfig.components(separatedBy: "\n")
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
