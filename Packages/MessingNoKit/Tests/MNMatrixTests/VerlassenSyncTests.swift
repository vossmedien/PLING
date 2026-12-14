import Foundation
import Testing
import MNAccess
import MNTestSupport
@testable import MNMatrix

/// One publication represents one received membership update; no timer or second refresh may be needed.
@Suite @MainActor struct VerlassenSyncTests {
    private let own = "@ich:lab.invalid"

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PLING_VERLASSEN_ISOLATION"] == "1"))
    func foundationCacheBleibtImWegwerfVerzeichnis() throws {
        let home = try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
        let root = URL(fileURLWithPath: home)
        #expect(root.deletingLastPathComponent().lastPathComponent.hasPrefix("pling-verlassen-bau."))
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        #expect(caches.resolvingSymlinksInPath().path
            == root.appendingPathComponent("Library/Caches").resolvingSymlinksInPath().path)
    }

    @Test(arguments: [Network.whatsapp, .matrix])
    func eigenesVerlassenSchlaegtGefolgtUndTombstone(_ network: Network) throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var beendet = raum("!weg:lab.invalid")
        beendet.network = network
        beendet.membership = .left
        beendet.memberEventSender = own
        beendet.isFollowedByDetection = true
        beendet.hasTombstone = true
        beendet.removalNotice = ChatRemovalRule.replacedNotice
        lab.inbox.preferences.setFollowChoice(beendet.id, true)
        lab.inbox.show([beendet, raum("!bleibt:lab.invalid")])
        #expect(lab.inbox.rooms.map(\.id) == ["!bleibt:lab.invalid"])
        #expect(lab.inbox.visibleRooms.map(\.id) == ["!bleibt:lab.invalid"])
        #expect(ChatRemovalRule.hidesFromRoomList(membership: .left, memberEventSender: own, ownUserID: own))
    }

    /// Review #52 F1: after a restart the sender read can fail; the restored own-leave notice still hides the row,
    /// while a kick notice with the same unknown sender stays.
    @Test func wiederhergestellterEigenerAustrittBleibtOhneAbsenderVerborgen() throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var eigen = raum("!eigen:lab.invalid")
        eigen.membership = .left
        eigen.memberEventSender = nil
        eigen.removalNotice = ChatRemovalRule.ownLeaveNotice
        var gekickt = raum("!kick:lab.invalid")
        gekickt.membership = .left
        gekickt.memberEventSender = nil
        gekickt.removalNotice = ChatRemovalRule.removedNotice
        lab.inbox.show([eigen, gekickt])
        #expect(lab.inbox.rooms.map(\.id) == [gekickt.id])
    }

    /// Review #52 F2: a diff that changes no listed fact does not publish the list again.
    @Test func unveraenderteMitgliedschaftVeroeffentlichtNichtNeu() throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        lab.inbox.show([raum("!a:lab.invalid"), raum("!b:lab.invalid")])
        lab.inbox.raumMitgliedschaftAntwort = { _ in .joined }
        let vorher = lab.inbox.roomsVersion
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(lab.inbox.roomsVersion == vorher)
        lab.inbox.raumMitgliedschaftAntwort = { $0 == "!a:lab.invalid" ? .banned : .joined }
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(lab.inbox.roomsVersion != vorher, "eine geänderte Mitgliedschaft veröffentlicht")
        #expect(lab.inbox.rooms.map(\.id) == ["!a:lab.invalid", "!b:lab.invalid"], "ein Bann blendet nicht aus")
    }

    /// Issue #87: a diff reads the rooms it names and the rows not read yet, never every row again.
    @Test func diffLiestNurGenannteUndUngeleseneZeilen() throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        lab.inbox.show([raum("!a:lab.invalid"), raum("!b:lab.invalid")])
        var reads: [String] = []
        lab.inbox.raumMitgliedschaftAntwort = { id in
            reads.append(id)
            return id == "!b:lab.invalid" ? .banned : .joined
        }
        lab.inbox.aktualisiereListenmitgliedschaften(nur: ["!a:lab.invalid"])
        #expect(Set(reads) == ["!a:lab.invalid", "!b:lab.invalid"], "beim ersten Mal wird jede Zeile gelesen")
        #expect(lab.inbox.rooms.first { $0.id == "!b:lab.invalid" }?.membership == .banned)
        reads = []
        lab.inbox.show(lab.inbox.rooms + [raum("!c:lab.invalid")])
        lab.inbox.aktualisiereListenmitgliedschaften(nur: ["!b:lab.invalid"])
        #expect(Set(reads) == ["!b:lab.invalid", "!c:lab.invalid"], "genannt oder neu gelistet")
        reads = []
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(Set(reads) == ["!a:lab.invalid", "!b:lab.invalid", "!c:lab.invalid"], "ohne Nennung jede Zeile")
    }

    @Test func aktuelleMitgliedschaftSchlaegtGecachtenJoin() async throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var cached = raum("!cache:lab.invalid")
        cached.memberEventSender = own
        lab.inbox.show([cached])
        #expect(lab.inbox.visibleRooms.count == 1)
        var reads: [String] = []
        lab.inbox.raumMitgliedschaftAntwort = { id in reads.append(id); return .left }
        lab.inbox.raumAbsenderAntwort = { _ in own }
        lab.inbox.aktualisiereListenmitgliedschaften()
        let removed = await Warten.bis { lab.inbox.rooms.isEmpty }
        try #require(removed)
        #expect(reads == [cached.id])
        #expect(lab.inbox.rooms.isEmpty)
        #expect(lab.inbox.visibleRooms.isEmpty)
    }

    @Test func spaeteSprachvorschauBringtVerlasseneZeileNichtZurueck() async throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var cached = raum("!sprache:lab.invalid")
        cached.memberEventSender = own
        cached.lastEventID = "$sprache"
        let control = raum("!bleibt:lab.invalid")
        lab.inbox.show([cached, control])
        try #require(lab.inbox.rooms.count == 2)
        try #require(lab.inbox.visibleRooms.first?.sprachvorschau == nil)
        var preview = cached
        preview.sprachvorschau = "Erfundene Kurzfassung"
        preview.sprachvorschauEventID = cached.lastEventID
        lab.inbox.applySprachvorschau([preview, control])
        #expect(lab.inbox.rooms.first?.sprachvorschau == preview.sprachvorschau)
        #expect(lab.inbox.visibleRooms.first?.sprachvorschau == preview.sprachvorschau)
        var cleared = preview
        cleared.sprachvorschau = nil
        cleared.sprachvorschauEventID = nil
        lab.inbox.applySprachvorschau([cleared, control])
        #expect(lab.inbox.visibleRooms.first?.sprachvorschau == nil)
        lab.inbox.applySprachvorschau([preview, control])
        #expect(lab.inbox.visibleRooms.first?.sprachvorschau == preview.sprachvorschau)
        lab.inbox.raumMitgliedschaftAntwort = { $0 == cached.id ? .left : .joined }
        lab.inbox.raumAbsenderAntwort = { _ in own }
        lab.inbox.aktualisiereListenmitgliedschaften()
        let removed = await Warten.bis { lab.inbox.rooms.map(\.id) == [control.id] }
        try #require(removed)
        // A surviving control keeps the inbox nonempty. Replacing it with the old snapshot resurrects the leave.
        lab.inbox.applySprachvorschau([preview, control])
        #expect(lab.inbox.rooms.map(\.id) == [control.id])
        #expect(lab.inbox.visibleRooms.map(\.id) == [control.id])
        lab.inbox.applySprachvorschau([preview, control])
        #expect(lab.inbox.rooms.map(\.id) == [control.id])
    }

    @Test func einladungUndErneuterBeitrittUeberschreibenAltesLeave() throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var old = raum("!einladung:lab.invalid")
        old.membership = .left
        old.memberEventSender = own
        lab.inbox.show([old])
        try #require(lab.inbox.rooms.isEmpty)
        // The list supplies a cached joined row, while the fresh client already knows the new invite.
        old.membership = .joined
        lab.inbox.show([old])
        lab.inbox.raumMitgliedschaftAntwort = { _ in .invited }
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(lab.inbox.rooms.map(\.id) == [old.id])
        #expect(lab.inbox.rooms.first?.membership == .invited)
        #expect(lab.inbox.rooms.first?.isInvite == true)
        lab.inbox.raumMitgliedschaftAntwort = { _ in .joined }
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(lab.inbox.rooms.first?.membership == .joined)
        #expect(lab.inbox.rooms.first?.isInvite == false)
    }

    @Test(arguments: [RoomMembership.left, .banned])
    func fremderKickOderBannUndFehlerBleiben(_ membership: RoomMembership) throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        defer { lab.entferneDateien() }
        var kicked = raum("!kick:lab.invalid")
        kicked.membership = membership
        kicked.memberEventSender = "@admin:lab.invalid"
        kicked.removalNotice = ChatRemovalRule.removedNotice
        var resync = raum("!resync:lab.invalid")
        resync.membership = membership
        resync.memberEventSender = kicked.memberEventSender
        resync.removalNotice = ChatRemovalRule.notInRemoteNotice
        var failed = raum("!fehler:lab.invalid")
        failed.membership = .left
        failed.memberEventSender = own
        failed.removalNotice = "Chat konnte nicht entfernt werden."
        lab.inbox.show([kicked, resync, failed])
        #expect(lab.inbox.rooms.map(\.rowLine) == [ChatRemovalRule.removedNotice,
            ChatRemovalRule.notInRemoteNotice, "Chat konnte nicht entfernt werden."])
        // An obsolete voice snapshot must not change a kick into an own leave.
        var stale = kicked
        stale.memberEventSender = own
        lab.inbox.applySprachvorschau([stale])
        #expect(lab.inbox.rooms.count == 3)
        #expect(lab.inbox.rooms.first?.memberEventSender == kicked.memberEventSender)
    }

    @Test func unbekannterAbsenderUndSelbstBannSindKeinEigenesLeave() {
        #expect(!ChatRemovalRule.hidesFromRoomList(membership: .left, memberEventSender: nil, ownUserID: own))
        #expect(!ChatRemovalRule.hidesFromRoomList(membership: .banned, memberEventSender: own, ownUserID: own))
        #expect(!ChatRemovalRule.hidesFromRoomList(membership: .left, memberEventSender: own, ownUserID: nil))
    }

    @Test func langsamerFremderAbsenderBlockiertEigenesVerlassenNicht() async throws {
        let lab = try VerlassenUmgebung(ownUserID: own)
        let tor = VerlassenTor()
        defer { tor.oeffnen(); lab.entferneDateien() }
        let slow = raum("!langsam:lab.invalid")
        let leaving = raum("!eigen:lab.invalid")
        var knownKick = raum("!bekannter-kick:lab.invalid")
        knownKick.membership = .left
        knownKick.memberEventSender = "@admin:lab.invalid"
        knownKick.removalNotice = ChatRemovalRule.removedNotice
        lab.inbox.show([slow, leaving, knownKick])
        var memberships: [String: RoomMembership] = [slow.id: .left, leaving.id: .left, knownKick.id: .left]
        var reads: [String] = []
        var senders: [String] = []
        lab.inbox.raumMitgliedschaftAntwort = { id in reads.append(id); return memberships[id] }
        lab.inbox.raumAbsenderAntwort = { id in
            senders.append(id)
            if id == slow.id { await tor.warten(); return "@admin:lab.invalid" }
            return own
        }
        lab.inbox.aktualisiereListenmitgliedschaften()
        let independentlyRemoved = await Warten.bis {
            tor.wartet && !lab.inbox.rooms.contains { $0.id == leaving.id }
        }
        try #require(independentlyRemoved)
        #expect(lab.inbox.rooms.map(\.id) == [slow.id, knownKick.id])
        #expect(senders.sorted() == [leaving.id, slow.id].sorted())
        // Another unrelated diff does not restart the blocked read or reread a known kick's sender.
        reads = []
        lab.inbox.aktualisiereListenmitgliedschaften()
        #expect(reads == [slow.id, knownKick.id])
        #expect(senders.count == 2)
        // An invite supersedes the pending leave; its late result must not overwrite the new membership.
        let slowRead = try #require(lab.inbox.listenMitgliedschaftTasks[slow.id]?.1)
        memberships[slow.id] = .invited
        lab.inbox.aktualisiereListenmitgliedschaften()
        tor.oeffnen()
        await slowRead.value
        #expect(lab.inbox.rooms.first?.membership == .invited)
        #expect(lab.inbox.rooms.first?.isInvite == true)
    }

    @Test func auswegBrauchtBestaetigung() throws {
        let lab = try VerlassenUmgebung()
        defer { lab.entferneDateien() }
        let room = raum("!kanal:lab.invalid")
        lab.inbox.show([room])
        lab.inbox.requestChatAction(.removeChat, on: room.id)
        #expect(lab.inbox.pendingChatAction?.action == .removeChat)
        #expect(lab.inbox.rooms.count == 1)
        let facts = try #require(lab.inbox.chatActionFacts(room.id))
        let prompt = ChatActionPrompt.message(.removeChat, roomName: room.name, network: room.network, facts: facts)
        // A WhatsApp group: the dialog names the leave at the service and the local forgetting.
        #expect(prompt.contains("Du verlässt die Gruppe auch in WhatsApp"))
        #expect(prompt.contains("in Pling vergessen"))
        lab.inbox.cancelPendingChatAction()
        #expect(lab.inbox.pendingChatAction == nil)
        #expect(lab.inbox.rooms.count == 1)
    }

    private func raum(_ id: String) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Erfundener Laborraum", network: .whatsapp, preview: "")
        room.isGroup = true
        return room
    }
}

/// Every store, defaults suite and cleanup callback belongs to this invented device.
@MainActor final class VerlassenUmgebung {
    let directory: URL
    let inbox: InboxModel

    init(ownUserID: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pling-verlassen-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = ownUserID.map { StoredSession(homeserverURL: "https://lab.invalid", userID: $0,
            deviceID: "ERFUNDEN", accessToken: "erfunden", refreshToken: nil) }
        inbox = InboxModel(store: MemorySessionStore(session), dataDirectory: directory,
                           defaults: Testsuite.defaults("verlassen-sync"),
                           extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                           signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                          removeTemporaryMedia: {}),
                           repairTokens: MemoryRepairTokenStore())
        inbox.medienCache = .init(ordner: directory.appendingPathComponent("medien-cache"))
        inbox.abschriftAblage = AbschriftAblage(directory: directory.appendingPathComponent("abschrift"),
                                              secrets: MemorySecretStorage())
    }

    func entferneDateien() { try? FileManager.default.removeItem(at: directory) }
}

/// A deterministic suspended sender/summary read, using invented values only and no fixed delay.
@MainActor final class VerlassenTor {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var wartet = false
    private var offen = false

    func warten() async {
        wartet = true
        if !offen { await withCheckedContinuation { continuation = $0 } }
    }

    func oeffnen() {
        offen = true
        continuation?.resume()
        continuation = nil
    }
}
