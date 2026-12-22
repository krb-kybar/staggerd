import Foundation

/// Key remapping at the HID level (the same mechanism as `hidutil property --set UserKeyMapping`).
///
/// This runs below the CGEventTap, so it works for keys an event tap handles badly, such as
/// Caps Lock (a toggle that arrives as flagsChanged, with its own LED and activation delay).
/// It needs no permission. The mapping lives in the HID system until reboot, so staggerd applies it
/// at startup and on reload, and clears it when it exits.
struct KeyRemap: Equatable {
    let from: UInt64
    let to: UInt64

    private static func kb(_ usage: UInt64) -> UInt64 { 0x7_0000_0000 | usage }

    /// HID usages (keyboard page 0x07, plus fn on the Apple vendor page), keyed by name.
    /// Names follow the bindsym key names where they overlap.
    static let usages: [String: UInt64] = {
        var m: [String: UInt64] = [:]
        for (i, ch) in "abcdefghijklmnopqrstuvwxyz".enumerated() { m[String(ch)] = kb(0x04 + UInt64(i)) }
        for (i, ch) in "123456789".enumerated() { m[String(ch)] = kb(0x1E + UInt64(i)) }
        m["0"] = kb(0x27)
        for n in 1...12 { m["f\(n)"] = kb(0x3A + UInt64(n - 1)) }
        for n in 13...24 { m["f\(n)"] = kb(0x68 + UInt64(n - 13)) }
        let named: [(UInt64, [String])] = [
            (0x28, ["return", "enter"]), (0x29, ["escape", "esc"]), (0x2A, ["backspace"]),
            (0x2B, ["tab"]), (0x2C, ["space"]), (0x2D, ["minus", "-"]), (0x2E, ["equal", "="]),
            (0x2F, ["bracketleft", "["]), (0x30, ["bracketright", "]"]), (0x31, ["backslash", "\\"]),
            (0x33, ["semicolon", ";"]), (0x34, ["apostrophe", "quote", "'"]), (0x35, ["grave", "`"]),
            (0x36, ["comma", ","]), (0x37, ["period", "."]), (0x38, ["slash", "/"]),
            (0x39, ["capslock", "caps_lock", "caps"]),
            (0x46, ["print", "printscreen"]), (0x47, ["scroll_lock", "scrolllock"]), (0x48, ["pause"]),
            (0x49, ["insert"]), (0x4A, ["home"]), (0x4B, ["prior", "page_up", "pageup"]),
            (0x4C, ["delete"]), (0x4D, ["end"]), (0x4E, ["next", "page_down", "pagedown"]),
            (0x4F, ["right"]), (0x50, ["left"]), (0x51, ["down"]), (0x52, ["up"]),
            (0x58, ["kp_enter"]), (0x64, ["section", "non_us_backslash"]), (0x65, ["menu", "application"]),
            (0xE0, ["ctrl", "control", "lctrl", "left_ctrl"]),
            (0xE1, ["shift", "lshift", "left_shift"]),
            (0xE2, ["alt", "option", "lalt", "loption", "left_alt", "left_option"]),
            (0xE3, ["cmd", "command", "lcmd", "left_cmd"]),
            (0xE4, ["rctrl", "right_ctrl"]), (0xE5, ["rshift", "right_shift"]),
            (0xE6, ["ralt", "roption", "right_alt", "right_option"]), (0xE7, ["rcmd", "right_cmd"]),
        ]
        for (usage, names) in named { for n in names { m[n] = kb(usage) } }
        m["fn"] = 0xFF_0000_0003
        return m
    }()

    /// A key name from `usages`, or a raw usage such as 0x700000039.
    static func usage(named name: String) -> UInt64? {
        let lower = name.lowercased()
        if let u = usages[lower] { return u }
        if lower.hasPrefix("0x") { return UInt64(lower.dropFirst(2), radix: 16) }
        return nil
    }

    /// Whether staggerd has set a mapping that it must clear on exit.
    private static var applied = false

    /// Installs `remaps`, replacing any user key mapping. Does nothing when there are none and
    /// staggerd never installed any, so mappings set by other tools are left alone.
    static func apply(_ remaps: [KeyRemap]) {
        guard Sys.live else { return }
        if remaps.isEmpty && !applied { return }
        let entries = remaps.map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0.from),\"HIDKeyboardModifierMappingDst\":\($0.to)}"
        }
        if runHidutil("{\"UserKeyMapping\":[\(entries.joined(separator: ","))]}") {
            applied = !remaps.isEmpty
            logMsg(remaps.isEmpty ? "key remaps cleared" : "applied \(remaps.count) key remap(s)")
        }
    }

    /// Removes the mapping staggerd installed, if any.
    static func clear() { apply([]) }

    private static func runHidutil(_ json: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--set", json]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            logMsg("could not run hidutil:", error)
            return false
        }
        if p.terminationStatus != 0 {
            logMsg("hidutil failed with status \(p.terminationStatus)")
            return false
        }
        return true
    }
}
