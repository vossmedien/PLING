import Foundation
import Testing
import MNTestSupport
import MNCore
@testable import MNMatrix

/// User report 8.11.2026 (build 1424, Mac and iPhone): WhatsApp and Instagram twice in the sidebar although each has
/// one real account. User rule: one tile per service and real account, paired 1:1 by account identity, link, name or
/// as the only pair; chat and web share it. Review F1–F4 of c6889ba3 have their own cases. Invented services, logins, names and web accounts only; private defaults per test.
@Suite(.timeLimit(.minutes(1))) @MainActor struct DiensteDoppeltTests {
    private let scratch = DiensteDoppeltScratch()
    private let nummer = "+491700000001"

    private func login(_ network: Network, _ id: String, _ name: String?, abgemeldet: Bool = false) -> BridgeLogin {
        BridgeLogin(network: network, loginID: id, remoteName: name, abgemeldet: abgemeldet)
    }

    private func web(_ serviceID: String, _ name: String, alter: TimeInterval = 0) -> Account {
        Account(serviceID: serviceID, displayName: name, createdAt: Date(timeIntervalSince1970: 1_780_000_000 + alter))
    }

    private func raeume(_ network: Network, login: String?, anzahl: Int = 2) -> [RoomSummary] {
        (1...anzahl).map { nummer in
            var raum = RoomSummary(id: "!\(network.rawValue)-\(login ?? "ohne")-\(nummer):hs.invalid", name: "Demo \(nummer)",
                                   network: network, preview: "", timestamp: Date(timeIntervalSince1970: Double(nummer)))
            raum.loginID = login
            raum.unread = 1
            return raum
        }
    }

    private func antworten(_ inbox: InboxModel, _ antwort: [Network: [BridgeLogin]]) async {
        inbox.bridgeLoginAnswer = { bridge in antwort[bridge.network].map { .success($0) } }
        await inbox.refreshBridgeAvailability()
    }

    /// The tiles as `AppModel.dienstKacheln` builds them.
    private func kacheln(_ inbox: InboxModel, konten: [Account], kennung: [UUID: String] = [:]) -> [DienstEintrag] {
        DienstKacheln.bauen(eintraege: inbox.filterableServiceEntries, konten: konten,
                            verknuepft: inbox.wirksameVerknuepfungen(inbox.preferences.paarungsVerknuepfungen),
                            nativName: { inbox.kontoName(for: $0) },
                            eindeutig: { inbox.loginListeEindeutig($0) }, webKennung: kennung)
    }

    private func von(_ network: Network, _ kacheln: [DienstEintrag]) -> [DienstEintrag] {
        kacheln.filter { $0.network == network }
    }

    // MARK: Case 1: a named web account beside the one login

    @Test func aNamedWebAccountBesideTheOneLoginSharesItsTile() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1") + raeume(.instagram, login: "ig-1"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-1", nummer)], .instagram: [login(.instagram, "ig-1", "demo_insta")]])
        let konten = [web("whatsapp", "Demo Handy"), web("instagram", "Mein Demo-Profil")]
        let alle = kacheln(inbox, konten: konten)
        for network in [Network.whatsapp, .instagram] {
            #expect(von(network, alle).count == 1, "\(network.rawValue): \(von(network, alle).map(\.id))")
            #expect(von(network, alle).first?.hatBeideSeiten == true)
        }
    }

    @Test func aSeparatedWebAccountStaysApart() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-1"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-1", nummer)]])
        let konto = web("whatsapp", "Demo Handy")
        inbox.preferences.trenne(webKonto: konto.id, dienst: Network.whatsapp.rawValue)
        #expect(von(.whatsapp, kacheln(inbox, konten: [konto])).count == 2, "„Verknüpfung trennen“ ist ein ausdrückliches zweites Konto")
    }

    // MARK: User report 9.11.2026: one Instagram account in three tiles, WhatsApp in two

    /// One account: the bridge login, a chat no login claims (its row was attributed before the login list came),
    /// the web account whose page names its `ds_user_id`, and an older stored copy linked to the login. Exactly one
    /// tile with Chat and Web.
    @Test func oneAccountWithBridgeWebAndAnOrphanedCopyIsOneTile() async throws {
        let inbox = scratch.inbox()
        let login = "100000000000331"
        inbox.labSeed(rooms: raeume(.instagram, login: login, anzahl: 3) + raeume(.instagram, login: nil, anzahl: 1))
        await antworten(inbox, [.instagram: [self.login(.instagram, login, "demo_insta")]])

        let kopie = web("instagram", "Instagram", alter: 0)
        let konto = web("instagram", "Instagram", alter: 60)
        // As on the user's Mac: one unlinked web account beside the login is the same account, 1:1.
        let allein = von(.instagram, kacheln(inbox, konten: [konto]))
        #expect(allein.count == 1 && allein.first?.hatBeideSeiten == true, "\(allein.map(\.id))")
        // An older build stored a new linked copy per sign-in.
        for web in [kopie, konto] {
            inbox.preferences.verknuepfe(webKonto: web.id, dienst: "instagram", netzwerk: "instagram", loginID: login)
        }
        // The page names its ds_user_id, which is never the bridge's login ID.
        let eigene = von(.instagram, kacheln(inbox, konten: [kopie, konto], kennung: [konto.id: "4200000001"]))
        #expect(eigene.count == 1, "\(eigene.map(\.id))")
        let kachel = try #require(eigene.first)
        #expect(kachel.hatBeideSeiten)
        #expect(kachel.webKontoIDs == [kopie.id, konto.id])
    }

    /// Two logins keep the entry for the chats no login claims: those may be either account's.
    @Test func twoLoginsKeepTheEntryForUnclaimedChats() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.instagram, login: "ig-1") + raeume(.instagram, login: "ig-2") + raeume(.instagram, login: nil))
        await antworten(inbox, [.instagram: [login(.instagram, "ig-1", "eins"), login(.instagram, "ig-2", "zwei")]])
        #expect(von(.instagram, kacheln(inbox, konten: [])).count == 3)
    }

    // MARK: 1:1 (user rule 8.11.2026): a login gets at most one web account

    @Test func oneLoginAndOneWebAccountShareATile() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let eigene = von(.whatsapp, kacheln(inbox, konten: [web("whatsapp", "WhatsApp")]))
        #expect(eigene.count == 1)
        #expect(eigene.first?.hatBeideSeiten == true)
    }

    @Test func oneLoginAndTwoWebAccountsWithAMatchingNamePairThatOne() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1-U1"))
        await antworten(inbox, [.slack: [login(.slack, "T1-U1", "Demo Team")]])
        let passend = web("slack", "Demo Team")
        let anderes = web("slack", "Zweites Team", alter: 10)
        let eigene = von(.slack, kacheln(inbox, konten: [passend, anderes]))
        #expect(eigene.count == 2, "\(eigene.map(\.id))")
        #expect(eigene.first { $0.hatNativ }?.konto?.id == passend.id)
        #expect(eigene.contains { $0.konto?.id == anderes.id && !$0.hatNativ && $0.weitereKonten.isEmpty })
    }

    @Test func oneLoginAndTwoWebAccountsWithoutAnyProofStayApartAndOfferTheChoice() async throws {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let eins = web("whatsapp", "WhatsApp")
        let zwei = web("whatsapp", "Zweithandy", alter: 10)
        let alle = kacheln(inbox, konten: [eins, zwei])
        let eigene = von(.whatsapp, alle)
        #expect(eigene.count == 3, "nicht geraten: \(eigene.map(\.id))")
        #expect(eigene.allSatisfy { !$0.hatBeideSeiten && $0.weitereKonten.isEmpty })
        // "Web-Konto zuordnen …" on the login's tile offers both; the choice is stored as a link.
        let nativ = try #require(eigene.first { $0.hatNativ })
        #expect(Set(DienstKachelRegeln.verknuepfbar(mit: nativ, in: alle).compactMap(\.konto?.id)) == [eins.id, zwei.id])
        inbox.preferences.verknuepfe(webKonto: zwei.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "491700000001")
        let danach = von(.whatsapp, kacheln(inbox, konten: [eins, zwei]))
        #expect(danach.count == 2)
        #expect(danach.first { $0.hatNativ }?.konto?.id == zwei.id)
    }

    @Test func twoLoginsAndOneWebAccountStayApart() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001") + raeume(.whatsapp, login: "491700000002"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer),
                                            login(.whatsapp, "491700000002", "+491700000002")]])
        let eigene = von(.whatsapp, kacheln(inbox, konten: [web("whatsapp", "WhatsApp")]))
        #expect(eigene.count == 3)
        #expect(eigene.allSatisfy { !$0.hatBeideSeiten })
    }

    // MARK: Account identity (phone number, user ID)

    @Test func theIdentityPairsExactlyTheMatchingWebAccount() async throws {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let erstes = web("whatsapp", "WhatsApp")
        let zweites = web("whatsapp", "Zweithandy", alter: 10)
        let eigene = von(.whatsapp, kacheln(inbox, konten: [erstes, zweites],
                                            kennung: [erstes.id: "491700000002", zweites.id: "491700000001"]))
        #expect(eigene.count == 2, "Konto A mit Bridge und Web, Konto B nur Web")
        #expect(eigene.first { $0.hatNativ }?.konto?.id == zweites.id)
        #expect(eigene.first { $0.hatNativ }?.paarungBelegt == true)
        #expect(eigene.contains { $0.konto?.id == erstes.id && !$0.hatNativ })
        // B's identity is known and differs: no "zuordnen" offer between the two.
        let alle = kacheln(inbox, konten: [erstes, zweites], kennung: [erstes.id: "491700000002", zweites.id: "491700000001"])
        let nurWeb = try #require(alle.first { $0.konto?.id == erstes.id })
        #expect(DienstKachelRegeln.verknuepfbar(mit: nurWeb, in: alle, webKennung: [erstes.id: "491700000002"]).isEmpty)
    }

    @Test func aDifferentIdentityVetoesTheOneToOneGuess() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.messenger, login: "1000000001"))
        await antworten(inbox, [.messenger: [login(.messenger, "1000000001", "Demo Profil")]])
        let konto = web("messenger", "Demo Profil")
        #expect(von(.messenger, kacheln(inbox, konten: [konto])).count == 1, "ohne Kennung: 1:1 und gleicher Name")
        #expect(von(.messenger, kacheln(inbox, konten: [konto], kennung: [konto.id: "1000000002"])).count == 2,
                "eine andere Nutzer-ID ist ein anderes Konto, auch bei gleichem Namen")
    }

    @Test func theWebSideNamesItsIdentityAsTheBridgeDoes() {
        #expect(DienstKennung.ausWeb(netzwerk: "whatsapp", wert: #""491700000001:12@c.us""#) == "491700000001")
        #expect(DienstKennung.ausLogin(netzwerk: "whatsapp", loginID: "491700000001") == "491700000001")
        #expect(DienstKennung.ausWeb(netzwerk: "messenger", wert: "1000000001") == "1000000001")
        // Instagram's login ID is the Messenger-side FBID, never the page's `ds_user_id`: no identity at all.
        #expect(DienstKennung.quelle(netzwerk: "instagram") == nil)
        #expect(DienstKennung.ausLogin(netzwerk: "instagram", loginID: "1000000001") == nil)
        #expect(DienstKennung.ausWeb(netzwerk: "x", wert: "u%3D1000000001") == "1000000001")
        #expect(DienstKennung.ausWeb(netzwerk: "telegram", wert: #"{"dcID":2,"id":1000000001}"#) == "1000000001")
        #expect(DienstKennung.ausWeb(netzwerk: "telegram", wert: #"{"dcID":2,"id":"1000000001"}"#) == "1000000001")
        #expect(DienstKennung.ausWeb(netzwerk: "whatsapp", wert: nil) == nil, "nicht angemeldet")
        #expect(DienstKennung.ausLogin(netzwerk: "whatsapp", loginID: "labor-wa") == nil)
        #expect(DienstKennung.ausLogin(netzwerk: "slack", loginID: "123") == nil, "Slack nennt keine Kennung")
    }

    /// Review R2-1: W is linked to the login of number 1; the user then signs number 2 (no bridge login) into W.
    @Test func aLinkDoesNotJoinTwoAccountsTheIdentitiesTellApart() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let konto = web("whatsapp", "WhatsApp")
        inbox.preferences.verknuepfe(webKonto: konto.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "491700000001")
        #expect(von(.whatsapp, kacheln(inbox, konten: [konto])).count == 1, "vorher: verknüpft, Kennung unbekannt")
        let getrennt = von(.whatsapp, kacheln(inbox, konten: [konto], kennung: [konto.id: "491700000002"]))
        #expect(getrennt.count == 2, "die Verknüpfung schlägt die Kennung nicht")
        #expect(getrennt.allSatisfy { !$0.hatBeideSeiten }, "kein Umschalter bei einem unechten Paar")
        // The app drops the wrong link and tells the user; the next start stays split.
        #expect(inbox.verknuepfeNachKennung(webKonto: konto.id, network: .whatsapp, kontoKennung: "491700000002"))
        #expect(inbox.preferences.verknuepfung(webKonto: konto.id, dienst: "whatsapp") == DienstPaarungRegel.anderesKonto)
        #expect(von(.whatsapp, kacheln(inbox, konten: [konto])).count == 2)
        // Back to number 1: paired again, no notice.
        #expect(!inbox.verknuepfeNachKennung(webKonto: konto.id, network: .whatsapp, kontoKennung: "491700000001"))
        #expect(von(.whatsapp, kacheln(inbox, konten: [konto])).count == 1)
    }

    /// Review R3-1: two copies linked to the same login, an older build's copy per sign-in. One page loaded and named
    /// its identity, the other did not yet (or never will): still one tile, at every moment of the start.
    @Test func linkedCopiesStayOneTileWhileOnlyOneNamesItsIdentity() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let alt = web("whatsapp", "WhatsApp", alter: 0)
        let neu = web("whatsapp", "WhatsApp Web", alter: 10)
        for konto in [alt, neu] {
            inbox.preferences.verknuepfe(webKonto: konto.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "491700000001")
        }
        var stufen: [[DienstEintrag]] = []
        for kennung in [[:], [neu.id: "491700000001"], [alt.id: "491700000001"],
                        [alt.id: "491700000001", neu.id: "491700000001"]] as [[UUID: String]] {
            stufen.append(von(.whatsapp, kacheln(inbox, konten: [alt, neu], kennung: kennung)))
        }
        for eigene in stufen {
            #expect(eigene.count == 1, "\(eigene.map(\.id))")
            #expect(eigene.first?.hatBeideSeiten == true)
            #expect(Set(eigene.first?.webKontoIDs ?? []) == [alt.id, neu.id])
        }
        // Same tile ID at every step and on the next start: no flapping.
        #expect(Set(stufen.map { $0.first?.id }).count == 1)
        for (id, wert) in [(neu.id, "491700000001")] { inbox.verknuepfeNachKennung(webKonto: id, network: .whatsapp, kontoKennung: wert) }
        #expect(von(.whatsapp, kacheln(inbox, konten: [alt, neu])).map(\.id) == stufen[0].map(\.id))
    }

    @Test func aLinkedCopyWithAContradictingIdentityStandsApart() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let alt = web("whatsapp", "WhatsApp", alter: 0)
        let neu = web("whatsapp", "WhatsApp Web", alter: 10)
        for konto in [alt, neu] {
            inbox.preferences.verknuepfe(webKonto: konto.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "491700000001")
        }
        // Either copy may be the one whose page names another number: that account never shares the login's tile.
        for anderes in [alt, neu] {
            let eigene = von(.whatsapp, kacheln(inbox, konten: [alt, neu], kennung: [anderes.id: "491700000002"]))
            let paar = eigene.first { $0.hatNativ }
            #expect(paar?.webKontoIDs.contains(anderes.id) != true, "\(eigene.map(\.id))")
            #expect(eigene.contains { !$0.hatNativ && $0.webKontoIDs.contains(anderes.id) })
        }
    }

    /// Review R2-2: only a page on one of the service's exact hosts may name the identity.
    @Test func onlyTheServicesOwnHostNamesTheIdentity() {
        let wert = #""491700000001:3@c.us""#
        #expect(DienstKennung.ausWeb(netzwerk: "whatsapp", wert: wert, host: "web.whatsapp.com") == "491700000001")
        for fremd in ["labor.invalid", "web.whatsapp.com.labor.invalid", "whatsapp.com", "labor-web.whatsapp.com", nil] {
            #expect(DienstKennung.ausWeb(netzwerk: "whatsapp", wert: wert, host: fremd) == nil, "\(fremd ?? "-")")
        }
        #expect(DienstKennung.ausWeb(netzwerk: "telegram", wert: #"{"id":1000000001}"#, host: "web.telegram.org.invalid") == nil)
        #expect(DienstKennung.ausWeb(netzwerk: "telegram", wert: #"{"id":1000000001}"#, host: "web.telegram.org") == "1000000001")
    }

    /// LID question: WhatsApp Web keeps the LID apart (`WALid`); should `last-wid-md` ever hold one, it is unknown,
    /// not a contradiction: no second tile, and the hand assignment stays open.
    @Test func aLidIsAnUnknownIdentity() async throws {
        #expect(DienstKennung.ausWeb(netzwerk: "whatsapp", wert: #""123456789012345:3@lid""#) == nil)
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let konto = web("whatsapp", "WhatsApp")
        let lid = DienstKennung.ausWeb(netzwerk: "whatsapp", wert: #""123456789012345:3@lid""#)
        let alle = kacheln(inbox, konten: [konto], kennung: lid.map { [konto.id: $0] } ?? [:])
        #expect(von(.whatsapp, alle).count == 1)
    }

    /// Review R2-3: two Signal numbers that end alike are two accounts.
    @Test func twoSignalNumbersThatEndAlikeAreNoOldAndNewLogin() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.signal, login: "sig-a") + raeume(.signal, login: "sig-b"))
        await antworten(inbox, [.signal: [login(.signal, "sig-a", "+491700005678", abgemeldet: true),
                                          login(.signal, "sig-b", "+491799995678")]])
        #expect(inbox.sichtbareLogins(for: .signal).count == 2)
        #expect(inbox.rooms.filter { $0.loginID == "sig-a" }.count == 2)
        // The same number written another way is the same account.
        let gleich = scratch.inbox()
        gleich.labSeed(rooms: raeume(.signal, login: "sig-a") + raeume(.signal, login: "sig-b"))
        await antworten(gleich, [.signal: [login(.signal, "sig-a", "+49 170 0005678", abgemeldet: true),
                                           login(.signal, "sig-b", "+491700005678")]])
        #expect(gleich.sichtbareLogins(for: .signal).map(\.loginID) == ["sig-b"])
    }

    /// Two starts: the first reads the identity from the page and stores the pair as a link; the second has no page
    /// yet and shows the same tiles (review F3: no flapping between starts).
    @Test func theTilesStayTheSameOverTwoStarts() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "491700000001"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "491700000001", nummer)]])
        let erstes = web("whatsapp", "WhatsApp")
        let zweites = web("whatsapp", "Zweithandy", alter: 10)
        let kennung = [erstes.id: "491700000001", zweites.id: "491700000002"]
        let start1 = von(.whatsapp, kacheln(inbox, konten: [erstes, zweites], kennung: kennung))
        for (id, wert) in kennung { inbox.verknuepfeNachKennung(webKonto: id, network: .whatsapp, kontoKennung: wert) }
        let start2 = von(.whatsapp, kacheln(inbox, konten: [erstes, zweites]))
        #expect(start1.count == 2)
        #expect(start1.map(\.id) == start2.map(\.id))
        #expect(start2.first { $0.hatNativ }?.konto?.id == erstes.id)
        // A separation stays, whatever the page says.
        inbox.preferences.trenne(webKonto: erstes.id, dienst: "whatsapp")
        inbox.verknuepfeNachKennung(webKonto: erstes.id, network: .whatsapp, kontoKennung: "491700000001")
        #expect(inbox.preferences.verknuepfung(webKonto: erstes.id, dienst: "whatsapp") == DienstPaarungRegel.getrennt)
    }

    // MARK: Case 3: the bridge still lists the old login after a new pairing

    @Test func aLoggedOutOldLoginBesideItsNewPairingIsNoSecondTile() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-alt") + raeume(.whatsapp, login: "wa-neu")
                      + raeume(.instagram, login: "ig-alt") + raeume(.instagram, login: "ig-neu"))
        await antworten(inbox, [
            .whatsapp: [login(.whatsapp, "wa-alt", nummer, abgemeldet: true), login(.whatsapp, "wa-neu", nummer)],
            .instagram: [login(.instagram, "ig-alt", "demo_insta", abgemeldet: true), login(.instagram, "ig-neu", "demo_insta")],
        ])
        let alle = kacheln(inbox, konten: [web("whatsapp", "WhatsApp Web"), web("instagram", "Instagram")])
        for (network, neu) in [(Network.whatsapp, "wa-neu"), (.instagram, "ig-neu")] {
            let eigene = von(network, alle)
            #expect(eigene.count == 1, "\(network.rawValue): \(eigene.map(\.id))")
            #expect(eigene.first?.nativ?.loginID == neu)
            #expect(eigene.first?.hatBeideSeiten == true)
            // The old login's chats are the new one's: no chat is lost and none needs a tile of its own.
            #expect(inbox.rooms.filter { $0.network == network }.allSatisfy { $0.loginID == neu })
            #expect(inbox.accountLabel(for: ServiceLoginRef(network: network, loginID: neu)) == nil, "Ein Konto: kein Kontoname")
            // Lab picture 8.11.: the tile counted only the new login's chats, the service row said "alle Konten".
            #expect(inbox.unread(for: ServiceLoginRef(network: network, loginID: neu)) == 4, "Ungelesen beider Logins auf der einen Kachel")
            #expect(inbox.sichtbareLogins(for: network).map(\.loginID) == [neu])
        }
        // Settings still lists the old login, so it can be removed there.
        #expect(inbox.logins(for: .whatsapp).count == 2)
    }

    @Test func aKeptOldLoginTheBridgeNoLongerListsIsNoSecondTile() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-alt"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-alt", nummer)]])
        // New pairing under a new ID: the old login is gone from `whoami`, nothing proves its logout, it is kept.
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-neu", nummer)]])
        #expect(inbox.logins(for: .whatsapp).count == 2, "Der alte Login bleibt erhalten (nichts gelöscht)")
        let eigene = von(.whatsapp, kacheln(inbox, konten: [web("whatsapp", "WhatsApp")]))
        #expect(eigene.count == 1, "WhatsApp: \(eigene.map(\.id))")
        #expect(eigene.first?.nativ?.loginID == "wa-neu")
        #expect(eigene.first?.hatBeideSeiten == true)
    }

    @Test func aLoggedOutLoginOfAnotherAccountKeepsItsTile() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-arbeit") + raeume(.whatsapp, login: "wa-privat"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-arbeit", "Demo Arbeit", abgemeldet: true),
                                            login(.whatsapp, "wa-privat", nummer)]])
        // Another name is another account the service ended: it stays visible, with its own chats.
        #expect(inbox.filterableServiceEntries.filter { $0.network == .whatsapp }.count == 2)
        #expect(inbox.rooms.filter { $0.loginID == "wa-arbeit" }.count == 2)
        // It does not count as active: the web account belongs to the one active login.
        #expect(inbox.loginListeEindeutig("whatsapp"))
    }

    /// The bridge answers in the form of mautrix-go `RespWhoamiLogin`: the state is nested, older bridges flat.
    @Test func theWhoamiStateIsRead() throws {
        let json = #"""
        {"logins":[{"id":"a","name":"x","state":{"state_event":"BAD_CREDENTIALS"}},{"id":"b","state_event":"LOGGED_OUT"},
        {"id":"c","state":{"state_event":"CONNECTED"},"state_event":"CONNECTED"},{"id":"d"}]}
        """#
        let logins = try JSONDecoder().decode(BridgeProvisioningClient.Whoami.self, from: Data(json.utf8)).logins ?? []
        #expect(logins.map(\.istAbgemeldet) == [true, true, false, false])
    }

    // MARK: Review F1: a kept login of another account is never pushed aside

    @Test func aKeptNamelessLoginBesideAnotherAccountKeepsItsTileAndPlace() async throws {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1-U1") + raeume(.slack, login: "T2-U2"))
        await antworten(inbox, [.slack: [login(.slack, "T1-U1", nil), login(.slack, "T2-U2", "Zweites Team")]])
        let eins = RailSlot.login(.slack, "T1-U1").id
        inbox.railLayout.setOrder([eins, "messages", RailSlot.login(.slack, "T2-U2").id])
        // The bridge skips T1 for one answer: it is kept, nothing proves a logout.
        await antworten(inbox, [.slack: [login(.slack, "T2-U2", "Zweites Team")]])
        let erste = try #require(inbox.logins(for: .slack).first { $0.loginID == "T1-U1" })
        #expect(inbox.istInaktiv(erste))
        #expect(inbox.altloginNachfolger(erste) == nil, "ein namenloser gehaltener Login ist kein Altlogin")
        #expect(inbox.rooms.filter { $0.loginID == "T1-U1" }.count == 2, "seine Chats bleiben seine")
        #expect(von(.slack, kacheln(inbox, konten: [])).count == 2)
        inbox.vereinheitlicheSlots(kacheln: kacheln(inbox, konten: []), kontoIDs: [])
        #expect(inbox.railLayout.orderIDs.first == eins, "sein Platz bleibt")
    }

    @Test func aKeptLoginOfAnotherUserIDIsNoOldLoginDespiteTheName() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.messenger, login: "1000000001") + raeume(.messenger, login: "1000000002"))
        await antworten(inbox, [.messenger: [login(.messenger, "1000000001", "Demo")]])
        await antworten(inbox, [.messenger: [login(.messenger, "1000000002", "Demo")]])
        #expect(inbox.sichtbareLogins(for: .messenger).count == 2, "andere Nutzer-ID, anderes Konto")
        #expect(inbox.altloginSlotAbbildung.isEmpty)
    }

    @Test func aLoggedOutNamelessLoginBesideTheOneActiveLoginIsReplaced() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1-alt") + raeume(.slack, login: "T1-neu"))
        await antworten(inbox, [.slack: [login(.slack, "T1-alt", nil, abgemeldet: true), login(.slack, "T1-neu", "Demo Team")]])
        #expect(inbox.sichtbareLogins(for: .slack).map(\.loginID) == ["T1-neu"])
    }

    // MARK: Review F2: a link to the old login belongs to its successor

    @Test func aLinkToTheOldLoginPairsWithItsSuccessorBesideASecondAccount() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1-alt") + raeume(.slack, login: "T1-neu") + raeume(.slack, login: "T2"))
        await antworten(inbox, [.slack: [login(.slack, "T1-alt", "Demo Team", abgemeldet: true),
                                         login(.slack, "T1-neu", "Demo Team"), login(.slack, "T2", "Zweites Team")]])
        let konto = web("slack", "Slack")
        inbox.preferences.verknuepfe(webKonto: konto.id, dienst: "slack", netzwerk: "slack", loginID: "T1-alt")
        let eigene = von(.slack, kacheln(inbox, konten: [konto]))
        #expect(eigene.count == 2, "\(eigene.map(\.id))")
        #expect(eigene.first { $0.konto?.id == konto.id }?.nativ?.loginID == "T1-neu")
        // Nothing stored changed: the link still names the old login.
        #expect(inbox.preferences.verknuepfung(webKonto: konto.id, dienst: "slack") == "slack/T1-alt")
    }

    @Test func aLinkToALoggedOutLoginOfAnotherAccountStaysWithIt() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1") + raeume(.slack, login: "T2"))
        await antworten(inbox, [.slack: [login(.slack, "T1", "Erstes Team", abgemeldet: true), login(.slack, "T2", "Zweites Team")]])
        let konto = web("slack", "Slack")
        inbox.preferences.verknuepfe(webKonto: konto.id, dienst: "slack", netzwerk: "slack", loginID: "T1")
        let eigene = von(.slack, kacheln(inbox, konten: [konto]))
        #expect(eigene.first { $0.konto?.id == konto.id }?.nativ?.loginID == "T1")
        #expect(eigene.count == 2)
    }

    // MARK: Review F4 and the rail through the start path

    /// A restart before the bridge answered: the kept old login comes back from the stored state together with its
    /// successor, so the old login is no tile for a moment.
    @Test func aRestartBeforeTheFirstAnswerShowsTheSuccessorAtOnce() async {
        let erste = scratch.inbox()
        erste.labSeed(rooms: raeume(.slack, login: "T1-alt"))
        await antworten(erste, [.slack: [login(.slack, "T1-alt", "Demo Team")]])
        await antworten(erste, [.slack: [login(.slack, "T1-neu", "Demo Team")]])
        #expect(erste.sichtbareLogins(for: .slack).map(\.loginID) == ["T1-neu"])

        let zweite = scratch.inbox() // same defaults: the stored state of the first run
        #expect(zweite.logins(for: .slack).map(\.loginID).sorted() == ["T1-alt", "T1-neu"])
        #expect(zweite.sichtbareLogins(for: .slack).map(\.loginID) == ["T1-neu"])
        #expect(zweite.altloginSlotAbbildung.isEmpty, "ein gehaltener Login zieht nicht dauerhaft um")
    }

    @Test func theOldLoginsSlotHandsItsPlaceToTheNewOneOnTheStartPath() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.slack, login: "T1-alt") + raeume(.slack, login: "T1-neu"))
        let alt = RailSlot.login(.slack, "T1-alt").id
        let neu = RailSlot.login(.slack, "T1-neu").id
        inbox.railLayout.setOrder(["service:signal", alt, "messages", neu])
        await antworten(inbox, [.slack: [login(.slack, "T1-alt", "Demo Team", abgemeldet: true), login(.slack, "T1-neu", "Demo Team")]])
        let konto = web("slack", "Slack")
        for _ in 0..<2 { // twice: the path is idempotent
            inbox.vereinheitlicheSlots(kacheln: kacheln(inbox, konten: [konto]), kontoIDs: [konto.id])
        }
        #expect(inbox.railLayout.orderIDs.filter { $0.hasPrefix("service:slack") } == [neu])
        #expect(inbox.railLayout.orderIDs.firstIndex(of: neu) == 1, "Die Kachel übernimmt den Platz des alten Logins")
    }

    // MARK: Diagnosis

    @Test func theDiagnosisTellsTheCasesApartWithNumbersOnly() async {
        let inbox = scratch.inbox()
        inbox.labSeed(rooms: raeume(.whatsapp, login: "wa-alt") + raeume(.whatsapp, login: "wa-neu"))
        await antworten(inbox, [.whatsapp: [login(.whatsapp, "wa-alt", nummer, abgemeldet: true), login(.whatsapp, "wa-neu", nummer)]])
        let benannt = web("whatsapp", "Demo Handy")
        let weg = web("whatsapp", "WhatsApp", alter: 10)
        inbox.preferences.verknuepfe(webKonto: weg.id, dienst: "whatsapp", netzwerk: "whatsapp", loginID: "wa-weg")
        let konten = [benannt, weg]
        let text = DienstDiagnose.text(inbox: inbox, konten: konten, kacheln: kacheln(inbox, konten: konten),
                                       webKennung: [benannt.id: "491700000001"])
        #expect(text.contains("whatsapp Logins: aktiv 1, abgemeldet 1, ohne Bridge-Eintrag 0, ersetzt 1, Eintraege 1 (ohne Login 0), eindeutig ja, Kennung bekannt 0"),
                "\(text)")
        #expect(text.contains("whatsapp Web: benannt 1, verknuepft 0, verknuepft ohne Login 1, anderes Konto 0, getrennt 0, Kennung bekannt 1, ohne Kachel 0"), "\(text)")
        for geheim in ["wa-alt", "wa-neu", "wa-weg", "Demo Handy", "0001", "4917", benannt.id.uuidString] {
            #expect(!text.contains(geheim), "kein Name, keine ID: \(geheim)")
        }
    }
}

private final class DiensteDoppeltScratch {
    let name = Testsuite.name("dienste-doppelt")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-dd-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
