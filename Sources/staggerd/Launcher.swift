import AppKit

/// A dmenu-style runner: a one-line bar at the top of the focused monitor that filters
/// applications (and optionally executables on $PATH) as you type.
///
/// Keys: type to filter, Tab / Shift+Tab / Up / Down / Ctrl+N / Ctrl+P to change the selection,
/// Return to launch it (a program name may be followed by arguments), Shift+Return to run the
/// typed text as a shell command, Escape to cancel. Return does nothing when there is no match.
final class Launcher: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    enum Source: String {
        case apps, commands, all
    }

    enum Item {
        case app(name: String, url: URL)
        case command(String)

        var name: String {
            switch self {
            case .app(let name, _): return name
            case .command(let c): return c
            }
        }
    }

    struct Style {
        var background: NSColor
        var text: NSColor
        var selectedBackground: NSColor
        var selectedText: NSColor
    }

    /// Called with the chosen item, or with a raw shell command for Shift+Return.
    var onLaunchApp: ((URL) -> Void)?
    var onRunCommand: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// Called when the bar appears or disappears.
    var onOpenChange: ((Bool) -> Void)?

    private var panel: LauncherPanel?
    private var field: NSTextField?
    private var list: LauncherListView?
    private var items: [Item] = []
    private var matches: [Item] = []
    private var selected = 0

    var isOpen: Bool { panel?.isVisible ?? false }

    /// `rect` is the monitor's visible frame in Accessibility coordinates.
    func show(on rect: CGRect, source: Source, style: Style) {
        items = Launcher.collect(source)
        let height: CGFloat = 30
        let frame = Coords.flip(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))

        if panel == nil { build(frame) }
        guard let panel, let field, let list else { return }

        panel.backgroundColor = style.background
        field.textColor = style.text
        field.stringValue = ""
        list.style = style
        let promptWidth = min(320, frame.width * 0.25)
        field.frame = NSRect(x: 10, y: (height - 20) / 2, width: promptWidth, height: 20)
        list.frame = NSRect(x: promptWidth + 20, y: 0, width: max(frame.width - promptWidth - 30, 0), height: height)

        panel.setFrame(frame, display: false)
        filter()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        onOpenChange?(true)
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        items = []
        matches = []
        onOpenChange?(false)
    }

    /// Feeds in keys that were pressed while the bar was still opening. They go through the
    /// event queue like real ones, so Shift+Return, Tab and Escape work as usual.
    func type(_ keys: [CGEvent]) {
        guard let panel, panel.isVisible else { return }
        for key in keys {
            guard let e = NSEvent(cgEvent: key), e.type == .keyDown,
                  let forPanel = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: e.modifierFlags,
                                                  timestamp: e.timestamp, windowNumber: panel.windowNumber, context: nil,
                                                  characters: e.characters ?? "",
                                                  charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "",
                                                  isARepeat: e.isARepeat, keyCode: e.keyCode) else { continue }
            NSApp.postEvent(forPanel, atStart: false)
        }
    }

    private func build(_ frame: NSRect) {
        let p = LauncherPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.delegate = self

        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        let f = NSTextField(frame: .zero)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = Launcher.font
        f.placeholderString = "run…"
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = self
        let l = LauncherListView(frame: .zero)
        l.onClick = { [weak self] idx in
            self?.selected = idx
            self?.accept(raw: false)
        }
        content.addSubview(f)
        content.addSubview(l)
        p.contentView = content
        panel = p
        field = f
        list = l
    }

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    // MARK: - filtering

    private func filter() {
        let query = (field?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty {
            matches = items
        } else {
            var scored: [(Int, Int, Item)] = []
            for (i, item) in items.enumerated() {
                if let s = Launcher.score(item.name.lowercased(), query) { scored.append((s, i, item)) }
            }
            scored.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
            matches = scored.map { $0.2 }
        }
        selected = 0
        list?.update(matches.map { $0.name }, selected: selected)
    }

    /// Lower is better; nil means no match. Exact < prefix < word prefix < substring < subsequence.
    static func score(_ name: String, _ query: String) -> Int? {
        if name == query { return 0 }
        if name.hasPrefix(query) { return 1 }
        if let r = name.range(of: query) {
            // hasPrefix and range(of:) are different implementations; if they ever disagree
            // about a match at the very start, there is no character before it to look at.
            guard r.lowerBound > name.startIndex else { return 1 }
            let before = name[name.index(before: r.lowerBound)]
            return before.isLetter || before.isNumber ? 3 : 2
        }
        var rest = Substring(name)
        for q in query {
            guard let i = rest.firstIndex(of: q) else { return nil }
            rest = rest[rest.index(after: i)...]
        }
        return 4
    }

    /// The shell command for a program picked from the list. The name is a file name found
    /// in a $PATH directory, so it is quoted: a file called `x; other-command` must run as a
    /// program of that name, not as two commands. Arguments typed after the name are kept
    /// as typed, as dmenu_run does.
    static func commandLine(for name: String, typed text: String) -> String {
        let quoted = Sanitize.shellQuote(name)
        guard text.lowercased().hasPrefix(name.lowercased() + " "), text.count > name.count else { return quoted }
        return quoted + " " + text.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
    }

    /// The program named by the first word of `text`, for "git status": with arguments after
    /// it, the text as a whole matches no item. Only an exact name counts, so that a typo is
    /// never handed to the shell.
    static func program(in items: [Item], typed text: String) -> Item? {
        guard let word = text.split(separator: " ").first else { return nil }
        return items.first {
            if case .command(let c) = $0 { return c == word }
            return false
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !matches.isEmpty else { return }
        selected = (selected + delta + matches.count) % matches.count
        list?.update(matches.map { $0.name }, selected: selected)
    }

    private func accept(raw: Bool) {
        let text = (field?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        if raw {
            close()
            if text.isEmpty { onCancel?() } else { onRunCommand?(text) }
            return
        }
        let match = matches.indices.contains(selected) ? matches[selected] : nil
        // Without a match the bar stays open, so that a typo can be corrected.
        guard let item = match ?? Launcher.program(in: items, typed: text) else { return }
        close()
        switch item {
        case .app(_, let url): onLaunchApp?(url)
        case .command(let c):
            onRunCommand?(Launcher.commandLine(for: c, typed: text))
        }
    }

    // MARK: - NSTextFieldDelegate / NSWindowDelegate

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            accept(raw: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            onCancel?()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveDown(_:)):
            moveSelection(1)
        case #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.moveUp(_:)):
            moveSelection(-1)
        default:
            return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking elsewhere dismisses the bar; focus stays where the click put it.
        close()
    }

    // MARK: - item sources

    static func collect(_ source: Source) -> [Item] {
        switch source {
        case .apps: return applications()
        case .commands: return executables()
        case .all: return applications() + executables()
        }
    }

    static func applications() -> [Item] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/System/Applications", "\(home)/Applications"]
        var seen = Set<String>()
        var out: [Item] = []

        func scan(_ dir: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for n in names where !n.hasPrefix(".") {
                let path = (dir as NSString).appendingPathComponent(n)
                if n.hasSuffix(".app") {
                    let name = String(n.dropLast(4))
                    if seen.insert(name.lowercased()).inserted {
                        out.append(.app(name: name, url: URL(fileURLWithPath: path)))
                    }
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { scan(path, depth: depth - 1) }
                }
            }
        }
        for r in roots { scan(r, depth: 2) }
        if seen.insert("finder").inserted {
            out.append(.app(name: "Finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func executables() -> [Item] {
        let fm = FileManager.default
        var seen = Set<String>()
        for dir in searchPath() {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for n in names where !n.hasPrefix(".") && !seen.contains(n) {
                if fm.isExecutableFile(atPath: (dir as NSString).appendingPathComponent(n)) { seen.insert(n) }
            }
        }
        return seen.sorted().map { .command($0) }
    }

    /// $PATH plus the usual Homebrew and system directories (the same set `exec` uses).
    static func searchPath() -> [String] {
        let env = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let extra = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        var seen = Set<String>()
        return (env + ":" + extra).split(separator: ":").map(String.init).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// A borderless, non-activating panel that can still take keyboard input, so the app you
/// were using stays frontmost while the bar is open.
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws the matches in one line, dmenu style, paging so the selection stays visible.
final class LauncherListView: NSView {
    var style = Launcher.Style(background: .black, text: .lightGray, selectedBackground: .systemBlue, selectedText: .white)
    var onClick: ((Int) -> Void)?
    private var names: [String] = []
    private var selected = 0
    private var hitRects: [(Int, NSRect)] = []

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ names: [String], selected: Int) {
        self.names = names
        self.selected = selected
        needsDisplay = true
    }

    private var attrs: [NSAttributedString.Key: Any] { [.font: Launcher.font] }
    private let pad: CGFloat = 8
    private let arrowWidth: CGFloat = 20

    private func width(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: attrs).width) + pad * 2
    }

    /// Splits the matches into pages that fit the width and returns the page holding the selection.
    private func page() -> Range<Int> {
        let avail = bounds.width - arrowWidth * 2
        var start = 0
        while start < names.count {
            var end = start
            var used: CGFloat = 0
            while end < names.count {
                let w = min(width(names[end]), avail)
                if used + w > avail, end > start { break }
                used += w
                end += 1
            }
            if selected < end { return start..<end }
            start = end
        }
        return 0..<0
    }

    override func draw(_ dirtyRect: NSRect) {
        hitRects = []
        let range = page()
        let font = Launcher.font
        let textHeight = font.ascender - font.descender
        let y = (bounds.height - textHeight) / 2
        func text(_ s: String, _ r: NSRect, _ color: NSColor) {
            var a = attrs
            a[.foregroundColor] = color
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            a[.paragraphStyle] = para
            (s as NSString).draw(in: NSRect(x: r.minX + pad, y: y, width: max(r.width - pad * 2, 0), height: textHeight + 2), withAttributes: a)
        }
        let arrowAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.text]
        if range.lowerBound > 0 { ("<" as NSString).draw(at: NSPoint(x: 4, y: y), withAttributes: arrowAttrs) }
        var x = arrowWidth
        let avail = bounds.width - arrowWidth * 2
        for i in range {
            let r = NSRect(x: x, y: 0, width: min(width(names[i]), avail), height: bounds.height)
            if i == selected {
                style.selectedBackground.setFill()
                r.fill()
            }
            text(names[i], r, i == selected ? style.selectedText : style.text)
            hitRects.append((i, r))
            x += r.width
        }
        if range.upperBound < names.count {
            (">" as NSString).draw(at: NSPoint(x: bounds.width - arrowWidth + 4, y: y), withAttributes: arrowAttrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = hitRects.first(where: { $0.1.contains(p) }) { onClick?(hit.0) }
    }
}
