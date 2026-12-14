import Foundation

/// Whether the process holds `com.apple.developer.siri`. `INVocabulary` raises an uncatchable
/// `NSInternalInconsistencyException` without it, which only happens in unsigned simulator builds. A device build is
/// provisioned with the entitlement (`iOS/MessingNo.entitlements`), so there the answer is always "present" and the
/// check can never switch Siri off silently; the non-public `SecTask` lookup (via `dlsym`) exists only in the
/// simulator build. If the lookup is unavailable the answer stays "present".
public enum SiriBerechtigung {
    public static let vorhanden: Bool = {
        #if targetEnvironment(simulator)
        typealias Erzeuge = @convention(c) (CFAllocator?) -> CFTypeRef?
        typealias Wert = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> CFTypeRef?
        guard let handle = dlopen(nil, RTLD_NOW),
              let erzeuge = dlsym(handle, "SecTaskCreateFromSelf"),
              let wert = dlsym(handle, "SecTaskCopyValueForEntitlement"),
              let task = unsafeBitCast(erzeuge, to: Erzeuge.self)(nil)
        else { return true }
        let antwort = unsafeBitCast(wert, to: Wert.self)(task, "com.apple.developer.siri" as CFString, nil)
        return (antwort as? Bool) == true
        #else
        return true
        #endif
    }()
}
