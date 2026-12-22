import AppKit

/// Global hotkeys via a CGEventTap. Unlike Carbon hotkeys this works with any modifier
/// combination (including Option-only shortcuts) and swallows only the keys that are bound.
final class KeyboardHook {
    fileprivate static var current: KeyboardHook?
    fileprivate var tap: CFMachPort?

    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .defaultTap,
                                        eventsOfInterest: mask,
                                        callback: keyboardTapCallback,
                                        userInfo: nil) else { return false }
        tap = t
        KeyboardHook.current = self
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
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
