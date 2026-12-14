import Foundation
import Observation
import WebKit

/// The bundled filter list. Its origin, licence, version and checksum are documented in
/// `docs/WERBEBLOCKER.md`; the file is the single source for both apps.
public struct WebAdBlockSource: Codable, Equatable, Sendable {
    public let version: Int
    public let stand: String
    public let lizenz: String
    public let hosts: [String]
}

/// The two switches the user has: one for the whole app and one per service, plus the service's own
/// exceptions for pages that need a blocked host.
@MainActor @Observable
public final class WebAdBlockSettings {
    public static let shared = WebAdBlockSettings()

    /// Off means every web view loads without any rule list.
    public var globalEnabled: Bool {
        didSet { save() }
    }
    /// Services whose own switch is off. Everything else follows `globalEnabled`; the default is on.
    public private(set) var disabledServices: Set<String> {
        didSet { save() }
    }
    /// Extra domains per service whose pages stay unblocked, e.g. a dashboard that breaks on a tracker.
    public private(set) var exceptions: [String: [String]] {
        didSet { save() }
    }

    @ObservationIgnored private let defaults: UserDefaults
    static let defaultsKey = "messingno.werbeblocker"

    struct Stored: Codable {
        var globalEnabled = true
        var disabledServices: Set<String> = []
        var exceptions: [String: [String]] = [:]
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            globalEnabled = stored.globalEnabled
            disabledServices = stored.disabledServices
            exceptions = stored.exceptions
        } else {
            globalEnabled = true
            disabledServices = []
            exceptions = [:]
        }
    }

    public func isEnabled(forService serviceID: String?) -> Bool {
        guard globalEnabled else { return false }
        guard let serviceID else { return true }
        return !disabledServices.contains(serviceID)
    }

    public func setEnabled(_ enabled: Bool, forService serviceID: String) {
        if enabled { disabledServices.remove(serviceID) } else { disabledServices.insert(serviceID) }
    }

    public func exceptions(forService serviceID: String?) -> [String] {
        guard let serviceID else { return [] }
        return exceptions[serviceID] ?? []
    }

    /// Accepts the text field's comma or newline separated input and keeps only domain-shaped entries.
    public func setExceptions(_ domains: [String], forService serviceID: String) {
        let cleaned = domains.compactMap(Self.normalizedDomain).reduce(into: [String]()) { result, domain in
            if !result.contains(domain) { result.append(domain) }
        }.prefix(50).map { $0 }
        if cleaned.isEmpty { exceptions.removeValue(forKey: serviceID) } else { exceptions[serviceID] = cleaned }
    }

    public static func normalizedDomain(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if let scheme = value.range(of: "://") { value = String(value[scheme.upperBound...]) }
        value = value.split(separator: "/").first.map(String.init) ?? value
        value = value.split(separator: ":").first.map(String.init) ?? value
        if value.hasPrefix("*.") { value.removeFirst(2) }
        guard value.contains("."), !value.contains(" "), value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else {
            return nil
        }
        return value
    }

    private func save() {
        let stored = Stored(globalEnabled: globalEnabled, disabledServices: disabledServices, exceptions: exceptions)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// Compiles the bundled hosts into `WKContentRuleList`s and attaches them to a web view.
///
/// WebKit compiles each list separately and applies the same limits as Safari content blockers, so the list is
/// split into small chunks (500 rules each; the framework allows far more per list, but small chunks compile
/// quickly and one broken chunk cannot take the rest down). Compilation happens off the main thread and the
/// result is cached in `WKContentRuleListStore`, so a restart reuses it.
@MainActor
public enum WebAdBlocker {
    public static let rulesPerList = 500
    static let store: WKContentRuleListStore = WKContentRuleListStore.default()
    static var cache: [String: WKContentRuleList] = [:]
    static var bundledSource: WebAdBlockSource?

    /// Third-party resource types an ad request can have. `document` is included for ad frames; the
    /// `third-party` load type keeps a person's own navigation to such a host working.
    static let blockedResourceTypes = ["document", "image", "style-sheet", "script", "font", "media", "raw", "svg-document", "popup"]

    /// Pages whose scripts and images must never be touched, whatever the list says. They are login and
    /// captcha hosts, not ad hosts.
    public static let protectedDomains = [
        "accounts.google.com", "accounts.youtube.com", "appleid.apple.com", "appleid.cdn-apple.com",
        "idmsa.apple.com", "auth.openai.com", "login.live.com", "login.microsoft.com",
        "login.microsoftonline.com", "login.xing.com", "login.kleinanzeigen.de",
        "facebook.com", "www.facebook.com", "m.facebook.com", "web.whatsapp.com",
        "recaptcha.net", "www.recaptcha.net", "hcaptcha.com", "challenges.cloudflare.com",
    ]

    public static func source() -> WebAdBlockSource? {
        if let bundledSource { return bundledSource }
        guard let url = Bundle.module.url(forResource: "werbeblocker-regeln", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let source = try? JSONDecoder().decode(WebAdBlockSource.self, from: data) else { return nil }
        bundledSource = source
        return source
    }

    /// The JSON for each list. Pure so the split and the exception order can be tested without WebKit.
    public static func encodedLists(hosts: [String], exceptions: [String],
                                    rulesPerList: Int = WebAdBlocker.rulesPerList) -> [String] {
        let size = max(1, rulesPerList)
        // WebKit allows at most 100 domains in one `if-domain`; the protected login hosts come first so a
        // long exception list can never push them out.
        let allow = Array((protectedDomains + exceptions).map { "*" + $0 }.prefix(100))
        var lists: [String] = []
        var start = 0
        while start < hosts.count {
            let slice = hosts[start..<min(start + size, hosts.count)]
            var rules = slice.map { hostRule(host: $0) }
            // Exceptions must come after the rules of the same list; a later list is a separate pass.
            rules.append(ignoreRule(domains: allow))
            lists.append(encode(rules))
            start += size
        }
        if lists.isEmpty, !allow.isEmpty { lists.append(encode([ignoreRule(domains: allow)])) }
        return lists
    }

    public static func hostRule(host: String) -> [String: Any] {
        let escaped = host.split(separator: ".").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\.")
        return [
            "trigger": [
                "url-filter": "^https?://([^/]+\\.)?\(escaped)[:/]",
                "resource-type": blockedResourceTypes,
                "load-type": ["third-party"],
            ],
            "action": ["type": "block"],
        ]
    }

    public static func ignoreRule(domains: [String]) -> [String: Any] {
        [
            "trigger": ["url-filter": ".*", "if-domain": domains],
            "action": ["type": "ignore-previous-rules"],
        ]
    }

    static func encode(_ rules: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    /// Cache key over the compiled JSON itself: a changed list, exception set or lab rule gets a new key, an
    /// unchanged one reuses the compiled list across launches. Hashing the content (not just the settings)
    /// keeps a stale list from surviving a rule change - the failure mode that first showed with a random
    /// lab port under a fixed key.
    static let identifierPrefix = "messingno-werbeblocker-"
    /// Test seam for the lab only; production never sets it.
    static var labCompileDelay: Duration?
    /// Test seam for the lab only: called when an attach starts, so a test can order two overlapping calls
    /// without a wall clock.
    static var labAttachStarted: (() -> Void)?

    static func identifier(index: Int, json: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in json.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "\(identifierPrefix)v\(source()?.version ?? 0)-\(index)-\(String(hash, radix: 16))"
    }

    /// One counter per content controller. Compiling suspends, so two callers can finish out of order (the
    /// first page load and a settings change, or a service switch); only the newest call may set the lists.
    static var generations: [ObjectIdentifier: Int] = [:]
    /// The identifiers the newest call of each controller put on it. Pruning keeps them, so two open accounts
    /// with different exceptions do not delete each other's lists. The controller is held weakly, so a closed
    /// account does not keep its old lists alive.
    static var applied: [ObjectIdentifier: (controller: ControllerRef, ids: Set<String>)] = [:]

    final class ControllerRef {
        weak var controller: WKUserContentController?
        init(_ controller: WKUserContentController) { self.controller = controller }
    }

    /// Identifiers still in use by a live controller; dead entries are dropped on the way.
    static func liveIdentifiers() -> Set<String> {
        applied = applied.filter { $0.value.controller.controller != nil }
        return Set(applied.values.flatMap { $0.ids })
    }

    /// Compiles (or loads) and attaches the lists. Returns false when a chunk failed, so the caller can
    /// still show the page instead of hiding the failure.
    @discardableResult
    public static func attach(to controller: WKUserContentController, serviceID: String?,
                              settings: WebAdBlockSettings = .shared,
                              extraRules: [[String: Any]] = []) async -> Bool {
        labAttachStarted?()
        let key = ObjectIdentifier(controller)
        let generation = (generations[key] ?? 0) + 1
        generations[key] = generation
        guard settings.isEnabled(forService: serviceID), let source = source() else {
            // No await happened, so this call is still the newest one.
            controller.removeAllContentRuleLists()
            applied[key] = (ControllerRef(controller), [])
            await prune(keeping: liveIdentifiers())
            return true
        }
        let encoded = encodedLists(hosts: source.hosts, exceptions: settings.exceptions(forService: serviceID),
                                   extraRules: extraRules)
        let lists = await compiled(encoded)
        // A newer call took over while this one compiled; it owns the controller now.
        guard generations[key] == generation else { return true }
        // A chunk that failed to compile is not applied; its list is not current either.
        let kept = Set(lists.map { identifier(index: $0.index, json: encoded[$0.index]) })
        controller.removeAllContentRuleLists()
        for entry in lists { controller.add(entry.list) }
        applied[key] = (ControllerRef(controller), kept)
        await prune(keeping: liveIdentifiers())
        return lists.count == encoded.count
    }

    static func encodedLists(hosts: [String], exceptions: [String],
                             extraRules: [[String: Any]]) -> [String] {
        guard !extraRules.isEmpty else { return encodedLists(hosts: hosts, exceptions: exceptions) }
        // Lab pages add their own rule for an invented ad path; it travels in a list of its own so the
        // production chunks stay byte-identical.
        return [encode(extraRules + [ignoreRule(domains: protectedDomains.map { "*" + $0 } + exceptions.map { "*" + $0 })])]
            + encodedLists(hosts: hosts, exceptions: exceptions)
    }

    static func compiled(_ encoded: [String]) async -> [(index: Int, list: WKContentRuleList)] {
        // Test seam: lets the lab hold a compilation open and provoke the overlapping-call race.
        if let delay = labCompileDelay { try? await Task.sleep(for: delay) }
        var result: [(index: Int, list: WKContentRuleList)] = []
        for (index, json) in encoded.enumerated() {
            let id = identifier(index: index, json: json)
            if let cached = cache[id] { result.append((index, cached)); continue }
            if let existing = try? await store.contentRuleList(forIdentifier: id) {
                cache[id] = existing
                result.append((index, existing))
                continue
            }
            if let list = try? await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) {
                cache[id] = list
                result.append((index, list))
            }
        }
        return result
    }

    /// Removes compiled lists this app left behind under its own prefix. Lists of other apps and the ones
    /// still in use by an open controller stay.
    static func prune(keeping keep: Set<String>) async {
        guard let identifiers = try? await store.availableIdentifiers() else { return }
        for identifier in identifiers where identifier.hasPrefix(identifierPrefix) && !keep.contains(identifier) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
            cache.removeValue(forKey: identifier)
        }
    }

    public static func clearCache() { cache.removeAll() }
}
