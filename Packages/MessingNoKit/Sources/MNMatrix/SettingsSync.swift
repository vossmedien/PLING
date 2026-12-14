import Foundation
import MNCore

/// Carries the device-to-device settings between the app and the account's account data.
///
/// The controller never needs to know which setter the user touched: each beat it compares the live app state with the
/// document it last knew, stamps only the entries that differ, and merges the server's answer per entry. That keeps the
/// seam to `InboxPreferences` small and lets one code path serve the first start (migration), a normal change and a
/// change from the other device.
@MainActor
public final class SettingsSync {
    /// Everything the controller reads or writes in the app. Closures keep the app model free of sync details.
    public struct Host {
        public let preferences: InboxPreferences
        public let defaults: UserDefaults
        public let deviceID: String
        public let bookmarks: () -> [InboxModel.Bookmark]
        public let addBookmark: (_ roomID: String, _ eventID: String, _ at: Date) -> Void
        public let removeBookmark: (_ eventID: String) -> Void
        /// Read marks per room: "read" up to a message time, or "unread" from a click. Room IDs and times only.
        public let readMarks: () -> [String: (kind: String, at: Date)]
        public let applyReadMark: (_ roomID: String, _ kind: String, _ at: Date) -> Void
        /// Status story event ids the user has seen, per status room. Ids only, never a picture or text.
        public let statusSeen: () -> [String: [String]]
        public let applyStatusSeen: (_ roomID: String, _ eventIDs: Set<String>) -> Void
        /// The best Plingy result of this device, and the way the other device's result arrives.
        public let spielBestwert: () -> PlingyBestwertEintrag?
        public let applySpielBestwert: (PlingyBestwertEintrag) -> Void
        /// The paused Plingy run of this device, and the way the other device's run arrives.
        public let spielStand: () -> PlingySpielstand?
        public let applySpielStand: (PlingySpielstand) -> Void

        public init(preferences: InboxPreferences, defaults: UserDefaults, deviceID: String,
                    bookmarks: @escaping () -> [InboxModel.Bookmark],
                    addBookmark: @escaping (String, String, Date) -> Void,
                    removeBookmark: @escaping (String) -> Void,
                    readMarks: @escaping () -> [String: (kind: String, at: Date)] = { [:] },
                    applyReadMark: @escaping (String, String, Date) -> Void = { _, _, _ in },
                    statusSeen: @escaping () -> [String: [String]] = { [:] },
                    applyStatusSeen: @escaping (String, Set<String>) -> Void = { _, _ in },
                    spielBestwert: @escaping () -> PlingyBestwertEintrag? = { nil },
                    applySpielBestwert: @escaping (PlingyBestwertEintrag) -> Void = { _ in },
                    spielStand: @escaping () -> PlingySpielstand? = { nil },
                    applySpielStand: @escaping (PlingySpielstand) -> Void = { _ in }) {
            self.preferences = preferences
            self.defaults = defaults
            self.deviceID = deviceID
            self.bookmarks = bookmarks
            self.addBookmark = addBookmark
            self.removeBookmark = removeBookmark
            self.readMarks = readMarks
            self.applyReadMark = applyReadMark
            self.statusSeen = statusSeen
            self.applyStatusSeen = applyStatusSeen
            self.spielBestwert = spielBestwert
            self.applySpielBestwert = applySpielBestwert
            self.spielStand = spielStand
            self.applySpielStand = applySpielStand
        }
    }

    private let host: Host
    private let load: () async -> String?
    private let save: (String) async -> Bool
    private let rereadMutes: () async -> Void
    private let rereadPolicy: () async -> Void
    private let log: (String) -> Void

    private(set) var document = SyncedDocument()
    /// Entries this device confirmed on the server, with the stamp it wrote. A later read that lacks one (or has an
    /// older one) means another device wrote over it; the entry is sent again.
    private var written: [String: Int64] = [:]
    /// Entries waiting for a confirmed write.
    private var pending: Set<String> = []
    /// Read marks the size budget dropped, with their time. The host may still have them; they stay out of the
    /// document until the user reads that chat again (a newer time).
    private var suppressed: [String: Int64] = [:]
    private var started = false
    private var ready = false
    private var writing = false
    private var dirty = false
    private var loop: Task<Void, Never>?
    private var soon: Task<Void, Never>?
    private var cycle = 0
    private var failureTold = false
    /// Set when the account holds a document from a newer app. This device then never writes and says why.
    public private(set) var pausedNewerVersion: Int?
    private var pausedUnreadable = false
    public var isPaused: Bool { pausedNewerVersion != nil || pausedUnreadable }
    /// The sentence for the settings page; nil while the document is compatible.
    public var onNotice: ((String?) -> Void)?
    private static let writeAttempts = 3

    /// Rails and reaction counts live outside `InboxPreferences`; their keys are read and written here.
    public static let railOrderKey = "messingno.railOrder"
    public static let railFoldersKey = "messingno.railFolders"
    /// The chosen look (`ThemeStand.themeSchluessel` in the app). Only the id travels; glass, calm mode and glitch
    /// strength stay per device, because they depend on the screen and the hardware (docs/GERAETESYNC.md).
    public static let themeKey = "messingno.theme"

    public init(host: Host, load: @escaping () async -> String?, save: @escaping (String) async -> Bool,
                rereadMutes: @escaping () async -> Void = {}, rereadPolicy: @escaping () async -> Void = {},
                log: @escaping (String) -> Void = { _ in }) {
        self.host = host
        self.load = load
        self.save = save
        self.rereadMutes = rereadMutes
        self.rereadPolicy = rereadPolicy
        self.log = log
    }

    // MARK: Lifecycle

    /// First read: merges what this device already had with what the account holds. Local-only entries survive with the
    /// oldest stamp, so a value the user set before this feature existed is never lost; an entry the other device
    /// changed later keeps its newer stamp and wins. Then the loop starts.
    public func start() async {
        guard !started else { return }
        started = true
        adoptLegacyScheduled()
        // The snapshot is taken after the read: a change made while it was on its way is part of it.
        let vorher = snapshot()
        let state = await readState()
        let jetzt = snapshot()
        var local = SyncedDocument()
        for (key, value) in jetzt { local.entries[key] = SyncedEntry(t: 0, v: value) }
        switch state {
        case .newerVersion(let version):
            pause(for: version)
        case .unreadable:
            // Never overwrite a document this build cannot read; a later version can.
            pausedUnreadable = true
            onNotice?("Die Einstellungen auf dem Server sind für diese Version nicht lesbar. Dieses Gerät ändert sie nicht.")
        case .none:
            document = local
            applyView(document)
            pending = Set(document.entries.keys)
            dirty = !pending.isEmpty
            await writeVerified()
        case .document(let remote):
            local.merge(remote)
            // A change the user made during the read is newer than anything the account holds; with stamp 0 the
            // account's older entry would win and put the old state back.
            let waehrendDesLesens = SyncDiff.changed(from: vorher, to: jetzt)
            if !waehrendDesLesens.isEmpty {
                let stamp = local.nextStamp()
                for (key, value) in waehrendDesLesens { local.set(key, value, at: stamp) }
            }
            document = local
            applyView(document)
            // Everything local-only or newer is new to the account, and the write confirms any entry an older run lost.
            pending = Set(document.entries.keys)
            dirty = !pending.isEmpty
            await writeVerified()
        }
        ready = true
        startLoop()
    }

    public func stop() {
        started = false
        ready = false
        soon?.cancel()
        soon = nil
        loop?.cancel()
        loop = nil
    }

    /// A local change: stored on the account right away instead of at the next beat, so the other device does not
    /// wait a whole interval for something the user just did.
    public func localChangedSoon() {
        guard started else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.flushAndWrite()
        }
    }

    private func flushAndWrite() async {
        // Before the first read has merged the account, the document here is only this device's: stamping it now
        // would send old local state as new and bring back what another device deleted. `start` takes the change.
        guard ready else { return }
        flushLocal()
        if dirty { await writeVerified() }
    }

    /// Reads and writes once, e.g. on the way to the background or after the app came back.
    public func pollNow() async {
        guard started else { return }
        await cycleOnce()
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Geraetesync.pollInterval)
                guard !Task.isCancelled else { return }
                await self?.cycleOnce()
                await self?.readRemoteStateEveryFewCycles()
            }
        }
    }

    /// The row state (a mute written by another device) is cheap to re-read; the notification document less often.
    private func readRemoteStateEveryFewCycles() async {
        cycle += 1
        if cycle % Geraetesync.muteEvery == 0 { await rereadMutes() }
        if cycle % Geraetesync.policyEvery == 0 { await rereadPolicy() }
    }

    // MARK: One beat

    private func cycleOnce() async {
        guard ready, !writing else { return }
        if pausedNewerVersion != nil { return } // never write over a newer app's document
        flushLocal()
        switch await readState() {
        case .newerVersion(let version):
            pause(for: version)
            return
        case .unreadable:
            return
        case .none:
            break
        case .document(let remote):
            // A change made while the read was on its way is stamped first, or the merged document would put the
            // older state back over it.
            flushLocal()
            if document.merge(remote) { applyView(document) }
            // A later write by another device may have removed an entry this one had already confirmed. Without a
            // compare-and-set on account data, this check is what keeps the last writer from losing it for good.
            var lost = false
            for (key, stamp) in written where (remote.entries[key]?.t ?? .min) < stamp {
                pending.insert(key)
                lost = true
            }
            if lost { dirty = true }
            if pausedUnreadable {
                pausedUnreadable = false
                onNotice?(nil)
            }
        }
        if dirty { await writeVerified() }
    }

    /// Writes, reads back and only then considers the entries delivered. A server that took the write but handed the
    /// entries back missing or older lost them to a concurrent writer; the merged document is sent again, a bounded
    /// number of times. No second read happens before the save: the beat already read the document.
    private func writeVerified() async {
        guard !isPaused, !writing, !pending.isEmpty else { dirty = false; return }
        writing = true
        defer { writing = false }
        var attempt = 0
        while attempt < Self.writeAttempts {
            attempt += 1
            guard let text = await encodedForSave() else {
                dirty = true
                if !failureTold {
                    failureTold = true
                    log("Gerätesync: Einstellungen passen nicht in das Kontodaten-Limit")
                }
                return
            }
            guard await save(text) else {
                dirty = true
                if !failureTold {
                    failureTold = true
                    log("Gerätesync: Einstellungen konnten nicht gespeichert werden")
                }
                return
            }
            guard case .document(let back) = await readState() else {
                // Not readable yet: the next beat checks and resends if the entries are missing.
                dirty = true
                return
            }
            flushLocal() // same reason as in the beat: a change during the write must not be undone by the merge
            var lost: Set<String> = []
            for key in pending {
                guard let mine = document.entries[key] else { continue }
                if let theirs = back.entries[key], theirs.t >= mine.t { continue }
                lost.insert(key)
            }
            if document.merge(back) { applyView(document) }
            if lost.isEmpty {
                for key in pending where document.entries[key] != nil {
                    written[key] = max(written[key] ?? 0, document.entries[key]?.t ?? 0)
                }
                pending.removeAll()
                dirty = false
                failureTold = false
                return
            }
            // Another device wrote over these; its entries are merged, ours stay and go out again. The ones the
            // server did confirm keep their guard against a later overwrite.
            for key in pending.subtracting(lost) where document.entries[key] != nil {
                written[key] = max(written[key] ?? 0, document.entries[key]?.t ?? 0)
            }
            pending = lost
            dirty = true
        }
        if !failureTold {
            failureTold = true
            log("Gerätesync: Einträge wurden zwischenzeitlich überschrieben; neuer Versuch folgt")
        }
    }

    /// The document as it goes to the server, pruned and within the account-data budget. Keys the pruning dropped
    /// stop being awaited, or the writer would retry them forever. Pruning, trimming and encoding run off the main
    /// thread: trimming re-encodes the whole document per dropped entry and held the start check under load (#68).
    /// A change stamped while they ran stays in the document and pending; only an entry they dropped unchanged goes.
    private func encodedForSave() async -> String? {
        let vorher = document
        let (copy, data) = await Task.detached(priority: .utility) { Self.gespeichert(vorher) }.value
        let dropped = Set(vorher.entries.keys).subtracting(copy.entries.keys)
        for key in dropped where document.entries[key] == vorher.entries[key] {
            pending.remove(key)
            written[key] = nil
            if key.hasPrefix("reading."), let at = vorher.entries[key]?.v?.mapValue?["at"]?.intValue {
                suppressed[String(key.dropFirst("reading.".count))] = at
            }
            document.entries[key] = nil
        }
        document.v = Geraetesync.format(fuer: document.entries)
        guard let data, data.count <= Geraetesync.maxBytes else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The pure part of `encodedForSave`: the pruned and trimmed copy and its encoding.
    nonisolated static func gespeichert(_ document: SyncedDocument) -> (SyncedDocument, Data?) {
        var copy = document
        copy.prune()
        copy.trim()
        copy.v = Geraetesync.format(fuer: copy.entries)
        return (copy, try? JSONEncoder().encode(copy))
    }

    /// Stamps every entry whose live value differs from what this device last knew.
    private func flushLocal() {
        guard !isPaused else { return }
        let now = snapshot()
        let changed = SyncDiff.changed(from: document.live, to: now)
        guard !changed.isEmpty else { return }
        let stamp = document.nextStamp()
        for (key, value) in changed {
            document.set(key, value, at: stamp)
            pending.insert(key)
        }
        dirty = true
    }

    // MARK: Remote state

    enum RemoteState: Sendable {
        case none
        case document(SyncedDocument)
        case newerVersion(Int)
        case unreadable
    }

    private func readState() async -> RemoteState {
        guard let text = await load() else { return .none }
        // Off the main thread: the document is up to 48 KB of JSON (#68).
        return await Task.detached(priority: .utility) { Self.decodeState(text) }.value
    }

    nonisolated static func decodeState(_ text: String) -> RemoteState {
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable }
        let version = (object["v"] as? NSNumber)?.intValue ?? 0
        guard version <= Geraetesync.version else { return .newerVersion(version) }
        guard let decoded = try? JSONDecoder().decode(SyncedDocument.self, from: data) else { return .unreadable }
        return .document(decoded)
    }

    private func pause(for version: Int) {
        guard pausedNewerVersion != version else { return }
        pausedNewerVersion = version
        pausedUnreadable = false
        dirty = false
        pending.removeAll()
        onNotice?("Die Einstellungen auf dem Server stammen aus einer neueren Pling-Version (Format \(version)). Dieses Gerät ändert sie nicht, bis es aktualisiert ist.")
        log("Gerätesync pausiert: Dokumentversion \(version)")
    }

    // MARK: Live state → document

    /// What this device would put into the document right now. It holds IDs, times, names of focus profiles and labels,
    /// and emoji counts only. No message body, no sender, no draft and no scheduled text ever appears here.
    func snapshot() -> [String: SyncValue] {
        let preferences = host.preferences
        var values: [String: SyncValue] = [:]
        for (roomID, until) in preferences.snoozes {
            values["snooze." + roomID] = .int(Self.millis(until))
        }
        for (roomID, person) in preferences.personLinks {
            values["person." + roomID] = .string(person)
        }
        for (roomID, followed) in preferences.followChoices {
            values["follow." + roomID] = .bool(followed)
        }
        for profile in preferences.profiles {
            values["profile." + profile.id] = .map([
                "name": .string(profile.name),
                "networks": .list(profile.networks.map { .string($0.rawValue) }.sorted { lhs, rhs in
                    if case .string(let a) = lhs, case .string(let b) = rhs { return a < b }
                    return false
                }),
            ])
        }
        if let active = preferences.activeProfileID { values["profileActive"] = .string(active) }
        for label in preferences.labels.labels {
            values["label." + label.id] = Self.labelWert(label, bisher: document.value("label." + label.id))
        }
        for (roomID, ids) in preferences.labels.zuordnungen where !ids.isEmpty {
            values["labelRaum." + roomID] = .list(ids.sorted().map { .string($0) })
        }
        values["filterOrder"] = .list(preferences.filterOrder.reihenfolge.map { .string($0.rawValue) })
        if let order = host.defaults.string(forKey: Self.railOrderKey) { values["railOrder"] = .string(order) }
        if let folders = host.defaults.string(forKey: Self.railFoldersKey) { values["railFolders"] = .string(folders) }
        if let theme = host.defaults.string(forKey: Self.themeKey) { values["theme"] = .string(theme) }
        // Counts only ever grow; the larger count is kept so a pick on one device is never lost to an older one.
        for (emoji, count) in Reaktionshaeufigkeit(defaults: host.defaults).alle {
            let known = document.value("reaction." + emoji)?.intValue ?? 0
            values["reaction." + emoji] = .int(max(Int64(count), known))
        }
        for bookmark in host.bookmarks() {
            values["bookmark." + bookmark.id] = .map([
                "room": .string(bookmark.roomID),
                "at": .int(Self.millis(bookmark.timestamp)),
            ])
        }
        for (roomID, mark) in host.readMarks() {
            let at = Self.millis(mark.at)
            if let limit = suppressed[roomID], at <= limit { continue }
            values["reading." + roomID] = .map(["kind": .string(mark.kind), "at": .int(at)])
        }
        // One best for Mac and iPhone: higher wins, an equal score keeps the earlier day. Local and the document are
        // compared here, so a device that lost a write still sends the better entry at the next beat.
        if let bestwert = PlingyBestwertEintrag.zusammenfuehren(host.spielBestwert(),
                                                                Self.bestwertAus(document.value("spiel.bestwert"))) {
            values["spiel.bestwert"] = Self.bestwertWert(bestwert)
        }
        // The paused run: the newer stand wins, a stand another device already continued never overwrites it.
        if let eigen = host.spielStand(),
           let zusammen = PlingySpielstand.zusammenfuehren(lokal: eigen,
                                                          fremd: Self.spielStandAus(document.value("spiel.stand"))) {
            values["spiel.stand"] = Self.spielStandWert(zusammen.stand)
        }
        for (roomID, eventIDs) in host.statusSeen() where !eventIDs.isEmpty {
            values["statusSeen." + roomID] = .list(eventIDs.sorted().map { .string($0) })
        }
        for message in preferences.scheduled {
            values["scheduled." + message.id.uuidString] = .map([
                "room": .string(message.roomID),
                "at": .int(Self.millis(message.sendAt)),
                "owner": .string(message.ownerDeviceID ?? host.deviceID),
            ])
        }
        return values
    }

    // MARK: Document → live state

    /// Applies the merged document to the app. Only families the document actually carries are touched, so a family the
    /// account never saw keeps this device's defaults.
    func applyView(_ document: SyncedDocument) {
        let preferences = host.preferences

        applyMap(document, family: "snooze") { live in
            let target = live.compactMapValues { $0.intValue.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
            for (roomID, until) in target where preferences.snoozes[roomID] != until { preferences.snooze(roomID, until: until) }
            for roomID in preferences.snoozes.keys where target[roomID] == nil { preferences.unsnooze(roomID) }
        }

        applyMap(document, family: "person") { live in
            let target = live.compactMapValues(\.stringValue)
            for (roomID, person) in target where preferences.personLinks[roomID] != person {
                preferences.link(roomID: roomID, toPerson: person)
            }
            for roomID in preferences.personLinks.keys where target[roomID] == nil {
                preferences.link(roomID: roomID, toPerson: nil)
            }
        }

        applyMap(document, family: "follow") { live in
            let target = live.compactMapValues(\.boolValue)
            for (roomID, followed) in target where preferences.followChoices[roomID] != followed {
                preferences.setFollowChoice(roomID, followed)
            }
            for roomID in preferences.followChoices.keys where target[roomID] == nil {
                preferences.setFollowChoice(roomID, nil)
            }
        }

        if document.entries.keys.contains(where: { $0.hasPrefix("profile.") }) {
            for (id, value) in document.entries(in: "profile") {
                guard let map = value.mapValue, let name = map["name"]?.stringValue else { continue }
                let networks = Set((map["networks"]?.listValue ?? []).compactMap(\.stringValue).compactMap(Network.init(rawValue:)))
                let profile = FocusProfile(id: id, name: name, networks: networks)
                if preferences.profiles.first(where: { $0.id == id }) != profile { preferences.updateProfile(profile) }
            }
            let liveIDs = Set(document.entries(in: "profile").map(\.id))
            for profile in preferences.profiles where !liveIDs.contains(profile.id) {
                preferences.removeProfile(id: profile.id)
            }
        }

        if document.entries["profileActive"] != nil {
            let active = document.value("profileActive")?.stringValue
            if preferences.activeProfileID != active { preferences.activeProfileID = active }
        }

        // One step for definitions and assignments: a deletion on the other device takes the marks off here too.
        // `uebernehmeLabels` writes nothing when the state is unchanged, so the rows stay as they are.
        if document.entries.keys.contains(where: { $0.hasPrefix("label.") || $0.hasPrefix("labelRaum.") }) {
            preferences.uebernehmeLabels(Self.labelBestand(aus: document))
        }

        if document.entries["filterOrder"] != nil {
            let raws = (document.value("filterOrder")?.listValue ?? []).compactMap(\.stringValue)
            let order = InboxFilterOrder(raws.compactMap(InboxFilter.init(rawValue:)))
            if preferences.filterOrder != order { preferences.applyFilterOrder(order) }
        }
        if document.entries["railOrder"] != nil {
            applyDefault(document.value("railOrder")?.stringValue, key: Self.railOrderKey)
        }
        if document.entries["railFolders"] != nil {
            applyDefault(document.value("railFolders")?.stringValue, key: Self.railFoldersKey)
        }
        // The app's theme state follows the stored value as soon as it changes (`ThemeStand`), without a restart.
        if document.entries["theme"] != nil {
            applyDefault(document.value("theme")?.stringValue, key: Self.themeKey)
        }

        if document.entries.keys.contains(where: { $0.hasPrefix("reaction.") }) {
            var counts: [String: Int] = [:]
            for (emoji, value) in document.entries(in: "reaction") {
                counts[emoji] = Int(value.intValue ?? 0)
            }
            Reaktionshaeufigkeit(defaults: host.defaults).uebernehmen(counts)
        }

        if document.entries.keys.contains(where: { $0.hasPrefix("bookmark.") }) {
            let live = Dictionary(uniqueKeysWithValues: document.entries(in: "bookmark").map { ($0.id, $0.value) })
            let known = Set(host.bookmarks().map(\.id))
            for (eventID, value) in live {
                guard !known.contains(eventID), let map = value.mapValue,
                      let roomID = map["room"]?.stringValue else { continue }
                let at = map["at"]?.intValue.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date()
                host.addBookmark(roomID, eventID, at)
            }
            for entry in document.entries where entry.key.hasPrefix("bookmark.") && entry.value.v == nil {
                let eventID = String(entry.key.dropFirst("bookmark.".count))
                if known.contains(eventID) { host.removeBookmark(eventID) }
            }
        }

        applyMap(document, family: "reading") { live in
            for (roomID, value) in live {
                guard let map = value.mapValue, let kind = map["kind"]?.stringValue,
                      let at = map["at"]?.intValue else { continue }
                host.applyReadMark(roomID, kind, Date(timeIntervalSince1970: Double(at) / 1000))
            }
        }

        // Seen status stories are monotonic: the host unions the other device's ids with its own, so two devices
        // reading different stories of the same feed never lose one another's marks.
        applyMap(document, family: "statusSeen") { live in
            for (roomID, value) in live {
                let ids = Set((value.listValue ?? []).compactMap(\.stringValue))
                if !ids.isEmpty { host.applyStatusSeen(roomID, ids) }
            }
        }

        if document.entries["spiel.bestwert"] != nil,
           let bestwert = Self.bestwertAus(document.value("spiel.bestwert")) {
            host.applySpielBestwert(bestwert)
        }

        if let fremd = Self.spielStandAus(document.value("spiel.stand")) {
            let eigen = host.spielStand()
            if let zusammen = PlingySpielstand.zusammenfuehren(lokal: eigen, fremd: fremd),
               zusammen.stand != eigen || zusammen.anderswoFortgesetzt {
                host.applySpielStand(zusammen.stand)
            }
        }

        if document.entries.keys.contains(where: { $0.hasPrefix("scheduled.") }) {
            let live = Dictionary(uniqueKeysWithValues: document.entries(in: "scheduled").map { ($0.id, $0.value) })
            let known = Set(preferences.scheduled.map(\.id.uuidString))
            for (id, value) in live {
                guard !known.contains(id), let uuid = UUID(uuidString: id), let map = value.mapValue,
                      let roomID = map["room"]?.stringValue, let at = map["at"]?.intValue else { continue }
                let owner = map["owner"]?.stringValue
                guard owner != host.deviceID else { continue } // this device already has its own copy with the text
                preferences.schedule(ScheduledMessage(id: uuid, roomID: roomID, text: "",
                                                      sendAt: Date(timeIntervalSince1970: Double(at) / 1000),
                                                      ownerDeviceID: owner))
            }
            for entry in document.entries where entry.key.hasPrefix("scheduled.") && entry.value.v == nil {
                guard let uuid = UUID(uuidString: String(entry.key.dropFirst("scheduled.".count))) else { continue }
                preferences.cancelScheduled(uuid)
            }
        }
    }

    /// Runs `body` only when the document carries this family at all (live entries or tombstones).
    private func applyMap(_ document: SyncedDocument, family: String, _ body: ([String: SyncValue]) -> Void) {
        guard document.entries.keys.contains(where: { $0.hasPrefix(family + ".") }) else { return }
        body(Dictionary(uniqueKeysWithValues: document.entries(in: family).map { ($0.id, $0.value) }))
    }

    private func applyDefault(_ value: String?, key: String) {
        if let value {
            if host.defaults.string(forKey: key) != value { host.defaults.set(value, forKey: key) }
        } else if host.defaults.string(forKey: key) != nil {
            host.defaults.removeObject(forKey: key)
        }
    }

    /// A scheduled message from before this feature has no owner; this device becomes its owner and says so.
    private func adoptLegacyScheduled() {
        for message in host.preferences.scheduled where message.ownerDeviceID == nil {
            var adopted = message
            adopted.ownerDeviceID = host.deviceID
            host.preferences.replaceScheduled(adopted)
        }
    }

    // MARK: Coding

    nonisolated static func decode(_ text: String) -> SyncedDocument? {
        guard let data = text.data(using: .utf8),
              let document = try? JSONDecoder().decode(SyncedDocument.self, from: data),
              document.v <= Geraetesync.version else { return nil }
        return document
    }

    nonisolated static func millis(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
}
