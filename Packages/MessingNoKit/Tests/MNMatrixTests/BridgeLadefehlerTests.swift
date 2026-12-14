import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

/// `whoami` may answer 200 without a login that still exists: `bridgev2` skips a login its connector cannot load.
/// Chats are hidden only on positive proof of a logout (`BridgeCleanupRule.abmeldungBelegt`); otherwise they stay and
/// the service is marked "Verbindung gestört – neu verbinden". Invented ids only.
@MainActor @Suite struct BridgeLadefehlerTests {
    private let suite = Testsuite.name("ladefehler")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-ladefehler-\(UUID().uuidString)")

    private struct EmptyStore: SessionStore {
        func load() -> StoredSession? {
            StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                          accessToken: "erfunden", refreshToken: nil)
        }
        func save(_ session: StoredSession) throws {}
        func clear() {}
    }

    private let login = BridgeLogin(network: .whatsapp, loginID: "login-a", spaceRoomID: "!raumA")
    private let slack = BridgeLogin(network: .slack, loginID: "T1-U1")

    private func inbox(_ defaults: UserDefaults, raum: RoomMembership?, antwort: [BridgeLogin]) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let inbox = InboxModel(store: EmptyStore(), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {})).mitEigenenCaches()
        let netze = Set(antwort.map(\.network)).union([.whatsapp, .slack])
        inbox.bridgeLoginAnswer = { bridge in netze.contains(bridge.network) ? .success(antwort.filter { $0.network == bridge.network }) : nil }
        inbox.bridgeLogoutAnswer = { _, _ in }
        inbox.raumMitgliedschaftAntwort = { $0 == "!raumA" ? raum : nil }
        return inbox
    }

    private func zeige(_ inbox: InboxModel) {
        let space = BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp", loginID: login.loginID,
                                   children: ["!wa"])
        inbox.labSeed(rooms: [RoomSummary(id: "!wa", name: "Raum wa", network: .whatsapp, preview: "Hallo"),
                              RoomSummary(id: "!slack", name: "Raum slack", network: .slack, preview: "Hallo")],
                      bridge: ["!raumA": space,
                               "!slack": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "T1", channelID: "C1"))])
    }

    @Test func dieRegelVerlangtEinenBeleg() {
        #expect(BridgeCleanupRule.abmeldungBelegt(selbstBeendet: true, raumMitgliedschaften: [.joined]))
        #expect(BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: [.left]))
        #expect(BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: [.left, .banned]))
        #expect(!BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: [.joined]))
        #expect(!BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: [.left, nil]))
        #expect(!BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: [.left, .joined]))
        // No space known (Slack): no signal at all.
        #expect(!BridgeCleanupRule.abmeldungBelegt(selbstBeendet: false, raumMitgliedschaften: []))
        let a = "slack/T1-U1", b = "slack/T2-U2"
        let nurA: (String) -> Bool = { $0 == a }
        #expect(BridgeCleanupRule.waiseBelegt(login: a, fremd: false, dienstBeendet: false, bekannteLogins: [a, b], belegt: nurA))
        #expect(!BridgeCleanupRule.waiseBelegt(login: b, fremd: false, dienstBeendet: false, bekannteLogins: [a, b], belegt: nurA))
        #expect(!BridgeCleanupRule.waiseBelegt(login: nil, fremd: true, dienstBeendet: false, bekannteLogins: [a], belegt: nurA))
        #expect(!BridgeCleanupRule.waiseBelegt(login: nil, fremd: false, dienstBeendet: false, bekannteLogins: [a, b], belegt: nurA))
        #expect(BridgeCleanupRule.waiseBelegt(login: nil, fremd: false, dienstBeendet: false, bekannteLogins: [a], belegt: nurA))
        #expect(!BridgeCleanupRule.waiseBelegt(login: nil, fremd: false, dienstBeendet: false, bekannteLogins: [], belegt: nurA))
        #expect(BridgeCleanupRule.waiseBelegt(login: b, fremd: true, dienstBeendet: true, bekannteLogins: [], belegt: nurA))
    }

    /// Case 1: the login is missing, its space is still joined. The chats stay across a restart, the service is
    /// marked, and the same login answering again lifts the mark.
    @Test func ladefehlerMitRaumBehaeltDieChats() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let erste = try inbox(defaults, raum: .joined, antwort: [])
        zeige(erste)
        erste.takeBridgeLogins(["whatsapp": [login]])

        await erste.refreshBridgeAvailability()

        #expect(erste.rooms.contains { $0.id == "!wa" })
        #expect(!erste.hiddenRooms.hides("!wa"))
        #expect(erste.logins(for: .whatsapp).map(\.loginID) == ["login-a"])
        #expect(erste.verbindungGestoert(.whatsapp))
        #expect(erste.connectedServices.contains(.whatsapp))
        #expect(!erste.disconnectedNetworks.contains(.whatsapp))

        let zweite = try inbox(defaults, raum: .joined, antwort: [])
        #expect(zweite.verbindungGestoert(.whatsapp))
        #expect(zweite.logins(for: .whatsapp).map(\.loginID) == ["login-a"])
        zeige(zweite)
        await zweite.refreshBridgeAvailability()
        #expect(zweite.rooms.contains { $0.id == "!wa" })
        #expect(zweite.verbindungGestoert(.whatsapp))

        zweite.bridgeLoginAnswer = { [login] bridge in bridge.network == .whatsapp ? .success([login]) : nil }
        await zweite.refreshBridgeAvailability()
        #expect(!zweite.verbindungGestoert(.whatsapp))
        #expect(zweite.rooms.contains { $0.id == "!wa" })
    }

    /// Case 2: the login is missing and its space is gone, as every real logout deletes it. The chats leave the
    /// inbox as before, and a later answer does not bring them back.
    @Test func abmeldungOhneRaumBlendetAus() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: .left, antwort: [])
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login]])

        await inbox.refreshBridgeAvailability()

        #expect(!inbox.rooms.contains { $0.id == "!wa" })
        #expect(inbox.hiddenRooms.hides("!wa", by: "whatsapp/login-a"))
        #expect(inbox.logins(for: .whatsapp).isEmpty)
        #expect(!inbox.verbindungGestoert(.whatsapp))
        #expect(inbox.disconnectedNetworks.contains(.whatsapp))
        await inbox.refreshBridgeAvailability()
        #expect(inbox.hiddenRooms.hides("!wa"))
    }

    /// The app's own complete bridge fetch is the proof in the app: the SDK's room list does not follow a space's
    /// leave. A fetch past the room limit proves nothing.
    @Test(arguments: [false, true])
    func einVollstaendigerAbrufOhneDenRaumBelegtDieAbmeldung(abgeschnitten: Bool) async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: nil, antwort: [])
        inbox.raumMitgliedschaftAntwort = nil
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login]])
        await inbox.refreshBridgeAvailability()
        #expect(inbox.verbindungGestoert(.whatsapp))

        let anzahl = abgeschnitten ? BridgeRoomFetch.roomLimit + 1 : 2
        let antwort = Data(#"{"pos":"1","rooms":{"!wa":{"required_state":[]},"!slack":{"required_state":[]}},"lists":{"bridge":{"count":\#(anzahl)}}}"#.utf8)
        inbox.bridgeFetchTransport = { request in
            (antwort, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await inbox.labFetchBridgeRooms()
        await inbox.refreshBridgeAvailability()

        #expect(inbox.labRaumMitgliedschaft("!raumA") == (abgeschnitten ? nil : .left))
        #expect(inbox.rooms.contains { $0.id == "!wa" } == abgeschnitten)
        #expect(inbox.verbindungGestoert(.whatsapp) == abgeschnitten)
    }

    /// Case 3: a service without login spaces (Slack) has no positive logout signal. Its chats stay, marked.
    @Test func unklarOhneSignalBleibtSichtbar() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let erste = try inbox(defaults, raum: nil, antwort: [])
        zeige(erste)
        erste.takeBridgeLogins(["slack": [slack]])

        await erste.refreshBridgeAvailability()

        #expect(erste.rooms.contains { $0.id == "!slack" })
        #expect(!erste.hiddenRooms.hides("!slack"))
        #expect(erste.logins(for: .slack).map(\.loginID) == ["T1-U1"])
        #expect(erste.verbindungGestoert(.slack))
        // A restart keeps the login although no space names it.
        let zweite = try inbox(defaults, raum: nil, antwort: [])
        #expect(zweite.logins(for: .slack).map(\.loginID) == ["T1-U1"])
        zeige(zweite)
        await zweite.refreshBridgeAvailability()
        #expect(zweite.rooms.contains { $0.id == "!slack" })
        #expect(zweite.verbindungGestoert(.slack))
    }

    /// A logout this app made is proof by itself: the chats stay hidden, also when the space is still joined and a
    /// fresh index names the login again.
    @Test func eigeneAbmeldungBleibtAusgeblendet() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: .joined, antwort: [])
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login], "slack": [slack]])

        await inbox.logout(login)
        await inbox.logout(slack)
        zeige(inbox)
        await inbox.refreshBridgeAvailability()

        #expect(!inbox.rooms.contains { $0.id == "!wa" || $0.id == "!slack" })
        #expect(inbox.logins(for: .whatsapp).isEmpty)
        #expect(!inbox.verbindungGestoert(.whatsapp))
        #expect(!inbox.verbindungGestoert(.slack))
    }

    // MARK: - Review b782cd39

    private func zeigeSlack(_ inbox: InboxModel) {
        inbox.labSeed(rooms: [RoomSummary(id: "!slackA", name: "Raum A", network: .slack, preview: "Hallo"),
                              RoomSummary(id: "!slackB", name: "Raum B", network: .slack, preview: "Hallo")],
                      bridge: ["!slackA": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "T1", channelID: "C1")),
                               "!slackB": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "T2", channelID: "C2"))])
    }

    /// F1: Pling ended Slack workspace A; after a restart the bridge cannot load B and lists nothing. The start
    /// cleanup must not take A's logout as proof for B.
    @Test func eineEigeneAbmeldungBelegtKeinenAnderenLogin() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let a = BridgeLogin(network: .slack, loginID: "T1-U1"), b = BridgeLogin(network: .slack, loginID: "T2-U2")
        let erste = try inbox(defaults, raum: nil, antwort: [a, b])
        zeigeSlack(erste)
        await erste.refreshBridgeAvailability()
        erste.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([b]) : nil }
        await erste.logout(a)
        #expect(!erste.rooms.contains { $0.id == "!slackA" })
        #expect(erste.rooms.contains { $0.id == "!slackB" })

        let zweite = try inbox(defaults, raum: nil, antwort: [])
        zweite.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([]) : nil }
        zeigeSlack(zweite)
        await zweite.refreshBridgeAvailability()
        await zweite.labCleanUpOrphanedRooms()

        #expect(zweite.rooms.contains { $0.id == "!slackB" }, "B wurde ohne Beleg ausgeblendet")
        #expect(!zweite.rooms.contains { $0.id == "!slackA" })
        #expect(zweite.verbindungGestoert(.slack))
    }

    /// The same pass still hides what is proven: a workspace Pling ended, after a restart, with nothing else known.
    @Test func dieStartbereinigungBlendetEinenSelbstBeendetenDienstAus() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let a = BridgeLogin(network: .slack, loginID: "T1-U1")
        let erste = try inbox(defaults, raum: nil, antwort: [a])
        erste.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([a]) : nil }
        zeigeSlack(erste)
        await erste.refreshBridgeAvailability()
        erste.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([]) : nil }
        await erste.disconnect(.slack)

        let zweite = try inbox(defaults, raum: nil, antwort: [])
        zweite.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([]) : nil }
        zeigeSlack(zweite)
        await zweite.refreshBridgeAvailability()
        await zweite.labCleanUpOrphanedRooms()
        #expect(!zweite.rooms.contains { $0.network == .slack })
        #expect(!zweite.verbindungGestoert(.slack))
    }

    /// F2: a kept login is not in the bridge's cache, so its logout answers 404. "Abmelden" then hides locally, on Mac
    /// and iPhone alike; a 404 for a login the bridge does list stays an error.
    @Test func einBehaltenerLoginLaesstSichAbmelden() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: .joined, antwort: [])
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login]])
        await inbox.refreshBridgeAvailability()
        #expect(inbox.verbindungGestoert(.whatsapp))
        inbox.bridgeLogoutAnswer = { _, _ in
            throw BridgeProvisioningClient.ProvisioningError(status: 404, code: "M_NOT_FOUND", message: "Login not found")
        }

        await inbox.logout(inbox.logins(for: .whatsapp)[0])

        #expect(inbox.errorMessage == nil)
        #expect(!inbox.rooms.contains { $0.id == "!wa" })
        #expect(inbox.hiddenRooms.hides("!wa", by: "whatsapp/login-a"))
        #expect(!inbox.verbindungGestoert(.whatsapp))
        await inbox.refreshBridgeAvailability()
        #expect(inbox.logins(for: .whatsapp).isEmpty)

        let gesund = BridgeLogin(network: .slack, loginID: "T1-U1")
        inbox.bridgeLoginAnswer = { bridge in bridge.network == .slack ? .success([gesund]) : nil }
        await inbox.refreshBridgeAvailability()
        await inbox.logout(gesund)
        #expect(inbox.errorMessage?.contains("nicht bestätigt") == true)
    }

    /// F3: only a complete answer proves a space gone. Without a count, or with the space named but without its
    /// `m.bridge`, nothing is proven.
    @Test(arguments: [
        #"{"pos":"1","rooms":{"!wa":{"required_state":[]}},"lists":{"bridge":{}}}"#,
        #"{"pos":"1","rooms":{"!wa":{"required_state":[]},"!raumA":{"required_state":[]},"!slack":{"required_state":[]}},"lists":{"bridge":{"count":3}}}"#,
        #"{"pos":"1","rooms":{"!wa":{"required_state":[]},"!slack":"kaputt"},"lists":{"bridge":{"count":2}}}"#,
    ])
    func einUnvollstaendigerAbrufBelegtNichts(antwort: String) async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: nil, antwort: [])
        inbox.raumMitgliedschaftAntwort = nil
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login]])
        await inbox.refreshBridgeAvailability()
        let daten = Data(antwort.utf8)
        inbox.bridgeFetchTransport = { request in
            (daten, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await inbox.labFetchBridgeRooms()
        await inbox.refreshBridgeAvailability()
        #expect(inbox.labRaumMitgliedschaft("!raumA") == nil)
        #expect(inbox.rooms.contains { $0.id == "!wa" })
        #expect(inbox.verbindungGestoert(.whatsapp))
    }

    /// F4: a login that arrives while a fetch runs brings a space the older answer cannot know. That space is not
    /// left.
    @Test func einRaumAusEinemLaufendenAbrufGiltNichtAlsVerlassen() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        final class Antworten: @unchecked Sendable {
            let lock = NSLock()
            var logins: [BridgeLogin] = []
            func setze(_ neu: [BridgeLogin]) { lock.withLock { logins = neu } }
            func lies() -> [BridgeLogin] { lock.withLock { logins } }
        }
        let neu = BridgeLogin(network: .whatsapp, loginID: "login-b", spaceRoomID: "!raumB")
        let antworten = Antworten()
        antworten.setze([login])
        let inbox = try inbox(defaults, raum: nil, antwort: [])
        inbox.raumMitgliedschaftAntwort = nil
        inbox.bridgeLoginAnswer = { bridge in bridge.network == .whatsapp ? .success(antworten.lies()) : nil }
        zeige(inbox)
        await inbox.refreshBridgeAvailability()
        let daten = Data(#"{"pos":"1","rooms":{"!wa":{"required_state":[]},"!raumA":{"required_state":[]},"!slack":{"required_state":[]}},"lists":{"bridge":{"count":3}}}"#.utf8)
        let alt = login
        inbox.bridgeFetchTransport = { [inbox] request in
            // While the fetch is on its way, a new login with its own space signs in.
            antworten.setze([alt, neu])
            await inbox.refreshBridgeAvailability()
            return (daten, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await inbox.labFetchBridgeRooms()
        #expect(inbox.labRaumMitgliedschaft("!raumB") != .left)

        // B fails to load next: without a proof its chats stay.
        antworten.setze([login])
        await inbox.refreshBridgeAvailability()
        #expect(Set(inbox.logins(for: .whatsapp).map(\.loginID)) == ["login-a", "login-b"])
        #expect(inbox.verbindungGestoert(.whatsapp))
    }

    /// F5: what the old path hid without proof (hidden under the login's key, nothing this app ended) comes back once
    /// the login's space shows it still exists, and the service is marked.
    @Test func altbestandOhneBelegKommtZurueck() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: .joined, antwort: [])
        inbox.hiddenRooms.hide(["!wa"], by: "whatsapp/login-a")
        zeige(inbox)
        #expect(!inbox.rooms.contains { $0.id == "!wa" })

        await inbox.refreshBridgeAvailability()
        zeige(inbox)

        #expect(!inbox.hiddenRooms.hides("!wa"))
        #expect(inbox.rooms.contains { $0.id == "!wa" })
        #expect(inbox.verbindungGestoert(.whatsapp))
    }

    // MARK: - Re-Review b99597f2

    /// F6: one range holds at most `roomLimit` rooms, the newest first. Past the limit a quiet login space sorts out
    /// of it, so exactly 1000 entries of 1500 are not complete; 1000 of 1000 are.
    @Test(arguments: [(1500, false), (1001, false), (1000, true)])
    func ueberDemLimitIstKeinAbrufVollstaendig(anzahl: Int, vollstaendig: Bool) throws {
        let raeume = (0..<BridgeRoomFetch.roomLimit).map { #""!r\#($0)":{"required_state":[]}"# }.joined(separator: ",")
        let daten = Data(#"{"pos":"1","rooms":{\#(raeume)},"lists":{"bridge":{"count":\#(anzahl)}}}"#.utf8)
        let ergebnis = try BridgeRoomFetch.decode(daten)
        #expect(ergebnis.roomIDs.count == BridgeRoomFetch.roomLimit)
        #expect(ergebnis.complete == vollstaendig)
    }

    /// F7: a logout from before `selbstBeendet` existed: the chats are hidden under the login's key, its space is
    /// gone and nothing names the login. The start cleanup leaves them to `hiddenRooms` and does not mark the service.
    @Test func eineAlteAbmeldungIstKeineStoerung() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, raum: nil, antwort: [])
        inbox.hiddenRooms.hide(["!wa"], by: "whatsapp/login-a")
        inbox.labSeed(rooms: [], bridge: ["!wa": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "erfunden", channelID: "C1"))])
        inbox.verbundeneRaeumeAntwort = { [(id: "!wa", network: .whatsapp)] }

        await inbox.refreshBridgeAvailability()
        await inbox.labCleanUpOrphanedRooms()

        #expect(!inbox.verbindungGestoert(.whatsapp))
        #expect(inbox.hiddenRooms.hides("!wa", by: "whatsapp/login-a"))
        #expect(!inbox.rooms.contains { $0.id == "!wa" })
    }

    /// A state stored by an earlier version (without the newer fields) is read, not dropped.
    @Test func einAelterGespeicherterStandBleibt() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        defaults.set(Data(#"{"logins":{"whatsapp":[{"loginID":"login-a","spaceRoomID":"!raumA"}]},"dienste":["slack"]}"#.utf8),
                     forKey: "messingno.bridgeStoerung.v1")
        let inbox = try inbox(defaults, raum: .joined, antwort: [])
        #expect(inbox.verbindungGestoert(.whatsapp))
        #expect(inbox.verbindungGestoert(.slack))
        #expect(inbox.logins(for: .whatsapp).map(\.loginID) == ["login-a"])
    }

    /// The iPhone's service-wide "Entfernen und Daten löschen …" ends nothing while the bridge names a login of the
    /// service, so it is offered only when every login is a kept one.
    @Test func dasDienstEntfernenNurOhneGesundenLogin() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let gesund = BridgeLogin(network: .whatsapp, loginID: "login-b")
        let inbox = try inbox(defaults, raum: .joined, antwort: [])
        zeige(inbox)
        inbox.takeBridgeLogins(["whatsapp": [login]])
        await inbox.refreshBridgeAvailability()
        #expect(inbox.verbindungGestoert(.whatsapp))
        #expect(inbox.dienstEntfernbar(.whatsapp))

        inbox.bridgeLoginAnswer = { bridge in bridge.network == .whatsapp ? .success([gesund]) : nil }
        await inbox.refreshBridgeAvailability()
        #expect(inbox.verbindungGestoert(.whatsapp))
        #expect(!inbox.dienstEntfernbar(.whatsapp))
    }
}
