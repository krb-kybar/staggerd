import AppKit

extension WindowManager {
    /// Runs an i3 command (or a chain separated by ';' / ','). Returns "ok" or the error/output text.
    @discardableResult
    func run(_ input: String) -> String {
        guard started else { return "staggerd is not ready (Accessibility permission missing?)" }
        var results: [String] = []
        for segment in CommandParser.splitChain(input) {
            let r = execute(segment)
            if !r.isEmpty { results.append(r) }
        }
        scheduleLayout()
        return results.isEmpty ? "ok" : results.joined(separator: "\n")
    }

    private func execute(_ segment: String) -> String {
        let line = segment.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return "" }
        let raw = CommandParser.tokenize(line)
        guard let first = raw.first?.lowercased() else { return "" }
        let rawArgs = Array(raw.dropFirst())
        let args = rawArgs.map { $0.lowercased() }

        switch first {
        case "exec", "exec_always":
            var rest = String(line.dropFirst(first.count)).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("--no-startup-id") {
                rest = String(rest.dropFirst("--no-startup-id".count)).trimmingCharacters(in: .whitespaces)
            }
            spawn(rest)
            return ""
        case "launcher": return cmdLauncher(args)
        case "focus": return cmdFocus(args)
        case "move": return cmdMove(args, rawArgs)
        case "workspace": return cmdWorkspace(rawArgs)
        case "split":
            switch args.first ?? "" {
            case "h", "horizontal": split(.horizontal)
            case "v", "vertical": split(.vertical)
            case "t", "toggle": split(nil)
            default: return "split: expected h, v or toggle"
            }
            return ""
        case "layout": return cmdLayout(args)
        case "fullscreen": return cmdFullscreen(args)
        case "floating": return cmdFloating(args)
        case "kill": cmdKill(); return ""
        case "resize": return cmdResize(args)
        case "balance": cmdBalance(); return ""
        case "mode":
            let name = rawArgs.filter { !$0.hasPrefix("--") }.joined(separator: " ")
            guard config.modes[name] != nil || name == "default" else { return "unknown mode '\(name)'" }
            mode = name
            updateUI()
            return ""
        case "reload": reload(); return ""
        case "restart": restart(); return ""
        case "exit": quit(); return ""
        case "nop": return ""
        case "get_workspaces": return workspacesDescription()
        case "get_tree": return treeDescription()
        case "get_version": return "staggerd \(staggerdVersion)"
        default: return "unknown command '\(first)'"
        }
    }

    func spawn(_ command: String) {
        guard !command.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        let extra = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = (env["PATH"].map { "\($0):" } ?? "") + extra
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            logMsg("exec failed:", command, error)
        }
    }

    private func cmdLauncher(_ a: [String]) -> String {
        guard let source = Launcher.Source(rawValue: a.first ?? "apps") else {
            return "launcher: expected apps, commands or all"
        }
        if launcher.isOpen {
            launcher.close()
            return ""
        }
        launcher.onLaunchApp = { url in
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
                if let error { logMsg("launcher: could not open", url.path, error) }
            }
        }
        launcher.onRunCommand = { [weak self] cmd in self?.spawn(cmd) }
        launcher.onCancel = { [weak self] in
            // Hand keyboard focus back to the window that had it.
            if let self, let w = self.focusedWindow { self.focusWindow(w) }
        }
        let style = Launcher.Style(background: config.tabInactiveColor,
                                   text: config.tabInactiveTextColor,
                                   selectedBackground: config.tabActiveColor,
                                   selectedText: config.tabActiveTextColor)
        launcher.show(on: focusedMonitor.visibleFrame, source: source, style: style)
        return ""
    }

    func currentTarget() -> FocusTarget {
        let ws = focusedWorkspace
        if let sel = ws.selected, sel !== ws, sel.workspace === ws { return .tiled(sel) }
        if let w = focusedWindow {
            if w.isFloating { return .floating(w) }
            if let n = w.node { return .tiled(n) }
        }
        if let leaf = ws.focusedLeaf { return .tiled(leaf) }
        return .none
    }

    // MARK: - focus

    private func cmdFocus(_ a: [String]) -> String {
        guard let what = a.first else { return "focus: missing argument" }
        if let dir = Direction(rawValue: what) {
            focusDirection(dir)
            return ""
        }
        switch what {
        case "parent": focusParent()
        case "child": focusChild()
        case "mode_toggle": focusModeToggle(nil)
        case "floating": focusModeToggle(true)
        case "tiling": focusModeToggle(false)
        case "output":
            guard a.count > 1, let m = resolveOutput(a[1]) else { return "focus output: no such output" }
            focusedMonitorID = m.id
            if let w = m.workspace.focusCandidate { focusWindow(w) } else { updateUI() }
        default: return "focus: unknown argument '\(what)'"
        }
        return ""
    }

    func focusDirection(_ dir: Direction) {
        switch currentTarget() {
        case .tiled(let node):
            if let target = neighbor(of: node, dir) {
                if let w = leafWindow(target) { focusWindow(w) }
                return
            }
        case .floating(let w):
            if let next = geometricNeighbor(of: w, dir) {
                focusWindow(next)
                return
            }
        case .none:
            break
        }
        if let m = adjacentMonitor(dir, from: focusedMonitor) {
            focusedMonitorID = m.id
            if let w = m.workspace.focusCandidate { focusWindow(w) } else { updateUI() }
        }
    }

    /// i3 semantics: walk up until a container with the right orientation has a sibling that way.
    func neighbor(of node: Node, _ dir: Direction) -> Node? {
        var cur = node
        while let p = cur.parent {
            if p.layout.orientation == dir.orientation, let i = p.indexOf(cur) {
                let j = dir.isForward ? i + 1 : i - 1
                if j >= 0 && j < p.children.count { return p.children[j] }
            }
            cur = p
        }
        return nil
    }

    func geometricNeighbor(of w: ManagedWindow, _ dir: Direction) -> ManagedWindow? {
        guard let from = w.element.frame?.center else { return nil }
        var best: (ManagedWindow, CGFloat)?
        for m in monitors {
            for c in m.workspace.allWindows where c !== w {
                guard let f = c.isFloating ? c.element.frame : c.expectedFrame else { continue }
                let p = f.center
                let dx = p.x - from.x, dy = p.y - from.y
                let ok: Bool
                switch dir {
                case .left: ok = dx < -1
                case .right: ok = dx > 1
                case .up: ok = dy < -1
                case .down: ok = dy > 1
                }
                guard ok else { continue }
                let score = dir.orientation == .horizontal ? abs(dx) + 2 * abs(dy) : abs(dy) + 2 * abs(dx)
                if best == nil || score < best!.1 { best = (c, score) }
            }
        }
        return best?.0
    }

    func adjacentMonitor(_ dir: Direction, from m: Monitor) -> Monitor? {
        let c = m.frame.center
        var best: (Monitor, CGFloat)?
        for o in monitors where o !== m {
            let p = o.frame.center
            let dx = p.x - c.x, dy = p.y - c.y
            let ok: Bool
            switch dir {
            case .left: ok = dx < 0
            case .right: ok = dx > 0
            case .up: ok = dy < 0
            case .down: ok = dy > 0
            }
            guard ok else { continue }
            let score = dir.orientation == .horizontal ? abs(dx) + 2 * abs(dy) : abs(dy) + 2 * abs(dx)
            if best == nil || score < best!.1 { best = (o, score) }
        }
        return best?.0
    }

    func resolveOutput(_ arg: String) -> Monitor? {
        if let dir = Direction(rawValue: arg) { return adjacentMonitor(dir, from: focusedMonitor) }
        guard let i = monitors.firstIndex(where: { $0 === focusedMonitor }) else { return nil }
        switch arg {
        case "next": return monitors[(i + 1) % monitors.count]
        case "prev": return monitors[(i - 1 + monitors.count) % monitors.count]
        case "primary": return monitors.first
        default:
            // Numbered outputs count left to right (top to bottom on ties), like the physical desk.
            guard let n = Int(arg), n >= 1, n <= monitors.count else { return nil }
            return orderedMonitors[n - 1]
        }
    }

    func focusParent() {
        guard case .tiled(let node) = currentTarget(), let p = node.parent, !(p is Workspace) else { return }
        focusedWorkspace.selected = p
        updateUI()
    }

    func focusChild() {
        let ws = focusedWorkspace
        guard let sel = ws.selected as? Container else { return }
        let child = sel.lastFocused.flatMap { lf in sel.children.first { $0 === lf } } ?? sel.children.first
        ws.selected = (child is WindowNode) ? nil : child
        updateUI()
    }

    func focusModeToggle(_ toFloating: Bool?) {
        let ws = focusedWorkspace
        let current = focusedWindow
        let wantFloating = toFloating ?? !(current?.isFloating ?? false)
        if wantFloating {
            if let w = ws.floating.last(where: { $0 !== current }) ?? ws.floating.last { focusWindow(w) }
        } else if let leaf = ws.focusedLeaf {
            focusWindow(leaf.window)
        }
    }

    // MARK: - move

    private func cmdMove(_ lower: [String], _ rawArgs: [String]) -> String {
        var a = lower
        var raw = rawArgs
        guard !a.isEmpty else { return "move: missing argument" }

        if let dir = Direction(rawValue: a[0]) {
            let amount = a.count > 1 ? CGFloat(Double(a[1]) ?? 20) : 20
            moveDirection(dir, floatingAmount: amount)
            return ""
        }
        if a[0] == "workspace", a.count >= 4, a[1] == "to", a[2] == "output" {
            moveWorkspaceToOutput(a[3])
            return ""
        }
        if a[0] == "position" || (a[0] == "window" && a.count > 1 && a[1] == "position") {
            if case .floating(let w) = currentTarget() { centerFloating(w, on: focusedMonitor) }
            return ""
        }
        if a[0] == "container" || a[0] == "window" {
            a.removeFirst(); raw.removeFirst()
        }
        if a.first == "to" {
            a.removeFirst(); raw.removeFirst()
        }
        guard let kind = a.first else { return "move: missing target" }
        if kind == "workspace" {
            a.removeFirst(); raw.removeFirst()
            let keep = raw.indices.filter { !raw[$0].hasPrefix("--") }
            let fa = keep.map { a[$0] }, fr = keep.map { raw[$0] }
            guard let name = resolveWorkspaceName(fa, fr) else { return "move: bad workspace" }
            moveTarget(toWorkspace: workspace(named: name))
            return ""
        }
        if kind == "output", a.count > 1 {
            guard let m = resolveOutput(a[1]) else { return "move: no such output" }
            moveTarget(toWorkspace: m.workspace)
            return ""
        }
        return "move: unsupported '\(lower.joined(separator: " "))'"
    }

    func moveDirection(_ dir: Direction, floatingAmount: CGFloat) {
        switch currentTarget() {
        case .floating(let w):
            guard var f = w.element.frame else { return }
            switch dir {
            case .left: f.origin.x -= floatingAmount
            case .right: f.origin.x += floatingAmount
            case .up: f.origin.y -= floatingAmount
            case .down: f.origin.y += floatingAmount
            }
            w.element.setPosition(f.origin)
            updateUI()
        case .tiled(let node):
            moveNode(node, dir)
        case .none:
            break
        }
    }

    /// Port of i3's "move <direction>" for tiled containers.
    func moveNode(_ node: Node, _ dir: Direction) {
        guard let ws = node.workspace else { return }
        var cur: Node = node
        while let p = cur.parent {
            if p.layout.orientation == dir.orientation, let i = p.indexOf(cur) {
                let j = dir.isForward ? i + 1 : i - 1
                if cur === node {
                    if j >= 0 && j < p.children.count {
                        let sibling = p.children[j]
                        if let sc = sibling as? Container {
                            // Move into the neighbouring container.
                            p.remove(node)
                            let at = sc.layout.orientation == dir.orientation
                                ? (dir.isForward ? 0 : sc.children.count)
                                : sc.children.count
                            sc.insert(node, at: at)
                            cleanup(p)
                        } else {
                            p.swapChildren(i, j)
                        }
                        finishMove()
                        return
                    }
                } else {
                    // The node is nested deeper: take it out and put it next to its ancestor.
                    guard let oldParent = node.parent else { return }
                    oldParent.remove(node)
                    let ci = p.indexOf(cur) ?? 0
                    p.insert(node, at: dir.isForward ? ci + 1 : ci)
                    cleanup(oldParent)
                    finishMove()
                    return
                }
            }
            cur = p
        }

        // Reached the workspace root without being able to move.
        let alone = ws.children.count == 1 && ws.children[0] === node
        if ws.layout.orientation == dir.orientation || alone {
            if let m = adjacentMonitor(dir, from: monitorFor(ws)) {
                moveTarget(toWorkspace: m.workspace, follow: true)
            }
            return
        }
        // Re-root: wrap the current content and split the workspace in the requested orientation.
        let wrapper = Container(layout: ws.layout)
        let kids = ws.children
        ws.children = []
        for k in kids {
            k.parent = wrapper
            wrapper.children.append(k)
        }
        wrapper.lastFocused = ws.lastFocused
        ws.layout = dir.orientation == .horizontal ? .splith : .splitv
        ws.lastSplitLayout = ws.layout
        ws.insert(wrapper, at: 0)
        guard let oldParent = node.parent else { return }
        oldParent.remove(node)
        ws.insert(node, at: dir.isForward ? ws.children.count : 0)
        cleanup(oldParent)
        finishMove()
    }

    private func finishMove() {
        if let w = focusedWindow { setFocusChain(w) }
        applyLayoutNow()
    }

    func swapNodes(_ a: Node, _ b: Node) {
        guard let pa = a.parent, let pb = b.parent, let ia = pa.indexOf(a), let ib = pb.indexOf(b) else { return }
        let fa = a.fraction, fb = b.fraction
        pa.children[ia] = b
        pb.children[ib] = a
        a.parent = pb
        b.parent = pa
        a.fraction = fb
        b.fraction = fa
        for w in collectWindows(a) { w.workspace = pb.workspace }
        for w in collectWindows(b) { w.workspace = pa.workspace }
    }

    /// "move container to workspace X" – moves the focused window/container (or floating window).
    func moveTarget(toWorkspace target: Workspace, follow: Bool = false) {
        let source = focusedWorkspace
        guard target !== source else { return }
        let focusedBefore = focusedWindow
        var moved: [ManagedWindow] = []

        switch currentTarget() {
        case .none:
            return
        case .floating(let w):
            detach(w)
            attach(w, to: target)
            moved = [w]
            if isVisible(target) { centerFloating(w, on: monitorFor(target)) }
        case .tiled(let node):
            guard let p = node.parent else { return }
            moved = collectWindows(node)
            p.remove(node)
            cleanup(p)
            source.selected = nil
            for w in moved {
                if source.fullscreen === w { source.fullscreen = nil }
                if source.lastFocusedWindow === w { source.lastFocusedWindow = nil }
                w.workspace = target
            }
            if let anchor = target.focusedLeaf, let ap = anchor.parent, let i = ap.indexOf(anchor) {
                ap.insert(node, at: i + 1)
            } else {
                target.insert(node, at: target.children.count)
            }
        }

        if let w = moved.first(where: { $0 === focusedBefore }) ?? moved.first {
            target.lastFocusedWindow = w
            setFocusChain(w)
        }
        garbageCollect(source)
        if follow {
            show(target, focus: true)
        } else {
            applyLayoutNow()
            if let next = source.focusCandidate { focusWindow(next) } else { updateUI() }
        }
    }

    func moveWorkspaceToOutput(_ arg: String) {
        let src = focusedMonitor
        guard let dst = resolveOutput(arg), dst !== src else { return }
        let ws = src.workspace
        let replacement = workspaces.first { !isVisible($0) && $0 !== ws && $0.screenID == src.id }
            ?? workspace(named: nextFreeWorkspaceName(), screenID: src.id)
        src.workspace = replacement
        replacement.screenID = src.id
        let old = dst.workspace
        dst.workspace = ws
        ws.screenID = dst.id
        garbageCollect(old)
        focusedMonitorID = dst.id
        for f in ws.floating where !f.hiddenOffscreen { centerFloating(f, on: dst) }
        applyLayoutNow()
        if let w = ws.focusCandidate { focusWindow(w) } else { updateUI() }
    }

    // MARK: - workspace

    func resolveWorkspaceName(_ a: [String], _ raw: [String]) -> String? {
        guard let first = a.first else { return nil }
        switch first {
        case "next", "next_on_output": return relativeWorkspace(1)?.name
        case "prev", "prev_on_output": return relativeWorkspace(-1)?.name
        case "back_and_forth": return previousWorkspaceName
        case "current": return focusedWorkspace.name
        case "number":
            let rest = raw.dropFirst().joined(separator: " ")
            guard !rest.isEmpty else { return nil }
            if let n = Int(rest.prefix(while: { $0.isNumber })),
               let existing = workspaces.first(where: { $0.number == n }) {
                return existing.name
            }
            return rest
        default:
            return raw.joined(separator: " ")
        }
    }

    private func cmdWorkspace(_ rawArgs: [String]) -> String {
        let raw = rawArgs.filter { !$0.hasPrefix("--") }
        let a = raw.map { $0.lowercased() }
        guard let name = resolveWorkspaceName(a, raw) else { return "workspace: missing or unknown name" }
        switchToWorkspace(name, allowBackAndForth: a.first != "back_and_forth")
        return ""
    }

    // MARK: - split / layout

    func split(_ o: Orientation?) {
        guard case .tiled(let node) = currentTarget(), let p = node.parent else { return }
        let orientation = o ?? (p.layout.orientation == .horizontal ? .vertical : .horizontal)
        let layout: Layout = orientation == .horizontal ? .splith : .splitv
        if p.children.count == 1 {
            p.layout = layout
            p.lastSplitLayout = layout
            return
        }
        let c = Container(layout: layout)
        p.replace(node, with: c)
        c.insert(node, at: 0)
        c.lastFocused = node
        focusedWorkspace.selected = nil
    }

    private func cmdLayout(_ a: [String]) -> String {
        guard case .tiled(let node) = currentTarget() else { return "" }
        guard let c = (node as? Container) ?? node.parent else { return "" }
        let joined = a.joined(separator: " ")
        let newLayout: Layout
        switch joined {
        case "splith": newLayout = .splith
        case "splitv": newLayout = .splitv
        case "stacking", "stacked": newLayout = .stacked
        case "tabbed": newLayout = .tabbed
        case "default": newLayout = config.defaultLayout
        case "toggle split":
            if c.layout.isSplit {
                newLayout = c.layout == .splith ? .splitv : .splith
            } else {
                newLayout = c.lastSplitLayout
            }
        case "toggle":
            switch c.layout {
            case .stacked: newLayout = .tabbed
            case .tabbed: newLayout = c.lastSplitLayout
            default: newLayout = .stacked
            }
        case "toggle all":
            switch c.layout {
            case .splith: newLayout = .splitv
            case .splitv: newLayout = .stacked
            case .stacked: newLayout = .tabbed
            case .tabbed: newLayout = .splith
            }
        default:
            return "layout: unknown '\(joined)'"
        }
        c.layout = newLayout
        if newLayout.isSplit { c.lastSplitLayout = newLayout }
        applyLayoutNow()
        if let w = focusedWindow { focusWindow(w) } // keep the active tab on top
        return ""
    }

    // MARK: - fullscreen / floating / kill

    private func cmdFullscreen(_ a: [String]) -> String {
        guard let w = focusedWindow, let ws = w.workspace, !w.isFloating else { return "" }
        let arg = a.first ?? "toggle"
        let enable: Bool
        switch arg {
        case "enable": enable = true
        case "disable": enable = false
        default: enable = ws.fullscreen !== w
        }
        if enable {
            ws.fullscreen = w
        } else if ws.fullscreen === w {
            ws.fullscreen = nil
        }
        applyLayoutNow()
        focusWindow(w)
        return ""
    }

    private func cmdFloating(_ a: [String]) -> String {
        guard let w = focusedWindow else { return "" }
        switch a.first ?? "toggle" {
        case "enable": setFloating(w, true)
        case "disable": setFloating(w, false)
        case "toggle": setFloating(w, !w.isFloating)
        default: return "floating: expected enable, disable or toggle"
        }
        return ""
    }

    func setFloating(_ w: ManagedWindow, _ floating: Bool) {
        guard w.isFloating != floating, let ws = w.workspace else { return }
        if !floating, let f = w.element.frame { w.savedFloatingFrame = f }
        detach(w)
        w.isFloating = floating
        attach(w, to: ws)
        if floating {
            let vf = monitorFor(ws).visibleFrame
            let size = w.savedFloatingFrame?.size ?? CGSize(width: vf.width * 0.6, height: vf.height * 0.6)
            let s = CGSize(width: min(size.width, vf.width), height: min(size.height, vf.height))
            AXFrame.set(w.element, pid: w.pid,
                        frame: CGRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height))
        }
        markFocused(w)
        applyLayoutNow()
        focusWindow(w)
    }

    private func cmdKill() {
        switch currentTarget() {
        case .floating(let w): closeWindow(w)
        case .tiled(let node): collectWindows(node).forEach { closeWindow($0) }
        case .none: break
        }
    }

    func closeWindow(_ w: ManagedWindow) {
        if let button = w.element.element(kAXCloseButtonAttribute) {
            button.perform(kAXPressAction)
        } else {
            logMsg("no close button for", w.debugName)
        }
    }

    // MARK: - resize

    private func cmdResize(_ a: [String]) -> String {
        guard a.count >= 2 else { return "resize: expected 'resize grow|shrink width|height [N px] [or N ppt]'" }
        let sign: CGFloat
        switch a[0] {
        case "grow": sign = 1
        case "shrink": sign = -1
        default: return "resize: expected grow or shrink"
        }
        let o: Orientation
        switch a[1] {
        case "width", "left", "right": o = .horizontal
        case "height", "up", "down": o = .vertical
        default: return "resize: expected width or height"
        }
        var px: CGFloat?
        var ppt: CGFloat?
        var i = 2
        while i < a.count {
            if let v = Double(a[i]) {
                let unit = i + 1 < a.count ? a[i + 1] : "px"
                if unit == "ppt" { ppt = CGFloat(v) } else { px = CGFloat(v) }
            }
            i += 1
        }
        switch currentTarget() {
        case .floating(let w):
            guard var f = w.element.frame else { return "" }
            let delta = sign * (px ?? 20)
            if o == .horizontal { f.size.width = max(f.size.width + delta, 50) } else { f.size.height = max(f.size.height + delta, 50) }
            w.element.setSize(f.size)
        case .tiled(let node):
            if ppt == nil && px == nil { ppt = 10 }
            if let ppt {
                resizeTiled(node, o, deltaPx: nil, deltaPpt: sign * ppt, forwardSide: nil)
            } else if let px {
                resizeTiled(node, o, deltaPx: sign * px, deltaPpt: nil, forwardSide: nil)
            }
            applyLayoutNow()
        case .none:
            break
        }
        return ""
    }

    /// Grows `node` (or the nearest ancestor split in orientation `o`) at the expense of a neighbour.
    /// `forwardSide`: true = take from the right/bottom neighbour only, false = left/top only, nil = either.
    @discardableResult
    func resizeTiled(_ node: Node, _ o: Orientation, deltaPx: CGFloat?, deltaPpt: CGFloat?, forwardSide: Bool?) -> Bool {
        var cur = node
        while let p = cur.parent {
            if p.layout.isSplit, p.layout.orientation == o, p.children.count > 1, let i = p.indexOf(cur) {
                var j: Int?
                if let fwd = forwardSide {
                    let k = fwd ? i + 1 : i - 1
                    if k >= 0 && k < p.children.count { j = k }
                } else {
                    j = i + 1 < p.children.count ? i + 1 : i - 1
                }
                if let j {
                    let nb = p.children[j]
                    let total = p.children.reduce(CGFloat(0)) { $0 + $1.fraction }
                    let length = o == .horizontal ? p.rect.width : p.rect.height
                    var delta: CGFloat = 0
                    if let deltaPpt {
                        delta = deltaPpt / 100 * total
                    } else if let deltaPx, length > 0 {
                        delta = deltaPx / length * total
                    }
                    let minF = 0.05 * total
                    delta = min(delta, nb.fraction - minF)
                    delta = max(delta, -(cur.fraction - minF))
                    cur.fraction += delta
                    nb.fraction -= delta
                    return true
                }
            }
            cur = p
        }
        return false
    }

    private func cmdBalance() {
        focusedWorkspace.balance()
        applyLayoutNow()
    }

    // MARK: - introspection (staggerd-msg get_workspaces / get_tree)

    func workspacesDescription() -> String {
        workspaces.map { ws in
            let vis = isVisible(ws) ? "visible" : "hidden"
            let foc = ws === focusedWorkspace ? " focused" : ""
            return "\(ws.name)\t\(vis)\(foc)\t\(ws.allWindows.count) window(s)"
        }.joined(separator: "\n")
    }

    func treeDescription() -> String {
        var out: [String] = []
        func pct(_ f: CGFloat) -> String { String(format: "%.0f%%", Double(f * 100)) }
        func walk(_ n: Node, _ depth: Int) {
            let pad = String(repeating: "  ", count: depth)
            if let ws = n as? Workspace {
                out.append("\(pad)workspace \"\(ws.name)\" [\(ws.layout.rawValue)]\(isVisible(ws) ? " (visible)" : "")")
                for c in ws.children { walk(c, depth + 1) }
                for f in ws.floating { out.append("\(pad)  floating: \(f.debugName) \"\(f.title)\"") }
            } else if let c = n as? Container {
                out.append("\(pad)\(c.layout.rawValue) \(pct(c.fraction))")
                for k in c.children { walk(k, depth + 1) }
            } else if let w = n as? WindowNode {
                out.append("\(pad)\(w.window.debugName) \"\(w.window.title)\" \(pct(w.fraction))")
            }
        }
        for ws in workspaces { walk(ws, 0) }
        return out.joined(separator: "\n")
    }
}
