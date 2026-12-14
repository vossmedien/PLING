import Foundation
import MNCore
import Testing
import MNTestSupport
@testable import MNMatrix

/// The default order of the service rail: the user's Singlebox list, applied over the stable service IDs of the data
/// basis. Only the order changes; a service the list names but this installation does not have is never created, and
/// an arrangement the user dragged themselves stays. Invented defaults per test, no account, no network.
@MainActor
@Suite struct SingleboxReihenfolgeTests {
    private func layout() -> RailLayout {
        let name = Testsuite.name("messingno.singlebox")
        let defaults = Testsuite.defaults(name: name)
        Testsuite.entferne(name)
        return RailLayout(defaults: defaults)
    }

    /// The stable service ID the rail view supplies: a bridge by its catalog ID, a web account by `Account.serviceID`.
    private func dienst(_ id: String) -> String? {
        guard let slot = RailSlot(id: id) else { return nil }
        switch slot {
        case .service(let network), .login(let network, _): return network.serviceID
        case .account: return "webseite"
        case .messages: return nil
        }
    }

    // MARK: The list

    @Test func derRangFolgtDerSingleboxListeVonObenNachUnten() {
        let reihe = ["chatgpt", "poe", "whatsapp", "telegram", "nextcloud", "teams", "mattermost", "webex", "fiverr",
                     "instagram", "messenger", "linkedin", "xing", "slack", "discord", "kleinanzeigen"]
        let raenge = reihe.compactMap { RailStandardordnung.rang(fuer: $0) }
        #expect(raenge.count == reihe.count, "jeder genannte Dienst hat einen Platz")
        #expect(raenge == raenge.sorted(), "die Reihenfolge ist streng von oben nach unten")
        #expect(Set(raenge).count == raenge.count, "kein Dienst teilt sich den Platz mit einem anderen")
    }

    @Test func einUnbekannterDienstHatKeinenPlatzInDerListe() {
        for unbekannt in ["signal", "x", "reddit", "matrix", "custom", "webseite", nil] {
            #expect(RailStandardordnung.rang(fuer: unbekannt) == nil, "\(unbekannt ?? "nil") steht danach")
        }
    }

    // MARK: The default sort of a rail without a stored order

    @Test func unbekannteDiensteFolgenDenGenanntenInHeutigerOrdnung() {
        // The rail sorts by this rank first: a named service always comes before an unnamed one, whose rank is nil.
        #expect(RailLayout.standardRang("service:whatsapp", dienst: dienst) == RailStandardordnung.rang(fuer: "whatsapp"))
        #expect(RailLayout.standardRang("service:signal", dienst: dienst) == nil)
        #expect(RailLayout.standardRang("service:x", dienst: dienst) == nil)
        // A web account carries the catalog service of its account, not a display name.
        let web = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000CC")!
        let konten: (String) -> String? = { id in
            id == RailSlot.account(web).id ? "teams" : self.dienst(id)
        }
        #expect(RailLayout.standardRang(RailSlot.account(web).id, dienst: konten) == RailStandardordnung.rang(fuer: "teams"))
    }

    @Test func nachrichtenBleibenUnten() {
        #expect(RailLayout.standardRang("messages", dienst: dienst) == nil)
        #expect(RailLayout.standardRang("folder:0A0A0A0A-0000-4000-8000-0000000000AA", dienst: dienst) == nil)
    }

    // MARK: The one-time migration

    @Test func dieMigrationOrdnetEineUnveraenderteLeisteEinmalUm() {
        let layout = layout()
        // The app's own order was the tile order of an older build: Discord arrived first, then WhatsApp, then Telegram.
        layout.setOrder(["service:discord", "service:whatsapp", "service:telegram"])
        #expect(layout.standardisiere(basis: ["service:discord", "service:whatsapp", "service:telegram"], dienst: dienst))
        #expect(layout.orderIDs == ["service:whatsapp", "service:telegram", "service:discord"])
    }

    @Test func eineEigeneVerschiebungBleibtErhalten() {
        let layout = layout()
        // The user pulled Telegram above WhatsApp: the stored order contradicts the tile order.
        layout.setOrder(["service:telegram", "service:whatsapp", "service:discord"])
        #expect(!layout.standardisiere(basis: ["service:whatsapp", "service:telegram", "service:discord"], dienst: dienst))
        #expect(layout.orderIDs == ["service:telegram", "service:whatsapp", "service:discord"])
    }

    @Test func dieMigrationLaeuftNurEinmal() {
        let layout = layout()
        layout.setOrder(["service:discord", "service:whatsapp", "service:telegram"])
        #expect(layout.standardisiere(basis: ["service:discord", "service:whatsapp", "service:telegram"], dienst: dienst))
        // A later arrangement by the user must survive the next start; the migration does not run a second time.
        layout.setOrder(["service:discord", "service:whatsapp", "service:telegram"])
        #expect(!layout.standardisiere(basis: ["service:whatsapp", "service:telegram", "service:discord"], dienst: dienst))
        #expect(layout.orderIDs == ["service:discord", "service:whatsapp", "service:telegram"])
    }

    @Test func einFehlenderDienstWirdNichtAngelegt() {
        let layout = layout()
        layout.setOrder(["service:discord", "service:whatsapp"])
        // Telegram and every other service of the list are not installed: the order names them, the rail does not.
        #expect(layout.standardisiere(basis: ["service:discord", "service:whatsapp"], dienst: dienst))
        #expect(layout.orderIDs == ["service:whatsapp", "service:discord"])
        #expect(!layout.orderIDs.contains("service:telegram"))
    }

    @Test func einOrdnerZiehtAlsGruppeMit() {
        let ordner = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000AA")!
        let layout = layout()
        let marker = RailFolder.orderID(for: ordner)
        // Unchanged app order: WhatsApp, Telegram, Discord, then the Slack folder with its workspaces.
        layout.setOrder(["service:whatsapp", "service:telegram", "service:discord", marker,
                        "service:slack:TA1-U1", "service:slack:TA2-U2"])
        layout.adopt(orderIDs: layout.orderIDs,
                     folders: [RailFolder(id: ordner, name: "Slack",
                                          slotIDs: ["service:slack:TA1-U1", "service:slack:TA2-U2"])],
                     collapsed: [])
        #expect(layout.standardisiere(basis: ["service:whatsapp", "service:telegram", "service:discord",
                                              "service:slack:TA1-U1", "service:slack:TA2-U2"], dienst: dienst))
        // Slack stands before Discord now; the folder keeps its members and their order.
        #expect(layout.orderIDs == ["service:whatsapp", "service:telegram", marker,
                                    "service:slack:TA1-U1", "service:slack:TA2-U2", "service:discord"])
        #expect(layout.folders.first?.slotIDs == ["service:slack:TA1-U1", "service:slack:TA2-U2"])
    }

    @Test func einNeuerDienstOrdnerStehtBeiSeinemDienstUndNichtAmEnde() {
        let ablage = Testsuite.defaults(name: Testsuite.name("messingno.singlebox-ordner"))
        Testsuite.entferne(Testsuite.name("messingno.singlebox-ordner"))
        ablage.set("service:whatsapp,service:discord", forKey: RailLayout.orderKey)
        // The one-time pass already ran: from now on the stored order is the user's.
        ablage.set(true, forKey: RailLayout.standardReihenfolgeKey)
        let layout = RailLayout(defaults: ablage)
        // Two Slack workspaces arrive later; createFolder appends them behind the last row.
        layout.ensureServiceFolder(for: .slack, name: "Slack",
                                   slotIDs: ["service:slack:TA1-U1", "service:slack:TA2-U2"])
        let folder = layout.folders.first { $0.slotIDs.count == 2 }
        #expect(folder != nil)
        let basis = ["service:whatsapp", "service:discord", "service:slack:TA1-U1", "service:slack:TA2-U2"]
        let gespeichert = layout.orderIDs.firstIndex(of: RailFolder.orderID(for: folder!.id))
        let platz = layout.ordnerRang(folder!, gespeichert: gespeichert,
                                      standard: RailStandardordnung.rang(fuer: "slack"), basis: basis)
        #expect(platz == RailStandardordnung.rang(fuer: "slack"), "der neue Ordner steht bei Slack, nicht am Ende")
        #expect(platz != gespeichert, "die gespeicherte Stelle waere hinter Discord")
    }

    @Test func einVerschobenerOrdnerBleibtWoDerNutzerIhnHingestelltHat() {
        let ablage = Testsuite.defaults(name: Testsuite.name("messingno.singlebox-verschoben"))
        Testsuite.entferne(Testsuite.name("messingno.singlebox-verschoben"))
        let ordner = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000AA")!
        ablage.set("folder:\(ordner.uuidString),service:slack:TA1-U1,service:slack:TA2-U2,service:whatsapp",
                   forKey: RailLayout.orderKey)
        ablage.set(#"[{"id":"\#(ordner.uuidString)","name":"Slack","slotIDs":["service:slack:TA1-U1","service:slack:TA2-U2"]}]"#,
                   forKey: RailLayout.foldersKey)
        ablage.set(true, forKey: RailLayout.standardReihenfolgeKey)
        let layout = RailLayout(defaults: ablage)
        let folder = layout.folders.first!
        // The folder stands above WhatsApp although Slack comes after it: the user moved it, so its place stays.
        let basis = ["service:whatsapp", "service:slack:TA1-U1", "service:slack:TA2-U2"]
        #expect(!layout.istUnberuehrt(basis: basis))
        #expect(layout.ordnerRang(folder, gespeichert: 0, standard: RailStandardordnung.rang(fuer: "slack"), basis: basis) == 0)
    }

    @Test func einVerborgenerOrdnerBehaeltSeinenPlatzImEinmalLauf() {
        let ordner = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000AA")!
        let ablage = Testsuite.defaults(name: Testsuite.name("messingno.singlebox-verborgen"))
        Testsuite.entferne(Testsuite.name("messingno.singlebox-verborgen"))
        let marker = RailFolder.orderID(for: ordner)
        ablage.set("\(marker),service:slack:TA1-U1,service:slack:TA2-U2,service:whatsapp", forKey: RailLayout.orderKey)
        ablage.set(#"[{"id":"\#(ordner.uuidString)","name":"Slack","slotIDs":["service:slack:TA1-U1","service:slack:TA2-U2"]}]"#,
                   forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: ablage)
        // Every Slack member is hidden in this pass: the folder has no row of its own, but it keeps its place.
        #expect(layout.standardisiere(basis: ["service:whatsapp", "service:telegram"], dienst: dienst))
        #expect(layout.orderIDs.first == marker, "der verborgene Ordner steht wieder an seinem Platz")
        #expect(layout.orderIDs.contains("service:whatsapp"))
        #expect(layout.folders.first?.slotIDs == ["service:slack:TA1-U1", "service:slack:TA2-U2"],
                "Ordner und Mitglieder bleiben erhalten")
    }

    @Test func eineLeereLeisteBekommtDieStandardreihenfolgeEinmal() {
        let layout = layout()
        // Nothing stored: the one-time pass writes the default order, so both platforms read the same document.
        #expect(layout.standardisiere(basis: ["service:discord", "service:whatsapp"], dienst: dienst))
        #expect(layout.orderIDs == ["service:whatsapp", "service:discord"])
        #expect(!layout.standardisiere(basis: ["service:discord", "service:whatsapp"], dienst: dienst))
    }

    // MARK: Insert at a place inside a folder (#43)

    private static let arbeit = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000D1")!
    private static let familie = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000D2")!
    private static let a = "service:slack:TA1-U1"
    private static let b = "service:slack:TA2-U2"
    private static let c = "service:signal"

    /// WhatsApp outside, the folder "Arbeit" with three services, then a second folder with `familie`.
    private func ordnerLeiste(_ name: String, familie: [String] = ["service:telegram", "service:discord", "service:x"])
        -> (layout: RailLayout, ablage: UserDefaults) {
        let suite = Testsuite.name(name)
        let ablage = Testsuite.defaults(name: suite)
        Testsuite.entferne(suite)
        let arbeit = RailFolder.orderID(for: Self.arbeit), zweiter = RailFolder.orderID(for: Self.familie)
        ablage.set((["service:whatsapp", arbeit, Self.a, Self.b, Self.c, zweiter] + familie).joined(separator: ","),
                   forKey: RailLayout.orderKey)
        let ordner = [RailFolder(id: Self.arbeit, name: "Arbeit", slotIDs: [Self.a, Self.b, Self.c], istAutomatisch: false),
                      RailFolder(id: Self.familie, name: "Familie", slotIDs: familie, istAutomatisch: false)]
        ablage.set(String(data: try! JSONEncoder().encode(ordner), encoding: .utf8), forKey: RailLayout.foldersKey)
        return (RailLayout(defaults: ablage), ablage)
    }

    private func mitglieder(_ layout: RailLayout, _ id: UUID = SingleboxReihenfolgeTests.arbeit) -> [String]? {
        layout.folder(id)?.slotIDs
    }

    @Test func einDienstVonAussenLandetZwischenZweiMitgliedernUndBleibtNachDemNeustart() {
        let (layout, ablage) = ordnerLeiste("messingno.einfuegen-aussen")
        layout.insert("service:whatsapp", into: Self.arbeit, at: 1)
        #expect(mitglieder(layout) == [Self.a, "service:whatsapp", Self.b, Self.c])
        #expect(layout.folderID(containing: "service:whatsapp") == Self.arbeit)
        // A new instance reads the same store: the place survives the restart, and nothing is repaired away.
        let neu = RailLayout(defaults: ablage)
        #expect(mitglieder(neu) == [Self.a, "service:whatsapp", Self.b, Self.c])
        #expect(neu.orderIDs == layout.orderIDs)
        #expect(!neu.normalisiere(), "der gespeicherte Stand ist bereits sauber")
    }

    @Test func einfuegenAnDenRaendernUndJenseitsDavon() {
        let (vorn, _) = ordnerLeiste("messingno.einfuegen-vorn")
        vorn.insert("service:whatsapp", into: Self.arbeit, at: 0)
        #expect(mitglieder(vorn) == ["service:whatsapp", Self.a, Self.b, Self.c])
        let (hinten, _) = ordnerLeiste("messingno.einfuegen-hinten")
        hinten.insert("service:whatsapp", into: Self.arbeit, at: 3)
        #expect(mitglieder(hinten) == [Self.a, Self.b, Self.c, "service:whatsapp"])
        let (weit, _) = ordnerLeiste("messingno.einfuegen-weit")
        weit.insert("service:whatsapp", into: Self.arbeit, at: 99)
        #expect(mitglieder(weit) == [Self.a, Self.b, Self.c, "service:whatsapp"], "ein zu großer Index hängt an")
        weit.insert("service:x", into: Self.arbeit, at: -4)
        #expect(mitglieder(weit)?.first == "service:x", "ein negativer Index ist der Anfang")
        weit.insert("service:whatsapp", into: UUID(), at: 0)
        #expect(mitglieder(weit)?.count == 5, "ein unbekannter Ordner ändert nichts")
    }

    @Test func einMitgliedWandertImOrdnerAnJedeStelle() {
        // The index counts the stored members, the moving one included: the places before and after itself change
        // nothing.
        let faelle: [(String, Int, [String])] = [
            (Self.a, 0, [Self.a, Self.b, Self.c]), (Self.a, 1, [Self.a, Self.b, Self.c]),
            (Self.a, 2, [Self.b, Self.a, Self.c]), (Self.a, 3, [Self.b, Self.c, Self.a]),
            (Self.b, 0, [Self.b, Self.a, Self.c]), (Self.b, 1, [Self.a, Self.b, Self.c]),
            (Self.b, 2, [Self.a, Self.b, Self.c]), (Self.b, 3, [Self.a, Self.c, Self.b]),
            (Self.c, 0, [Self.c, Self.a, Self.b]), (Self.c, 1, [Self.a, Self.c, Self.b]),
            (Self.c, 2, [Self.a, Self.b, Self.c]), (Self.c, 3, [Self.a, Self.b, Self.c]),
        ]
        for (index, fall) in faelle.enumerated() {
            let (layout, ablage) = ordnerLeiste("messingno.einfuegen-sortieren-\(index)")
            layout.insert(fall.0, into: Self.arbeit, at: fall.1)
            #expect(mitglieder(layout) == fall.2, "\(fall.0) an Stelle \(fall.1)")
            #expect(mitglieder(RailLayout(defaults: ablage)) == fall.2, "nach dem Neustart: \(fall.0) an Stelle \(fall.1)")
            #expect(layout.folders.count == 2, "kein Ordner entsteht oder vergeht beim Sortieren")
        }
    }

    @Test func einMitgliedEinesAnderenOrdnersWechseltAnDieGezeigteStelle() {
        let (layout, _) = ordnerLeiste("messingno.einfuegen-wechsel")
        layout.insert("service:discord", into: Self.arbeit, at: 2)
        #expect(mitglieder(layout) == [Self.a, Self.b, "service:discord", Self.c])
        #expect(mitglieder(layout, Self.familie) == ["service:telegram", "service:x"], "der alte Ordner behält den Rest")
        // A folder left with one service dissolves into that service's row; the target keeps the shown place.
        let (klein, _) = ordnerLeiste("messingno.einfuegen-wechsel-klein", familie: ["service:telegram", "service:discord"])
        klein.insert("service:discord", into: Self.arbeit, at: 1)
        #expect(mitglieder(klein) == [Self.a, "service:discord", Self.b, Self.c])
        #expect(klein.folder(Self.familie) == nil)
        #expect(klein.orderIDs.contains("service:telegram"))
        #expect(!klein.orderIDs.contains(RailFolder.orderID(for: Self.familie)))
    }

    @Test func einKindLandetAufDerLinieUeberSeinemOrdnerDavor() {
        let marker = RailFolder.orderID(for: Self.arbeit)
        let (layout, _) = ordnerLeiste("messingno.heraus-davor")
        layout.detachFromFolder(Self.b, before: marker, vorEigenemOrdner: true)
        #expect(mitglieder(layout) == [Self.a, Self.c])
        #expect(Array(layout.orderIDs.prefix(3)) == ["service:whatsapp", Self.b, marker], "vor dem Ordner, nicht dahinter")
        // A folder of two dissolves; the remaining service stands on the folder's row and the pulled one before it.
        let zweiter = RailFolder.orderID(for: Self.familie)
        let (klein, _) = ordnerLeiste("messingno.heraus-davor-klein", familie: ["service:telegram", "service:discord"])
        klein.detachFromFolder("service:discord", before: zweiter, vorEigenemOrdner: true)
        #expect(klein.folder(Self.familie) == nil)
        #expect(Array(klein.orderIDs.suffix(2)) == ["service:discord", "service:telegram"])
        // Without the flag the marker still means the folder's own rows: the service lands after the folder.
        let (alt, _) = ordnerLeiste("messingno.heraus-danach")
        alt.detachFromFolder(Self.b, before: marker)
        #expect(alt.orderIDs.firstIndex(of: Self.b)! > alt.orderIDs.firstIndex(of: Self.c)!)
    }
}
