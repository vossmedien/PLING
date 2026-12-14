import Foundation
import MNCore
@testable import MNMatrix
import MNTestSupport
import Testing

/// Typing activity window and hard ceiling for deferring background room-list refreshes.
@Suite @MainActor struct TippAktivitaetTests {
    @Test func activeOnlyWithinTrailingWindowAndClearedOnEnd() {
        let tippen = TippAktivitaet(fenster: .milliseconds(450), hoechstDauer: .seconds(1))
        let t0 = ContinuousClock.now
        #expect(!tippen.istAktiv(jetzt: t0))

        tippen.notieren(jetzt: t0)
        #expect(tippen.istAktiv(jetzt: t0))
        #expect(tippen.istAktiv(jetzt: t0 + .milliseconds(449)))
        #expect(!tippen.istAktiv(jetzt: t0 + .milliseconds(450)))

        tippen.notieren(jetzt: t0 + .milliseconds(500))
        #expect(tippen.istAktiv(jetzt: t0 + .milliseconds(600)))
        tippen.beenden()
        #expect(!tippen.istAktiv(jetzt: t0 + .milliseconds(600)))
    }

    @Test func continuousTypingNeverFreezesRefreshPastCeiling() {
        let tippen = TippAktivitaet(fenster: .milliseconds(450), hoechstDauer: .seconds(1))
        let seit = ContinuousClock.now
        // User types every 200 ms for 1.2 s: refresh defers up to 1 s, then runs.
        for schritt in 0 ..< 5 {
            let jetzt = seit + .milliseconds(schritt * 200)
            tippen.notieren(jetzt: jetzt)
            #expect(tippen.pausiertRefresh(seit: seit, jetzt: jetzt))
        }
        #expect(tippen.restpause(seit: seit, jetzt: seit + .milliseconds(810)) == .milliseconds(190))
        let nachDeckel = seit + .seconds(1)
        tippen.notieren(jetzt: nachDeckel)
        #expect(tippen.istAktiv(jetzt: nachDeckel))
        #expect(!tippen.pausiertRefresh(seit: seit, jetzt: nachDeckel), "Deckel verhindert eingefrorene Liste")
    }

    @Test func inboxDefersRefreshWhileTypingAndReleasesAfterWindowOrCeiling() {
        let suite = Testsuite.name("tipp-refresh")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(
            store: MemorySessionStore(),
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-tipp-\(UUID().uuidString)"),
            defaults: defaults,
            extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
            signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})
        )
        let tippen = TippAktivitaet()
        inbox.tippAktivitaet = tippen
        let t0 = ContinuousClock.now
        #expect(!inbox.sollRefreshAufschieben(seit: t0, jetzt: t0))

        tippen.notieren(jetzt: t0)
        #expect(inbox.sollRefreshAufschieben(seit: t0, jetzt: t0 + .milliseconds(200)))
        #expect(!inbox.sollRefreshAufschieben(seit: t0, jetzt: t0 + .milliseconds(450)))

        tippen.notieren(jetzt: t0 + .milliseconds(900))
        #expect(!inbox.sollRefreshAufschieben(seit: t0, jetzt: t0 + .seconds(1)))
    }
}

/// Counting and optionally blocking in-memory keychain for testing `ExtensionSpiegelSchreiber`.
private final class ZaehlenderExtensionKeychain: ExtensionKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private(set) var schreibZaehler: [String: Int] = [:]
    private(set) var leseZaehler: [String: Int] = [:]
    private(set) var schreibAufMainThread = false
    var beimNaechstenSchreiben: DispatchSemaphore?
    var sperreBeimSchreiben: DispatchSemaphore?

    func read(account: String) -> Data? {
        lock.withLock {
            leseZaehler[account, default: 0] += 1
            return items[account]
        }
    }

    func write(_ data: Data, account: String) {
        let (signal, sperre) = lock.withLock { () -> (DispatchSemaphore?, DispatchSemaphore?) in
            let s = beimNaechstenSchreiben
            beimNaechstenSchreiben = nil
            let w = sperreBeimSchreiben
            sperreBeimSchreiben = nil
            return (s, w)
        }
        signal?.signal()
        sperre?.wait()
        lock.withLock {
            if Thread.isMainThread { schreibAufMainThread = true }
            schreibZaehler[account, default: 0] += 1
            items[account] = data
        }
    }

    func delete(account: String) {
        lock.withLock { items[account] = nil }
    }

    var istLeer: Bool { lock.withLock { items.isEmpty } }
    var gesamtSchreibvorgaenge: Int { lock.withLock { schreibZaehler.values.reduce(0, +) } }
}

@Suite @MainActor struct ExtensionSpiegelSchreiberTests {
    @Test func deduplicatesUnchangedMirrorsAndWritesOffMainThread() {
        let keychain = ZaehlenderExtensionKeychain()
        let session = SharedExtensionSession(keychain: keychain)
        let schreiber = ExtensionSpiegelSchreiber(session: session, asynchron: true)

        let badge = MitteilungsPush.BadgeState(count: 3, rooms: ["!a"], status: [])
        schreiber.saveBadge(badge)
        schreiber.saveBadge(badge)
        schreiber.saveBadge(badge)

        schreiber.saveReactionState(enabled: true, silentRooms: ["!s"])
        schreiber.saveReactionState(enabled: true, silentRooms: ["!s"])

        let spiegel = SharedExtensionSession.VorschauSpiegel(standard: .text, raeume: ["!a": .nichts], dienste: [:])
        schreiber.saveVorschau(spiegel)
        schreiber.saveVorschau(spiegel)

        schreiber.saveNotification(roomID: "!a", eventID: "$1", title: "Anna", body: "Text")
        schreiber.removeNotifications(roomIDs: ["!a", "!b"])
        schreiber.removeNotifications(roomIDs: ["!a", "!b"])
        schreiber.removeNotifications(roomIDs: ["!b"])

        schreiber.abwarten()

        #expect(!keychain.schreibAufMainThread, "Keychain-Spiegel-Writes müssen abseits des Main Threads laufen")
        #expect(keychain.schreibZaehler[SharedExtensionSession.badgeAccount] == 1)
        #expect(keychain.schreibZaehler[SharedExtensionSession.reactionsAccount] == 1)
        #expect(keychain.schreibZaehler[SharedExtensionSession.previewAccount] == 1)
        // One saveNotification + one removeNotifications (the two repeated removeNotifications skipped completely).
        #expect(keychain.schreibZaehler[SharedExtensionSession.cacheAccount] == 2)
        #expect(session.notification(roomID: "!a", eventID: "$1") == nil)

        // Saving a fresh notification for "!a" makes it removable again.
        schreiber.saveNotification(roomID: "!a", eventID: "$2", title: "Anna", body: "Neu")
        schreiber.removeNotifications(roomIDs: ["!a"])
        schreiber.abwarten()
        #expect(session.notification(roomID: "!a", eventID: "$2") == nil)
        #expect(keychain.schreibZaehler[SharedExtensionSession.cacheAccount] == 4)
    }

    @Test func signOutDiscardsQueuedWritesAndLeavesKeychainEmpty() {
        let keychain = ZaehlenderExtensionKeychain()
        let session = SharedExtensionSession(keychain: keychain)
        let schreiber = ExtensionSpiegelSchreiber(session: session, asynchron: true)

        let imSchreiben = DispatchSemaphore(value: 0)
        let weiter = DispatchSemaphore(value: 0)
        keychain.beimNaechstenSchreiben = imSchreiben
        keychain.sperreBeimSchreiben = weiter

        schreiber.saveBadge(.init(count: 1, rooms: ["!a"], status: []))
        imSchreiben.wait()
        // Queue several writes behind the blocked in-flight write.
        schreiber.saveBadge(.init(count: 2, rooms: ["!a", "!b"], status: []))
        schreiber.saveReactionState(enabled: true, silentRooms: ["!a"])
        schreiber.saveVorschau(.init(standard: .text, raeume: ["!a": .text], dienste: [:]))
        schreiber.saveNotification(roomID: "!a", eventID: "$1", title: "Anna", body: "Geheim")
        schreiber.saveNotificationSources(["!a": "Signal"])

        let abgemeldet = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            schreiber.abmeldenUndLeeren()
            abgemeldet.signal()
        }
        weiter.signal()
        abgemeldet.wait()
        schreiber.abwarten()

        #expect(keychain.istLeer, "nach Sign-out darf kein nachlaufender Spiegel-Write im Keychain bleiben")
        #expect(keychain.gesamtSchreibvorgaenge == 1, "nur der bereits laufende Write vor Sign-out durfte noch enden")

        // After sign-out, dedup state is cleared so a new session can write the same badge again.
        schreiber.saveBadge(.init(count: 1, rooms: ["!a"], status: []))
        schreiber.abwarten()
        #expect(session.badge()?.count == 1)
    }

    @Test func draftStorePersistsOffMainThreadAndSignOutWipesCleanly() {
        let suite = Testsuite.name("entwurf-ablage")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }

        let ablage = EntwurfAblage(defaults: defaults, schluessel: "messingno.drafts.test")
        ablage.speichere(["!a": "Entwurf"])
        ablage.abwarten()
        let daten = defaults.data(forKey: "messingno.drafts.test")
        let gelesen = daten.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        #expect(gelesen == ["!a": "Entwurf"])

        // Immediate empty write after sending clears the saved draft.
        ablage.speichere([:])
        ablage.abwarten()
        let nachSenden = defaults.data(forKey: "messingno.drafts.test")
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        #expect(nachSenden == [:])

        // Sign-out barrier drops queued writes before key removal.
        ablage.speichere(["!a": "Geheim"])
        ablage.zuruecksetzen()
        defaults.removeObject(forKey: "messingno.drafts.test")
        ablage.abwarten()
        #expect(defaults.data(forKey: "messingno.drafts.test") == nil)
    }

    @Test func announceReadTransitionsDoesNotDoubleFireWhenStoreIsWired() {
        final class Speicher: RaumMitteilungen {
            var entfernt: [String] = []
            func entfernen(raum: String) { entfernt.append(raum) }
        }
        let suite = Testsuite.name("doppel-cleanup")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(
            store: MemorySessionStore(),
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-cleanup-\(UUID().uuidString)"),
            defaults: defaults,
            extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
            signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})
        )
        let speicher = Speicher()
        var hookAufrufe: [String] = []
        inbox.raumMitteilungen = speicher
        inbox.onRoomRead = { hookAufrufe.append($0) }

        let vorher = RoomSummary(id: "!r", name: "Test", network: .matrix, preview: "Hi",
                                 timestamp: Date(timeIntervalSince1970: 1_000), unread: 2)
        let nachher = RoomSummary(id: "!r", name: "Test", network: .matrix, preview: "Hi",
                                  timestamp: Date(timeIntervalSince1970: 1_000), unread: 0)
        inbox.announceReadTransitions(previous: ["!r": vorher], next: [nachher])
        #expect(speicher.entfernt == ["!r"])
        #expect(hookAufrufe.isEmpty, "bei gesetztem raumMitteilungen darf onRoomRead nicht doppelt feuern")

        // Without raumMitteilungen (e.g. GeraetesyncLab), onRoomRead still fires once.
        inbox.raumMitteilungen = nil
        inbox.announceReadTransitions(previous: ["!r": vorher], next: [nachher])
        #expect(hookAufrufe == ["!r"])
    }
}
