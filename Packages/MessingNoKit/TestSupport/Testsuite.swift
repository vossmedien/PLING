import Foundation

/// The one place where tests and labs get their `UserDefaults`.
///
/// Earlier versions created a real suite per test. That leaves files behind on this macOS: `cfprefsd` writes a
/// domain again minutes after its last write, no matter how often the file was deleted, so a run left hundreds of
/// `~/Library/Preferences/*.plist` entries. A suite that is never created cannot come back. `Testsuite` therefore
/// returns a throw-away, memory-backed `UserDefaults`: same API, same values for every instance of the same name,
/// nothing on disk. `entferne` drops the memory and, as a safety net, an older real `.plist` of a name this process
/// created itself.
///
/// Two rules keep the safety net from ever touching someone else's settings:
///
/// * A name this helper accepts has the fixed prefix `mn-tests-`, a purpose, a `-` and a UUID: no `/`, no `..`, no
///   bundle id, no `group.` name. Among the tracked prefixes it is the one the original finding named (`mn-tests-`).
/// * Only names that this process handed out itself are removed. A name that is well formed but was never created
///   here, and every other string, is refused before anything is removed.
///
/// A process killed without its exit handlers still leaves nothing behind, because nothing was written.
public enum Testsuite {
    /// Fixed prefix of every suite name. Tests pin it; the check script reports the forbidden constructor on every
    /// line that does not carry a written reason (`suiten-ok: …`), never by exempting a whole file.
    public static let praefix = "mn-tests-"

    private static let sperre = NSLock()
    /// Every name this process issued, the allowlist for `defaults(name:)` and `entferne`.
    nonisolated(unsafe) private static var ausgegeben: Set<String> = []
    /// Every suite this process created, the allowlist for `entferneAlle`.
    nonisolated(unsafe) private static var alle: Set<String> = []
    nonisolated(unsafe) private static var waechterEingerichtet = false

    private static let erlaubteZeichen = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")

    /// A new, unique suite name: `mn-tests-<zweck>-<UUID>`.
    public static func name(_ zweck: String) -> String {
        precondition(!zweck.isEmpty, "Testsuite: Zweck fehlt")
        precondition(!zweck.contains(".."), "Testsuite: Zweck darf kein .. enthalten")
        precondition(zweck.rangeOfCharacter(from: erlaubteZeichen.inverted) == nil,
                     "Testsuite: Zweck darf nur Buchstaben, Ziffern, Punkt, Binde- und Unterstrich enthalten")
        let name = "\(praefix)\(zweck)-\(UUID().uuidString)"
        sperre.lock()
        ausgegeben.insert(name)
        sperre.unlock()
        return name
    }

    /// A fresh throw-away suite and its name. `entferne` drops it.
    public static func anlegen(_ zweck: String) -> (name: String, defaults: UserDefaults) {
        let name = name(zweck)
        merke(name)
        return (name, FluechtigeAblage(suite: name))
    }

    /// A fresh throw-away suite. Register it once and `entferne` drops it.
    public static func defaults(_ zweck: String) -> UserDefaults {
        anlegen(zweck).defaults
    }

    /// The suite under an already chosen name, registered for removal. Used where a test class keeps the name.
    ///
    /// Only names from `name(_:)` are accepted: a bundle id, a `group.` name, a path, and a well-formed name that this
    /// process never issued would otherwise reach the safety net in `entferne`.
    public static func defaults(name: String) -> UserDefaults {
        precondition(istEigenerName(name), "Testsuite: fremder Suitenname \(name)")
        precondition(istAusgegeben(name), "Testsuite: Name wurde nicht von Testsuite.name ausgegeben: \(name)")
        merke(name)
        return FluechtigeAblage(suite: name)
    }

    /// Whether `name` is one this helper produced: prefix, purpose, UUID, no path characters.
    public static func istEigenerName(_ name: String) -> Bool {
        guard name.hasPrefix(praefix) else { return false }
        guard !name.contains(".."), !name.contains("/"), !name.contains("\\") else { return false }
        guard name.rangeOfCharacter(from: erlaubteZeichen.inverted) == nil else { return false }
        guard name.count >= praefix.count + 1 + 36 + 1 else { return false }
        guard UUID(uuidString: String(name.suffix(36))) != nil else { return false }
        return !name.dropFirst(praefix.count).dropLast(37).isEmpty
    }

    /// Whether this process handed out `name` through `name(_:)`. Only then may `defaults(name:)` and `entferne` use it.
    public static func istAusgegeben(_ name: String) -> Bool {
        sperre.lock()
        defer { sperre.unlock() }
        return ausgegeben.contains(name)
    }

    /// Drops a suite this process created: the memory and, as a safety net, a real persistent domain of an older
    /// run with that name. Anything else is refused without touching memory or disk.
    @discardableResult
    public static func entferne(_ name: String) -> Bool {
        guard istEigenerName(name), istAusgegeben(name) else { return false }
        sperre.lock()
        let registriert = alle.remove(name) != nil
        sperre.unlock()
        guard registriert else { return false }
        FluechtigeAblage.entferne(name)
        UserDefaults.standard.removePersistentDomain(forName: name)  // suiten-ok: Der Helfer löscht nur seine eigene Domain.
        if let pfad = plistURL(name) { try? FileManager.default.removeItem(at: pfad) }
        return true
    }

    /// Drops every suite this process created.
    public static func entferneAlle() {
        sperre.lock()
        let namen = alle
        alle.removeAll()
        sperre.unlock()
        for name in namen {
            FluechtigeAblage.entferne(name)
            UserDefaults.standard.removePersistentDomain(forName: name)  // suiten-ok: Der Helfer löscht nur seine eigene Domain.
            if let pfad = plistURL(name) { try? FileManager.default.removeItem(at: pfad) }
        }
    }

    /// Runs `koerper` with a fresh suite and removes it afterwards, also when the body throws.
    @discardableResult
    public static func withSuite<T>(_ zweck: String, _ koerper: (String, UserDefaults) throws -> T) rethrows -> T {
        let name = name(zweck)
        merke(name)
        defer { entferne(name) }
        return try koerper(name, FluechtigeAblage(suite: name))
    }

    /// Suites of this process that were created and not yet removed; for the helper's own test and diagnostics.
    public static var offeneSuiten: [String] {
        sperre.lock()
        defer { sperre.unlock() }
        return alle.sorted()
    }

    /// Where an older real suite of that name would live; the end pass and the check script use it. `nil` for any
    /// name the helper would refuse, so a path can never leave the Preferences folder.
    public static func plistURL(_ name: String) -> URL? {
        guard istEigenerName(name) else { return nil }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        return library.appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(name).plist")
    }

    fileprivate static func merke(_ name: String) {
        sperre.lock()
        alle.insert(name)
        let starten = !waechterEingerichtet
        waechterEingerichtet = true
        sperre.unlock()
        if starten { atexit(reinigeBeimProzessende) }
    }
}

/// C function pointer for `atexit`: it may not capture anything, so it reaches the helper through this function.
private func reinigeBeimProzessende() {
    Testsuite.entferneAlle()
}

/// A `UserDefaults` that keeps its values in memory instead of a persistent domain.
///
/// Every instance of the same suite name shares the same values, so a test may construct a second reader and see
/// what the first wrote. Nothing is written to `~/Library/Preferences`, so neither the file nor `cfprefsd` can
/// leave anything behind after the run. Values are checked and copied like the real thing: an object that is no
/// property-list type stops the test instead of passing here and failing in the app.
public final class FluechtigeAblage: UserDefaults, @unchecked Sendable {  // suiten-ok: Die flüchtige Suite des Helfers.
    private static let sperre = NSLock()
    nonisolated(unsafe) private static var werte: [String: [String: Any]] = [:]
    nonisolated(unsafe) private static var vorgaben: [String: [String: Any]] = [:]

    private let kennung: String

    public init(suite name: String) {
        kennung = name
        // The superclass store is never used: every accessor below answers from the memory. The default store
        // (`suiteName: nil`) creates no domain, so no slip can leave `mn-tests-fluechtig.plist` behind.
        super.init(suiteName: nil)!
    }

    /// `UserDefaults()` reaches `init(suiteName:)` internally; without this override the superclass would call an
    /// initialiser this class never implements. It stays on the default store and creates no domain.
    public override init?(suiteName: String?) {
        kennung = suiteName ?? "mn-tests-fluechtig"
        super.init(suiteName: nil)
    }

    public static func entferne(_ name: String) {
        sperre.lock()
        werte.removeValue(forKey: name)
        vorgaben.removeValue(forKey: name)
        sperre.unlock()
    }

    /// The value as the plist layer would store it: property-list types only, copied so a later change of the
    /// caller's array or dictionary cannot alter the stored value. URLs become their string, as in the real thing.
    private static func kopiere(_ wert: Any, _ schluessel: String) -> Any {
        if let url = wert as? URL { return url.absoluteString }
        precondition(PropertyListSerialization.propertyList(wert, isValidFor: .binary),
                     "Testsuite: \(type(of: wert)) für \"\(schluessel)\" ist kein Property-List-Typ")
        let behaelter: [String: Any] = ["wert": wert]
        guard let daten = try? PropertyListSerialization.data(fromPropertyList: behaelter, format: .binary, options: 0),
              let zurueck = try? PropertyListSerialization.propertyList(from: daten, options: [], format: nil) as? [String: Any],
              let kopie = zurueck["wert"] else {
            preconditionFailure("Testsuite: Wert für \"\(schluessel)\" ließ sich nicht kopieren")
        }
        return kopie
    }

    // MARK: The accessors product code uses

    public override func object(forKey defaultName: String) -> Any? {
        FluechtigeAblage.sperre.lock()
        defer { FluechtigeAblage.sperre.unlock() }
        return FluechtigeAblage.werte[kennung]?[defaultName] ?? FluechtigeAblage.vorgaben[kennung]?[defaultName]
    }

    public override func set(_ value: Any?, forKey defaultName: String) {
        FluechtigeAblage.sperre.lock()
        defer { FluechtigeAblage.sperre.unlock() }
        if let value {
            FluechtigeAblage.werte[kennung, default: [:]][defaultName] = FluechtigeAblage.kopiere(value, defaultName)
        } else {
            FluechtigeAblage.werte[kennung]?[defaultName] = nil
        }
    }

    public override func set(_ value: Int, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    public override func set(_ value: Double, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    public override func set(_ value: Float, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    public override func set(_ value: Bool, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    public override func set(_ url: URL?, forKey defaultName: String) { set(url as Any?, forKey: defaultName) }
    public override func setValue(_ value: Any?, forKey key: String) { set(value, forKey: key) }

    public override func removeObject(forKey defaultName: String) { set(nil as Any?, forKey: defaultName) }

    public override func register(defaults registrationDictionary: [String: Any]) {
        FluechtigeAblage.sperre.lock()
        defer { FluechtigeAblage.sperre.unlock() }
        var zusammen = FluechtigeAblage.vorgaben[kennung] ?? [:]
        // Like the real defaults: a later registration replaces the value of an earlier one.
        for (schluessel, wert) in registrationDictionary {
            zusammen[schluessel] = FluechtigeAblage.kopiere(wert, "register")
        }
        FluechtigeAblage.vorgaben[kennung] = zusammen
    }

    public override func string(forKey defaultName: String) -> String? {
        if let text = object(forKey: defaultName) as? String { return text }
        if let zahl = object(forKey: defaultName) as? NSNumber { return zahl.stringValue }
        return nil
    }
    public override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    public override func dictionary(forKey defaultName: String) -> [String: Any]? {
        object(forKey: defaultName) as? [String: Any]
    }
    public override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    public override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    public override func url(forKey defaultName: String) -> URL? {
        if let url = object(forKey: defaultName) as? URL { return url }
        return (object(forKey: defaultName) as? String).flatMap { URL(string: $0) }
    }
    // Like the real defaults, the typed getters also accept a stored string ("123", "YES").
    public override func integer(forKey defaultName: String) -> Int {
        if let zahl = object(forKey: defaultName) as? NSNumber { return zahl.intValue }
        if let text = object(forKey: defaultName) as? String { return (text as NSString).integerValue }
        return 0
    }
    public override func float(forKey defaultName: String) -> Float {
        if let zahl = object(forKey: defaultName) as? NSNumber { return zahl.floatValue }
        if let text = object(forKey: defaultName) as? String { return (text as NSString).floatValue }
        return 0
    }
    public override func double(forKey defaultName: String) -> Double {
        if let zahl = object(forKey: defaultName) as? NSNumber { return zahl.doubleValue }
        if let text = object(forKey: defaultName) as? String { return (text as NSString).doubleValue }
        return 0
    }
    public override func bool(forKey defaultName: String) -> Bool {
        if let zahl = object(forKey: defaultName) as? NSNumber { return zahl.boolValue }
        if let text = object(forKey: defaultName) as? String { return (text as NSString).boolValue }
        return false
    }

    public override func dictionaryRepresentation() -> [String: Any] {
        FluechtigeAblage.sperre.lock()
        defer { FluechtigeAblage.sperre.unlock() }
        var zusammen = FluechtigeAblage.vorgaben[kennung] ?? [:]
        for (schluessel, wert) in FluechtigeAblage.werte[kennung] ?? [:] { zusammen[schluessel] = wert }
        return zusammen
    }

    @discardableResult
    public override func synchronize() -> Bool { true }

    // MARK: Domains and suites in memory

    public override func persistentDomain(forName domainName: String) -> [String: Any]? {
        FluechtigeAblage.sperre.lock()
        defer { FluechtigeAblage.sperre.unlock() }
        return FluechtigeAblage.werte[domainName]
    }

    public override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        FluechtigeAblage.sperre.lock()
        FluechtigeAblage.werte[domainName] = domain.mapValues { FluechtigeAblage.kopiere($0, domainName) }
        FluechtigeAblage.sperre.unlock()
    }

    public override func removePersistentDomain(forName domainName: String) {
        FluechtigeAblage.sperre.lock()
        FluechtigeAblage.werte[domainName] = nil
        FluechtigeAblage.sperre.unlock()
    }

    public override func setVolatileDomain(_ domain: [String: Any], forName domainName: String) {
        setPersistentDomain(domain, forName: "volatil.\(domainName)")
    }

    public override func removeVolatileDomain(forName domainName: String) {
        removePersistentDomain(forName: "volatil.\(domainName)")
    }

    public override func addSuite(named suiteName: String) {
        // Nothing to add: every suite lives in the same memory, and a real domain must never appear.
    }

    public override func removeSuite(named suiteName: String) {
        FluechtigeAblage.entferne(suiteName)
    }
}

/// A suite that cleans up with its owner: the last reference drops the values. Use it where a test class or lab
/// keeps its own defaults; a plain value in a test function is enough with `Testsuite.withSuite`.
public final class FluechtigeTestsuite {
    public let name: String
    public let defaults: UserDefaults

    public init(_ zweck: String = "suite") {
        let name = Testsuite.name(zweck)
        self.name = name
        self.defaults = Testsuite.defaults(name: name)
    }

    deinit { Testsuite.entferne(name) }
}
