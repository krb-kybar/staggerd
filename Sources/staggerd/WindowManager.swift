import AppKit
import ApplicationServices

final class Monitor {
    let id: CGDirectDisplayID
    /// Full screen frame, Accessibility coordinates.
    var frame: CGRect
    /// Frame minus menu bar and Dock, Accessibility coordinates.
    var visibleFrame: CGRect
    var workspace: Workspace

    init(id: CGDirectDisplayID, frame: CGRect, visibleFrame: CGRect, workspace: Workspace) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.workspace = workspace
    }
}

/// What commands like move/kill/layout operate on.
enum FocusTarget {
    case tiled(Node)
    case floating(ManagedWindow)
    case none
}

final class WindowManager {
    static let shared = WindowManager()

    var config = Config() { didSet { publishHotkeys() } }
    var windows: [CGWindowID: ManagedWindow] = [:]
    var workspaces: [Workspace] = []
    var monitors: [Monitor] = []
    var focusedMonitorID: CGDirectDisplayID = 0
    var observers: [pid_t: AppObserver] = [:]
    var mode = "default" { didSet { publishHotkeys() } }
    var previousWorkspaceName: String?
    var started = false { didSet { publishHotkeys() } }

    /// After staggerd switches workspaces itself, stale focus notifications must not drag us back.
    var suppressFocusFollowUntil = Date.distantPast
    var layoutScheduled = false
    var pendingUserChanges = Set<CGWindowID>()
    var userChangeTimer: Timer?
    var userDragDetected = false
    var reconcileTimer: Timer?
    var keyboardRetryTimer: Timer?
    var isInitialScan = false
    var lastMouseWindowID: CGWindowID?

    /// True while the screen is locked or asleep: the layout is frozen (see Suspend.swift).
    var suspended = false
    var removalSnapshot: LayoutSnapshot?
    /// Windows their apps have not reported again since unlocking.
    var unconfirmed = Set<CGWindowID>()
    var settleDeadline = Date.distantPast
    /// Name of the workspace a disconnected monitor was showing, for when it comes back.
    var lastShown: [CGDirectDisplayID: String] = [:]

    let keyboard = KeyboardHook()
    let statusBar = StatusBar()
    let overlays = Overlays()
    let launcher = Launcher()

    // MARK: - Derived state

    var focusedMonitor: Monitor { monitors.first { $0.id == focusedMonitorID } ?? monitors[0] }
    var focusedWorkspace: Workspace { focusedMonitor.workspace }

    var focusedWindow: ManagedWindow? {
        let ws = focusedWorkspace
        if let w = ws.lastFocusedWindow, w.workspace === ws { return w }
        return nil
    }

    func monitor(showing ws: Workspace) -> Monitor? { monitors.first { $0.workspace === ws } }
    func isVisible(_ ws: Workspace) -> Bool { monitor(showing: ws) != nil }

    func monitorFor(_ ws: Workspace) -> Monitor {
        monitor(showing: ws) ?? monitors.first { $0.id == ws.screenID } ?? focusedMonitor
    }

    /// Monitors left to right (top to bottom on ties), like the physical desk.
    var orderedMonitors: [Monitor] {
        monitors.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
    }

    // MARK: - Startup

    func start() {
        guard !started else { return }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        config = Config.load()
        KeyRemap.apply(config.keyRemaps)
        setupMonitors()
        started = true
        statusBar.setup()
        launcher.onOpenChange = { [weak self] _ in self?.publishHotkeys() }
        installObservers()

        isInitialScan = true
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            observe(app)
        }
        isInitialScan = false

        keyboard.setMouseTracking(config.focusFollowsMouse)
        if !keyboard.start() {
            logMsg("could not create the keyboard event tap; retrying (is Accessibility permission granted?)")
            keyboardRetryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                if let self, self.keyboard.start() {
                    self.keyboard.setMouseTracking(self.config.focusFollowsMouse)
                    t.invalidate()
                    logMsg("keyboard event tap installed")
                }
            }
        }
        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.reconcileAll()
        }
        for cmd in config.startupExecs + config.alwaysExecs { spawn(cmd) }

        applyLayoutNow()
        syncFocusFromSystem(allowSwitch: false)
        logMsg("staggerd \(staggerdVersion) started: \(windows.count) windows, \(monitors.count) monitor(s)")
    }

    private func installObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        func appFrom(_ n: Notification) -> NSRunningApplication? {
            n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        }

        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = appFrom(n) else { return }
            self.observe(app)
            let pid = app.processIdentifier
            for delay in [0.3, 1.0, 2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refreshApp(pid) }
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            // While suspended this waits for reconcileAll, which runs on resume.
            guard let self, let app = appFrom(n), !self.updateSuspension() else { return }
            let pid = app.processIdentifier
            self.observers[pid]?.stop()
            self.observers[pid] = nil
            self.removeWindows(of: pid)
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.syncFocusFromSystem(allowSwitch: true)
        }
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = appFrom(n) else { return }
            self.refreshApp(app.processIdentifier)
        }
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = appFrom(n) else { return }
            self.refreshApp(app.processIdentifier)
        }
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reconcileAll()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                // Displays come and go around sleep; resume() reads them again.
                guard let self, !self.updateSuspension() else { return }
                self.setupMonitors()
                self.applyLayoutNow()
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.updateSuspension() }
        }
        // Only a hint to look at the session: any program can post these.
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.updateSuspension()
            }
        }
    }

    func setupMonitors() {
        updateMonitors(NSScreen.screens.map {
            (id: $0.displayID, frame: Coords.flip($0.frame), visibleFrame: Coords.flip($0.visibleFrame))
        })
    }

    /// Builds one Monitor per screen, keeping the workspace of screens that still exist.
    func updateMonitors(_ screens: [(id: CGDirectDisplayID, frame: CGRect, visibleFrame: CGRect)]) {
        // No screens at all is a passing state while displays sleep: keep what we have.
        if screens.isEmpty, !monitors.isEmpty { return }
        let oldFrames = monitors.map { $0.frame }
        for m in monitors where !screens.contains(where: { $0.id == m.id }) {
            lastShown[m.id] = m.workspace.name
        }
        var newMonitors: [Monitor] = []
        for screen in screens {
            if let existing = monitors.first(where: { $0.id == screen.id }) {
                existing.frame = screen.frame
                existing.visibleFrame = screen.visibleFrame
                newMonitors.append(existing)
            } else {
                let ws = workspaceForNewMonitor(id: screen.id, taken: newMonitors.map { $0.workspace })
                newMonitors.append(Monitor(id: screen.id, frame: screen.frame, visibleFrame: screen.visibleFrame, workspace: ws))
            }
        }
        if newMonitors.isEmpty {
            let fallback = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let ws = workspaceForNewMonitor(id: 0, taken: [])
            newMonitors.append(Monitor(id: 0, frame: fallback, visibleFrame: fallback, workspace: ws))
        }
        monitors = newMonitors
        if !monitors.contains(where: { $0.id == focusedMonitorID }) {
            focusedMonitorID = monitors[0].id
        }
        if monitors.map({ $0.frame }) != oldFrames { reparkHiddenWindows() }
    }

    private func workspaceForNewMonitor(id: CGDirectDisplayID, taken: [Workspace]) -> Workspace {
        let shown = taken + monitors.map { $0.workspace }
        if let name = lastShown.removeValue(forKey: id),
           let ws = workspaces.first(where: { $0.name == name }), !shown.contains(where: { $0 === ws }) {
            ws.screenID = id
            return ws
        }
        if let ws = workspaces.first(where: { candidate in
            candidate.screenID == id && !shown.contains(where: { $0 === candidate })
        }) {
            return ws
        }
        var n = 1
        while workspaces.contains(where: { $0.name == String(n) }) { n += 1 }
        return workspace(named: String(n), screenID: id)
    }

    // MARK: - Window discovery

    func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard Sys.live, pid != getpid(), app.activationPolicy == .regular else { return }
        if observers[pid] == nil, let o = AppObserver(pid: pid) { observers[pid] = o }
        refreshApp(pid)
    }

    /// Re-reads the window list of one application and adds/removes windows accordingly.
    func refreshApp(_ pid: pid_t) {
        guard Sys.live, started, pid != getpid(), !updateSuspension() else { return }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.activationPolicy == .regular else {
            removeWindows(of: pid)
            return
        }
        if observers[pid] == nil, let o = AppObserver(pid: pid) { observers[pid] = o }
        observers[pid]?.ensureRegistered()
        if app.isHidden {
            removeWindows(of: pid)
            return
        }
        let axApp = AXUIElementCreateApplication(pid)
        // nil means the app did not answer: keep what we have rather than dropping windows.
        guard let elements = axApp.elements(kAXWindowsAttribute) else { return }

        var seen = Set<CGWindowID>()
        var changed = false
        for el in elements {
            guard let id = el.windowID else { continue }
            unconfirmed.remove(id)
            if windows[id] != nil {
                if el.bool(kAXMinimizedAttribute) == true || el.bool("AXFullScreen") == true { continue }
                seen.insert(id)
            } else if isManageable(el) {
                seen.insert(id)
                addWindow(el, id: id, app: app)
                changed = true
            }
        }
        for w in windows.values where w.pid == pid && !seen.contains(w.id) && mayRemoveMissing(w.id) {
            removeWindow(w)
            changed = true
        }
        if changed { scheduleLayout() }
    }

    func isManageable(_ el: AXUIElement) -> Bool {
        guard el.role == (kAXWindowRole as String) else { return false }
        let sub = el.subrole ?? ""
        guard ["AXStandardWindow", "AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(sub) else { return false }
        if el.bool(kAXMinimizedAttribute) == true { return false }
        if el.bool("AXFullScreen") == true { return false }
        guard let s = el.size, s.width > 1, s.height > 1 else { return false }
        return true
    }

    func addWindow(_ el: AXUIElement, id: CGWindowID, app: NSRunningApplication) {
        let mw = ManagedWindow(id: id, pid: app.processIdentifier, element: el,
                               appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "")
        mw.isFloating = shouldFloat(mw)
        windows[id] = mw
        observers[mw.pid]?.watch(el)

        let ws: Workspace
        if let name = config.assignment(for: mw) {
            ws = workspace(named: name)
        } else if isInitialScan, let f = el.frame, let m = monitors.first(where: { $0.frame.contains(f.center) }) {
            ws = m.workspace
        } else {
            ws = focusedWorkspace
        }
        attach(mw, to: ws)

        // A floating window left off-screen (e.g. after a crash) is brought back.
        if mw.isFloating, isVisible(ws), let f = el.frame, !monitors.contains(where: { $0.frame.contains(f.center) }) {
            centerFloating(mw, on: monitorFor(ws))
        }
        logMsg("managing", mw.logName, "on workspace", ws.name, mw.isFloating ? "(floating)" : "")
    }

    func shouldFloat(_ w: ManagedWindow) -> Bool {
        if let rule = config.floatingRule(for: w) { return rule }
        if w.element.subrole != "AXStandardWindow" { return true }
        if !w.element.isSettable(kAXSizeAttribute) { return true }
        if w.element.element("AXFullScreenButton") == nil && w.element.element("AXZoomButton") == nil { return true }
        return false
    }

    func removeWindow(_ w: ManagedWindow) {
        noteRemoval()
        let wasFocused = (w === focusedWindow)
        let ws = w.workspace
        detach(w)
        windows[w.id] = nil
        logMsg("unmanaging", w.logName)
        if let ws {
            if wasFocused, isVisible(ws) {
                suppressFocusFollowUntil = Date().addingTimeInterval(0.6)
                if let next = ws.focusCandidate { focusWindow(next) }
            }
            garbageCollect(ws)
        }
        scheduleLayout()
    }

    func removeWindows(of pid: pid_t) {
        for w in windows.values where w.pid == pid { removeWindow(w) }
    }

    /// IDs of all windows that exist in the window server (nil if the query failed).
    func existingWindowIDs() -> Set<CGWindowID>? {
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// Periodic safety net for missed notifications.
    func reconcileAll() {
        guard Sys.live, started, !updateSuspension() else { return }
        let apps = NSWorkspace.shared.runningApplications
        for app in apps where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            if observers[app.processIdentifier] == nil { observe(app) } else { refreshApp(app.processIdentifier) }
        }
        // The screen may have locked while the apps were being asked.
        guard !updateSuspension() else { return }
        let running = Set(apps.map { $0.processIdentifier })
        for (pid, o) in observers where !running.contains(pid) {
            o.stop()
            observers[pid] = nil
            removeWindows(of: pid)
        }
        if let existing = existingWindowIDs() {
            for w in windows.values where !existing.contains(w.id) && mayRemoveMissing(w.id) { removeWindow(w) }
        }
        // Some apps move their windows by themselves; keep hidden windows parked.
        for w in windows.values where w.hiddenOffscreen {
            if let e = w.expectedFrame, let f = w.element.frame,
               abs(f.minX - e.minX) > 2 || abs(f.minY - e.minY) > 2 {
                w.element.setPosition(e.origin)
            }
        }
        if NSEvent.pressedMouseButtons == 0 { scheduleLayout() }
    }

    // MARK: - Tree bookkeeping

    func attach(_ w: ManagedWindow, to ws: Workspace) {
        w.workspace = ws
        if w.isFloating {
            ws.floating.append(w)
            return
        }
        let node = WindowNode(w)
        w.node = node
        let anchor: Node? = {
            if let sel = ws.selected, sel !== ws, sel.workspace === ws { return sel }
            return ws.focusedLeaf
        }()
        if let anchor, let p = anchor.parent, let i = p.indexOf(anchor) {
            p.insert(node, at: i + 1)
        } else {
            ws.insert(node, at: ws.children.count)
        }
    }

    func detach(_ w: ManagedWindow) {
        guard let ws = w.workspace else { return }
        if let node = w.node, let p = node.parent {
            p.remove(node)
            cleanup(p)
        }
        w.node = nil
        ws.floating.removeAll { $0 === w }
        if ws.fullscreen === w { ws.fullscreen = nil }
        if ws.lastFocusedWindow === w { ws.lastFocusedWindow = nil }
        ws.selected = nil
        w.workspace = nil
    }

    /// Removes empty containers, collapses single-child containers and flattens the root.
    func cleanup(_ start: Container) {
        let ws = start.workspace
        var c: Container? = start
        while let cur = c {
            let parent = cur.parent
            if !(cur is Workspace), let parent {
                if cur.children.isEmpty {
                    parent.remove(cur)
                } else if cur.children.count == 1 {
                    parent.replace(cur, with: cur.children[0])
                }
            }
            c = parent
        }
        if let ws, ws.children.count == 1, let only = ws.children[0] as? Container {
            ws.layout = only.layout
            ws.lastSplitLayout = only.lastSplitLayout
            ws.children = []
            for k in only.children {
                k.parent = ws
                ws.children.append(k)
            }
            ws.lastFocused = only.lastFocused
        }
    }

    func setFocusChain(_ w: ManagedWindow) {
        guard let node = w.node else { return }
        var child: Node = node
        while let p = child.parent {
            p.lastFocused = child
            child = p
        }
    }

    func markFocused(_ w: ManagedWindow) {
        guard let ws = w.workspace else { return }
        ws.lastFocusedWindow = w
        ws.selected = nil
        setFocusChain(w)
        if let m = monitor(showing: ws) { focusedMonitorID = m.id }
    }

    // MARK: - Focus

    /// Called whenever macOS reports a focus change (clicks, Cmd-Tab, app activation...).
    func syncFocusFromSystem(allowSwitch: Bool) {
        guard Sys.live, started, !suspended, let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        guard pid != getpid() else { return }
        let axApp = AXUIElementCreateApplication(pid)
        guard let el = axApp.element(kAXFocusedWindowAttribute), let id = el.windowID else {
            updateUI()
            return
        }
        if windows[id] == nil { refreshApp(pid) }
        guard let w = windows[id], let ws = w.workspace else {
            updateUI()
            return
        }
        if w === focusedWindow {
            updateUI()
            return
        }
        if !isVisible(ws) {
            // e.g. Cmd-Tab to an app whose window lives on a hidden workspace: follow it.
            guard allowSwitch, Date() > suppressFocusFollowUntil else { return }
            markFocused(w)
            show(ws, focus: false)
            return
        }
        markFocused(w)
        scheduleLayout() // refreshes tab bars
        updateUI()
    }

    func focusWindow(_ w: ManagedWindow) {
        guard let ws = w.workspace else { return }
        markFocused(w)
        if !isVisible(ws) { show(ws, focus: false) }
        if Sys.live, !SkyLight.focus(pid: w.pid, windowID: w.id) {
            if let app = NSRunningApplication(processIdentifier: w.pid) {
                _ = app.activate(options: [.activateIgnoringOtherApps])
            }
        }
        w.element.set(kAXMainAttribute, kCFBooleanTrue)
        w.element.perform(kAXRaiseAction)
        if Sys.live, config.mouseFollowsFocus, !w.isFloating, let f = w.expectedFrame, !f.contains(Coords.mouseLocation()) {
            CGWarpMouseCursorPosition(f.center)
        }
        lastMouseWindowID = w.id
        updateUI()
    }

    // MARK: - Workspaces

    @discardableResult
    func workspace(named name: String, screenID: CGDirectDisplayID? = nil) -> Workspace {
        if let ws = workspaces.first(where: { $0.name == name }) { return ws }
        let screen = screenID ?? (monitors.isEmpty ? 0 : focusedMonitorID)
        let ws = Workspace(name: name, screenID: screen, layout: config.defaultLayout)
        workspaces.append(ws)
        workspaces.sort(by: Workspace.ordered)
        return ws
    }

    func switchToWorkspace(_ requested: String, allowBackAndForth: Bool = true) {
        var name = requested
        if name == focusedWorkspace.name {
            guard allowBackAndForth, config.autoBackAndForth, let prev = previousWorkspaceName else { return }
            name = prev
        }
        show(workspace(named: name), focus: true)
    }

    /// Makes a workspace visible (on the monitor it belongs to) and optionally focuses its window.
    func show(_ target: Workspace, focus: Bool) {
        let before = focusedWorkspace
        if let m = monitor(showing: target) {
            focusedMonitorID = m.id
        } else {
            let m = monitors.first(where: { $0.id == target.screenID }) ?? focusedMonitor
            let old = m.workspace
            m.workspace = target
            target.screenID = m.id
            focusedMonitorID = m.id
            if old !== target { garbageCollect(old) }
        }
        if before !== target {
            previousWorkspaceName = before.name
            garbageCollect(before)
        }
        suppressFocusFollowUntil = Date().addingTimeInterval(0.6)
        applyLayoutNow()
        if focus, let w = target.focusCandidate { focusWindow(w) }
        updateUI()
    }

    /// Empty workspaces disappear when they are not shown (like i3).
    func garbageCollect(_ ws: Workspace) {
        if !isVisible(ws) && ws.isEmpty {
            workspaces.removeAll { $0 === ws }
        }
    }

    func relativeWorkspace(_ offset: Int) -> Workspace? {
        let list = workspaces.filter { !$0.isEmpty || isVisible($0) }
        guard !list.isEmpty, let i = list.firstIndex(where: { $0 === focusedWorkspace }) else { return nil }
        return list[((i + offset) % list.count + list.count) % list.count]
    }

    func nextFreeWorkspaceName() -> String {
        var n = 1
        while workspaces.contains(where: { $0.name == String(n) }) { n += 1 }
        return String(n)
    }

    // MARK: - Events

    func handleAXNotification(_ name: String, element: AXUIElement) {
        guard started else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        switch name {
        case kAXWindowCreatedNotification:
            refreshApp(pid)
            syncFocusFromSystem(allowSwitch: false)
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            syncFocusFromSystem(allowSwitch: true)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            if let id = element.windowID { windowMovedOrResized(id) }
        default:
            // destroyed, (de)miniaturized, hidden, shown
            refreshApp(pid)
        }
    }

    /// Hands the event tap the bindings it should swallow. The tap runs on its own thread
    /// and sees only this copy, so it never waits for the main thread.
    func publishHotkeys() {
        let bindings = started ? (config.modes[mode] ?? []) : []
        keyboard.setTable(HotkeyTable(bindings: bindings, launcherOpen: launcher.isOpen))
    }

    /// Runs the command of a key binding the event tap matched. Main thread.
    /// `hold` is set when the tap is holding keys back for the launcher this command opens.
    func runBinding(_ cmd: String, hold: Int? = nil) {
        defer {
            keyboard.commandFinished()
            if let hold {
                // One turn of the run loop later, when the launcher has the keyboard. If it did
                // not open, the keys are dropped: they were not meant for any other app.
                DispatchQueue.main.async { [self] in
                    let keys = keyboard.endHold(hold)
                    if launcher.isOpen { launcher.type(keys) }
                }
            }
        }
        guard started else { return }
        let result = run(cmd)
        // Only the command's name: its arguments, which the result may quote, can hold secrets.
        if result != "ok" { logMsg("a key binding failed:", CommandParser.tokenize(cmd).first ?? "") }
    }

    func mouseMoved(to p: CGPoint) {
        // Not while the launcher is open: focusing a window would take the keyboard from it
        // and close it before its items can be clicked.
        guard started, config.focusFollowsMouse, !launcher.isOpen, NSEvent.pressedMouseButtons == 0 else { return }
        guard let w = tiledWindow(at: p, excluding: nil) else {
            lastMouseWindowID = nil
            return
        }
        guard w.id != lastMouseWindowID else { return }
        lastMouseWindowID = w.id
        if w !== focusedWindow, !pointInsideFloatingWindow(p) { focusWindow(w) }
    }

    func tiledWindow(at p: CGPoint, excluding: ManagedWindow?) -> ManagedWindow? {
        for m in monitors {
            for w in m.workspace.tiledWindows where w !== excluding {
                if let node = w.node, node.rect.contains(p) { return w }
            }
        }
        return nil
    }

    func pointInsideFloatingWindow(_ p: CGPoint) -> Bool {
        for m in monitors {
            for w in m.workspace.floating where !w.hiddenOffscreen {
                if let f = w.element.frame, f.contains(p) { return true }
            }
        }
        return false
    }

    /// Windows dragged or resized with the mouse: resizing changes the split ratio,
    /// dropping a window onto another one swaps them. Anything else snaps back.
    func windowMovedOrResized(_ id: CGWindowID) {
        guard let w = windows[id], !w.hiddenOffscreen else { return }
        if NSEvent.pressedMouseButtons != 0 { userDragDetected = true }
        pendingUserChanges.insert(id)
        userChangeTimer?.invalidate()
        userChangeTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            self?.processUserChanges()
        }
        if w === focusedWindow { updateBorder() }
    }

    func processUserChanges() {
        if NSEvent.pressedMouseButtons != 0 {
            userChangeTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                self?.processUserChanges()
            }
            return
        }
        let ids = pendingUserChanges
        pendingUserChanges.removeAll()
        let byUser = userDragDetected
        userDragDetected = false
        guard byUser else { return }

        for id in ids {
            guard let w = windows[id], !w.isFloating, let node = w.node, let ws = w.workspace, isVisible(ws),
                  ws.fullscreen !== w, let exp = w.expectedFrame, let cur = w.element.frame else { continue }
            if cur.approxEquals(exp, tolerance: 3) { continue }
            let widthChanged = abs(cur.width - exp.width) > 3
            let heightChanged = abs(cur.height - exp.height) > 3
            if widthChanged || heightChanged {
                if widthChanged {
                    let leftEdgeMoved = abs(cur.minX - exp.minX) > 3
                    resizeTiled(node, .horizontal, deltaPx: cur.width - exp.width, deltaPpt: nil, forwardSide: !leftEdgeMoved)
                }
                if heightChanged {
                    let topEdgeMoved = abs(cur.minY - exp.minY) > 3
                    resizeTiled(node, .vertical, deltaPx: cur.height - exp.height, deltaPpt: nil, forwardSide: !topEdgeMoved)
                }
            } else if let other = tiledWindow(at: Coords.mouseLocation(), excluding: w), let otherNode = other.node {
                swapNodes(node, otherNode)
            }
        }
        applyLayoutNow()
    }

    // MARK: - UI

    func updateUI() {
        guard started else { return }
        updateBorder()
        let shown = workspaces.filter { !$0.isEmpty || isVisible($0) }
        let groups = orderedMonitors.map { m in shown.filter { monitorFor($0) === m } }
        // Empty groups are kept so each monitor keeps its color by position.
        statusBar.update(groups: groups,
                         focused: focusedWorkspace,
                         visible: monitors.map { $0.workspace },
                         mode: mode)
    }

    func updateBorder() {
        let ws = focusedWorkspace
        var rect: CGRect?
        if let sel = ws.selected, sel !== ws, sel.workspace === ws {
            rect = sel.rect
        } else if let w = focusedWindow, !w.hiddenOffscreen,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid {
            rect = w.element.frame
        }
        overlays.setBorder(rect, config: config)
    }

    // MARK: - Lifecycle

    func reload() {
        guard Sys.live else { return }
        config = Config.load()
        KeyRemap.apply(config.keyRemaps)
        keyboard.setMouseTracking(config.focusFollowsMouse)
        for cmd in config.alwaysExecs { spawn(cmd) }
        if config.modes[mode] == nil { mode = "default" }
        overlays.reset()
        applyLayoutNow()
        logMsg("config re-applied (\(config.errors.count) error(s))")
    }

    func restart() {
        reload()
        reconcileAll()
        applyLayoutNow()
    }

    func quit() {
        guard Sys.live else { return }
        logMsg("exiting, restoring windows")
        restoreAllWindows()
        NSApp.terminate(nil)
    }

    /// Brings every parked window back on screen so nothing is lost when staggerd exits.
    func restoreAllWindows() {
        guard let main = monitors.first else { return }
        let vf = main.visibleFrame
        var offset: CGFloat = 0
        for w in windows.values where w.hiddenOffscreen {
            if w.isFloating, let saved = w.savedFloatingFrame {
                AXFrame.set(w.element, pid: w.pid, frame: saved)
            } else {
                let size = w.element.size ?? CGSize(width: vf.width * 0.6, height: vf.height * 0.6)
                let s = CGSize(width: min(size.width, vf.width), height: min(size.height, vf.height))
                AXFrame.set(w.element, pid: w.pid, frame: CGRect(x: vf.minX + offset, y: vf.minY + offset, width: s.width, height: s.height))
                offset = (offset + 30).truncatingRemainder(dividingBy: 300)
            }
            w.hiddenOffscreen = false
        }
        overlays.hideAll()
    }
}
