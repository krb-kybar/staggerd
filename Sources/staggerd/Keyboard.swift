import AppKit

/// The bindings of the current mode, in a form the tap thread can read without touching
/// the window manager's state.
struct HotkeyTable {
    struct Entry {
        let modifiers: CGEventFlags
        let keyCode: UInt16
        let command: String
        let opensLauncher: Bool
        /// Whether holding the key down runs the command again and again.
        let repeats: Bool
    }

    private(set) var entries: [Entry] = []
    /// While the launcher is open, every key goes to it, except the binding that opens it:
    /// pressing that again closes it.
    var launcherOpen = false

    init() {}

    init(bindings: [KeyBinding], launcherOpen: Bool) {
        entries = bindings.map {
            Entry(modifiers: $0.modifiers, keyCode: $0.keyCode, command: $0.command,
                  opensLauncher: CommandParser.tokenize($0.command).first?.lowercased() == "launcher",
                  repeats: HotkeyTable.isRepeatable($0.command))
        }
        self.launcherOpen = launcherOpen
    }

    /// Only steps in a direction and resizing may repeat. Anything else, above all `kill`
    /// and "move container to workspace", would go on to the next window, and the next.
    static func isRepeatable(_ command: String) -> Bool {
        let segments = CommandParser.splitChain(command)
        return !segments.isEmpty && segments.allSatisfy { segment in
            let words = CommandParser.tokenize(segment).map { $0.lowercased() }
            switch words.first {
            case "resize": return true
            case "focus", "move": return words.count > 1 && Direction(rawValue: words[1]) != nil
            default: return false
            }
        }
    }

    /// The command bound to this key press, or nil when the key is not ours to swallow.
    func command(code: UInt16, flags: CGEventFlags) -> String? {
        entry(code: code, flags: flags)?.command
    }

    func entry(code: UInt16, flags: CGEventFlags) -> Entry? {
        let mods = flags.intersection(KeyMap.relevantModifiers)
        for e in entries where e.keyCode == code && e.modifiers == mods {
            if launcherOpen && !e.opensLauncher { continue }
            return e
        }
        return nil
    }
}

/// Decides what happens to each key press. A value type without locks or clocks, so that it
/// can be tested without an event tap.
///
/// The launcher opens on the main thread, some time after its key was pressed. Keys typed in
/// between are meant for the launcher, not for the app that still has the keyboard, so they
/// are held and handed to the launcher once it is open. They are kept in memory only, and
/// thrown away if the launcher does not open in time.
struct KeyRouter {
    enum Action: Equatable {
        /// Not ours: the key goes on to the focused app.
        case pass
        case swallow
        /// Swallow the key and run the command. `hold` identifies the hold this key started;
        /// whoever runs the command must end it with `endHold`.
        case run(String, hold: Int?)
    }

    /// If the main thread is stuck for longer than this, typing must work again.
    static let holdLimit: TimeInterval = 3
    static let maxHeldKeys = 128

    var table = HotkeyTable()
    private var pendingCommands = 0
    private var holdID = 0
    private var holdDeadline: TimeInterval?
    private var held: [CGEvent] = []

    /// `now` is in seconds, from any clock that only moves forward.
    mutating func route(_ event: CGEvent, now: TimeInterval) -> Action {
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let entry = table.entry(code: code, flags: event.flags)

        if let deadline = holdDeadline {
            if now >= deadline {
                clearHold()
            } else if let entry, entry.opensLauncher {
                if isRepeat { return .swallow }
                // Pressed again before the launcher opened: it will open and close at once.
                clearHold()
                pendingCommands += 1
                return .run(entry.command, hold: nil)
            } else {
                // Past the limit the rest is dropped, so what arrives is never missing
                // something from the middle.
                if held.count < KeyRouter.maxHeldKeys, let copy = event.copy() { held.append(copy) }
                return .swallow
            }
        }

        guard let entry else { return .pass }
        if isRepeat {
            // Repeats must not queue up behind a busy main thread and then run in a burst.
            guard entry.repeats, pendingCommands == 0 else { return .swallow }
        }
        pendingCommands += 1
        guard entry.opensLauncher, !table.launcherOpen else { return .run(entry.command, hold: nil) }
        holdID += 1
        holdDeadline = now + KeyRouter.holdLimit
        return .run(entry.command, hold: holdID)
    }

    /// A command returned by `route` has run.
    mutating func commandFinished() { pendingCommands = max(0, pendingCommands - 1) }

    /// Ends a hold and returns its keys, oldest first. Empty when it is no longer the current
    /// hold or its time ran out: keys that old would come as a surprise.
    mutating func endHold(_ id: Int, now: TimeInterval) -> [CGEvent] {
        guard id == holdID, let deadline = holdDeadline else { return [] }
        let keys = now < deadline ? held : []
        clearHold()
        return keys
    }

    private mutating func clearHold() {
        holdDeadline = nil
        held.removeAll()
    }
}

/// Global hotkeys via a CGEventTap. Unlike Carbon hotkeys this works with any modifier
/// combination (including Option-only shortcuts) and swallows only the keys that are bound.
///
/// The taps see as little as possible: the key tap gets key-down events only, compares them
/// with the bindings and logs nothing. Keys are kept only in the moment between the launcher
/// key and the launcher opening (see KeyRouter). Mouse movement is tapped only
/// while `focus_follows_mouse` is on, and only listened to.
///
/// The key tap is an active tap: macOS holds every key press until the callback returns.
/// So the callback runs on a thread of its own and does little more than a table lookup. The
/// main thread makes Accessibility calls that wait up to a second on an app that has
/// stopped answering; if the tap were serviced there, such an app would stall typing in
/// every app. Matched commands are handed to the main thread and run there.
final class KeyboardHook {
    private let lock = NSLock()
    // Guarded by `lock`: read on the tap thread, written on the main thread.
    private var router = KeyRouter()
    private var keyTap: CFMachPort?
    private var mouseTap: CFMachPort?
    private var pendingMouse: CGPoint?

    private var mouseSource: CFRunLoopSource?

    /// The run loop of the thread that services the taps.
    private static let tapRunLoop: CFRunLoop = {
        let ready = DispatchSemaphore(value: 0)
        var loop: CFRunLoop?
        let thread = Thread {
            loop = CFRunLoopGetCurrent()
            // A run loop without sources returns at once; this port keeps it alive until
            // the taps are added, and while there are none.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "staggerd.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return loop!
    }()

    private func makeTap(_ type: CGEventType, options: CGEventTapOptions) -> (CFMachPort, CFRunLoopSource)? {
        // The hook lives as long as the process (WindowManager.shared owns it).
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: options,
                                        eventsOfInterest: CGEventMask(1 << type.rawValue),
                                        callback: eventTapCallback,
                                        userInfo: refcon),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0) else { return nil }
        let loop = KeyboardHook.tapRunLoop
        CFRunLoopAddSource(loop, source, .commonModes)
        CFRunLoopWakeUp(loop)
        CGEvent.tapEnable(tap: t, enable: true)
        return (t, source)
    }

    func start() -> Bool {
        lock.lock()
        let running = keyTap != nil
        lock.unlock()
        if running { return true }
        guard let (t, _) = makeTap(.keyDown, options: .defaultTap) else { return false }
        lock.lock()
        keyTap = t
        lock.unlock()
        return true
    }

    /// Replaces the bindings the tap matches against. Called on the main thread whenever
    /// the config, the binding mode or the launcher's visibility changes.
    func setTable(_ new: HotkeyTable) {
        lock.lock()
        router.table = new
        lock.unlock()
    }

    /// Installs or removes the mouse-movement tap.
    func setMouseTracking(_ wanted: Bool) {
        lock.lock()
        let existing = mouseTap
        lock.unlock()
        if wanted {
            // Movement is never swallowed, so listening is enough and delays nothing.
            guard existing == nil, let (t, source) = makeTap(.mouseMoved, options: .listenOnly) else { return }
            lock.lock()
            mouseTap = t
            lock.unlock()
            mouseSource = source
        } else if let t = existing {
            CGEvent.tapEnable(tap: t, enable: false)
            if let mouseSource { CFRunLoopRemoveSource(KeyboardHook.tapRunLoop, mouseSource, .commonModes) }
            CFMachPortInvalidate(t)
            lock.lock()
            mouseTap = nil
            pendingMouse = nil
            lock.unlock()
            mouseSource = nil
        }
    }

    // MARK: - tap thread

    fileprivate func reenable() {
        lock.lock()
        let taps = [keyTap, mouseTap]
        lock.unlock()
        for case let t? in taps { CGEvent.tapEnable(tap: t, enable: true) }
    }

    fileprivate func route(_ event: CGEvent) -> KeyRouter.Action {
        lock.lock()
        defer { lock.unlock() }
        let action = router.route(event, now: ProcessInfo.processInfo.systemUptime)
        if case .run(_, let hold?) = action {
            // The router looks at its time limit only when something happens. This throws the
            // held keys away even if no key follows and the main thread is stuck. It does
            // nothing if the hold has ended by then.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + KeyRouter.holdLimit) { [self] in
                _ = endHold(hold)
            }
        }
        return action
    }

    func commandFinished() {
        lock.lock()
        router.commandFinished()
        lock.unlock()
    }

    /// The keys typed since the launcher key was pressed; from here on keys flow normally.
    func endHold(_ id: Int) -> [CGEvent] {
        lock.lock()
        defer { lock.unlock() }
        return router.endHold(id, now: ProcessInfo.processInfo.systemUptime)
    }

    /// Keeps only the newest position: if the main thread is busy, movements must not
    /// pile up behind it.
    fileprivate func noteMouse(_ p: CGPoint) {
        lock.lock()
        let schedule = pendingMouse == nil
        pendingMouse = p
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            lock.lock()
            let latest = pendingMouse
            pendingMouse = nil
            lock.unlock()
            if let latest { WindowManager.shared.mouseMoved(to: latest) }
        }
    }
}

/// Runs on the tap thread. It must return quickly and must not touch the window manager.
private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let hook = Unmanaged<KeyboardHook>.fromOpaque(refcon).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        hook.reenable()
    case .keyDown:
        switch hook.route(event) {
        case .pass:
            break
        case .swallow:
            return nil
        case .run(let cmd, let hold):
            DispatchQueue.main.async { WindowManager.shared.runBinding(cmd, hold: hold) }
            return nil
        }
    case .mouseMoved:
        hook.noteMouse(event.location)
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
