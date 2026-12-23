import AppKit

/// Keeps the layout through sleep and screen lock.
///
/// While the session is locked, apps report no windows at all. Taken at face value that means
/// "everything was closed", and after unlocking every window would be adopted again on
/// whichever workspace has the focus. So nothing is added, removed or moved while suspended.
///
/// The windows can vanish a moment before macOS reports the lock, so the layout from before
/// the latest burst of removals is kept, and put back if a lock follows right away.
struct LayoutSnapshot {
    indirect enum Item {
        case window(ManagedWindow, fraction: CGFloat)
        case container(Tree, fraction: CGFloat)
    }

    struct Tree {
        let layout: Layout
        let lastSplitLayout: Layout
        let items: [Item]
        let lastFocused: Int?

        init(_ c: Container) {
            layout = c.layout
            lastSplitLayout = c.lastSplitLayout
            items = c.children.compactMap { k in
                if let w = k as? WindowNode { return .window(w.window, fraction: k.fraction) }
                if let sub = k as? Container { return .container(Tree(sub), fraction: k.fraction) }
                return nil
            }
            lastFocused = c.lastFocused.flatMap { c.indexOf($0) }
        }

        func rebuild(into c: Container) {
            c.layout = layout
            c.lastSplitLayout = lastSplitLayout
            c.children = items.map { item in
                let node: Node
                switch item {
                case let .window(w, fraction):
                    let wn = WindowNode(w)
                    w.node = wn
                    node = wn
                    node.fraction = fraction
                case let .container(tree, fraction):
                    let sub = Container(layout: tree.layout)
                    tree.rebuild(into: sub)
                    node = sub
                    node.fraction = fraction
                }
                node.parent = c
                return node
            }
            c.lastFocused = lastFocused.map { c.children[$0] }
        }
    }

    struct Space {
        let workspace: Workspace
        let screenID: CGDirectDisplayID
        let tree: Tree
        let floating: [ManagedWindow]
        let fullscreen: ManagedWindow?
        let lastFocusedWindow: ManagedWindow?
    }

    let windows: [CGWindowID: ManagedWindow]
    let spaces: [Space]
    let shown: [CGDirectDisplayID: Workspace]
    let focusedMonitorID: CGDirectDisplayID
    let previousWorkspaceName: String?
    /// When the latest removal of the burst happened.
    var lastRemoval: Date
}

extension WindowManager {
    /// Removals closer together than this belong to one burst.
    static let removalBurstGap: TimeInterval = 1.5
    /// A lock this soon after a burst is taken to be its cause.
    static let lockFollowsRemoval: TimeInterval = 3
    /// How long apps get to report their windows again after unlocking.
    static let settleTime: TimeInterval = 10

    /// Checks the session, enters or leaves suspension, and returns whether it is suspended.
    /// The state is always polled, so a missed notification cannot leave it stuck.
    @discardableResult
    func updateSuspension() -> Bool {
        guard Sys.live, started else { return suspended }
        let away = ScreenLock.isLocked || CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if away, !suspended {
            suspend()
        } else if !away, suspended {
            resume()
        }
        return suspended
    }

    func suspend(now: Date = Date()) {
        guard !suspended else { return }
        if let s = removalSnapshot, now.timeIntervalSince(s.lastRemoval) < Self.lockFollowsRemoval {
            restore(s)
        }
        removalSnapshot = nil
        suspended = true
        logMsg("locked or asleep: keeping the layout of \(windows.count) window(s)")
    }

    func resume(now: Date = Date()) {
        guard suspended else { return }
        suspended = false
        unconfirmed = Set(windows.keys)
        settleDeadline = now.addingTimeInterval(Self.settleTime)
        logMsg("unlocked and awake: restoring the layout")
        guard Sys.live else { return }
        setupMonitors()
        reconcileAll()
        applyLayoutNow()
        syncFocusFromSystem(allowSwitch: false)
    }

    /// False for a window its app has not reported since unlocking, until the app had time to.
    func mayRemoveMissing(_ id: CGWindowID, now: Date = Date()) -> Bool {
        !unconfirmed.contains(id) || now >= settleDeadline
    }

    /// Called before a window is removed.
    func noteRemoval(now: Date = Date()) {
        if let s = removalSnapshot, now.timeIntervalSince(s.lastRemoval) < Self.removalBurstGap {
            removalSnapshot?.lastRemoval = now
            return
        }
        removalSnapshot = LayoutSnapshot(
            windows: windows,
            spaces: workspaces.map {
                .init(workspace: $0, screenID: $0.screenID, tree: .init($0), floating: $0.floating,
                      fullscreen: $0.fullscreen, lastFocusedWindow: $0.lastFocusedWindow)
            },
            shown: Dictionary(monitors.map { ($0.id, $0.workspace) }, uniquingKeysWith: { a, _ in a }),
            focusedMonitorID: focusedMonitorID,
            previousWorkspaceName: previousWorkspaceName,
            lastRemoval: now)
    }

    func restore(_ s: LayoutSnapshot) {
        // Windows that appeared since the snapshot are kept, on the workspace of the same name.
        let newcomers = windows.values.filter { s.windows[$0.id] == nil }
            .sorted { $0.id < $1.id }
            .map { ($0, $0.workspace?.name) }
        let current = monitors.map { ($0, $0.workspace.name) }

        workspaces = s.spaces.map { $0.workspace }
        windows = s.windows
        for space in s.spaces {
            let ws = space.workspace
            ws.screenID = space.screenID
            space.tree.rebuild(into: ws)
            ws.floating = space.floating
            ws.fullscreen = space.fullscreen
            ws.lastFocusedWindow = space.lastFocusedWindow
            ws.selected = nil
            for w in ws.tiledWindows + space.floating { w.workspace = ws }
            for w in space.floating { w.node = nil }
        }

        // Monitors known to the snapshot show what they showed; others keep their workspace
        // unless it is taken.
        var taken: [Workspace] = []
        for m in monitors {
            if let ws = s.shown[m.id] {
                m.workspace = ws
                taken.append(ws)
            }
        }
        for (m, name) in current where s.shown[m.id] == nil {
            var ws = workspace(named: name, screenID: m.id)
            if taken.contains(where: { $0 === ws }) {
                ws = workspace(named: nextFreeWorkspaceName(), screenID: m.id)
            }
            m.workspace = ws
            taken.append(ws)
        }
        if monitors.contains(where: { $0.id == s.focusedMonitorID }) { focusedMonitorID = s.focusedMonitorID }
        previousWorkspaceName = s.previousWorkspaceName

        for (w, name) in newcomers {
            windows[w.id] = w
            attach(w, to: name.map { workspace(named: $0) } ?? focusedWorkspace)
        }
    }
}
