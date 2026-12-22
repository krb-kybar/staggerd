import AppKit

/// Global hotkeys via a CGEventTap. Unlike Carbon hotkeys this works with any modifier
/// combination (including Option-only shortcuts) and swallows only the keys that are bound.
///
/// The taps see as little as possible: the key tap gets key-down events only, and compares
/// them with the bindings without storing or logging anything. Mouse movement is tapped only
/// while `focus_follows_mouse` is on.
final class KeyboardHook {
    fileprivate static var current: KeyboardHook?
    fileprivate var keyTap: CFMachPort?
    fileprivate var mouseTap: CFMachPort?
    private var mouseSource: CFRunLoopSource?

    private static func makeTap(_ type: CGEventType) -> (CFMachPort, CFRunLoopSource)? {
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1 << type.rawValue),
                                        callback: keyboardTapCallback,
                                        userInfo: nil),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return (t, source)
    }

    func start() -> Bool {
        if keyTap != nil { return true }
        guard let (t, _) = KeyboardHook.makeTap(.keyDown) else { return false }
        keyTap = t
        KeyboardHook.current = self
        return true
    }

    /// Installs or removes the mouse-movement tap.
    func setMouseTracking(_ wanted: Bool) {
        if wanted {
            guard mouseTap == nil, let (t, source) = KeyboardHook.makeTap(.mouseMoved) else { return }
            mouseTap = t
            mouseSource = source
            KeyboardHook.current = self
        } else if let t = mouseTap {
            CGEvent.tapEnable(tap: t, enable: false)
            if let mouseSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), mouseSource, .commonModes) }
            CFMachPortInvalidate(t)
            mouseTap = nil
            mouseSource = nil
        }
    }

    fileprivate func reenable() {
        if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: true) }
        if let mouseTap { CGEvent.tapEnable(tap: mouseTap, enable: true) }
    }
}

private func keyboardTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        KeyboardHook.current?.reenable()
    case .keyDown:
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if WindowManager.shared.handleKey(code: code, flags: event.flags) { return nil }
    case .mouseMoved:
        WindowManager.shared.mouseMoved(to: event.location)
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
