import Foundation
import MNCore

/// Serializes and deduplicates `SharedExtensionSession` mirror writes off `@MainActor` so room-list refreshes and
/// incoming messages never block the UI thread on keychain I/O.
///
/// Sign-out safety: `abmeldenUndLeeren()` bumps the generation under lock, resets all dedup state, discards queued
/// pre-sign-out writes, drains any currently running write on the serial queue, and then clears the shared extension
/// keychain synchronously. Nothing queued before sign-out can ever land in the keychain afterwards.
final class ExtensionSpiegelSchreiber: @unchecked Sendable {
    private struct ReaktionsZustand: Equatable, Sendable {
        let enabled: Bool
        let silentRooms: Set<String>
    }

    private let session: SharedExtensionSession
    private let asynchron: Bool
    private let queue = DispatchQueue(label: "org.example.pling.source.extensionspiegel", qos: .utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var letzterBadge: MitteilungsPush.BadgeState?
    private var letzterReaktionsZustand: ReaktionsZustand?
    private var letzterVorschauSpiegel: SharedExtensionSession.VorschauSpiegel?
    private var entfernteMitteilungsRaeume: Set<String> = []

    init(session: SharedExtensionSession, asynchron: Bool? = nil) {
        self.session = session
        self.asynchron = asynchron ?? session.istSystemSchluesselbund
    }

    /// Last badge count written during this run, if any.
    var letzterBadgeWert: Int? { lock.withLock { letzterBadge?.count } }

    func saveBadge(_ state: MitteilungsPush.BadgeState) {
        let ziel: UInt64? = lock.withLock {
            guard state != letzterBadge else { return nil }
            letzterBadge = state
            return generation
        }
        guard let ziel else { return }
        ausfuehren(generation: ziel) { session in
            session.saveBadge(state)
        }
    }

    /// Drops one room's lowered-count entry from the stored badge state on the same serial queue as `saveBadge`.
    func entferneBadgeSenkung(raum: String) {
        let ziel = lock.withLock { generation }
        ausfuehren(generation: ziel) { [self] session in
            guard var aktuell = session.badge(), aktuell.gesenkt[raum] != nil else { return }
            aktuell.gesenkt[raum] = nil
            let schreiben = lock.withLock { () -> Bool in
                guard self.generation == ziel else { return false }
                self.letzterBadge = aktuell
                return true
            }
            guard schreiben else { return }
            session.saveBadge(aktuell)
        }
    }

    func saveReactionState(enabled: Bool, silentRooms: Set<String>) {
        let neu = ReaktionsZustand(enabled: enabled, silentRooms: silentRooms)
        let ziel: UInt64? = lock.withLock {
            guard neu != letzterReaktionsZustand else { return nil }
            letzterReaktionsZustand = neu
            return generation
        }
        guard let ziel else { return }
        ausfuehren(generation: ziel) { session in
            session.saveReactionState(enabled: enabled, silentRooms: silentRooms)
        }
    }

    func saveVorschau(_ spiegel: SharedExtensionSession.VorschauSpiegel) {
        let ziel: UInt64? = lock.withLock {
            guard spiegel != letzterVorschauSpiegel else { return nil }
            letzterVorschauSpiegel = spiegel
            return generation
        }
        guard let ziel else { return }
        ausfuehren(generation: ziel) { session in
            session.saveVorschau(spiegel)
        }
    }

    func saveNotification(roomID: String, eventID: String, title: String, body: String) {
        let ziel = lock.withLock { () -> UInt64 in
            entfernteMitteilungsRaeume.remove(roomID)
            return generation
        }
        ausfuehren(generation: ziel) { session in
            session.saveNotification(roomID: roomID, eventID: eventID, title: title, body: body)
        }
    }

    func removeNotification(roomID: String) {
        let ziel: UInt64? = lock.withLock {
            guard entfernteMitteilungsRaeume.insert(roomID).inserted else { return nil }
            return generation
        }
        guard let ziel else { return }
        ausfuehren(generation: ziel) { session in
            session.removeNotification(roomID: roomID)
        }
    }

    func removeNotifications(roomIDs: Set<String>) {
        guard !roomIDs.isEmpty else { return }
        let auftrag: (raeume: Set<String>, generation: UInt64)? = lock.withLock {
            let neu = roomIDs.subtracting(entfernteMitteilungsRaeume)
            guard !neu.isEmpty else { return nil }
            entfernteMitteilungsRaeume.formUnion(neu)
            return (neu, generation)
        }
        guard let auftrag else { return }
        ausfuehren(generation: auftrag.generation) { session in
            session.removeNotifications(roomIDs: auftrag.raeume)
        }
    }

    func saveNotificationSources(_ sources: [String: String]) {
        let ziel = lock.withLock { generation }
        ausfuehren(generation: ziel) { session in
            session.saveNotificationSources(sources)
        }
    }

    func savePause(until: Date?) {
        let ziel = lock.withLock { generation }
        ausfuehren(generation: ziel) { session in
            session.savePause(until: until)
        }
    }

    /// Sign-out barrier: discards queued writes, drains any running write and clears the extension keychain.
    func abmeldenUndLeeren() {
        lock.withLock {
            generation &+= 1
            letzterBadge = nil
            letzterReaktionsZustand = nil
            letzterVorschauSpiegel = nil
            entfernteMitteilungsRaeume = []
        }
        queue.sync {
            session.clear()
        }
    }

    /// Waits until all queued writes have finished (for tests and graceful shutdown).
    func abwarten() {
        queue.sync {}
    }

    private func ausfuehren(generation ziel: UInt64, _ aktion: @escaping @Sendable (SharedExtensionSession) -> Void) {
        if !asynchron {
            guard lock.withLock({ self.generation == ziel }) else { return }
            aktion(session)
            return
        }
        let session = self.session
        queue.async { [self] in
            guard lock.withLock({ self.generation == ziel }) else { return }
            aktion(session)
        }
    }
}

/// Bridges `SharedExtensionSession` with a process-local `MitteilungsMerkerSpeicher`, keeping `MitteilungsMerker`
/// checks in memory and offloading real keychain writes from `@MainActor`.
struct GecachteMerkerAblage: MitteilungsMerkerAblage, Sendable {
    let session: SharedExtensionSession
    let speicher: MitteilungsMerkerSpeicher

    func merkerDaten() -> Data? { session.merkerDaten() }
    func sichereMerkerDaten(_ daten: Data) { session.sichereMerkerDaten(daten) }
    var merkerSpeicher: MitteilungsMerkerSpeicher? { speicher }
}

/// Encodes and persists composer drafts on one serial utility queue off `@MainActor`.
/// Sign-out calls `zuruecksetzen()` before removing `UserDefaults` keys so no queued draft write can bring wiped
/// drafts back.
final class EntwurfAblage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.example.pling.source.entwuerfe", qos: .utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private let defaults: UserDefaults
    private let schluessel: String

    init(defaults: UserDefaults, schluessel: String) {
        self.defaults = defaults
        self.schluessel = schluessel
    }

    func speichere(_ entwuerfe: [String: String]) {
        let ziel = lock.withLock { generation }
        let defaults = self.defaults, schluessel = self.schluessel
        queue.async { [self] in
            guard lock.withLock({ self.generation == ziel }) else { return }
            guard let data = try? JSONEncoder().encode(entwuerfe) else { return }
            guard lock.withLock({ self.generation == ziel }) else { return }
            defaults.set(data, forKey: schluessel)
        }
    }

    /// Discards queued writes and waits for any in-flight write before returning.
    func zuruecksetzen() {
        lock.withLock { generation &+= 1 }
        queue.sync {}
    }

    /// Waits for all queued draft writes to land (for tests and graceful shutdown).
    func abwarten() {
        queue.sync {}
    }
}
