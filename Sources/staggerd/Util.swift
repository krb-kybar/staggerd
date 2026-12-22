import AppKit

let staggerdVersion = "0.1.0"

let logFileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/staggerd.log")

private let logHandle: FileHandle? = {
    let fm = FileManager.default
    let path = logFileURL.path
    // Start over when the log gets large.
    if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue > 5_000_000 {
        try? fm.removeItem(atPath: path)
    }
    if !fm.fileExists(atPath: path) {
        try? fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: nil)
    }
    let handle = try? FileHandle(forWritingTo: logFileURL)
    handle?.seekToEndOfFile()
    return handle
}()

private let logToTerminal = isatty(STDERR_FILENO) != 0

/// Logs to ~/Library/Logs/staggerd.log (and to the terminal when run from one).
func logMsg(_ items: Any...) {
    let text = items.map { "\($0)" }.joined(separator: " ")
    let stamp = ISO8601DateFormatter().string(from: Date())
    guard let data = "[\(stamp)] \(text)\n".data(using: .utf8) else { return }
    logHandle?.write(data)
    if logToTerminal { FileHandle.standardError.write(data) }
}

enum Orientation {
    case horizontal, vertical
}

enum Direction: String {
    case left, right, up, down

    var orientation: Orientation { (self == .left || self == .right) ? .horizontal : .vertical }
    var isForward: Bool { self == .right || self == .down }
}

/// macOS has two coordinate systems:
///  - Cocoa (NSScreen/NSWindow): origin bottom-left of the primary screen, y grows upwards.
///  - Quartz/Accessibility: origin top-left of the primary screen, y grows downwards.
/// All window-manager geometry is kept in Accessibility coordinates.
enum Coords {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Converts a rect between Cocoa and Accessibility coordinates (the transform is its own inverse).
    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Current mouse location in Accessibility coordinates.
    static func mouseLocation() -> CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }

    func approxEquals(_ o: CGRect, tolerance t: CGFloat = 2) -> Bool {
        abs(minX - o.minX) <= t && abs(minY - o.minY) <= t &&
            abs(width - o.width) <= t && abs(height - o.height) <= t
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

extension NSColor {
    /// Parses #rrggbb or #rrggbbaa.
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((v >> 24) & 0xff) / 255
            g = CGFloat((v >> 16) & 0xff) / 255
            b = CGFloat((v >> 8) & 0xff) / 255
            a = CGFloat(v & 0xff) / 255
        } else {
            r = CGFloat((v >> 16) & 0xff) / 255
            g = CGFloat((v >> 8) & 0xff) / 255
            b = CGFloat(v & 0xff) / 255
            a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
