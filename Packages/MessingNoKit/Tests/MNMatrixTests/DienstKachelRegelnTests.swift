import Foundation
import MNCore
import Testing
import MNTestSupport
@testable import MNMatrix

/// Counters, slot moves, hand-made links and the three remove choices of one tile.
@MainActor
@Suite struct DienstKachelRegelnTests {
    private let scratch = RegelnScratch()

    private func konto(_ name: String, _ host: String = "www.instagram.com") -> Account {
        Account(serviceID: "custom", displayName: name, url: URL(string: "https://\(host)/"))
    }

    private func paar(_ web: Account, login: String = "ig-1") -> DienstEintrag {
        DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .instagram, loginID: login)], konten: [web],
                            eindeutig: { _ in true })[0]
    }

    /// A pair with a proof: the account name equals the login's name. Only such a pair may move the web slot.
    private func paarBelegt(_ web: Account, login: String = "ig-1") -> DienstEintrag {
        DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .instagram, loginID: login)], konten: [web],
                            nativName: { _ in "Arbeit" }, eindeutig: { _ in false })[0]
    }

    // MARK: Unread

    // #78: a tile with chats counts its chats. The page's own counter also holds what the app cannot read away.
    @Test func aPairedTileCountsItsChatsOnly() {
        let web = konto("Instagram Web")
        let kachel = paar(web)
        let summe = kachel.ungelesen(nativ: { _ in 3 }, web: { $0 == web.id ? 4 : 0 })
        #expect(summe == 3)
        #expect(paar(web).ungelesen(nativ: { _ in 0 }, web: { _ in 4 }) == 0)
    }

    // F2-2: a copy that rides on a tile still brings its counter, on a tile that has only web pages.
    @Test func aWebTileCountsTheUnreadOfItsCopies() {
        let alt = konto("Instagram Web"), neu = konto("Instagram Web")
        let kachel = DienstEintrag(id: RailSlot.account(neu.id).id, dienstSchluessel: "instagram", network: .instagram,
                                   konto: neu, weitereKonten: [alt])
        #expect(kachel.ungelesen(nativ: { _ in 1 }, web: { $0 == alt.id ? 5 : 2 }) == 7)
        let ordner = DienstKachelRegeln.ordnerUngelesen(slotIDs: [kachel.id], kacheln: [kachel], nativ: { _ in 0 },
                                                        web: { $0 == alt.id ? 5 : 2 })
        #expect(ordner == 7)
    }

    // With a native side the copies are as silent as the leading page.
    @Test func aPairedTileIgnoresTheCountersOfItsCopies() {
        let alt = konto("Instagram Web"), neu = konto("Instagram Web")
        let kachel = DienstEintrag(id: "service:instagram:ig-1", dienstSchluessel: "instagram", network: .instagram,
                                   nativ: ServiceLoginRef(network: .instagram, loginID: "ig-1"), konto: neu,
                                   weitereKonten: [alt])
        #expect(kachel.ungelesen(nativ: { _ in 1 }, web: { $0 == alt.id ? 5 : 2 }) == 1)
        #expect(DienstKachelRegeln.webOhneZaehler([kachel]) == [alt.id, neu.id])
        let ordner = DienstKachelRegeln.ordnerUngelesen(slotIDs: [kachel.id], kacheln: [kachel], nativ: { _ in 1 },
                                                        web: { $0 == alt.id ? 5 : 2 })
        #expect(ordner == 1)
    }

    @Test func aFolderLeavesOutTheWebCounterOfItsPairedTile() {
        let web = konto("Instagram Web")
        let kachel = paar(web)
        let summe = DienstKachelRegeln.ordnerUngelesen(
            slotIDs: [kachel.id, "service:whatsapp"], kacheln: [kachel],
            nativ: { $0.count * 10 }, web: { $0 == web.id ? 4 : 0 })
        #expect(summe == 20)
    }

    // The web slot of a pair may still stand in a folder (a pair the rule only assumed keeps it). It adds nothing,
    // with or without its tile in the same folder.
    @Test func aStaleWebSlotOfAPairedTileCountsNothingInAFolder() {
        let web = konto("Instagram Web")
        let kachel = paar(web)
        let beide = DienstKachelRegeln.ordnerUngelesen(
            slotIDs: [kachel.id, RailSlot.account(web.id).id], kacheln: [kachel],
            nativ: { _ in 0 }, web: { _ in 4 })
        #expect(beide == 0)
        let nurWebSlot = DienstKachelRegeln.ordnerUngelesen(
            slotIDs: [RailSlot.account(web.id).id], kacheln: [kachel], nativ: { _ in 0 }, web: { _ in 4 })
        #expect(nurWebSlot == 0)
    }

    @Test func aFolderStillSumsItsWebOnlyTiles() {
        let web = konto("Teams", "teams.microsoft.com")
        let kachel = DienstKacheln.bauen(eintraege: [], konten: [web])[0]
        let summe = DienstKachelRegeln.ordnerUngelesen(
            slotIDs: [kachel.id, "service:whatsapp"], kacheln: [kachel],
            nativ: { $0.count * 10 }, web: { $0 == web.id ? 4 : 0 })
        #expect(summe == 14)
    }

    // MARK: Slots in both directions

    @Test func mergingMovesTheWebSlotOntoTheLoginSlotAndSplittingMovesItBack() {
        let web = konto("Arbeit")
        let kachel = paarBelegt(web)
        #expect(kachel.paarungBelegt, "gleicher Kontoname belegt das Paar")
        let alt = RailSlot.account(web.id).id
        let ordner = UUID()
        let defaults = scratch.defaults
        defaults.set("service:whatsapp,\(alt),service:telegram", forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(ordner.uuidString)","name":"Chats","slotIDs":["\#(alt)","service:telegram"]}]"#,
                     forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)

        let hin = DienstKachelRegeln.zusammenfuehrung([kachel])
        #expect(hin == [alt: kachel.id])
        layout.migrateSlots { hin[$0] ?? $0 }
        #expect(layout.folders.first?.slotIDs == [kachel.id, "service:telegram"])
        layout.migrateSlots { hin[$0] ?? $0 }   // idempotent
        #expect(layout.folders.first?.slotIDs == [kachel.id, "service:telegram"])

        // Only the native side leaves: the web tile keeps the place and the folder of the pair.
        let plan = DienstEntfernenPlan.bauen(.nativ, kachel: kachel, nativEntfernbar: true)
        layout.migrateSlots { plan.slotAbbildung[$0] ?? $0 }
        #expect(layout.folders.first?.slotIDs == [alt, "service:telegram"])
        #expect(layout.orderIDs.filter { !$0.hasPrefix("folder:") }.first == "service:whatsapp")
        #expect(Set(layout.folders.flatMap(\.slotIDs)).count == layout.folders.flatMap(\.slotIDs).count)
    }

    // Review N-1: a pair the rule only assumed (one unnamed web account, one login) still shows one tile, but its
    // slot must not move onto the login. When a second login splits the tile later, the web tile keeps its place.
    @Test func aGuessedPairDoesNotMoveTheWebSlot() {
        let web = konto("Instagram Web")
        let geraten = paar(web)
        #expect(geraten.hatBeideSeiten, "die Kachel zeigt weiter eine Seite")
        #expect(!geraten.paarungBelegt, "ohne Verknüpfung und ohne gleichen Namen ist das Paar nur vermutet")
        let alt = RailSlot.account(web.id).id
        #expect(DienstKachelRegeln.zusammenfuehrung([geraten]).isEmpty, "kein Slot zieht auf die Login-Kachel")

        // The place of the web tile stays where it is, even when a second login splits the guess.
        let defaults = scratch.defaults
        defaults.set("service:whatsapp,\(alt),service:telegram", forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        layout.migrateSlots { DienstKachelRegeln.zusammenfuehrung([geraten])[$0] ?? $0 }
        #expect(layout.orderIDs == ["service:whatsapp", alt, "service:telegram"])

        let geteilt = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-1"), ServiceLoginRef(network: .instagram, loginID: "ig-2")],
            konten: [web], nativName: { eintrag in "\(eintrag.loginID ?? "")" }, eindeutig: { _ in false })
        #expect(geteilt.count == 3, "die Web-Kachel steht wieder allein neben den beiden Logins")
        #expect(DienstKachelRegeln.zusammenfuehrung(geteilt).isEmpty)
        layout.migrateSlots { DienstKachelRegeln.zusammenfuehrung(geteilt)[$0] ?? $0 }
        #expect(layout.orderIDs == ["service:whatsapp", alt, "service:telegram"], "die Web-Kachel behält ihren Platz")
    }

    // MARK: The three remove choices

    @Test func removingOnlyTheWebSideLeavesTheLoginAndItsSlot() {
        let web = konto("Instagram Web")
        let plan = DienstEntfernenPlan.bauen(.web, kachel: paar(web), nativEntfernbar: true)
        #expect(plan.webKonto == web.id)
        #expect(plan.login == nil && !plan.ganzerDienst && plan.slotAbbildung.isEmpty)
    }

    @Test func removingOnlyTheNativeSideLeavesTheWebAccount() {
        let web = konto("Instagram Web")
        let plan = DienstEntfernenPlan.bauen(.nativ, kachel: paar(web), nativEntfernbar: true)
        #expect(plan.webKonto == nil)
        #expect(plan.login == ServiceLoginRef(network: .instagram, loginID: "ig-1"))
        #expect(plan.slotAbbildung.values.first == RailSlot.account(web.id).id)
    }

    @Test func removingBothTouchesBothAndMovesNothing() {
        let web = konto("Instagram Web")
        let plan = DienstEntfernenPlan.bauen(.beides, kachel: paar(web), nativEntfernbar: true)
        #expect(plan.webKonto == web.id)
        #expect(plan.login?.loginID == "ig-1")
        #expect(plan.slotAbbildung.isEmpty)
    }

    @Test func aLoginlessRemainderIsNeverEndedAsAWholeService() {
        let kachel = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .telegram)], konten: [])[0]
        let plan = DienstEntfernenPlan.bauen(.nativ, kachel: kachel, nativEntfernbar: false)
        #expect(plan.login == nil && !plan.ganzerDienst)
        #expect(DienstEntfernenPlan.bauen(.nativ, kachel: kachel, nativEntfernbar: true).ganzerDienst)
    }

    /// Ending the native side only hides its chats; leaving them is a separate choice and never touches the web side.
    @Test func deletingTheNativeChatsIsItsOwnChoice() {
        let web = konto("Instagram Web")
        #expect(!DienstEntfernenPlan.bauen(.nativ, kachel: paar(web), nativEntfernbar: true).datenLoeschen)
        let loeschen = DienstEntfernenPlan.bauen(.nativ, kachel: paar(web), nativEntfernbar: true, datenLoeschen: true)
        #expect(loeschen.datenLoeschen)
        #expect(loeschen.login?.loginID == "ig-1")
        #expect(loeschen.webKonto == nil)
        // A web-only removal has no native side to delete.
        #expect(!DienstEntfernenPlan.bauen(.web, kachel: paar(web), nativEntfernbar: true, datenLoeschen: true).datenLoeschen)
        let telegram = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .telegram)], konten: [])[0]
        let ganz = DienstEntfernenPlan.bauen(.nativ, kachel: telegram, nativEntfernbar: true, datenLoeschen: true)
        #expect(ganz.ganzerDienst && ganz.datenLoeschen)
    }

    // MARK: Links by hand

    @Test func aLinkPairsDifferentlyNamedAccountsAndASeparationHoldsThemApart() {
        let a = konto("Arbeit"), b = konto("Privat")
        let eintraege = [ServiceLoginRef(network: .instagram, loginID: "ig-1"),
                         ServiceLoginRef(network: .instagram, loginID: "ig-2")]
        let prefs = InboxPreferences(defaults: scratch.defaults)
        prefs.verknuepfe(webKonto: b.id, dienst: "instagram", netzwerk: "instagram", loginID: "ig-1")
        func bauen() -> [DienstEintrag] {
            DienstKacheln.bauen(eintraege: eintraege, konten: [a, b], verknuepft: prefs.paarungsVerknuepfungen,
                                nativName: { $0.loginID == "ig-1" ? "arbeit-name" : "privat-name" })
        }
        #expect(bauen().first { $0.nativ?.loginID == "ig-1" }?.konto?.id == b.id)
        // The second pair is no guess either: with two logins it waits for a link of its own (review F2-3).
        #expect(bauen().first { $0.nativ?.loginID == "ig-2" }?.konto == nil)
        #expect(bauen().filter(\.hatBeideSeiten).count == 1)

        // Separating: the web account stays alone even though it would pair by being the only candidate.
        let allein = konto("Allein")
        let prefs2 = InboxPreferences(defaults: scratch.defaults)
        prefs2.trenne(webKonto: allein.id, dienst: "instagram")
        let kacheln = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-9")],
                                          konten: [allein], verknuepft: prefs2.paarungsVerknuepfungen,
                                          eindeutig: { _ in true })
        #expect(kacheln.count == 2)
        #expect(kacheln.allSatisfy { !$0.hatBeideSeiten })
    }

    @Test func aLinkOfferListsOnlyTheOtherUnpairedSide() {
        let web = konto("Web")
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-1"), ServiceLoginRef(network: .instagram, loginID: "ig-2")],
            konten: [web], nativName: { $0.loginID })
        let webKachel = kacheln.first { $0.konto != nil && !$0.hatNativ }!
        let angebot = DienstKachelRegeln.verknuepfbar(mit: webKachel, in: kacheln)
        #expect(angebot.count == 2 && angebot.allSatisfy { $0.hatNativ && !$0.hatWeb })
        #expect(DienstKachelRegeln.verknuepfbar(mit: angebot[0], in: kacheln).map(\.id) == [webKachel.id])
        let paarKachel = paar(konto("Instagram Web"))
        #expect(DienstKachelRegeln.verknuepfbar(mit: paarKachel, in: [paarKachel]).isEmpty)
    }

    @Test func signingALoginOutDropsItsLinkButKeepsSeparations() {
        let a = UUID(), b = UUID()
        let prefs = InboxPreferences(defaults: scratch.defaults)
        prefs.verknuepfe(webKonto: a, dienst: "instagram", netzwerk: "instagram", loginID: "ig-1")
        prefs.verknuepfe(webKonto: b, dienst: "instagram", netzwerk: "instagram", loginID: "ig-2")
        prefs.trenne(webKonto: UUID(), dienst: "instagram")
        prefs.entferneVerknuepfungen(netzwerk: "instagram", loginID: "ig-1")
        #expect(prefs.verknuepfung(webKonto: a, dienst: "instagram") == nil)
        #expect(prefs.verknuepfung(webKonto: b, dienst: "instagram") == "instagram/ig-2")
        #expect(prefs.dienstVerknuepfungen.values.contains(DienstPaarungRegel.getrennt))
    }

    // MARK: "Nativ verbinden"

    @Test func aCancelledConnectDropsItsNoteAndASuccessfulOneKeepsIt() {
        let note = NativVormerkung(konto: UUID(), dienst: "instagram", network: .instagram, bekannteLogins: ["ig-1"])
        #expect(note.nachDialog(erfolgreich: false) == nil)
        #expect(note.nachDialog(erfolgreich: true) == note)
    }

    @Test func theLoginThatAppearsAfterConnectingIsTheNewOne() {
        let alt = BridgeLogin(network: .instagram, loginID: "ig-1", remoteName: "a")
        let neu = BridgeLogin(network: .instagram, loginID: "ig-2", remoteName: "b")
        #expect(DienstKachelRegeln.neuesLogin(vorher: ["ig-1"], jetzt: [alt])  == nil)
        #expect(DienstKachelRegeln.neuesLogin(vorher: ["ig-1"], jetzt: [alt, neu])?.loginID == "ig-2")
        #expect(DienstKachelRegeln.neuesLogin(vorher: [], jetzt: [alt, neu]) == nil)  // ambiguous: not guessed
    }

    // MARK: Row names

    /// Build 1824: next to the login rows "Backseed - …" a web-only Slack account read as "Slack", so the state of
    /// the Backseed row's web account seemed to belong to it. A web tile names its account.
    @Test func aWebTileOfAServiceWithSeveralAccountsNamesItsAccount() {
        let web = Account(serviceID: "slack", displayName: "Amyla")
        #expect(DienstKacheln.webName(web) == "Amyla")
        #expect(DienstKachelRegeln.zeilenName(dienst: "Slack", mehrere: true, nativ: nil, web: "Amyla") == "Amyla")
    }

    @Test func aSingleTileStaysTheServiceAndABridgeRowStaysItsLogin() {
        #expect(DienstKachelRegeln.zeilenName(dienst: "Slack", mehrere: false, nativ: nil, web: "Amyla") == "Slack")
        #expect(DienstKachelRegeln.zeilenName(dienst: "Slack", mehrere: true, nativ: "Backseed - …", web: "Slack Web")
                == "Backseed - …")
        // An account that was never renamed keeps the app's own name for it.
        let standard = Account(serviceID: "slack", displayName: "Slack Web")
        #expect(DienstKacheln.webName(standard) == "Slack Web")
        #expect(DienstKachelRegeln.zeilenName(dienst: "Slack", mehrere: true, nativ: nil, web: "Slack Web") == "Slack Web")
    }
}

private final class RegelnScratch {
    let name = Testsuite.name("messingno.regeln")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }
}
