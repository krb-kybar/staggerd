import AppKit

/// The bindings of the current mode, in a form the tap thread can read without touching
/// the window manager's state.
struct HotkeyTable {
    struct Entry {
        let modifiers: CGEventFlags
        let keyCode: UInt16
        let command: String
        let opensLauncher: Bool
    }

    private(set) var entries: [Entry] = []
    /// While the launcher is open, every key goes to it, except the binding that opens it:
    /// pressing that again closes it.
    var launcherOpen = false

    init() {}

    init(bindings: [KeyBinding], launcherOpen: Bool) {
        entries = bindings.map {
            Entry(modifiers: $0.modifiers, keyCode: $0.keyCode, command: $0.command,
                  opensLauncher: CommandParser.tokenize($0.command).first?.lowercased() == "launcher")
        }
        self.launcherOpen = launcherOpen
    }

    /// The command bound to this key press, or nil when the key is not ours to swallow.
    func command(code: UInt16, flags: CGEventFlags) -> String? {
        let mods = flags.intersection(KeyMap.relevantModifiers)
        for e in entries where e.keyCode == code && e.modifiers == mods {
            if launcherOpen && !e.opensLauncher { continue }
            return e.command
        }
        return nil
    }
}

/// Global hotkeys via a CGEventTap. Unlike Carbon hotkeys this works with any modifier
/// combination (including Option-only shortcuts) and swallows only the keys that are bound.
///
/// The taps see as little as possible: the key tap gets key-down events only, and compares
/// them with the bindings without storing or logging anything. Mouse movement is tapped only
/// while `focus_follows_mouse` is on, and only listened to.
///
/// The key tap is an active tap: macOS holds every key press until the callback returns.
/// So the callback runs on a thread of its own and does nothing but a table lookup. The
/// main thread makes Accessibility calls that wait up to a second on an app that has
/// stopped answering; if the tap were serviced there, such an app would stall typing in
/// every app. Matched commands are handed to the main thread and run there.
final class KeyboardHook {
    private let lock = NSLock()
    // Guarded by `lock`: read on the tap thread, written on the main thread.
    private var table = HotkeyTable()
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
        table = new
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

    fileprivate func command(code: UInt16, flags: CGEventFlags) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return table.command(code: code, flags: flags)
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
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if let cmd = hook.command(code: code, flags: event.flags) {
            DispatchQueue.main.async { WindowManager.shared.runBinding(cmd) }
            return nil
        }
    case .mouseMoved:
        hook.noteMouse(event.location)
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
