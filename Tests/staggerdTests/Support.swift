import AppKit
import Foundation
import Testing
@testable import staggerd

/// Every suite touches this first. With `Sys.live` off, nothing in the tests moves a window,
/// changes the key mapping, reads the user's config, writes the log or starts a program
/// through the window manager.
let headless: Void = {
    Sys.live = false
}()

/// Deterministic generator: a failing fuzz run can be repeated from its seed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum Fuzz {
    /// STAGGERD_FUZZ_SCALE=10 runs ten times as many cases; STAGGERD_FUZZ_SEED picks the seed.
    static let scale: Int = max(1, Int(ProcessInfo.processInfo.environment["STAGGERD_FUZZ_SCALE"] ?? "") ?? 1)
    static let seed: UInt64 = UInt64(ProcessInfo.processInfo.environment["STAGGERD_FUZZ_SEED"] ?? "") ?? 0x5744_4D31

    static func rng(_ salt: UInt64) -> SplitMix64 { SplitMix64(seed: seed ^ (salt &* 0x1000_0000_01B3)) }

    /// Pieces that parsers tend to mishandle.
    static let nasty: [String] = [
        "", " ", "\t", "\n", "\r\n", "\0", "\"", "'", "\\", "\\\"", ";", ",", "[", "]", "{", "}", "$", "$$", "#",
        "=", "+", "-", "--", "--no-startup-id", "lock", "0x", "0xffffffffffffffffff",
        "nan", "NaN", "inf", "-inf", "infinity", "1e308", "1e999", "-1e999", "0", "-0", "-1", "9223372036854775807",
        "99999999999999999999999999", "1.5", ".5", "5.", "٣", "²", "一", "１２",
        "e\u{301}", "é", "\u{1F469}\u{200D}\u{1F4BB}", "\u{202E}", "\u{1B}[31m", "\u{7}", "\u{FEFF}", "\u{2028}",
        "İ", "ß", "ﬃ", "\u{0}", "%s%n", "$(id)", "`id`", "../..", "/", "~",
        "px", "ppt", "or", "to", "workspace", "number", "output", "container", "window", "next", "prev",
        "mode", "bindsym", "set", "exec", "for_window", "assign", "remap", "gaps", "inner", "outer",
        "app=\"", "title=\"(a+)+$\"", "(", ")", "*", "?", "|", "^", ".*",
    ]

    static let alphabet = Array("abcxyz019 \t\"'\\;,[]{}$#=+-_./~()*?|^%&<>!@:")

    static func string(_ rng: inout SplitMix64, maxPieces: Int = 8) -> String {
        var out = ""
        for _ in 0..<Int.random(in: 0...maxPieces, using: &rng) {
            switch Int.random(in: 0..<10, using: &rng) {
            case 0..<4: out += nasty.randomElement(using: &rng)!
            case 4..<8: out.append(alphabet.randomElement(using: &rng)!)
            case 8:
                // Any scalar value at all, including controls, combining marks and astral planes.
                if let u = Unicode.Scalar(UInt32.random(in: 0...0x10FFFF, using: &rng)) { out.unicodeScalars.append(u) }
            default: out += String(repeating: "a", count: Int.random(in: 0...40, using: &rng))
            }
            if Bool.random(using: &rng) { out += " " }
        }
        return out
    }

    /// Flips, drops, repeats or inserts pieces of a valid input.
    static func mutate(_ s: String, _ rng: inout SplitMix64) -> String {
        var chars = Array(s)
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            let i = chars.isEmpty ? 0 : Int.random(in: 0..<chars.count, using: &rng)
            switch Int.random(in: 0..<5, using: &rng) {
            case 0: if !chars.isEmpty { chars.remove(at: i) }
            case 1: chars.insert(contentsOf: Array(nasty.randomElement(using: &rng)!), at: i)
            case 2: if !chars.isEmpty { chars.insert(contentsOf: chars[i...].prefix(Int.random(in: 1...20, using: &rng)), at: i) }
            case 3: if !chars.isEmpty { chars[i] = alphabet.randomElement(using: &rng)! }
            default: if !chars.isEmpty { chars.removeSubrange(i..<min(chars.count, i + Int.random(in: 1...10, using: &rng))) }
            }
        }
        return String(chars)
    }

    /// `multiline` allows newline and tab, which command answers use as separators.
    static func hasControlCharacters(_ s: String, multiline: Bool = false) -> Bool {
        s.unicodeScalars.contains { u in
            if multiline && (u == "\n" || u == "\t") { return false }
            switch u.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return true
            default: return u == "\u{202E}"
            }
        }
    }
}

/// A window manager with invented monitors and windows and no connection to the real desktop.
final class HeadlessWM {
    let wm = WindowManager()
    private var nextID: CGWindowID = 1

    init(monitors count: Int = 2) {
        _ = headless
        precondition(!Sys.live)
        for i in 0..<count {
            let frame = CGRect(x: CGFloat(i) * 1920, y: 0, width: 1920, height: 1080)
            let ws = wm.workspace(named: String(i + 1), screenID: CGDirectDisplayID(i + 1))
            wm.monitors.append(Monitor(id: CGDirectDisplayID(i + 1), frame: frame,
                                       visibleFrame: frame.insetBy(dx: 0, dy: 12), workspace: ws))
        }
        wm.focusedMonitorID = 1
        wm.started = true
    }

    @discardableResult
    func addWindow(floating: Bool = false, app: String = "App") -> ManagedWindow {
        // The element is never messaged while headless; it only has to exist.
        let w = ManagedWindow(id: nextID, pid: 1, element: AXUIElementCreateSystemWide(), appName: app, bundleID: "test.\(app)")
        nextID += 1
        w.isFloating = floating
        wm.windows[w.id] = w
        wm.attach(w, to: wm.focusedWorkspace)
        wm.markFocused(w)
        return w
    }

    func removeRandomWindow(_ rng: inout SplitMix64) {
        guard let w = wm.windows.values.sorted(by: { $0.id < $1.id }).randomElement(using: &rng) else { return }
        wm.removeWindow(w)
    }

    /// The properties every command must preserve, whatever it was given.
    func checkInvariants(_ context: @autoclosure () -> String) {
        var problems: [String] = []
        var seen: [CGWindowID: Int] = [:]

        func walk(_ c: Container, _ ws: Workspace, depth: Int) {
            if depth > 200 { problems.append("tree deeper than 200"); return }
            if !(c is Workspace), c.children.isEmpty { problems.append("empty container left in the tree") }
            var total: CGFloat = 0
            for k in c.children {
                if k.parent !== c { problems.append("child with the wrong parent") }
                if !k.fraction.isFinite || k.fraction <= 0 { problems.append("fraction \(k.fraction)") }
                total += k.fraction
                if let wn = k as? WindowNode {
                    seen[wn.window.id, default: 0] += 1
                    if wn.window.node !== wn { problems.append("window.node does not point back") }
                    if wn.window.workspace !== ws { problems.append("tiled window with the wrong workspace") }
                    if wn.window.isFloating { problems.append("floating window in the tiling tree") }
                } else if let sub = k as? Container {
                    if sub is Workspace { problems.append("workspace nested in a tree") }
                    walk(sub, ws, depth: depth + 1)
                }
            }
            if !c.children.isEmpty, abs(total - 1) > 0.01 { problems.append("fractions sum to \(total)") }
        }

        if Set(wm.workspaces.map { $0.name }).count != wm.workspaces.count { problems.append("duplicate workspace names") }
        for ws in wm.workspaces {
            if ws.parent != nil { problems.append("workspace with a parent") }
            if ws.name.count > 64 || ws.name.isEmpty || Fuzz.hasControlCharacters(ws.name) { problems.append("bad workspace name") }
            walk(ws, ws, depth: 0)
            for f in ws.floating {
                seen[f.id, default: 0] += 1
                if f.workspace !== ws || !f.isFloating || f.node != nil { problems.append("inconsistent floating window") }
            }
            if let fs = ws.fullscreen, wm.windows[fs.id] !== fs { problems.append("fullscreen points at an unmanaged window") }
        }
        for (id, w) in wm.windows where seen[id] != 1 {
            problems.append("window \(w.id) is in the tree \(seen[id] ?? 0) times")
        }
        if seen.count != wm.windows.count { problems.append("tree holds windows that are not managed") }
        if wm.monitors.isEmpty { problems.append("no monitors") }
        for m in wm.monitors {
            if !wm.workspaces.contains(where: { $0 === m.workspace }) { problems.append("monitor shows a discarded workspace") }
        }
        if Set(wm.monitors.map { ObjectIdentifier($0.workspace) }).count != wm.monitors.count {
            problems.append("one workspace on two monitors")
        }
        if wm.config.modes[wm.mode] == nil && wm.mode != "default" { problems.append("unknown mode") }
        for m in wm.monitors {
            for w in m.workspace.tiledWindows {
                if let r = w.expectedFrame, !(r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite) {
                    problems.append("non-finite frame \(r)")
                }
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5)) after: \(context())")
    }
}

/// A scratch directory with a short path (Unix socket paths are limited to 103 bytes).
func makeScratchDirectory() -> String {
    let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("sdt-\(UInt32.random(in: 0...UInt32.max))")
    try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return path
}
