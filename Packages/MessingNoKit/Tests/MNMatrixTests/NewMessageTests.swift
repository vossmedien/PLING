import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@Suite("Neue Nachricht")
struct NewMessageTests {
    @Test("Bestehende Chats stehen vor Kontakten und werden nicht doppelt gezeigt")
    func existingFirst() {
        let known = [NewMessageContact(id: "room-a", name: "Anna", roomID: "!a", isExistingChat: true)]
        let contacts = [
            BridgeProvisioningClient.Contact(id: "b", name: "Bernd", avatarURL: nil, identifiers: nil,
                                             mxid: "@b:s", dmRoomID: nil),
            BridgeProvisioningClient.Contact(id: "a", name: "Anna", avatarURL: nil, identifiers: nil,
                                             mxid: "@a:s", dmRoomID: "!a"),
        ]
        let merged = NewMessageModel.merge(contacts: contacts.map(Self.contact), known: known)
        #expect(merged.map(\.name) == ["Anna", "Bernd"])
        #expect(merged.first?.roomID == "!a")
        #expect(merged.first?.isExistingChat == true)
    }

    @Test("Ein Kontakt mit bestehendem DM-Raum öffnet diesen Raum")
    func contactKeepsRoom() {
        let contact = BridgeProvisioningClient.Contact(id: "a", name: "Anna", avatarURL: nil,
                                                       identifiers: ["+49123"], mxid: "@a:s", dmRoomID: "!a")
        let row = Self.contact(contact)
        #expect(row.roomID == "!a")
        #expect(row.isExistingChat == false)
    }

    @Test("Suche findet Namen und Kennungen ohne Rücksicht auf Groß- und Kleinschreibung")
    func matchesNameAndIdentifier() {
        let row = NewMessageContact(id: "a", name: "Jürgen Müller", roomID: nil,
                                    identifiers: ["+49 170 1234567"])
        #expect(NewMessageModel.matches(row, "jürgen"))
        #expect(NewMessageModel.matches(row, "MULLER"))
        #expect(NewMessageModel.matches(row, "1234"))
        #expect(!NewMessageModel.matches(row, "Bernd"))
        #expect(NewMessageModel.matches(row, ""))
    }

    @Test("Ohne Nachricht gibt es keine Listenzeile, mit Nachricht schon")
    func sectionVisibility() {
        #expect(!InboxSection.noMessages.appearsInList)
        #expect(InboxSection.active.appearsInList)
        #expect(InboxSection.history.appearsInList)
    }

    @Test("Gleiche Kennung ergibt eine Zeile; gleicher Name allein versteckt niemanden")
    func mergeByIdentity() {
        // The known chat carries the bridge's peer identifier; the contact without a room is the same person.
        let known = [NewMessageContact(id: "!a", name: "Anna", roomID: "!a",
                                       identifiers: ["491701234567"], isExistingChat: true)]
        let same = [NewMessageContact(id: "491701234567@s.whatsapp.net", name: "Anna",
                                      identifiers: ["+49 170 1234567"])]
        let merged = NewMessageModel.merge(contacts: same, known: known)
        #expect(merged.count == 1)
        #expect(merged.first?.roomID == "!a")
        // Two different people with the same name stay two rows: no identity proves they are one.
        let other = [NewMessageContact(id: "bob", name: "Anna")]
        #expect(NewMessageModel.merge(contacts: other, known: known).count == 2)
        // Two contacts with one name stay two rows as well.
        let two = [NewMessageContact(id: "x", name: "Anna"), NewMessageContact(id: "y", name: "Anna")]
        #expect(NewMessageModel.merge(contacts: two, known: []).count == 2)
        // Opaque service ids may share digits; only a phone-like value compares by digits.
        let slackKnown = [NewMessageContact(id: "!s", name: "Slack Anna", roomID: "!s",
                                            identifiers: ["TTEAM|U123456A"], isExistingChat: true)]
        #expect(NewMessageModel.merge(contacts: [NewMessageContact(id: "U123456B", name: "Andere Person")],
                                      known: slackKnown).count == 2)
        // The matching Slack user id (the last part of `team|user`) is the same person.
        #expect(NewMessageModel.merge(contacts: [NewMessageContact(id: "U123456A", name: "Slack Anna")],
                                      known: slackKnown).count == 1)
        // The kept row carries the contact's name, so local search still finds it.
        let aliasKnown = [NewMessageContact(id: "!m", name: "Alice Work", roomID: "!m",
                                            identifiers: ["491701234567"], isExistingChat: true)]
        let aliasContact = [NewMessageContact(id: "alice", name: "Alice Müller",
                                              identifiers: ["+49 170 1234567"])]
        let aliasMerged = NewMessageModel.merge(contacts: aliasContact, known: aliasKnown)
        #expect(aliasMerged.count == 1)
        #expect(NewMessageModel.matches(aliasMerged[0], "Müller"))
        #expect(NewMessageModel.matches(aliasMerged[0], "Alice"))
    }

    @MainActor
    @Test("Abmelden entfernt die hier angelegten Chats")
    func signOutClearsCreatedRooms() async {
        let scratch = NewMessageScratch()
        let inbox = scratch.inbox()
        inbox.markRoomCreated("!neu:hs.invalid")
        #expect(inbox.isCreatedRoom("!neu:hs.invalid"))
        await inbox.logout()
        #expect(!inbox.isCreatedRoom("!neu:hs.invalid"))
        #expect(scratch.defaults.stringArray(forKey: "messingno.createdRooms.v1") == nil)
    }

    @Test("Ein frisch angelegter Chat bittet um die erste Nachricht, ein leerer Bridge-Raum nennt den Grund")
    func emptyChatWording() {
        #expect(ChatLeertext.text(network: .whatsapp, createdHere: false, language: .german)
            == "Für diesen Chat liegt kein Verlauf auf dem Server. Die Bridge kann ihn nicht nachladen.")
        #expect(ChatLeertext.text(network: .whatsapp, createdHere: false, language: .english)
            == "There is no history for this chat on the server. The bridge cannot load it.")
        #expect(ChatLeertext.text(network: .whatsapp, createdHere: true, language: .german)
            == "Noch keine Nachrichten. Schreibe die erste.")
        #expect(ChatLeertext.text(network: .whatsapp, createdHere: true, language: .english)
            == "No messages yet. Write the first one.")
        // An unbridged room has no bridge to blame, even when it is empty.
        #expect(ChatLeertext.text(network: .matrix, createdHere: false, language: .german)
            == "Noch keine Nachrichten. Schreibe die erste.")
        #expect(ChatLeertext.text(network: nil, createdHere: false, language: .german)
            == "Noch keine Nachrichten. Schreibe die erste.")
    }

    @Test("Am Anfang eines Bridge-Raums steht, wo der Verlauf auf dem Server endet, ohne Fehlendes zu behaupten; ein Matrix-Raum beginnt wirklich dort")
    func historyStartWording() {
        #expect(ChatLeertext.anfang(network: .whatsapp, createdHere: false, language: .german)
            == "Weiter zurück liegt nichts auf dem Server.")
        #expect(ChatLeertext.anfang(network: .whatsapp, createdHere: false, language: .english)
            == "Nothing older on the server.")
        #expect(ChatLeertext.anfang(network: .whatsapp, createdHere: true, language: .german) == nil)
        #expect(ChatLeertext.anfang(network: .matrix, createdHere: false, language: .german) == nil)
        #expect(ChatLeertext.anfang(network: nil, createdHere: false, language: .german) == nil)
    }

    private static func contact(_ contact: BridgeProvisioningClient.Contact) -> NewMessageContact {
        NewMessageContact(id: contact.id, name: contact.displayName,
                          roomID: contact.dmRoomID.flatMap { $0.isEmpty ? nil : $0 },
                          identifiers: contact.identifiers ?? [])
    }
}

/// The bridge answers a stub, never a server: 501 for a service without contact list, and no request at all when
/// an existing chat is opened.
private final class ProvisioningStatusStub: URLProtocol {
    nonisolated(unsafe) static var status = 501
    nonisolated(unsafe) static var paths: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.paths.append(request.url?.path ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"errcode":"M_UNRECOGNIZED","error":"Unsupported"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Neue Nachricht: Bridge-Antworten", .serialized)
@MainActor
struct NewMessageBridgeTests {
    private let scratch = NewMessageScratch()

    @Test("Antwort 501: keine Kontaktsuche, bekannte Chats bleiben")
    func unsupportedContactListKeepsKnownChats() async {
        let inbox = scratch.inbox()
        inbox.show([Self.room(id: "!a:hs.invalid", name: "Anna")])
        let model = NewMessageModel(inbox: inbox, clientForBridge: { _ in Self.client(status: 501) })
        model.useForTesting(NewMessageService(network: .whatsapp, loginID: "lab-wa", bridgeID: "whatsapp",
                                              title: "WhatsApp"))
        await model.reload()
        #expect(model.contactSearch == false)
        #expect(model.results.map(\.roomID) == ["!a:hs.invalid"])
        #expect(model.results.first?.isExistingChat == true)
    }

    @Test("Ein bestehender Raum wird geöffnet, ohne einen Chat anzulegen")
    func openingAKnownRoomCreatesNothing() async {
        let inbox = scratch.inbox()
        inbox.show([Self.room(id: "!a:hs.invalid", name: "Anna")])
        // The stub's paths are static: a request from an earlier test must not decide this one.
        ProvisioningStatusStub.paths = []
        let model = NewMessageModel(inbox: inbox, clientForBridge: { _ in Self.client(status: 200) })
        let opened = await model.open(NewMessageContact(id: "anna", name: "Anna", roomID: "!a:hs.invalid",
                                                        isExistingChat: true))
        #expect(opened == "!a:hs.invalid")
        #expect(inbox.selectedRoomID == "!a:hs.invalid")
        #expect(!ProvisioningStatusStub.paths.contains { $0.contains("create_dm") })
    }

    private static func room(id: String, name: String) -> RoomSummary {
        var room = RoomSummary(id: id, name: name, network: .whatsapp, preview: "Erfunden", isDirect: true)
        room.loginID = "lab-wa"
        return room
    }

    private static func client(status: Int) -> BridgeProvisioningClient {
        ProvisioningStatusStub.status = status
        ProvisioningStatusStub.paths = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProvisioningStatusStub.self]
        var client = BridgeProvisioningClient(homeserver: URL(string: "https://hs.invalid")!, bridge: "whatsapp",
                                               userID: "@ich:hs.invalid", accessToken: "erfunden")
        client.session = URLSession(configuration: configuration)
        return client
    }
}

/// Private defaults and an invented session: no test touches the user's preferences or a real server.
private final class NewMessageScratch {
    let name = Testsuite.name("messingno.neuenachricht")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory
                              .appendingPathComponent("mn-neuenachricht-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                         removeTemporaryMedia: {})).mitEigenenCaches()
    }
}
