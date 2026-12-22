import AppKit
import ApplicationServices

/// Private but long-stable API used by every macOS window manager to map an AX window to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

extension AXUIElement {
    func value(_ attr: String) -> CFTypeRef? {
        guard Sys.live else { return nil }
        var v: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(self, attr as CFString, &v)
        return err == .success ? v : nil
    }

    func string(_ attr: String) -> String? { value(attr) as? String }
    func bool(_ attr: String) -> Bool? { value(attr) as? Bool }

    func element(_ attr: String) -> AXUIElement? {
        guard let v = value(attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// The answer comes from the other app, which may put anything in the array: keep only
    /// real elements, since handing another type to the AX functions would crash.
    func elements(_ attr: String) -> [AXUIElement]? {
        guard let array = value(attr) as? [AnyObject] else { return nil }
        return array.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var title: String? { string(kAXTitleAttribute) }

    var windowID: CGWindowID? {
        guard Sys.live else { return nil }
        var id: CGWindowID = 0
        return (_AXUIElementGetWindow(self, &id) == .success && id != 0) ? id : nil
    }

    var position: CGPoint? {
        guard let v = value(kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    var size: CGSize? {
        guard let v = value(kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    func setPosition(_ point: CGPoint) {
        guard Sys.live, point.x.isFinite, point.y.isFinite else { return }
        var p = point
        if let v = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, v)
        }
    }

    func setSize(_ size: CGSize) {
        guard Sys.live, size.width.isFinite, size.height.isFinite else { return }
        var s = size
        if let v = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, v)
        }
    }

    func set(_ attr: String, _ value: CFTypeRef) {
        guard Sys.live else { return }
        AXUIElementSetAttributeValue(self, attr as CFString, value)
    }

    func isSettable(_ attr: String) -> Bool {
        guard Sys.live else { return false }
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attr as CFString, &settable) == .success && settable.boolValue
    }

    func perform(_ action: String) {
        guard Sys.live else { return }
        AXUIElementPerformAction(self, action as CFString)
    }
}

enum AXFrame {
    /// Sets a window frame. "AXEnhancedUserInterface" (enabled by some apps / assistive tools) makes
    /// resizing animated and unreliable, so it is switched off for the duration of the change.
    static func set(_ element: AXUIElement, pid: pid_t, frame: CGRect) {
        guard Sys.live else { return }
        let app = AXUIElementCreateApplication(pid)
        let enhanced = app.bool("AXEnhancedUserInterface") ?? false
        if enhanced { app.set("AXEnhancedUserInterface", kCFBooleanFalse) }
        element.setPosition(frame.origin)
        element.setSize(frame.size)
        element.setPosition(frame.origin)
        if enhanced { app.set("AXEnhancedUserInterface", kCFBooleanTrue) }
    }
}

/// Watches one application for window lifecycle notifications.
final class AppObserver {
    let pid: pid_t
    let app: AXUIElement
    private var observer: AXObserver?
    private var registered = false

    static let appNotifications: [String] = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification,
    ]

    static let windowNotifications: [String] = [
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]

    init?(pid: pid_t) {
        self.pid = pid
        self.app = AXUIElementCreateApplication(pid)
        var obs: AXObserver?
        guard AXObserverCreate(pid, axObserverCallback, &obs) == .success, let created = obs else { return nil }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        ensureRegistered()
    }

    /// Apps that are still launching refuse registrations, so this is retried on every refresh.
    func ensureRegistered() {
        guard !registered, let observer else { return }
        var ok = true
        for n in AppObserver.appNotifications {
            let err = AXObserverAddNotification(observer, app, n as CFString, nil)
            if err != .success && err != .notificationAlreadyRegistered { ok = false }
        }
        registered = ok
    }

    func watch(_ window: AXUIElement) {
        guard let observer else { return }
        for n in AppObserver.windowNotifications {
            AXObserverAddNotification(observer, window, n as CFString, nil)
        }
    }

    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
    }
}

private func axObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    WindowManager.shared.handleAXNotification(notification as String, element: element)
}
