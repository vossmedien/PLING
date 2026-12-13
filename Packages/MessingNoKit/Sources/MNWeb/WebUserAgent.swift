import Foundation
import WebKit

/// Which platform's browser string to build. Kept explicit so the rules are testable on any host.
public enum WebPlatform: String, Sendable, CaseIterable {
    case macOS
    case iOS

    public static var current: WebPlatform {
        #if os(iOS)
        .iOS
        #else
        .macOS
        #endif
    }
}

/// The browser string a web service sees.
///
/// WebKit's own default is a bare engine string without the `Version/… Safari/…` part, and several services
/// reject it as an unknown browser. The app therefore presents the strings Safari itself sends: the platform
/// token Apple keeps stable for compatibility, the system's real WebKit version, and the Safari version that
/// ships with this system. Nothing is pinned to a release; a new macOS or iOS version yields a new string.
public enum WebUserAgent {
    /// Apple freezes this token on macOS for web compatibility; Safari reports the same value.
    static let macOSPlatformToken = "Macintosh; Intel Mac OS X 10_15_7"
    /// Used only until the running engine has reported its own version.
    public static let fallbackWebKitVersion = "605.1.15"

    /// Builds the complete string. Pure: the caller supplies what the system reports, so tests can pin it.
    public static func make(platform: WebPlatform, osVersion: OperatingSystemVersion,
                            safariVersion: String, webKitVersion: String = fallbackWebKitVersion) -> String {
        let engine = "AppleWebKit/\(webKitVersion) (KHTML, like Gecko)"
        switch platform {
        case .macOS:
            return "Mozilla/5.0 (\(macOSPlatformToken)) \(engine) Version/\(safariVersion) Safari/\(webKitVersion)"
        case .iOS:
            let os = "\(osVersion.majorVersion)_\(osVersion.minorVersion)"
            return "Mozilla/5.0 (iPhone; CPU iPhone OS \(os) like Mac OS X) \(engine) Version/\(safariVersion) Mobile/15E148 Safari/604.1"
        }
    }

    /// The Safari release that belongs to a system version. Safari shares the system's major version since
    /// macOS 26 and iOS 8; older macOS releases used a lower Safari number (macOS 15 ships Safari 18).
    public static func safariVersion(osVersion: OperatingSystemVersion, installedSafari: String? = nil) -> String {
        if let installedSafari, !installedSafari.isEmpty { return installedSafari }
        switch osVersion.majorVersion {
        case 26...: return "\(osVersion.majorVersion).\(osVersion.minorVersion)"
        case 15: return "18.\(osVersion.minorVersion)"
        case 14: return "17.\(osVersion.minorVersion)"
        case 13: return "16.\(osVersion.minorVersion)"
        case 12: return "15.\(osVersion.minorVersion)"
        case 11: return "14.0"
        case 10: return "15.0"
        default: return "\(osVersion.majorVersion).\(osVersion.minorVersion)"
        }
    }

    /// Reads `AppleWebKit/605.1.15` out of a user agent the engine reported itself.
    public static func webKitVersion(in userAgent: String) -> String? {
        guard let range = userAgent.range(of: "AppleWebKit/") else { return nil }
        let rest = userAgent[range.upperBound...]
        let version = rest.prefix { $0.isNumber || $0 == "." }
        return version.isEmpty ? nil : String(version)
    }

    /// The string the next web view uses: the account override, then the service default, then the system value.
    @MainActor public static func resolved(accountOverride: String?, serviceDefault: String?) -> String {
        for candidate in [accountOverride, serviceDefault] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return current
    }

    /// The system string, cached for the process.
    @MainActor public static var current: String {
        if let cached { return cached }
        let built = make(platform: .current, osVersion: ProcessInfo.processInfo.operatingSystemVersion,
                         safariVersion: safariVersion(osVersion: ProcessInfo.processInfo.operatingSystemVersion,
                                                      installedSafari: installedSafariVersion),
                         webKitVersion: engineVersion ?? fallbackWebKitVersion)
        cached = built
        return built
    }

    /// Asks the running engine for its own version once, so the string never names a WebKit that is not there.
    /// A failure keeps the system Safari version and the documented fallback engine token.
    @MainActor public static func prepare() async {
        if probed { return }
        probed = true
        let probe = WKWebView(frame: .zero)
        if let reported = try? await probe.evaluateJavaScript("navigator.userAgent") as? String,
           let version = webKitVersion(in: reported) {
            engineVersion = version
            cached = nil
        }
    }

    @MainActor private static var cached: String?
    @MainActor private static var engineVersion: String?
    @MainActor private static var probed = false

    /// Safari's own version, where the system allows reading it. The sandbox normally prevents it; the
    /// version-to-Safari mapping above then applies.
    static var installedSafariVersion: String? {
        #if os(macOS)
        let path = "/Applications/Safari.app/Contents/Info.plist"
        guard let dict = NSDictionary(contentsOfFile: path),
              let version = dict["CFBundleShortVersionString"] as? String else { return nil }
        return version
        #else
        return nil
        #endif
    }
}
