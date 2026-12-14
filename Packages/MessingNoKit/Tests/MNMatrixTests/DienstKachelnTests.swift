import Foundation
import MNCore
import Testing
import MNTestSupport
@testable import MNMatrix

/// One tile per service account: the pairing builder, the rail migration and the standard-view setting.
@MainActor
@Suite struct DienstKachelnTests {
    private let scratch = KachelScratch()

    private func account(_ serviceID: String, _ name: String, host: String? = nil) -> Account {
        Account(serviceID: serviceID, displayName: name, url: host.flatMap { URL(string: "https://\($0)/") })
    }

    @Test func aWebAccountOfTheSameServiceSharesTheNativeTile() {
        let eintraege = [ServiceLoginRef(network: .instagram, loginID: "ig-1")]
        let kacheln = DienstKacheln.bauen(eintraege: eintraege,
                                          konten: [account("instagram", "Instagram Web", host: "www.instagram.com")],
                                          eindeutig: { _ in true })
        #expect(kacheln.count == 1)
        #expect(kacheln[0].hatNativ)
        #expect(kacheln[0].hatWeb)
        #expect(kacheln[0].id == "service:instagram:ig-1")
    }

    @Test func aCustomAccountWithAnInstagramAddressIsStillInstagram() {
        // Exactly the reported case: the user added Instagram as "Eigene Webseite", the bridge login exists.
        let kacheln = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-1")],
                                          konten: [account("custom", "Instagram Web", host: "www.instagram.com")],
                                          eindeutig: { _ in true })
        #expect(kacheln.count == 1)
        #expect(kacheln[0].hatWeb)
        #expect(kacheln[0].konto?.displayName == "Instagram Web")
    }

    @Test func aWebOnlyServiceKeepsItsOwnTile() {
        let kacheln = DienstKacheln.bauen(eintraege: [], konten: [account("teams", "Teams (Web)")])
        #expect(kacheln.count == 1)
        #expect(!kacheln[0].hatNativ)
        #expect(kacheln[0].konto?.displayName == "Teams (Web)")
    }

    @Test func aNativeOnlyServiceKeepsItsTile() {
        let kacheln = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .telegram, loginID: "tg-1")], konten: [])
        #expect(kacheln.count == 1)
        #expect(kacheln[0].hatNativ)
        #expect(!kacheln[0].hatWeb)
    }

    @Test func aSecondWebAccountOfOneServiceStaysVisible() {
        // Two Instagram accounts: the unpaired one must not vanish behind the paired one.
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-arbeit")],
            konten: [account("instagram", "Arbeit", host: "www.instagram.com"),
                     account("custom", "Privat", host: "www.instagram.com")],
            nativName: { _ in "Arbeit" })
        #expect(kacheln.filter { $0.network == .instagram }.count == 2)
        #expect(kacheln.contains { $0.hatNativ && $0.hatWeb })
        #expect(kacheln.contains { !$0.hatNativ && $0.hatWeb })
    }

    @Test func aWebAccountPairsWithTheLoginBesideALegacyEntry() {
        // A login-less legacy entry (rooms no bridge fact claims) sits next to the only login: those chats are that
        // login's (user report 9.11.2026), so there is one tile, and the web account belongs to it.
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-1"),
                        ServiceLoginRef(network: .instagram)],
            konten: [account("custom", "Instagram Web", host: "www.instagram.com")],
            nativName: { $0.loginID == nil ? nil : "vossmedien" },
            eindeutig: { _ in true })
        #expect(kacheln.count == 1)
        #expect(kacheln.contains { $0.nativ?.loginID == "ig-1" && $0.hatWeb })
    }

    @Test func aLinkKeepsThePairWhenASecondWebAccountArrives() {
        let erstes = account("instagram", "Instagram Web", host: "www.instagram.com")
        let zweites = account("instagram", "Zweites Web", host: "www.instagram.com")
        let link = "instagram/ig-1"
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram, loginID: "ig-1")],
            konten: [erstes, zweites],
            verknuepft: ["web:instagram:\(erstes.id.uuidString)": link,
                         "nativ:instagram:ig-1": link],
            nativName: { _ in "vossmedien" })
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.loginID == "ig-1" }?.konto?.id == erstes.id)
        #expect(kacheln.contains { $0.nativ == nil && $0.konto?.id == zweites.id })
    }

    @Test func aLinkPairsTheLoginlessEntryWithItsWebAccount() {
        let erstes = account("instagram", "Instagram Web", host: "www.instagram.com")
        let zweites = account("instagram", "Zweites", host: "www.instagram.com")
        let kacheln = DienstKacheln.bauen(
            eintraege: [ServiceLoginRef(network: .instagram)],
            konten: [erstes, zweites],
            verknuepft: ["web:instagram:\(erstes.id.uuidString)": "instagram/",
                         "nativ:instagram:": "instagram/"])
        #expect(kacheln.count == 2)
        #expect(kacheln.contains { $0.nativ != nil && $0.konto?.id == erstes.id })
        #expect(kacheln.contains { $0.nativ == nil && $0.konto?.id == zweites.id })
    }

    @Test func theAccountNameIsOnlyShownWithSeveralAccounts() {
        let eine = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1")], konten: [])
        #expect(!eine.zeigtKontonamen(eine.first))

        let zwei = DienstKacheln.bauen(eintraege: [ServiceLoginRef(network: .whatsapp, loginID: "wa-1"),
                                                   ServiceLoginRef(network: .whatsapp, loginID: "wa-2")], konten: [])
        #expect(zwei.zeigtKontonamen(zwei.first))
    }

    @Test func mergingASlotIntoItsServiceIsLosslessAndIdempotent() {
        let defaults = scratch.defaults
        let alt = "account:11111111-1111-1111-1111-111111111111"
        let neu = "service:instagram:ig-1"
        let ordner = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        defaults.set("\(alt),service:whatsapp,\(neu)", forKey: RailLayout.orderKey)
        // Two members: a one-service folder is dissolved by the shared rail rules, which is not what this test is
        // about. The merge has to keep the surviving membership, not drop it.
        defaults.set(#"[{"id":"\#(ordner.uuidString)","name":"Sozial","slotIDs":["\#(alt)","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)

        layout.migrateSlots { $0 == alt ? neu : $0 }
        // The folder owns a marker of its own in the order; the slots themselves must keep their places.
        #expect(layout.orderIDs.filter { !$0.hasPrefix("folder:") } == [neu, "service:whatsapp"])
        #expect(layout.folders.first?.slotIDs == [neu, "service:whatsapp"])

        // The same mapping again changes nothing.
        let vorher = layout.orderIDs
        layout.migrateSlots { $0 == alt ? neu : $0 }
        #expect(layout.orderIDs == vorher)
        #expect(layout.folders.first?.slotIDs == [neu, "service:whatsapp"])
        #expect(Set(layout.folders.flatMap(\.slotIDs)).count == layout.folders.flatMap(\.slotIDs).count)
    }

    @Test func theStandardViewSurvivesARestartAndFallsBackToTheService() {
        let defaults = scratch.defaults
        let erste = InboxPreferences(defaults: defaults, key: "messingno.test.dienstansicht")
        #expect(erste.gewaehlteDienstAnsicht(netzwerk: "instagram") == nil)
        erste.setzeDienstAnsicht(.web, netzwerk: "instagram")

        let zweite = InboxPreferences(defaults: defaults, key: "messingno.test.dienstansicht")
        #expect(zweite.dienstAnsicht(netzwerk: "instagram") == .web)
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram") == .web)
        // A second account of the service follows the service until it gets its own choice.
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram", loginID: "ig-2") == .web)
        zweite.setzeDienstAnsicht(.chat, netzwerk: "instagram", loginID: "ig-2")
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram", loginID: "ig-2") == .chat)
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram") == .web)
    }

    /// Regression 5.11.: the Chat|Web switch in the head stores the same per-login key the settings picker reads, so the
    /// choice survives opening other services, a restart and a second login of the same service.
    @Test func aHeadSwitchChoiceHoldsPerLoginAcrossOtherServicesAndRestart() {
        let defaults = scratch.defaults
        let erste = InboxPreferences(defaults: defaults, key: "messingno.test.kopfwechsel")
        erste.setzeDienstAnsicht(.web, netzwerk: "instagram", loginID: "ig-1")
        // Another service is visited and chosen; nothing of that touches the first service's choice.
        erste.setzeDienstAnsicht(.chat, netzwerk: "whatsapp", loginID: "wa-1")
        #expect(erste.gewaehlteDienstAnsicht(netzwerk: "instagram", loginID: "ig-1") == .web)

        let zweite = InboxPreferences(defaults: defaults, key: "messingno.test.kopfwechsel")
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram", loginID: "ig-1") == .web)
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "whatsapp", loginID: "wa-1") == .chat)
        // A second login that never chose stays on the default, not on the first login's Web choice.
        #expect(zweite.gewaehlteDienstAnsicht(netzwerk: "instagram", loginID: "ig-2") == nil)
    }

    @Test func aLinkSurvivesARestartAndIsDroppedWithItsAccount() {
        let defaults = scratch.defaults
        let konto = UUID()
        let erste = InboxPreferences(defaults: defaults, key: "messingno.test.verknuepfung")
        erste.verknuepfe(webKonto: konto, dienst: "instagram", netzwerk: "instagram", loginID: "ig-1")
        #expect(erste.verknuepfung(webKonto: konto, dienst: "instagram") == "instagram/ig-1")

        let zweite = InboxPreferences(defaults: defaults, key: "messingno.test.verknuepfung")
        #expect(zweite.verknuepfung(webKonto: konto, dienst: "instagram") == "instagram/ig-1")
        zweite.entferneVerknuepfungen(webKonto: konto)
        #expect(zweite.verknuepfung(webKonto: konto, dienst: "instagram") == nil)
    }

    @Test func linksBecomePairingKeysForBothSides() {
        let defaults = scratch.defaults
        let prefs = InboxPreferences(defaults: defaults, key: "messingno.test.paarung")
        let mitLogin = UUID()
        let ohneLogin = UUID()
        prefs.verknuepfe(webKonto: mitLogin, dienst: "instagram", netzwerk: "instagram", loginID: "ig-1")
        prefs.verknuepfe(webKonto: ohneLogin, dienst: "instagram", netzwerk: "instagram", loginID: "")
        let map = prefs.paarungsVerknuepfungen
        #expect(map["web:instagram:\(mitLogin.uuidString)"] == "instagram/ig-1")
        #expect(map["nativ:instagram:ig-1"] == "instagram/ig-1")
        #expect(map["web:instagram:\(ohneLogin.uuidString)"] == "instagram/")
        #expect(map["nativ:instagram:"] == "instagram/")
    }

    @Test func anUnknownStoredValueIsIgnored() {
        let defaults = scratch.defaults
        defaults.set(try! JSONSerialization.data(withJSONObject: ["dienstAnsichten": ["instagram": "kaputt"]]),
                     forKey: "messingno.test.kaputt")
        let preferences = InboxPreferences(defaults: defaults, key: "messingno.test.kaputt")
        #expect(preferences.dienstAnsicht(netzwerk: "instagram") == nil)
    }
}

private final class KachelScratch {
    let name = Testsuite.name("messingno.kachel")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }
}
