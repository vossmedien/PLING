import Foundation
import Testing
@testable import MNCore

/// User report 4.11.2026 on build 1086: many duplicate services on the Mac, several of them without chats. Exactly one
/// tile per account, and better a visible separate tile than a wrong merge: only web accounts linked to the same login
/// are copies of one account, and a web account pairs with a login by the rule only when the service has one login.
/// Invented accounts only.
@Suite struct DienstDatenbasisTests {
    private func nativ(_ login: String, _ netzwerk: String = "whatsapp", name: String? = nil) -> DienstKonto {
        DienstKonto(seite: .nativ, netzwerk: netzwerk, kennung: login, name: name)
    }

    private func web(_ id: String, _ netzwerk: String = "whatsapp", name: String? = nil,
                     verknuepft: String? = nil) -> DienstKonto {
        DienstKonto(seite: .web, netzwerk: netzwerk, kennung: id, name: name, verknuepft: verknuepft)
    }

    private let einLogin: (String) -> Bool = { _ in true }

    @Test func copiesLinkedToOneLoginAreOneTile() {
        // Build 1086 stored a new web account per "Im Web anmelden", each linked to the tile's login.
        let link = "whatsapp/wa-1"
        let kacheln = DienstPaarungRegel.kacheln([
            DienstKonto(seite: .nativ, netzwerk: "whatsapp", kennung: "wa-1", verknuepft: link),
            web("alt", verknuepft: link), web("mittel", verknuepft: link), web("neu", verknuepft: link),
            web("tg", "telegram"),
        ], eindeutig: einLogin)
        #expect(kacheln.count == 2)
        let whatsapp = kacheln.first { $0.netzwerk == "whatsapp" }
        #expect(whatsapp?.nativ?.kennung == "wa-1")
        #expect(whatsapp?.web?.kennung == "neu", "Die neueste Kopie führt")
        #expect(Set(whatsapp?.weitereWeb.map(\.kennung) ?? []) == ["alt", "mittel"])
    }

    // F2-1: "Im Web anmelden" on login A and then on login B gives two web accounts, one per login.
    @Test func webAccountsLinkedToTwoLoginsStayOnTheirOwnTiles() {
        let kacheln = DienstPaarungRegel.kacheln([
            DienstKonto(seite: .nativ, netzwerk: "whatsapp", kennung: "wa-1", name: "…0001", verknuepft: "whatsapp/wa-1"),
            DienstKonto(seite: .nativ, netzwerk: "whatsapp", kennung: "wa-2", name: "…0002", verknuepft: "whatsapp/wa-2"),
            web("web-a", verknuepft: "whatsapp/wa-1"),
            web("web-b", verknuepft: "whatsapp/wa-2"),
        ], eindeutig: { _ in false })
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "wa-1" }?.web?.kennung == "web-a")
        #expect(kacheln.first { $0.nativ?.kennung == "wa-2" }?.web?.kennung == "web-b")
        #expect(kacheln.allSatisfy { $0.weitereWeb.isEmpty }, "Keine Web-Sitzung wird Kopie eines anderen Logins")
    }

    // F2-2: an equal default name proves nothing. Two Slack workspaces or two Mattermost servers are two accounts.
    @Test func webAccountsWithTheDefaultNameStaySeparate() {
        let kacheln = DienstPaarungRegel.kacheln([
            web("ws-1", "slack"), web("ws-2", "slack"),
            web("mm-1", "web:mattermost"), web("mm-2", "web:mattermost"),
            web("wa-telefon-1"), web("wa-telefon-2"),
        ], eindeutig: einLogin)
        #expect(kacheln.count == 6)
        #expect(kacheln.allSatisfy { $0.weitereWeb.isEmpty })
    }

    // F2-3: with several logins nobody knows which phone the web session belongs to. No guess, no jumping.
    @Test func anUnnamedWebAccountIsNotGuessedOntoOneOfSeveralLogins() {
        let beide = [nativ("wa-1", name: "+49 170 0000001"), nativ("wa-2", name: "+49 170 0000002"), web("web")]
        let kacheln = DienstPaarungRegel.kacheln(beide, eindeutig: { _ in false })
        #expect(kacheln.count == 3)
        #expect(kacheln.allSatisfy { !$0.hatBeideSeiten })
        // The login list says two logins, only one has chats so far: still no pairing, and none once both have.
        let nurEiner = DienstPaarungRegel.kacheln([nativ("wa-2", name: "+49 170 0000002"), web("web")],
                                                  eindeutig: { _ in false })
        #expect(nurEiner.allSatisfy { !$0.hatBeideSeiten })
    }

    @Test func theOneLoginOfAServicePairsAnUnnamedWebAccount() {
        let kacheln = DienstPaarungRegel.kacheln([nativ(""), nativ("wa-1", name: "Arbeit"), web("web")], eindeutig: einLogin)
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "wa-1" }?.web?.kennung == "web")
        // The pair follows the login list: with a second login it splits again, nothing stays from the guess.
        let spaeter = DienstPaarungRegel.kacheln([nativ("wa-1", name: "Arbeit"), nativ("wa-2", name: "Privat"), web("web")],
                                                 eindeutig: { _ in false })
        #expect(spaeter.allSatisfy { !$0.hatBeideSeiten })
    }

    // Re-review R-2, case H, replaced by the user rule of 8.11.2026: one tile per service and real account. The web
    // account the user called "Arbeit" beside the only active login is that login's web side; only "Verknüpfung
    // trennen" keeps it apart.
    @Test func aNamedWebAccountJoinsTheOnlyLogin() {
        let kacheln = DienstPaarungRegel.kacheln([nativ("wa-1"), web("web", name: "Arbeit")], eindeutig: einLogin)
        #expect(kacheln.count == 1)
        #expect(kacheln[0].hatBeideSeiten && !kacheln[0].paarungBelegt)
        let getrennt = DienstPaarungRegel.kacheln([nativ("wa-1"), web("web", name: "Arbeit", verknuepft: DienstPaarungRegel.getrennt)],
                                                  eindeutig: einLogin)
        #expect(getrennt.count == 2)
        // A matching name still pairs.
        let gleich = DienstPaarungRegel.kacheln([nativ("wa-1", name: "Arbeit"), web("web", name: "arbeit")],
                                                eindeutig: einLogin)
        #expect(gleich.count == 1 && gleich[0].hatBeideSeiten)
    }

    @Test func aNamedWebAccountStillKeepsItsOwnTile() {
        let kacheln = DienstPaarungRegel.kacheln([nativ("wa-1", name: "Arbeit"), nativ("wa-2", name: "Privat"),
                                                  web("web", name: "Verein")])
        #expect(kacheln.count == 3)
        #expect(kacheln.allSatisfy { !$0.hatBeideSeiten })
    }

    @Test func aSeparatedWebAccountIsNeitherMergedNorPaired() {
        let kacheln = DienstPaarungRegel.kacheln([nativ("wa-1"), web("weg", verknuepft: DienstPaarungRegel.getrennt),
                                                  web("neu")], eindeutig: einLogin)
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "wa-1" }?.web?.kennung == "neu")
        #expect(kacheln.contains { $0.nativ == nil && $0.web?.kennung == "weg" && $0.weitereWeb.isEmpty })
    }
}
