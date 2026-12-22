import Foundation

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

    /// Returns false when this macOS does not offer the call.
    static func lock() -> Bool {
        guard let lockNow else { return false }
        _ = lockNow()
        return true
    }
}
