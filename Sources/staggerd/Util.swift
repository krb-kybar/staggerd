import AppKit

let staggerdVersion = "0.1.0"

/// False in the test suite: nothing then touches other apps' windows, the screen, the
/// keyboard mapping, the user's config or the process table. The tree logic still runs.
enum Sys {
    static var live = true
}

let logFileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/staggerd.log")

private let logHandle: FileHandle? = {
    guard Sys.live else { return nil }
    let fm = FileManager.default
    let path = logFileURL.path
    // Start over when the log gets large.
    if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue > 5_000_000 {
        try? fm.removeItem(atPath: path)
    }
    try? fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    // O_NOFOLLOW: never write through a symlink planted at the log path. 0600: the log is
    // nobody else's business.
    let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return nil }
    fchmod(fd, 0o600)
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}()

private let logToTerminal = isatty(STDERR_FILENO) != 0
private let logQueue = DispatchQueue(label: "staggerd.log")

/// Logs to ~/Library/Logs/staggerd.log (and to the terminal when run from one).
/// Never pass window titles, app names, file paths, typed text or command lines: the log must
/// not show what you were doing. Refer to a window by its `logName`.
/// Control characters are removed, so text taken from other apps cannot forge log lines.
func logMsg(_ items: Any...) {
    guard Sys.live else { return }
    let text = items.map { Sanitize.line("\($0)", maxLength: 2000) }.joined(separator: " ")
    let stamp = ISO8601DateFormatter().string(from: Date())
    guard let data = "[\(stamp)] \(text)\n".data(using: .utf8) else { return }
    logQueue.sync {
        if let logHandle { try? logHandle.write(contentsOf: data) }
        if logToTerminal { try? FileHandle.standardError.write(contentsOf: data) }
    }
}

/// Text that comes from other programs (window titles, app names, file names) is untrusted:
/// it ends up in the log, on screen and in shell command lines.
enum Sanitize {
    /// One printable line: control characters (including ESC, so no terminal escape
    /// sequences), line separators and bidirectional overrides are dropped; the result is
    /// cut to `maxLength` characters.
    static func line(_ s: String, maxLength: Int = 200) -> String {
        clean(s, maxLineLength: maxLength, multiline: false)
    }

    /// Several lines of output: like `line`, but newlines and tabs are kept.
    static func text(_ s: String, maxLineLength: Int = 2000) -> String {
        clean(s, maxLineLength: maxLineLength, multiline: true)
    }

    /// Works on Unicode scalars, not characters: "\r\n" or a tab with a combining mark is a
    /// single character that compares unequal to "\n" or "\t".
    private static func clean(_ s: String, maxLineLength: Int, multiline: Bool) -> String {
        var out = String.UnicodeScalarView()
        var n = 0
        for u in s.unicodeScalars {
            if multiline && u == "\n" {
                out.append(u)
                n = 0
                continue
            }
            if n >= maxLineLength {
                if multiline { continue } else { break }
            }
            if multiline && u == "\t" {
                out.append(u)
                n += 1
                continue
            }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                // Tabs become spaces; zero-width joiners are needed by emoji and some scripts.
                if u == "\t" { out.append(" "); n += 1 } else if u == "\u{200D}" { out.append(u) }
            default:
                out.append(u)
                n += 1
            }
        }
        return String(out)
    }

    /// Quotes `s` so that /bin/sh reads it as exactly one word.
    ///
    /// This works on Unicode scalars on purpose. String search works on whole characters, and
    /// an apostrophe followed by a combining accent is one character that is not "'", so a
    /// search-and-replace leaves that apostrophe unescaped while the shell still sees a quote.
    static func shellQuote(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        out.append("'")
        for u in s.unicodeScalars {
            if u == "'" {
                out.append(contentsOf: "'\\''".unicodeScalars)
            } else {
                out.append(u)
            }
        }
        out.append("'")
        return String(out)
    }

    /// A finite number within `range`, or nil. "nan", "inf" and overflowing values are
    /// refused, because a NaN frame makes AppKit raise an exception.
    static func number(_ s: String, in range: ClosedRange<Double>) -> CGFloat? {
        guard s.utf8.count <= 32, let v = Double(s), v.isFinite else { return nil }
        return CGFloat(min(max(v, range.lowerBound), range.upperBound))
    }

    /// A workspace name fit for the menu bar, or nil when nothing printable is left.
    static func workspaceName(_ s: String) -> String? {
        let name = line(s, maxLength: 64).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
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
