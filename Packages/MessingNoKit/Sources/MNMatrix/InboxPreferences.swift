import Foundation
import MNCore
import Observation

/// Device-local inbox state that has no Matrix equivalent: snoozes, scheduled messages, focus profiles, person links,
/// followed chats set by hand.
/// Pin/archive/mute live on the server (room tags, push rules) so they sync to the phone.
@MainActor @Observable
public final class InboxPreferences {
    /// Bumped on every saved choice. The inbox caches the visible rows and must not rebuild for an unchanged list.
    public private(set) var version = 0
    public private(set) var snoozes: [String: Date] = [:]
    /// This device only: no notification while the pause runs. Chat, badge and read state stay as they are.
    public private(set) var pausedUntil: Date?
    public private(set) var scheduled: [ScheduledMessage] = []
    public private(set) var profiles: [FocusProfile] = FocusProfile.defaults
    public var activeProfileID: String? {
        didSet {
            guard oldValue != activeProfileID else { return }
            save()
            badgeChanged()
        }
    }
    /// The inbox filter chips chosen last; "Alle" is the empty set. A device setting, so a sign-out keeps it.
    public var selectedFilters: Set<InboxFilter> = [] { didSet { save() } }
    /// The label chips chosen last, as label IDs. A device setting like the other chips.
    public var selectedLabels: Set<String> = [] { didSet { guard oldValue != selectedLabels else { return }; save() } }
    /// The account's labels and their chats. They travel with the account (`SettingsSync`), not per device.
    public private(set) var labels = LabelBestand()
    /// The order the user dragged the filter chips into; standard until then.
    public private(set) var filterOrder: InboxFilterOrder = .standard { didSet { save() } }
    /// Device setting: chats with unread messages get their own "Neu" section above the list.
    public var unreadSection: Bool = true { didSet { save() } }
    /// Device setting: that section is folded away; its count stays visible.
    public var unreadSectionCollapsed: Bool = false { didSet { save() } }
    public private(set) var personLinks: [String: String] = [:]
    /// Only rooms where the user decided against the detection: room ID -> followed.
    public private(set) var followChoices: [String: Bool] = [:]
    /// This device's copy of the account's setting. Nil until the user changed something: then the app stays off the
    /// server entirely.
    public internal(set) var notificationPolicy: NotificationPolicy? { didSet { save(); badgeChanged() } }
    /// Standard view per service: `network` or `network/login` → "chat" or "web". Without an entry the service
    /// opens Chat when its bridge is connected and Web otherwise.
    public private(set) var dienstAnsichten: [String: String] = [:] { didSet { save() } }
    /// A pairing the user made by hand: `<dienst>:<webKonto-UUID>` → `<netzwerk>/<loginID>`. It keeps one web account
    /// with one login when several accounts of the service exist and their names do not match.
    public private(set) var dienstVerknuepfungen: [String: String] = [:] { didSet { save() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    /// Called after a real change, so the account sync can pick it up without waiting for its next beat.
    @ObservationIgnored public var onLocalChange: (() -> Void)?
    /// Called when a change moves a badge: the active focus profile or the snoozed chats. The inbox then rewrites
    /// the extension's badge state and the Dock/app badge; no other change has to. The load does not call it.
    @ObservationIgnored public var onBadgeChange: (() -> Void)?
    /// While the stored state is being read no `didSet` may write half-loaded values back.
    @ObservationIgnored private var laden = false

    public init(defaults: UserDefaults = .standard, key: String = "messingno.inbox.preferences") {
        self.defaults = defaults
        self.key = key
        load()
    }

    public var activeProfile: FocusProfile? { profiles.first { $0.id == activeProfileID } }

    // MARK: Snooze

    public func snooze(_ roomID: String, until date: Date) { snoozes[roomID] = date; save(); badgeChanged() }
    public func unsnooze(_ roomID: String) { snoozes[roomID] = nil; save(); badgeChanged() }
    public func isSnoozed(_ roomID: String, now: Date = Date()) -> Bool { (snoozes[roomID] ?? .distantPast) > now }

    // MARK: Pause (all chats, this device)

    public func pauseNotifications(until date: Date) { pausedUntil = date; save() }
    public func resumeNotifications() { pausedUntil = nil; save() }
    public func isPaused(now: Date = Date()) -> Bool { (pausedUntil ?? .distantPast) > now }

    /// Snoozes whose time has come; removes them from the store.
    public func takeDueSnoozes(now: Date = Date()) -> [String] {
        let due = snoozes.filter { $0.value <= now }.map(\.key)
        guard !due.isEmpty else { return [] }
        due.forEach { snoozes[$0] = nil }
        save()
        badgeChanged()
        return due
    }

    // MARK: Scheduled messages

    public func schedule(_ message: ScheduledMessage) { scheduled.append(message); scheduled.sort { $0.sendAt < $1.sendAt }; save() }
    public func cancelScheduled(_ id: UUID) { scheduled.removeAll { $0.id == id }; save() }
    public func scheduled(in roomID: String) -> [ScheduledMessage] { scheduled.filter { $0.roomID == roomID } }

    /// Replaces one plan in place; used when this device becomes the owner of a plan from before the feature.
    public func replaceScheduled(_ message: ScheduledMessage) {
        guard let index = scheduled.firstIndex(where: { $0.id == message.id }) else { return schedule(message) }
        scheduled[index] = message
        scheduled.sort { $0.sendAt < $1.sendAt }
        save()
    }

    /// Due plans that this device sends. A plan another device owns is left for that device, so it goes out exactly
    /// once even while both apps run. A plan without an owner comes from before the feature and counts as this
    /// device's, which is how such a plan was always sent.
    public func takeDueScheduled(now: Date = Date(), owner: String?) -> [ScheduledMessage] {
        let due = scheduled.filter { $0.sendAt <= now && ($0.ownerDeviceID == nil || $0.ownerDeviceID == owner) }
        guard !due.isEmpty else { return [] }
        scheduled.removeAll { message in due.contains { $0.id == message.id } }
        save()
        return due
    }

    // MARK: Profiles & people

    public func updateProfile(_ profile: FocusProfile) {
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        save()
    }

    public func removeProfile(id: String) {
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = nil }
        save()
    }

    public func link(roomID: String, toPerson key: String?) { personLinks[roomID] = key; save() }

    public func setFollowChoice(_ roomID: String, _ followed: Bool?) { followChoices[roomID] = followed; save() }

    /// Dragging a chip: the order is a device setting, so it survives a sign-out like the selection does. A drag
    /// that ends on the standard row changes nothing and writes nothing.
    public func moveFilter(_ filter: InboxFilter, onto ziel: InboxFilter) {
        var order = filterOrder
        order.verschieben(filter, auf: ziel)
        guard order != filterOrder else { return }
        filterOrder = order
    }

    /// VoiceOver and keyboard move one step within the visible chips; both ends stop.
    public func moveFilter(_ filter: InboxFilter, within sichtbare: [InboxFilter], by richtung: Int) {
        var order = filterOrder
        order.verschieben(filter, innerhalb: sichtbare, um: richtung)
        guard order != filterOrder else { return }
        filterOrder = order
    }

    public func resetFilterOrder() {
        guard !filterOrder.istStandard else { return }
        // The standard is never stored (`save` writes no order then): a later build with another standard starts
        // from its own row instead of keeping this one forever.
        filterOrder = .standard
    }

    /// The order that came from the account. Unlike a drag it may be the standard order, which must then reach the
    /// file as "nothing chosen" again.
    public func applyFilterOrder(_ order: InboxFilterOrder) {
        guard order != filterOrder else { return }
        filterOrder = order
    }

    // MARK: Labels

    /// Creates a label, or returns the one with that name. Nil for an empty name.
    @discardableResult
    public func legeLabelAn(_ name: String, farbe: LabelFarbe) -> ChatLabel? {
        var bestand = labels
        let label = bestand.anlegen(name: name, farbe: farbe)
        uebernehmeLabels(bestand)
        return label
    }

    public func benenneLabel(_ id: String, in name: String) { aendereLabels { $0.umbenennen(id, in: name) } }
    public func faerbeLabel(_ id: String, in farbe: LabelFarbe) { aendereLabels { $0.umfaerben(id, in: farbe) } }
    /// Removes the label from the account and from every chat; a chosen chip for it goes too.
    public func loescheLabel(_ id: String) {
        aendereLabels { $0.loeschen(id) }
        if selectedLabels.contains(id) { selectedLabels.remove(id) }
    }
    public func setzeLabel(_ id: String, an roomID: String, _ an: Bool) { aendereLabels { $0.setze(id, an: roomID, an) } }

    /// The state the account holds. Saves (and bumps `version`) only when it differs, so an unchanged read from the
    /// other device rebuilds no row.
    public func uebernehmeLabels(_ bestand: LabelBestand) {
        guard bestand != labels else { return }
        labels = bestand
        save()
    }

    private func aendereLabels(_ aenderung: (inout LabelBestand) -> Bool) {
        var bestand = labels
        guard aenderung(&bestand) else { return }
        uebernehmeLabels(bestand)
    }

    // MARK: Standard view per service

    /// The view the user chose for one service (or one login). Nil means "not chosen".
    public func dienstAnsicht(netzwerk: String, loginID: String? = nil) -> DienstAnsicht? {
        dienstAnsichten[DienstPaarungRegel.einstellungsSchluessel(netzwerk: netzwerk, kennung: loginID)]
            .flatMap(DienstAnsicht.init(rawValue:))
    }

    /// Stores the choice; nil removes it, so the service follows its default again. A login-specific key falls back
    /// to the service's key, so a second account inherits the service's choice until it gets its own.
    public func setzeDienstAnsicht(_ ansicht: DienstAnsicht?, netzwerk: String, loginID: String? = nil) {
        let key = DienstPaarungRegel.einstellungsSchluessel(netzwerk: netzwerk, kennung: loginID)
        if let ansicht {
            guard dienstAnsichten[key] != ansicht.rawValue else { return }
            dienstAnsichten[key] = ansicht.rawValue
        } else {
            guard dienstAnsichten[key] != nil else { return }
            dienstAnsichten[key] = nil
        }
    }

    /// The stored choice for a login, else the service's choice, else nil.
    public func gewaehlteDienstAnsicht(netzwerk: String, loginID: String? = nil) -> DienstAnsicht? {
        dienstAnsicht(netzwerk: netzwerk, loginID: loginID) ?? dienstAnsicht(netzwerk: netzwerk)
    }

    // MARK: Pairing made by hand

    /// Links one web account to one login. A later "Im Web anmelden" on that tile then adds to the pair instead of
    /// splitting it.
    public func verknuepfe(webKonto: UUID, dienst: String, netzwerk: String, loginID: String) {
        let key = "\(dienst):\(webKonto.uuidString)"
        let wert = "\(netzwerk)/\(loginID)"
        guard dienstVerknuepfungen[key] != wert else { return }
        dienstVerknuepfungen[key] = wert
    }

    /// Separates a web account from its login: the pairing rule leaves it alone until the user links it again.
    public func trenne(webKonto: UUID, dienst: String) {
        let key = "\(dienst):\(webKonto.uuidString)"
        guard dienstVerknuepfungen[key] != DienstPaarungRegel.getrennt else { return }
        dienstVerknuepfungen[key] = DienstPaarungRegel.getrennt
    }

    /// Marks a web account whose page named another account than its linked login: it stands alone until its page
    /// names a login's identity again or the user links it (review R2-1).
    public func markiereAnderesKonto(webKonto: UUID, dienst: String) {
        let key = "\(dienst):\(webKonto.uuidString)"
        guard dienstVerknuepfungen[key] != DienstPaarungRegel.anderesKonto else { return }
        dienstVerknuepfungen[key] = DienstPaarungRegel.anderesKonto
    }

    /// Drops the links that point at one login, so a login connected later under the same ID is not paired unasked.
    /// Separations ("-") belong to the web account and stay.
    public func entferneVerknuepfungen(netzwerk: String, loginID: String) {
        let wert = "\(netzwerk)/\(loginID)"
        let betroffen = dienstVerknuepfungen.filter { $0.value == wert }.keys
        for key in betroffen { dienstVerknuepfungen[key] = nil }
    }

    /// The web accounts linked to one login (an empty login ID is the service's login-less entry).
    public func webKonten(verknuepftMit netzwerk: String, loginID: String) -> Set<UUID> {
        let wert = "\(netzwerk)/\(loginID)"
        return Set(dienstVerknuepfungen.compactMap { key, link in
            guard link == wert, let trenner = key.lastIndex(of: ":") else { return nil }
            return UUID(uuidString: String(key[key.index(after: trenner)...]))
        })
    }

    /// The link of one web account, when the user made one.
    public func verknuepfung(webKonto: UUID, dienst: String) -> String? {
        dienstVerknuepfungen["\(dienst):\(webKonto.uuidString)"]
    }

    /// Drops a link whose account or login is gone.
    public func entferneVerknuepfung(webKonto: UUID, dienst: String) {
        let key = "\(dienst):\(webKonto.uuidString)"
        guard dienstVerknuepfungen[key] != nil else { return }
        dienstVerknuepfungen[key] = nil
    }

    /// Drops every link of one web account, whatever service it was stored under.
    public func entferneVerknuepfungen(webKonto: UUID) {
        let suffix = ":\(webKonto.uuidString)"
        let betroffen = dienstVerknuepfungen.keys.filter { $0.hasSuffix(suffix) }
        guard !betroffen.isEmpty else { return }
        for key in betroffen { dienstVerknuepfungen[key] = nil }
    }

    /// The links in the shape the pairing rule reads: one key per side, both carrying the same value. An empty login
    /// ID belongs to the service's login-less entry.
    public var paarungsVerknuepfungen: [String: String] {
        var map: [String: String] = [:]
        for (key, link) in dienstVerknuepfungen {
            map["web:\(key)"] = link
            guard let trenner = link.firstIndex(of: "/") else { continue }
            let netzwerk = String(link[..<trenner])
            let loginID = String(link[link.index(after: trenner)...])
            map["nativ:\(netzwerk):\(loginID)"] = link
        }
        return map
    }

    /// Drops what belongs to the signed-out account; profiles are device settings and stay.
    public func clearAccountData() {
        snoozes = [:]
        pausedUntil = nil
        scheduled = []
        personLinks = [:]
        followChoices = [:]
        notificationPolicy = nil
        labels = LabelBestand()
        selectedLabels = []
        save()
        badgeChanged()
    }

    /// Drops this device's state for one room after it was removed. Scheduled messages for it must not fire later.
    public func forgetRoom(_ roomID: String) {
        let hatteSnooze = snoozes[roomID] != nil
        snoozes[roomID] = nil
        scheduled.removeAll { $0.roomID == roomID }
        personLinks[roomID] = nil
        followChoices[roomID] = nil
        var bestand = labels
        if bestand.vergessen(roomID) { labels = bestand }
        save()
        if hatteSnooze { badgeChanged() }
    }

    /// A change that moves a badge; the load must not report one before anything is there.
    private func badgeChanged() {
        guard !laden else { return }
        onBadgeChange?()
    }

    // MARK: Persistence

    private struct Stored: Codable {
        var snoozes: [String: Date] = [:]
        var pausedUntil: Date?
        var scheduled: [ScheduledMessage] = []
        var profiles: [FocusProfile] = FocusProfile.defaults
        var activeProfileID: String?
        var personLinks: [String: String] = [:]
        /// Optional: preferences saved before this existed have no such key and must still decode.
        var followChoices: [String: Bool]?
        /// As it travels between devices. Optional for the same reason.
        var notificationPolicy: Data?
        /// Raw values, so a filter the app no longer knows reads as nothing instead of failing the whole file.
        var selectedFilters: [String]?
        /// Raw values in the user's order; missing or unknown ones are completed on load.
        var filterOrder: [String]?
        /// Optional: preferences from before the "Neu" section existed.
        var unreadSection: Bool?
        var unreadSectionCollapsed: Bool?
        /// Optional: preferences from before a service had a standard view.
        var dienstAnsichten: [String: String]?
        /// Optional: preferences from before a web account could be linked to a login by hand.
        var dienstVerknuepfungen: [String: String]?
        /// Optional: preferences from before labels existed.
        var labels: LabelBestand?
        var selectedLabels: [String]?
    }

    private func load() {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        laden = true
        defer { laden = false }
        snoozes = s.snoozes
        pausedUntil = s.pausedUntil
        scheduled = s.scheduled
        profiles = s.profiles.isEmpty ? FocusProfile.defaults : s.profiles
        personLinks = s.personLinks
        followChoices = s.followChoices ?? [:]
        selectedFilters = Set((s.selectedFilters ?? []).compactMap(InboxFilter.init(rawValue:)))
        filterOrder = InboxFilterOrder.ausGespeicherter((s.filterOrder ?? []).compactMap(InboxFilter.init(rawValue:)))
        unreadSection = s.unreadSection ?? true
        unreadSectionCollapsed = s.unreadSectionCollapsed ?? false
        dienstAnsichten = (s.dienstAnsichten ?? [:]).filter { DienstAnsicht(rawValue: $0.value) != nil }
        dienstVerknuepfungen = s.dienstVerknuepfungen ?? [:]
        labels = s.labels ?? LabelBestand()
        selectedLabels = Set(s.selectedLabels ?? []).intersection(labels.ids)
        // Last, these two: their didSet saves, and anything not loaded by then would be written back empty.
        notificationPolicy = s.notificationPolicy.flatMap(NotificationPolicy.init(encoded:))
        activeProfileID = s.activeProfileID
    }

    private func save() {
        guard !laden else { return }
        version += 1
        let s = Stored(snoozes: snoozes, pausedUntil: pausedUntil, scheduled: scheduled, profiles: profiles, activeProfileID: activeProfileID, personLinks: personLinks,
                       followChoices: followChoices, notificationPolicy: try? notificationPolicy?.encoded(),
                       selectedFilters: selectedFilters.map(\.rawValue),
                       filterOrder: filterOrder.istStandard ? nil : filterOrder.reihenfolge.map(\.rawValue),
                       unreadSection: unreadSection, unreadSectionCollapsed: unreadSectionCollapsed,
                       dienstAnsichten: dienstAnsichten.isEmpty ? nil : dienstAnsichten,
                       dienstVerknuepfungen: dienstVerknuepfungen.isEmpty ? nil : dienstVerknuepfungen,
                       labels: labels.istLeer ? nil : labels,
                       selectedLabels: selectedLabels.isEmpty ? nil : selectedLabels.sorted())
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key) }
        onLocalChange?()
    }
}

/// The two quick pause choices of the menu bar, as dates. Pure, so the test can name "tomorrow 8:00" exactly.
public enum NotificationPause {
    public static func inOneHour(now: Date = Date()) -> Date { now.addingTimeInterval(3600) }

    /// The next 8:00 after `now`; before 8:00 that is today's, otherwise tomorrow's.
    public static func nextMorning(hour: Int = 8, now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0), matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(8 * 3600)
    }
}
