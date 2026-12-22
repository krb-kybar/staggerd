import AppKit

/// Reliable window focusing. Since macOS 14, `NSRunningApplication.activate` from a background
/// app is often ignored, so (like yabai and AeroSpace) we use the private SkyLight calls that
/// focus a specific window of a process. Everything is resolved with dlsym at runtime; if any
/// symbol is missing we fall back to the public API.
enum SkyLight {
    private struct PSN {
        var high: UInt32 = 0
        var low: UInt32 = 0
    }

    private typealias SetFrontFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32
    private typealias PostEventFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
    private typealias GetPSNFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let setFront: SetFrontFn? = symbol(handle, "_SLPSSetFrontProcessWithOptions")
    private static let postEvent: PostEventFn? = symbol(handle, "SLPSPostEventRecordTo")
    // RTLD_DEFAULT is ((void *) -2) on Darwin.
    private static let getPSN: GetPSNFn? = symbol(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID")

    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    /// Returns false if the private API is unavailable.
    static func focus(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let setFront = SkyLight.setFront, let postEvent = SkyLight.postEvent, let getPSN = SkyLight.getPSN else {
            return false
        }
        var psn = PSN()
        return withUnsafeMutablePointer(to: &psn) { ptr -> Bool in
            let raw = UnsafeMutableRawPointer(ptr)
            guard getPSN(pid, raw) == 0 else { return false }
            _ = setFront(raw, windowID, 0x200) // kCPSUserGenerated

            // Make the window key (same event records yabai sends).
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x3a] = 0x10
            withUnsafeBytes(of: windowID) { wb in
                for i in 0..<4 { bytes[0x3c + i] = wb[i] }
            }
            for i in 0x20..<0x30 { bytes[i] = 0xff }
            bytes[0x08] = 0x01
            bytes.withUnsafeMutableBytes { _ = postEvent(raw, $0.baseAddress!) }
            bytes[0x08] = 0x02
            bytes.withUnsafeMutableBytes { _ = postEvent(raw, $0.baseAddress!) }
            return true
        }
    }
}
