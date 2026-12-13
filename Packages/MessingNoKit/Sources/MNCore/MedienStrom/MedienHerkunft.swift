import Foundation

/// The same download mark `medienDatei` sets: on the Mac a file the app wrote counts as a download
/// for Gatekeeper. One rule for both paths, so a saved film carries the mark too.
public enum MedienHerkunft {
    public static func alsDownloadMarkieren(_ url: URL) {
        #if os(macOS)
        let quarantaene: [String: Any] = [kLSQuarantineAgentNameKey as String: "Pling",
                                         kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        try? (url as NSURL).setResourceValue(quarantaene, forKey: .quarantinePropertiesKey)
        #endif
    }
}
