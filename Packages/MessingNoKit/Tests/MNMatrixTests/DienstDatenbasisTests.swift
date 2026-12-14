import Foundation
import Testing
import MNTestSupport
import MNCore
@testable import MNMatrix

/// User report 4.11.2026 on build 1086: "ganz viele doppelte Dienste … viele davon zeigen keine Chats an". Exactly one
/// tile per account, no tile without a real source, and the stored rail of an older build is cleaned once without
/// losing a place or a folder. Invented services, logins, chats and web accounts only; private defaults per test.
@Suite(.timeLimit(.minutes(1))) @MainActor struct DienstDatenbasisKachelnTests {
    private func konto(_ serviceID: String, _ name: String, alter: TimeInterval) -> Account {
        Account(serviceID: serviceID, displayName: name, createdAt: Date(timeIntervalSince1970: 1_000_000 + alter))
    }

    /// The links as `InboxPreferences.paarungsVerknuepfungen` gives them, for web accounts linked to one login.
    private func links(_ konten: [Account], an loginID: String, _ netzwerk: String = "whatsapp") -> [String: String] {
        var map = ["nativ:\(netzwerk):\(loginID)": "\(netzwerk)/\(loginID)"]
        for konto in konten { map["web:\(netzwerk):\(konto.id.uuidString)"] = "\(netzwerk)/\(loginID)" }
        return map
    }

    @Test func copiesLinkedToOneLoginShowOneTileAndMoveTheirSlots() {
        let alt = konto("whatsapp", "WhatsApp Web", alter: 1)
        let neu = konto("whatsapp", "WhatsApp Web", alter: 9)
        let kacheln = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1")],
                                          konten: [neu, alt], verknuepft: links([alt, neu], an: "wa-1"))
        #expect(kacheln.count == 1)
        #expect(kacheln.first?.konto?.id == neu.id, "Die neueste Kopie öffnet sich")
        #expect(kacheln.first?.weitereKonten.map(\.id) == [alt.id])
        // The older copy's rail slot moves onto the tile: its place and folder survive, the duplicate goes.
        #expect(DienstKachelRegeln.zusammenfuehrung(kacheln)[RailSlot.account(alt.id).id] == RailSlot.login(.whatsapp, "wa-1").id)
    }

    // F2-2: two web accounts the user added under the service's name are two accounts, whatever their name.
    @Test func webAccountsWithTheDefaultNameAreNoCopies() {
        let erstes = Account(serviceID: "slack", displayName: "Slack", url: URL(string: "https://eins.slack.invalid/"))
        let zweites = Account(serviceID: "slack", displayName: "Slack", url: URL(string: "https://zwei.slack.invalid/"))
        let telefon1 = konto("whatsapp", "WhatsApp Web", alter: 1)
        let telefon2 = konto("whatsapp", "WhatsApp Web", alter: 2)
        let kacheln = DienstKacheln.bauen(eintraege: [], konten: [erstes, zweites, telefon1, telefon2],
                                          eindeutig: { _ in true })
        #expect(kacheln.count == 4)
        #expect(DienstKachelRegeln.zusammenfuehrung(kacheln).isEmpty, "Kein Slot wird weggemappt")
        #expect(kacheln.filter { $0.dienstSchluessel == "slack" }.count == 2)
        // The two tiles are told apart by their address, not both called "Web".
        #expect(DienstKacheln.webUnterscheidung(erstes, neben: [erstes, zweites]) == "eins")
        #expect(DienstKacheln.webUnterscheidung(zweites, neben: [erstes, zweites]) == "zwei")
        #expect(DienstKacheln.webUnterscheidung(telefon1, neben: [telefon1]) == "Web")
    }

    // F2-1 with the tiles: "Im Web anmelden" on login A, then on login B.
    @Test func webAccountsOfTwoLoginsKeepTheirTiles() {
        let a = konto("whatsapp", "WhatsApp Web", alter: 1)
        let b = konto("whatsapp", "WhatsApp Web", alter: 2)
        let prefs = InboxPreferences(defaults: scratch.defaults)
        prefs.verknuepfe(webKonto: a.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "wa-1")
        prefs.verknuepfe(webKonto: b.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "wa-2")
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1"), ServiceLoginRef(network: .whatsapp, loginID: "wa-2")],
            konten: [a, b], verknuepft: prefs.paarungsVerknuepfungen,
            nativName: { $0.loginID == "wa-1" ? "…0001" : "…0002" })
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.loginID == "wa-1" }?.konto?.id == a.id)
        #expect(kacheln.first { $0.nativ?.loginID == "wa-2" }?.konto?.id == b.id)
        #expect(DienstKachelRegeln.zusammenfuehrung(kacheln)[RailSlot.account(a.id).id] == RailSlot.login(.whatsapp, "wa-1").id)
        // "Im Web anmelden" on A again finds A's account instead of adding a third one.
        #expect(prefs.webKonten(verknuepftMit: "whatsapp", loginID: "wa-1") == [a.id])
    }

    // F2-3 with the tiles: two logins, one unnamed web account. It keeps its own tile, also while only one login has
    // chats, and stays there when the second one gets its first chat.
    @Test func anUnnamedWebAccountWaitsForALinkAmongSeveralLogins() {
        let web = konto("whatsapp", "WhatsApp Web", alter: 1)
        let zweiLogins: (String) -> Bool = { _ in false }
        let erst = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-2")], konten: [web],
                                       nativName: { _ in "…0002" }, eindeutig: zweiLogins)
        let dann = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1"), ServiceLoginRef(network: .whatsapp, loginID: "wa-2")],
            konten: [web], nativName: { $0.loginID == "wa-1" ? "…0001" : "…0002" }, eindeutig: zweiLogins)
        for kacheln in [erst, dann] {
            let eigene = kacheln.first { $0.konto?.id == web.id }
            #expect(eigene?.hatNativ == false, "Kein geratener Login")
            #expect(eigene.map { DienstKachelRegeln.verknuepfbar(mit: $0, in: kacheln).count } == kacheln.count - 1)
        }
        #expect(DienstKacheln.webName(web) == "WhatsApp Web")
        #expect(DienstKacheln.webName(Account(serviceID: "slack", displayName: "Slack")) == "Slack Web")
        // With one login the unnamed web account is that login's.
        let einer = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1")], konten: [web],
                                        eindeutig: { _ in true })
        #expect(einer.count == 1 && einer[0].hatBeideSeiten)
        // Case H (re-review R-2), replaced by the user rule of 8.11.2026: a web account the user named "Arbeit" beside
        // the only active login is that login's web side.
        let arbeit = konto("whatsapp", "Arbeit", alter: 2)
        let h = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1")], konten: [arbeit],
                                    nativName: { _ in nil }, eindeutig: { _ in true })
        #expect(h.count == 1)
        #expect(h.first { $0.konto?.id == arbeit.id }?.hatNativ == true)
    }

    @Test func aRenamedWebAccountKeepsItsOwnTile() {
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1"), ServiceLoginRef(network: .whatsapp, loginID: "wa-2")],
            konten: [konto("whatsapp", "Verein", alter: 1)],
            nativName: { $0.loginID == "wa-1" ? "Arbeit" : "Privat" })
        #expect(kacheln.count == 3)
    }

    // MARK: - No tile without a source, and the stored rail of build 813

    private let scratch = DatenbasisScratch()

    private func login(_ network: Network, _ id: String, _ name: String) -> BridgeLogin {
        BridgeLogin(network: network, loginID: id, remoteName: name)
    }

    private func raeume(_ network: Network, login: String?, anzahl: Int) -> [RoomSummary] {
        (1...anzahl).map { nummer in
            var raum = RoomSummary(id: "!\(network.rawValue)-\(login ?? "ohne")-\(nummer):hs.invalid", name: "Demo \(nummer)",
                                   network: network, preview: "", timestamp: Date(timeIntervalSince1970: Double(nummer)))
            raum.loginID = login
            return raum
        }
    }

    /// Answers like the bridges would: WhatsApp and Telegram with their logins, Signal removed (no login left).
    private func antworten(_ inbox: InboxModel, whatsapp: [BridgeLogin]) async {
        let telegram = [login(.telegram, "tg-1", "Telegram Konto")]
        inbox.bridgeLoginAnswer = { bridge in
            switch bridge.network {
            case .whatsapp: .success(whatsapp)
            case .telegram: .success(telegram)
            case .signal: .success([])
            default: nil
            }
        }
        await inbox.refreshBridgeAvailability()
    }

    @Test func aLoginWithoutChatsIsNoServiceUnlessItWasJustConnected() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 3) + raeume(.telegram, login: "tg-1", anzahl: 2))
        // The bridge still lists an old sign-in without a single chat of its own.
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"), login(.whatsapp, "wa-alt", "+49 170 0000009")])
        #expect(Set(inbox.filterableServiceEntries) == [ServiceLoginRef(network: .whatsapp, loginID: "wa-1"),
                                                         ServiceLoginRef(network: .telegram, loginID: "tg-1")])
        #expect(inbox.accountLabel(for: ServiceLoginRef(network: .whatsapp, loginID: "wa-1")) == nil,
                "Ein Login ohne Chats macht aus einem Konto keine zwei")
        // A login connected now shows up at once, its chats follow.
        inbox.merkeVerbindungsbeginn(.whatsapp)
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"), login(.whatsapp, "wa-alt", "+49 170 0000009"),
                                          login(.whatsapp, "wa-neu", "+49 170 0000002")])
        let neu = ServiceLoginRef(network: .whatsapp, loginID: "wa-neu")
        #expect(inbox.filterableServiceEntries.contains(neu))
        #expect(inbox.istFrischVerbunden(neu))
        #expect(!inbox.filterableServiceEntries.contains(ServiceLoginRef(network: .whatsapp, loginID: "wa-alt")))
    }

    @Test func theStoredRailOfBuild813IsCleanedOnceWithoutLosingAPlace() async {
        let altWeb = konto("whatsapp", "WhatsApp", alter: 1)
        let neuWeb = konto("whatsapp", "WhatsApp Web", alter: 5)
        let ordner = UUID()
        let defaults = scratch.defaults
        // 813 stored a single-login service under its service ID, every web account as its own slot, a login that
        // later went and a service whose bridge was removed. One folder holds a login, the old login and a web copy.
        defaults.set(["service:telegram", "account:\(neuWeb.id.uuidString)", "folder:\(ordner.uuidString)",
                      "service:whatsapp:wa-1", "service:whatsapp:wa-weg", "account:\(altWeb.id.uuidString)",
                      "service:signal", "messages"].joined(separator: ","), forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(ordner.uuidString)","name":"Messenger","slotIDs":["service:whatsapp:wa-1","service:whatsapp:wa-weg","account:\#(altWeb.id.uuidString)"]}]"#,
                     forKey: RailLayout.foldersKey)
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 3) + raeume(.telegram, login: "tg-1", anzahl: 2))
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001")])

        // What AppModel.vereinheitlicheDienstSlots does: tiles, their slot moves, then the one-time clean-up. Both web
        // accounts came from "Im Web anmelden" on the WhatsApp tile, so both are linked to its login.
        let kacheln = DienstKacheln.bauen(eintraege: inbox.filterableServiceEntries, konten: [altWeb, neuWeb],
                                          verknuepft: links([altWeb, neuWeb], an: "wa-1"),
                                          nativName: { inbox.displayName(for: $0) },
                                          eindeutig: { inbox.loginListeEindeutig($0) })
        #expect(kacheln.count == 2, "WhatsApp mit Web und Telegram: \(kacheln.map(\.id))")
        let mapping = DienstKachelRegeln.zusammenfuehrung(kacheln)
        inbox.railLayout.migrateSlots { mapping[$0] ?? $0 }
        inbox.bereinigeRailAltbestand(kontoIDs: [altWeb.id, neuWeb.id], kachelIDs: kacheln.map(\.id))

        let layout = inbox.railLayout
        let gespeichert = layout.orderIDs + layout.folders.flatMap(\.slotIDs)
        #expect(!gespeichert.contains { $0.hasPrefix("account:") }, "Web-Kopien liegen auf der WhatsApp-Kachel")
        #expect(!gespeichert.contains("service:signal") && !gespeichert.contains("service:whatsapp:wa-weg"))
        #expect(!gespeichert.contains("service:telegram"))
        // Telegram keeps its place before the folder; the folder, left with one member, gives it the folder's row.
        let telegram = layout.orderIDs.firstIndex(of: "service:telegram:tg-1")
        let folderStelle = layout.orderIDs.firstIndex(of: "folder:\(ordner.uuidString)")
            ?? layout.orderIDs.firstIndex(of: "service:whatsapp:wa-1")
        #expect(telegram != nil && folderStelle != nil && telegram! < folderStelle!, "Reihenfolge: \(layout.orderIDs)")
        #expect(layout.orderIDs.last == "messages")
        #expect(layout.altbestandErledigt.isSuperset(of: ["whatsapp", "telegram", "signal", RailLayout.webDienst]))

        // Once only: a slot added afterwards is the business of the paths that add and remove services.
        layout.setOrder(layout.orderIDs + ["service:whatsapp:wa-spaeter"])
        inbox.bereinigeRailAltbestand(kontoIDs: [neuWeb.id], kachelIDs: kacheln.map(\.id))
        #expect(layout.orderIDs.contains("service:whatsapp:wa-spaeter"))
    }

    @Test func dienstBleibtNachSpaeterKontoantwortSichtbarUndAbwaehlbar() async {
        let inbox = scratch.inbox()
        let konto = ServiceLoginRef(network: .whatsapp, loginID: "wa-1")
        let loginA = login(.whatsapp, "wa-1", "Privat")
        inbox.labSeed(rooms: raeume(.whatsapp, login: nil, anzahl: 1))
        inbox.filterNetwork(.whatsapp)
        await inbox.labBridgeAntworten(["whatsapp": [loginA]])
        inbox.applyLoginMapping()
        #expect(inbox.filterableServiceEntries.contains(konto))
        #expect(inbox.isServiceFiltered(konto))
        inbox.filterService(konto, extending: true)
        #expect(inbox.networkFilter.isEmpty)
        inbox.filterNetwork(.whatsapp)
        await inbox.labBridgeAntworten(["whatsapp": [loginA, login(.whatsapp, "wa-2", "Arbeit")]])
        #expect(!inbox.isServiceFiltered(konto))
        inbox.filterService(konto, extending: true)
        #expect(inbox.loginFilter == ["wa-1"])
    }

    // F2-4: one bridge answers, another one never does. The late service keeps its slots and every folder that holds
    // one, and it is cleaned on its own once its answer is there.
    @Test func aServiceWithoutAnAnswerKeepsItsSlotsAndFolders() async {
        let slackOrdner = UUID(), gemischt = UUID()
        let defaults = scratch.defaults
        defaults.set(["folder:\(slackOrdner.uuidString)", "folder:\(gemischt.uuidString)", "service:whatsapp:wa-weg",
                      "service:slack:ws-weg", "messages"].joined(separator: ","), forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(slackOrdner.uuidString)","name":"Slack","slotIDs":["service:slack:ws-1","service:slack:ws-2"]},{"id":"\#(gemischt.uuidString)","name":"Arbeit","slotIDs":["service:whatsapp:wa-1","service:whatsapp:wa-alt","service:slack:ws-3"]}]"#,
                     forKey: RailLayout.foldersKey)
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2) + raeume(.slack, login: "ws-1", anzahl: 1)
            + raeume(.slack, login: "ws-2", anzahl: 1) + raeume(.slack, login: "ws-3", anzahl: 1))
        // Only WhatsApp answers; the Slack bridge stays silent this run.
        await inbox.labBridgeAntworten(["whatsapp": [login(.whatsapp, "wa-1", "+49 170 0000001")]])
        inbox.bereinigeRailAltbestand(kontoIDs: [], kachelIDs: [])

        let layout = inbox.railLayout
        #expect(layout.folders.first { $0.id == slackOrdner }?.slotIDs == ["service:slack:ws-1", "service:slack:ws-2"])
        #expect(layout.folders.first { $0.id == gemischt }?.slotIDs
                == ["service:whatsapp:wa-1", "service:whatsapp:wa-alt", "service:slack:ws-3"],
                "Ein Ordner mit einem Slack-Slot bleibt ganz")
        #expect(layout.orderIDs.contains("service:slack:ws-weg"))
        #expect(!layout.orderIDs.contains("service:whatsapp:wa-weg"), "WhatsApp ist fertig: sein Altbestand geht")
        #expect(!layout.altbestandErledigt.contains("slack"))
        #expect(!layout.altbestandErledigt.contains("whatsapp"), "Aufgeschoben, weil sein toter Slot im gemischten Ordner liegt")

        // The Slack bridge answers in a later round: now both services are cleaned, folders keep their names.
        await inbox.labBridgeAntworten(["slack": [login(.slack, "ws-1", "Eins"), login(.slack, "ws-2", "Zwei"),
                                                  login(.slack, "ws-3", "Drei")]])
        inbox.bereinigeRailAltbestand(kontoIDs: [], kachelIDs: [])
        #expect(!layout.orderIDs.contains("service:slack:ws-weg"))
        #expect(layout.folders.first { $0.id == gemischt }?.slotIDs == ["service:whatsapp:wa-1", "service:slack:ws-3"])
        #expect(layout.folders.first { $0.id == slackOrdner }?.name == "Slack")
        #expect(layout.altbestandErledigt.isSuperset(of: ["whatsapp", "slack"]))
    }

    // F2-5: the bridge answers before the first room list. A login-less entry has no rooms yet and is not gone.
    @Test func nothingGoesBeforeTheFirstRoomList() async {
        let ordner = UUID()
        let defaults = scratch.defaults
        defaults.set(["folder:\(ordner.uuidString)", "messages"].joined(separator: ","), forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(ordner.uuidString)","name":"Messenger","slotIDs":["service:whatsapp:wa-1","service:whatsapp","service:telegram:tg-1"]}]"#,
                     forKey: RailLayout.foldersKey)
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: [], raumlisteVollstaendig: false)
        // Two logins: the old chats without a login keep their own login-less entry (docs/MEHRFACHKONTEN.md).
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"), login(.whatsapp, "wa-2", "+49 170 0000002")])
        inbox.bereinigeRailAltbestand(kontoIDs: [], kachelIDs: [])
        #expect(inbox.railLayout.folders.first?.slotIDs == ["service:whatsapp:wa-1", "service:whatsapp", "service:telegram:tg-1"],
                "\(inbox.railLayout.folders.map(\.slotIDs))")
        #expect(inbox.railLayout.altbestandErledigt.isEmpty)

        // The room list is there: the old chats without a login keep the login-less entry alive.
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2) + raeume(.whatsapp, login: "wa-2", anzahl: 1)
            + raeume(.whatsapp, login: nil, anzahl: 1)
            + raeume(.telegram, login: "tg-1", anzahl: 1))
        inbox.bereinigeRailAltbestand(kontoIDs: [], kachelIDs: [])
        #expect(inbox.railLayout.folders.first?.slotIDs == ["service:whatsapp:wa-1", "service:whatsapp", "service:telegram:tg-1"])
        #expect(inbox.railLayout.altbestandErledigt.contains("whatsapp"))
    }

    // F2-6: "freshly connected" comes from the connect action, not from the order of bridge answers.
    @Test func aConnectionIsFreshAlsoWhenTheBridgeAnsweredLate() async {
        do {
            // An earlier run knew wa-1.
            let vorher = scratch.inbox()
            await antworten(vorher, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001")])
        }
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2))
        // The bridge gave no answer at start; the user connects a second phone, then the first answer arrives.
        inbox.merkeVerbindungsbeginn(.whatsapp)
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"),
                                          login(.whatsapp, "wa-neu", "+49 170 0000002")])
        let neu = ServiceLoginRef(network: .whatsapp, loginID: "wa-neu")
        #expect(inbox.istFrischVerbunden(neu))
        #expect(inbox.filterableServiceEntries.contains(neu))
        #expect(!inbox.istFrischVerbunden(ServiceLoginRef(network: .whatsapp, loginID: "wa-1")))

        // A restart right after the connection keeps the tile until the first chat.
        let danach = scratch.inbox()
        #expect(danach.istFrischVerbunden(neu))
        danach.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2) + raeume(.whatsapp, login: "wa-neu", anzahl: 1))
        #expect(!danach.istFrischVerbunden(neu), "Mit dem ersten Chat ist es ein gewöhnlicher Login")
    }

    @Test func aLateOldLoginIsNotFresh() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2))
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001")])
        // The bridge loads an old sign-in late (it skips a login it cannot load and still answers). No connect action.
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"),
                                          login(.whatsapp, "wa-alt", "+49 170 0000009")])
        let alt = ServiceLoginRef(network: .whatsapp, loginID: "wa-alt")
        #expect(!inbox.istFrischVerbunden(alt))
        #expect(!inbox.filterableServiceEntries.contains(alt))
    }

    @Test func theLoginListDecidesWhetherARulePairIsSafe() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1", anzahl: 2))
        #expect(!inbox.loginListeEindeutig("whatsapp"), "Vor der Antwort ist nichts bekannt")
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001")])
        #expect(inbox.loginListeEindeutig("whatsapp"))
        // A second login without a single chat still makes two.
        await antworten(inbox, whatsapp: [login(.whatsapp, "wa-1", "+49 170 0000001"), login(.whatsapp, "wa-2", "+49 170 0000002")])
        #expect(!inbox.loginListeEindeutig("whatsapp"))
        #expect(!inbox.loginListeEindeutig("slack"), "Ohne Antwort der Slack-Bridge")
    }

    @Test func theDefaultNameIsRecognisedForEveryService() {
        #expect(DienstKacheln.eigenerName(konto("whatsapp", "WhatsApp", alter: 0), network: .whatsapp) == nil)
        #expect(DienstKacheln.eigenerName(konto("telegram", "telegram web", alter: 0), network: .telegram) == nil)
        #expect(DienstKacheln.eigenerName(konto("whatsapp", " ", alter: 0), network: .whatsapp) == nil)
        #expect(DienstKacheln.eigenerName(konto("whatsapp", "Arbeit", alter: 0), network: .whatsapp) == "Arbeit")
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class DatenbasisScratch {
    let name = Testsuite.name("datenbasis")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-datenbasis-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
