import AppKit

struct TabBarInfo {
    let id: ObjectIdentifier
    let rect: CGRect
    let vertical: Bool
    let titles: [String]
    let windows: [ManagedWindow?]
    let active: Int
}

extension WindowManager {
    func scheduleLayout() {
        guard Sys.live, !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in self?.applyLayoutNow() }
    }

    /// Positions every window: visible workspaces are tiled, hidden ones are parked off-screen.
    func applyLayoutNow() {
        layoutScheduled = false
        guard started, !suspended, !monitors.isEmpty else { return }
        var bars: [TabBarInfo] = []
        for m in monitors {
            let ws = m.workspace
            if let fs = ws.fullscreen, fs.workspace !== ws || fs.node == nil { ws.fullscreen = nil }
            let g = config.outerGap
            let area = m.visibleFrame.insetBy(dx: g, dy: g)
            layoutContainer(ws, area, ws: ws, monitor: m, bars: &bars)
            for f in ws.floating where f.hiddenOffscreen { restoreFloating(f, on: m) }
        }
        for ws in workspaces where !isVisible(ws) {
            for w in ws.allWindows { hide(w, in: ws) }
        }
        overlays.updateTabBars(bars, config: config) { [weak self] w in self?.focusWindow(w) }
        updateUI()
    }

    func layoutContainer(_ c: Container, _ rect: CGRect, ws: Workspace, monitor m: Monitor, bars: inout [TabBarInfo]) {
        c.rect = rect
        let kids = c.children
        guard !kids.isEmpty else { return }
        switch c.layout {
        case .splith, .splitv:
            let horizontal = c.layout == .splith
            let gap = config.innerGap
            let count = CGFloat(kids.count)
            let length = (horizontal ? rect.width : rect.height) - gap * (count - 1)
            let total = kids.reduce(CGFloat(0)) { $0 + $1.fraction }
            var offset = horizontal ? rect.minX : rect.minY
            let end = horizontal ? rect.maxX : rect.maxY
            for (i, k) in kids.enumerated() {
                let share = total > 0 ? k.fraction / total : 1 / count
                var size = (length * share).rounded()
                if i == kids.count - 1 { size = end - offset }
                let r = horizontal
                    ? CGRect(x: offset, y: rect.minY, width: size, height: rect.height)
                    : CGRect(x: rect.minX, y: offset, width: rect.width, height: size)
                place(k, r, ws: ws, monitor: m, bars: &bars)
                offset += size + gap
            }
        case .tabbed, .stacked:
            let th = config.tabHeight
            let barHeight = c.layout == .tabbed ? th : th * CGFloat(kids.count)
            let bar = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: barHeight)
            let content = CGRect(x: rect.minX, y: rect.minY + barHeight,
                                 width: rect.width, height: max(rect.height - barHeight, 100))
            let activeNode = c.lastFocused.flatMap { lf in kids.first { $0 === lf } } ?? kids[0]
            let active = kids.firstIndex { $0 === activeNode } ?? 0
            bars.append(TabBarInfo(id: ObjectIdentifier(c), rect: bar, vertical: c.layout == .stacked,
                                   titles: kids.map { self.tabTitle($0) },
                                   windows: kids.map { self.leafWindow($0) },
                                   active: active))
            for k in kids { place(k, content, ws: ws, monitor: m, bars: &bars) }
        }
    }

    func place(_ node: Node, _ rect: CGRect, ws: Workspace, monitor m: Monitor, bars: inout [TabBarInfo]) {
        if let wn = node as? WindowNode {
            wn.rect = rect
            setFrame(wn.window, ws.fullscreen === wn.window ? m.visibleFrame : rect)
        } else if let c = node as? Container {
            layoutContainer(c, rect, ws: ws, monitor: m, bars: &bars)
        }
    }

    func tabTitle(_ node: Node) -> String {
        if let wn = node as? WindowNode {
            let t = wn.window.title
            return t.isEmpty ? wn.window.appName : t
        }
        if let c = node as? Container {
            return "\(c.layout.rawValue)[\(c.children.map { tabTitle($0) }.joined(separator: " "))]"
        }
        return ""
    }

    func leafWindow(_ node: Node) -> ManagedWindow? {
        (node as? WindowNode)?.window ?? (node as? Container)?.focusedLeaf?.window
    }

    func setFrame(_ w: ManagedWindow, _ rect: CGRect) {
        // Do not fight the user while they drag this window around.
        if NSEvent.pressedMouseButtons != 0 && pendingUserChanges.contains(w.id) { return }
        let r = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                       width: max(rect.width.rounded(), 1), height: max(rect.height.rounded(), 1))
        let wasHidden = w.hiddenOffscreen
        w.hiddenOffscreen = false
        w.expectedFrame = r
        if !wasHidden, let cur = w.element.frame, cur.approxEquals(r) { return }
        AXFrame.set(w.element, pid: w.pid, frame: r)
    }

    /// Parks a window in a corner of its monitor with only one pixel visible. macOS offers no
    /// public API to drive Spaces, so this is how workspaces are emulated (as AeroSpace does).
    func hide(_ w: ManagedWindow, in ws: Workspace) {
        guard !w.hiddenOffscreen else { return }
        let current = w.element.frame
        if w.isFloating, let current { w.savedFloatingFrame = current }
        let size = current?.size ?? CGSize(width: 800, height: 600)
        let m = monitors.first { $0.id == ws.screenID } ?? monitors[0]
        let origin = hiddenOrigin(on: m, size: size)
        w.element.setPosition(origin)
        w.hiddenOffscreen = true
        w.expectedFrame = CGRect(origin: origin, size: size)
    }

    /// After monitors changed, the old parking spots may be in plain view or on no monitor.
    func reparkHiddenWindows() {
        for w in windows.values where w.hiddenOffscreen {
            guard let ws = w.workspace, let size = w.expectedFrame?.size else { continue }
            let m = monitors.first { $0.id == ws.screenID } ?? monitors[0]
            let origin = hiddenOrigin(on: m, size: size)
            w.element.setPosition(origin)
            w.expectedFrame = CGRect(origin: origin, size: size)
        }
    }

    /// Bottom-right or bottom-left corner, whichever overlaps other monitors the least.
    func hiddenOrigin(on m: Monitor, size: CGSize) -> CGPoint {
        let f = m.frame
        let bottomRight = CGPoint(x: f.maxX - 1, y: f.maxY - 1)
        let bottomLeft = CGPoint(x: f.minX - size.width + 1, y: f.maxY - 1)
        func overlap(_ p: CGPoint) -> CGFloat {
            let r = CGRect(origin: p, size: size)
            return monitors.filter { $0 !== m }.reduce(CGFloat(0)) { acc, o in
                let i = r.intersection(o.frame)
                return acc + (i.isNull ? 0 : i.width * i.height)
            }
        }
        return overlap(bottomRight) <= overlap(bottomLeft) ? bottomRight : bottomLeft
    }

    func restoreFloating(_ w: ManagedWindow, on m: Monitor) {
        if let saved = w.savedFloatingFrame, monitors.contains(where: { $0.frame.contains(saved.center) }) {
            AXFrame.set(w.element, pid: w.pid, frame: saved)
            w.hiddenOffscreen = false
        } else {
            centerFloating(w, on: m)
        }
    }

    func centerFloating(_ w: ManagedWindow, on m: Monitor) {
        let vf = m.visibleFrame
        let size = w.savedFloatingFrame?.size ?? w.element.size ?? CGSize(width: vf.width * 0.6, height: vf.height * 0.6)
        let s = CGSize(width: min(size.width, vf.width), height: min(size.height, vf.height))
        AXFrame.set(w.element, pid: w.pid,
                    frame: CGRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height))
        w.hiddenOffscreen = false
    }
}
