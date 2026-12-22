import AppKit

/// The `lock` command: locks the screen at once, as Ctrl+Cmd+Q does, leaving the display on.
///
/// macOS has no public call or command-line tool for this. The usual workaround, sending the
/// Ctrl+Cmd+Q keystroke through System Events, needs both Automation and Accessibility for
/// whatever sends it. Asking loginwindow directly needs no permission at all. The call is
/// private, so it is resolved at runtime and reported as unavailable if Apple removes it.
enum ScreenLock {
    private typealias LockFn = @convention(c) () -> Int32

    private static let lockNow: LockFn? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let p = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(p, to: LockFn.self)
    }()

    static var isAvailable: Bool { lockNow != nil }

    /// Whether the login session reports a locked screen.
    static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Asks for the lock and then checks that it happened. What the private call returns is
    /// undocumented, so the state of the session decides, not the return value. `onFailure`
    /// runs on the main queue: someone who walks away must not be left with an open screen
    /// and no sign of it. Returns false when this macOS does not offer the call.
    static func lock(onFailure: @escaping () -> Void) -> Bool {
        guard let lockNow else { return false }
        let code = lockNow()
        confirm(isLocked: { isLocked }) { locked in
            guard !locked else { return }
            logMsg("lock: the screen did not lock (loginwindow returned \(code))")
            onFailure()
        }
        return true
    }

    /// Calls `done` once: with true as soon as `isLocked` says so, with false after the last try.
    static func confirm(tries: Int = 20, interval: TimeInterval = 0.25, queue: DispatchQueue = .main,
                        isLocked: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        if isLocked() { return done(true) }
        guard tries > 1 else { return done(false) }
        queue.asyncAfter(deadline: .now() + interval) {
            confirm(tries: tries - 1, interval: interval, queue: queue, isLocked: isLocked, done: done)
        }
    }

    static func showFailure() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "The screen is not locked"
        alert.informativeText = "staggerd asked macOS to lock the screen, but it did not lock. Use Ctrl+Cmd+Q or the Apple menu instead."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
