import Foundation
import MNCockpit
import Testing
import MNTestSupport
@testable import MNMatrix

/// The cockpit's transport room in the inbox (Paket 2b, Schritt 5): it is no chat, so it never shows as one.
@Suite @MainActor struct CockpitRaumTests {
    private let scratch = CockpitRaumScratch()
    private let registration = CockpitRegistration(
        roomID: "!cockpit:labor.invalid", serviceUserID: "@dienst:labor.invalid",
        servicePin: CockpitDevicePin(deviceID: "DIENSTGERAET", curve25519Key: "erfundener-schluessel"))

    private func room(_ id: String) -> RoomSummary {
        RoomSummary(id: id, name: "Raum \(id)", network: .matrix, preview: "", timestamp: Date(timeIntervalSince1970: 1_000))
    }

    private func facts(for registration: CockpitRegistration, members: Int = 2, creatorIsService: Bool = true,
                       encrypted: Bool = true) -> CockpitRoomFacts {
        CockpitRoomFacts(roomID: registration.roomID, registered: true, encrypted: encrypted,
                         creatorIsService: creatorIsService, joinedMembers: members, hadFormerMembers: false,
                         tombstoned: false, userID: "@ich:hs.invalid", serviceUserID: registration.serviceUserID,
                         foreignMembers: members > 2)
    }

    /// An inbox whose check sees the given room facts and service verification.
    private func checkedInbox(room: CockpitRoomFacts?, serviceVerified: Bool = true) -> InboxModel {
        let inbox = scratch.inbox()
        inbox.cockpitTransportFacts = { _ in (room, serviceVerified) }
        return inbox
    }

    @Test("Der geprüfte Cockpit-Raum erscheint nicht in der Inbox, andere Räume schon")
    func registeredRoomIsHidden() async {
        let inbox = checkedInbox(room: facts(for: registration))
        inbox.show([room("!cockpit:labor.invalid"), room("!freund:labor.invalid")])
        #expect(inbox.rooms.map(\.id).contains("!cockpit:labor.invalid"))
        inbox.cockpitRegistration = registration
        #expect(await inbox.checkCockpitTransport() == registration)
        inbox.show([room("!cockpit:labor.invalid"), room("!freund:labor.invalid")])
        #expect(inbox.rooms.map(\.id) == ["!freund:labor.invalid"])
        #expect(inbox.registeredCockpitRoomID == "!cockpit:labor.invalid")
    }

    @Test("Nur eine geprüfte Registrierung meldet sich bei der App, ihr Ende ebenso")
    func registrationIsReported() async {
        let inbox = checkedInbox(room: facts(for: registration))
        var seen: [CockpitRegistration?] = []
        inbox.onCockpitRegistration = { seen.append($0) }
        inbox.cockpitRegistration = registration
        await inbox.checkCockpitTransport()
        await inbox.checkCockpitTransport()
        inbox.cockpitRegistration = nil
        await inbox.checkCockpitTransport()
        #expect(seen == [registration, nil])
    }

    @Test("B1: Registrierung auf einen Raum mit fremdem Creator, drei Mitgliedern oder ohne Verschlüsselung: nichts gesendet")
    func untrustedRoomCarriesNothing() async {
        for room in [facts(for: registration, creatorIsService: false), facts(for: registration, members: 3),
                     facts(for: registration, encrypted: false)] {
            let inbox = checkedInbox(room: room)
            var seen: [CockpitRegistration?] = []
            inbox.onCockpitRegistration = { seen.append($0) }
            inbox.cockpitRegistration = registration
            #expect(await inbox.checkCockpitTransport() == nil)
            #expect(inbox.trustedCockpitRegistration == nil)
            #expect(inbox.cockpitProblem == CockpitTransportCheck.roomRefused)
            #expect(seen.allSatisfy { $0 == nil })
            await #expect(throws: InboxModel.CockpitSendError.self) {
                try await inbox.sendCockpitEvent(type: CockpitEventType.order, body: "{}", relatesTo: nil)
            }
            // The chat stays in the inbox: a refused registration hides nothing.
            inbox.show([self.room("!cockpit:labor.invalid")])
            #expect(inbox.rooms.map(\.id) == ["!cockpit:labor.invalid"])
        }
    }

    @Test("B1: ein nicht verifizierter Dienst trägt keine Aufträge")
    func unverifiedServiceCarriesNothing() async {
        let inbox = checkedInbox(room: facts(for: registration), serviceVerified: false)
        inbox.cockpitRegistration = registration
        #expect(await inbox.checkCockpitTransport() == nil)
        #expect(inbox.cockpitProblem == CockpitTransportCheck.serviceUnverified)
    }

    @Test("B1: eine geänderte Registrierung wird nicht still übernommen, erst nach Bestätigung")
    func changedRegistrationIsNotAdopted() async {
        let other = CockpitRegistration(roomID: "!anderer:labor.invalid", serviceUserID: "@dienst:labor.invalid",
                                        servicePin: registration.servicePin)
        let inbox = scratch.inbox()
        inbox.cockpitTransportFacts = { candidate in (self.facts(for: candidate), true) }
        inbox.cockpitRegistration = registration
        #expect(await inbox.checkCockpitTransport() == registration)
        inbox.cockpitRegistration = other
        #expect(await inbox.checkCockpitTransport() == nil)
        #expect(inbox.trustedCockpitRegistration == nil)
        #expect(inbox.cockpitProblem == CockpitTransportCheck.changed)
        // The room taken over before stays hidden; the new one is not hidden.
        #expect(inbox.registeredCockpitRoomID == registration.roomID)
        #expect(registration.comparisonCode != other.comparisonCode)
        #expect(await !inbox.confirmCockpitChange(registration))
        inbox.cockpitTransportFacts = { candidate in (self.facts(for: candidate), false) }
        #expect(await !inbox.confirmCockpitChange(other))
        #expect(inbox.registeredCockpitRoomID == registration.roomID)
        inbox.cockpitTransportFacts = { candidate in (self.facts(for: candidate), true) }
        #expect(await inbox.confirmCockpitChange(other))
        #expect(inbox.trustedCockpitRegistration == other)
        #expect(inbox.cockpitProblem == nil)
    }
}

private final class CockpitRaumScratch {
    let speicher = FluechtigeTestsuite("cockpitraum")
    var defaults: UserDefaults { speicher.defaults }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-cockpit-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
