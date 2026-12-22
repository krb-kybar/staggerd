import AppKit
import Testing
@testable import staggerd

@Suite struct CommandTests {
    init() { _ = headless }

    @Test func basicTilingCommands() {
        let h = HeadlessWM()
        let a = h.addWindow(), b = h.addWindow(), c = h.addWindow()
        h.wm.applyLayoutNow()
        h.checkInvariants("three windows")
        #expect(h.wm.focusedWindow === c)
        #expect(h.wm.run("focus left") == "ok")
        #expect(h.wm.focusedWindow === b)
        #expect(h.wm.run("move left") == "ok")
        #expect(h.wm.focusedWorkspace.tiledWindows.map { $0.id } == [b.id, a.id, c.id])
        #expect(h.wm.run("split v; layout tabbed; fullscreen toggle; floating toggle; floating toggle; balance") == "ok")
        h.checkInvariants("chain")
        #expect(h.wm.run("move container to workspace number 7; workspace 7") == "ok")
        #expect(h.wm.focusedWorkspace.name == "7")
        #expect(h.wm.focusedWorkspace.tiledWindows.map { $0.id } == [b.id])
        h.checkInvariants("moved")
        #expect(h.wm.run("nosuchcommand").hasPrefix("unknown command"))
        #expect(h.wm.run("mode nosuchmode").hasPrefix("unknown mode"))
        #expect(h.wm.run("") == "ok")
    }

    @Test func hostileNumbersAndNames() {
        let h = HeadlessWM()
        for _ in 0..<4 { h.addWindow() }
        h.addWindow(floating: true)
        for cmd in ["resize grow width nan px", "resize shrink height inf ppt", "resize grow width 1e999 px or -inf ppt",
                    "resize grow width 99999999 ppt", "move left nan", "move up inf", "move right -1e999",
                    "focus output 99999999999999999999", "focus output -1", "move workspace to output 0",
                    "workspace number 99999999999999999999999", "workspace number ٣", "workspace \u{1B}[2J\u{7}",
                    "workspace " + String(repeating: "W", count: 100_000), "move container to workspace \n",
                    "workspace number", "move", "move to", "move container", "move container to", "resize", "focus",
                    "layout", "split", "mode", "fullscreen x", "floating x"] {
            _ = h.wm.run(cmd)
            h.wm.applyLayoutNow()
            h.checkInvariants(cmd.prefix(60).debugDescription)
        }
    }

    @Test func errorTextCannotCarryEscapeSequences() {
        let h = HeadlessWM()
        h.addWindow()
        for cmd in ["mode \u{1B}]0;pwned\u{7}", "focus \u{202E}txt.exe", "layout a\u{1B}[2Jb", "\u{7}\u{1B}[31mnosuch",
                    "move bogus\u{2028}x"] {
            let answer = h.wm.run(cmd)
            #expect(answer != "ok")
            #expect(!Fuzz.hasControlCharacters(answer, multiline: true), "\(answer.debugDescription)")
        }
        // The introspection commands went away with the socket: nothing reports window titles.
        for cmd in ["get_tree", "get_workspaces", "get_version"] {
            #expect(h.wm.run(cmd).hasPrefix("unknown command"))
        }
    }

    /// Random command sequences against a window manager with invented windows: whatever
    /// a binding says, the tree must stay consistent and nothing may crash.
    @Test func fuzzCommandSequences() {
        var rng = Fuzz.rng(9)
        let dirs = ["left", "right", "up", "down"]
        let words = ["focus", "move", "workspace", "split", "layout", "fullscreen", "floating", "kill", "resize", "balance",
                     "mode", "reload", "restart", "exit", "nop", "exec",
                     "exec_always", "launcher", "container", "window", "to", "output", "number", "next", "prev",
                     "back_and_forth", "current", "parent", "child", "mode_toggle", "tiling", "position", "center",
                     "toggle", "all", "enable", "disable", "grow", "shrink", "width", "height", "px", "ppt", "or",
                     "h", "v", "splith", "splitv", "stacking", "tabbed", "default", "primary", "1", "2", "3", "10",
                     "--no-startup-id", "lock", "\"resize\"", "apps", "commands"] + dirs

        func command(_ rng: inout SplitMix64) -> String {
            let d = dirs.randomElement(using: &rng)!
            let n = ["1", "2", "3", "4", "10", "web", "3: mail", "nan", "-1", "0"].randomElement(using: &rng)!
            switch Int.random(in: 0..<24, using: &rng) {
            case 0: return "focus \(d)"
            case 1: return "move \(d)"
            case 2: return "workspace \(n)"
            case 3: return "workspace number \(n)"
            case 4: return "move container to workspace \(n)"
            case 5: return "move container to workspace number \(n); workspace \(n)"
            case 6: return "split " + ["h", "v", "toggle"].randomElement(using: &rng)!
            case 7: return "layout " + ["splith", "splitv", "stacking", "tabbed", "default", "toggle", "toggle split", "toggle all"].randomElement(using: &rng)!
            case 8: return "fullscreen " + ["toggle", "enable", "disable"].randomElement(using: &rng)!
            case 9: return "floating " + ["toggle", "enable", "disable"].randomElement(using: &rng)!
            case 10: return "resize " + ["grow", "shrink"].randomElement(using: &rng)! + " " + ["width", "height"].randomElement(using: &rng)!
                + " " + ["10 px or 5 ppt", "200 px", "50 ppt", "nan px", "1e999 ppt", "-5 px", ""].randomElement(using: &rng)!
            case 11: return "focus " + ["parent", "child", "mode_toggle", "floating", "tiling"].randomElement(using: &rng)!
            case 12: return "focus output " + (dirs + ["next", "prev", "primary", "1", "2", "9"]).randomElement(using: &rng)!
            case 13: return "move workspace to output " + (dirs + ["next", "prev", "1", "2", "9"]).randomElement(using: &rng)!
            case 14: return "move container to output " + (dirs + ["next", "prev"]).randomElement(using: &rng)!
            case 15: return "workspace " + ["next", "prev", "back_and_forth", "current"].randomElement(using: &rng)!
            case 16: return ["balance", "kill", "nop", "reload", "restart", "exit",
                             "move position center", "exec true", "launcher apps"].randomElement(using: &rng)!
            case 17: return "mode " + ["default", "\"resize\"", "nosuch"].randomElement(using: &rng)!
            case 18, 19: // random words from the command vocabulary
                return (0..<Int.random(in: 1...7, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ")
            case 20: return Fuzz.mutate("move container to workspace number 3; workspace 3", &rng)
            case 21: return words.randomElement(using: &rng)! + " " + Fuzz.string(&rng)
            default: return Fuzz.string(&rng)
            }
        }

        for round in 0..<(250 * Fuzz.scale) {
            let h = HeadlessWM(monitors: Int.random(in: 1...3, using: &rng))
            h.wm.config.parse(Config.builtIn)
            if round % 3 == 0 { h.wm.config.defaultLayout = [.tabbed, .stacked, .splitv].randomElement(using: &rng)! }
            var history: [String] = []
            for _ in 0..<120 {
                let step: String
                switch Int.random(in: 0..<12, using: &rng) {
                case 0, 1:
                    h.addWindow(floating: Int.random(in: 0..<5, using: &rng) == 0)
                    step = "<add window>"
                case 2:
                    h.removeRandomWindow(&rng)
                    step = "<remove window>"
                default:
                    step = command(&rng)
                    let answer = h.wm.run(step)
                    #expect(!Fuzz.hasControlCharacters(answer, multiline: true),
                            "answer to \(step.debugDescription) carries control characters")
                }
                history.append(step)
                h.wm.applyLayoutNow()
                h.checkInvariants("round \(round): " + history.suffix(6).map { $0.debugDescription }.joined(separator: " | "))
            }
        }
    }
}
