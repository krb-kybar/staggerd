import AppKit

/// Draws the focus border and the title bars of tabbed/stacked containers.
final class Overlays {
    private var borderPanel: NSPanel?
    private var borderView: NSView?
    private var tabPanels: [ObjectIdentifier: (NSPanel, TabBarView)] = [:]

    private static func makePanel(_ frame: NSRect, level: NSWindow.Level) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = level
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return p
    }

    /// `rect` is in Accessibility coordinates; nil hides the border.
    func setBorder(_ rect: CGRect?, config: Config) {
        guard Sys.live else { return }
        guard let rect, config.borderWidth > 0, rect.width > 0, rect.height > 0,
              rect.width.isFinite, rect.height.isFinite, rect.minX.isFinite, rect.minY.isFinite else {
            borderPanel?.orderOut(nil)
            return
        }
        let bw = config.borderWidth
        let frame = Coords.flip(rect.insetBy(dx: -bw, dy: -bw))
        if borderPanel == nil {
            let p = Overlays.makePanel(frame, level: .floating)
            p.ignoresMouseEvents = true
            let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            p.contentView = v
            borderPanel = p
            borderView = v
        }
        guard let p = borderPanel, let v = borderView else { return }
        v.layer?.borderWidth = bw
        v.layer?.borderColor = config.focusedBorderColor.cgColor
        v.layer?.cornerRadius = config.borderRadius + bw
        if p.frame != frame { p.setFrame(frame, display: true) }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    func updateTabBars(_ bars: [TabBarInfo], config: Config, onSelect: @escaping (ManagedWindow) -> Void) {
        guard Sys.live else { return }
        var keep = Set<ObjectIdentifier>()
        for b in bars where b.rect.width.isFinite && b.rect.height.isFinite && b.rect.minX.isFinite && b.rect.minY.isFinite {
            keep.insert(b.id)
            let frame = Coords.flip(b.rect)
            let entry: (NSPanel, TabBarView)
            if let existing = tabPanels[b.id] {
                entry = existing
            } else {
                let p = Overlays.makePanel(frame, level: .normal)
                let v = TabBarView(frame: NSRect(origin: .zero, size: frame.size))
                v.autoresizingMask = [.width, .height]
                p.contentView = v
                entry = (p, v)
                tabPanels[b.id] = entry
            }
            let (panel, view) = entry
            view.titles = b.titles
            view.active = b.active
            view.vertical = b.vertical
            view.activeColor = config.tabActiveColor
            view.activeTextColor = config.tabActiveTextColor
            view.inactiveColor = config.tabInactiveColor
            view.inactiveTextColor = config.tabInactiveTextColor
            let windows = b.windows
            view.onClick = { idx in
                if idx >= 0, idx < windows.count, let w = windows[idx] { onSelect(w) }
            }
            view.needsDisplay = true
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
        for (id, e) in tabPanels where !keep.contains(id) {
            e.0.orderOut(nil)
            tabPanels[id] = nil
        }
    }

    func hideAll() {
        borderPanel?.orderOut(nil)
        for (_, e) in tabPanels { e.0.orderOut(nil) }
    }

    func reset() {
        hideAll()
        tabPanels.removeAll()
    }
}

final class TabBarView: NSView {
    var titles: [String] = []
    var active = 0
    var vertical = false
    var activeColor = NSColor.systemBlue
    var activeTextColor = NSColor.white
    var inactiveColor = NSColor.darkGray
    var inactiveTextColor = NSColor.lightGray
    var onClick: ((Int) -> Void)?

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func rectForTab(_ i: Int) -> NSRect {
        let n = CGFloat(max(titles.count, 1))
        if vertical {
            let h = bounds.height / n
            return NSRect(x: 0, y: CGFloat(i) * h, width: bounds.width, height: h)
        }
        let w = bounds.width / n
        return NSRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.6).setFill()
        bounds.fill()
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for (i, title) in titles.enumerated() {
            let r = rectForTab(i).insetBy(dx: 0.5, dy: 0.5)
            let isActive = i == active
            (isActive ? activeColor : inactiveColor).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isActive ? activeTextColor : inactiveTextColor,
                .paragraphStyle: para,
            ]
            let textHeight = font.ascender - font.descender + 2
            let textRect = NSRect(x: r.minX + 6, y: r.midY - textHeight / 2, width: max(r.width - 12, 0), height: textHeight)
            (title as NSString).draw(in: textRect, withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for i in 0..<titles.count where rectForTab(i).contains(p) {
            onClick?(i)
            return
        }
    }
}
