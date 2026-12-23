import AppKit

/// A window that staggerd manages.
final class ManagedWindow {
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    let appName: String
    let bundleID: String

    var isFloating = false
    weak var workspace: Workspace?
    weak var node: WindowNode?

    /// The frame staggerd last assigned (Accessibility coordinates).
    var expectedFrame: CGRect?
    /// Where a floating window was before its workspace got hidden.
    var savedFloatingFrame: CGRect?
    /// True while the window is parked off-screen because its workspace is not visible.
    var hiddenOffscreen = false

    init(id: CGWindowID, pid: pid_t, element: AXUIElement, appName: String, bundleID: String) {
        self.id = id
        self.pid = pid
        self.element = element
        self.appName = appName
        self.bundleID = bundleID
    }

    var title: String { element.title ?? "" }
    /// How the log refers to a window: by number only. Titles name documents, sites and people,
    /// and app names show what you were doing and when.
    var logName: String { "window #\(id)" }
}

enum Layout: String {
    case splith, splitv, tabbed, stacked

    var orientation: Orientation {
        switch self {
        case .splith, .tabbed: return .horizontal
        case .splitv, .stacked: return .vertical
        }
    }

    var isSplit: Bool { self == .splith || self == .splitv }
}

class Node {
    weak var parent: Container?
    /// Share of the parent's space (fractions of siblings sum to 1).
    var fraction: CGFloat = 1
    /// Rect assigned during the last layout pass (Accessibility coordinates).
    var rect: CGRect = .zero

    init() {}

    var workspace: Workspace? {
        var n: Node? = self
        while let cur = n {
            if let ws = cur as? Workspace { return ws }
            n = cur.parent
        }
        return nil
    }
}

final class WindowNode: Node {
    let window: ManagedWindow

    init(_ window: ManagedWindow) {
        self.window = window
        super.init()
    }
}

class Container: Node {
    var layout: Layout
    var lastSplitLayout: Layout
    var children: [Node] = []
    weak var lastFocused: Node?

    init(layout: Layout) {
        self.layout = layout
        self.lastSplitLayout = layout.isSplit ? layout : .splith
        super.init()
    }

    func indexOf(_ node: Node) -> Int? { children.firstIndex { $0 === node } }

    func insert(_ node: Node, at index: Int) {
        node.parent = self
        if children.isEmpty {
            node.fraction = 1
        } else {
            let total = children.reduce(CGFloat(0)) { $0 + $1.fraction }
            node.fraction = total / CGFloat(children.count)
        }
        children.insert(node, at: max(0, min(index, children.count)))
        normalizeFractions()
    }

    func remove(_ node: Node) {
        guard let i = indexOf(node) else { return }
        children.remove(at: i)
        node.parent = nil
        normalizeFractions()
        if lastFocused === node {
            lastFocused = children.isEmpty ? nil : children[min(i, children.count - 1)]
        }
    }

    func replace(_ old: Node, with new: Node) {
        guard let i = indexOf(old) else { return }
        new.parent = self
        new.fraction = old.fraction
        children[i] = new
        old.parent = nil
        if lastFocused === old { lastFocused = new }
    }

    /// Swaps positions while keeping the sizes where they were.
    func swapChildren(_ i: Int, _ j: Int) {
        let fi = children[i].fraction, fj = children[j].fraction
        children.swapAt(i, j)
        children[i].fraction = fi
        children[j].fraction = fj
    }

    func normalizeFractions() {
        guard !children.isEmpty else { return }
        let total = children.reduce(CGFloat(0)) { $0 + $1.fraction }
        if total <= 0 {
            for c in children { c.fraction = 1 / CGFloat(children.count) }
        } else {
            for c in children { c.fraction /= total }
        }
    }

    func balance() {
        for c in children {
            c.fraction = 1 / CGFloat(children.count)
            (c as? Container)?.balance()
        }
    }

    /// Follows the focus history down to a window.
    var focusedLeaf: WindowNode? {
        var node: Node = self
        while let c = node as? Container {
            let next: Node?
            if let lf = c.lastFocused, c.children.contains(where: { $0 === lf }) {
                next = lf
            } else {
                next = c.children.first
            }
            guard let n = next else { return nil }
            node = n
        }
        return node as? WindowNode
    }
}

final class Workspace: Container {
    let name: String
    var screenID: CGDirectDisplayID
    var floating: [ManagedWindow] = []
    weak var fullscreen: ManagedWindow?
    weak var lastFocusedWindow: ManagedWindow?
    /// A container selected with "focus parent" (nil = the focused window).
    weak var selected: Node?

    init(name: String, screenID: CGDirectDisplayID, layout: Layout) {
        self.name = name
        self.screenID = screenID
        super.init(layout: layout)
    }

    var tiledWindows: [ManagedWindow] { collectWindows(self) }
    var allWindows: [ManagedWindow] { tiledWindows + floating }
    var isEmpty: Bool { children.isEmpty && floating.isEmpty }

    var focusCandidate: ManagedWindow? {
        if let w = lastFocusedWindow, w.workspace === self { return w }
        return focusedLeaf?.window ?? floating.last
    }

    var number: Int? { Int(name.prefix(while: { $0.isNumber })) }

    static func ordered(_ a: Workspace, _ b: Workspace) -> Bool {
        switch (a.number, b.number) {
        case let (x?, y?) where x != y: return x < y
        case (.some, .none): return true
        case (.none, .some): return false
        default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

func collectWindows(_ node: Node) -> [ManagedWindow] {
    if let w = node as? WindowNode { return [w.window] }
    if let c = node as? Container { return c.children.flatMap { collectWindows($0) } }
    return []
}
