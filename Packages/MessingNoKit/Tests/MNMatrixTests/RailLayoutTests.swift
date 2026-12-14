import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// The rail's one document: order, folders and names. These tests are the pure model behind both the Mac rail and
/// the iPhone service row, so every path that changes membership is checked here instead of in a view.
@MainActor
struct RailLayoutTests {
    private let a = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000AA")!
    private let b = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000BB")!

    private func marker(_ id: UUID) -> String { RailFolder.orderID(for: id) }

    /// The labels the Mac rail supplies. The package itself never invents them, so every name test passes them.
    private func namen(_ id: String) -> String? {
        switch id {
        case "service:x": "X"
        case "service:slack", "service:slack:TA1-U1", "service:slack:TA2-U2": "Slack"
        case "service:signal": "Signal"
        case "service:telegram": "Telegram"
        case "service:whatsapp": "WhatsApp"
        case "messages": "Nachrichten"
        default: nil
        }
    }

    private func abgleich(_ layout: RailLayout) {
        layout.normalisiere(displayName: namen)
    }

    // MARK: - Auflösen auf jedem Weg

    @Test func removingOneOfTwoServicesDissolvesTheFolderAndKeepsTheRestInItsPlace() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let folder = layout.folders.first!
        let place = layout.orderIDs.firstIndex(of: marker(folder.id))!
        layout.removeSlot("service:slack", from: folder.id)
        abgleich(layout)

        #expect(layout.folders.isEmpty, "kein Einzelordner bleibt stehen")
        #expect(layout.orderIDs.contains("service:slack"), "der entfernte Dienst bleibt als Kachel")
        #expect(layout.orderIDs.firstIndex(of: "service:signal") == place,
                "der letzte Dienst steht an der Stelle des Ordners")
        #expect(!layout.orderIDs.contains(marker(folder.id)))
    }

    @Test func aMemberStoredBeforeTheMarkerStillTakesTheFolderPlace() {
        let layout = scratchLayout()
        // A service dragged downward keeps its old (earlier) place; the marker sits behind it. Dissolving must not
        // shift the remaining service one row too far.
        layout.setOrder(["service:x", "service:whatsapp", marker(a), "service:telegram", "service:signal"])
        layout.adopt(orderIDs: layout.orderIDs,
                     folders: [RailFolder(id: a, name: "Telegram & WhatsApp",
                                          slotIDs: ["service:telegram", "service:whatsapp"])],
                     collapsed: [])
        layout.removeSlot("service:telegram", from: a)
        abgleich(layout)
        #expect(layout.orderIDs == ["service:x", "service:whatsapp", "service:telegram", "service:signal"],
                "der Rest steht an der Ordnerstelle, nicht eine Zeile zu tief")
        #expect(layout.orderIDs.firstIndex(of: "service:whatsapp") == 1)
    }

    @Test func dissolvingAFolderKeepsMembersAtTheFolderRowEvenWhenOneStoodAboveIt() {
        let layout = scratchLayout()
        layout.setOrder(["service:x", "service:whatsapp", marker(a), "service:telegram", "service:signal"])
        layout.adopt(orderIDs: layout.orderIDs,
                     folders: [RailFolder(id: a, name: "Telegram & WhatsApp",
                                          slotIDs: ["service:telegram", "service:whatsapp"])],
                     collapsed: [])
        layout.deleteFolder(a)
        abgleich(layout)
        #expect(layout.orderIDs == ["service:x", "service:telegram", "service:whatsapp", "service:signal"],
                "beide Dienste stehen an der Ordnerstelle, in Ordnerreihenfolge")
    }

    @Test func pullingOneServiceOutOfAFolderDissolvesItAtTheSamePlace() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let folder = layout.folders.first!
        let place = layout.orderIDs.firstIndex(of: marker(folder.id))!
        layout.detachFromFolder("service:slack")
        abgleich(layout)
        #expect(layout.folders.isEmpty)
        #expect(layout.orderIDs.firstIndex(of: "service:signal") == place)
        #expect(layout.orderIDs.last == "service:slack", "ohne Ziel landet das Kind am Leistenende")
    }

    @Test func pullingAChildOutLandsBeforeTheGivenAnchor() {
        let layout = scratchLayout()
        layout.setOrder(["service:slack", "service:signal", "service:whatsapp"])
        layout.createFolder(containing: ["service:slack", "service:signal"])
        layout.detachFromFolder("service:slack", before: "service:whatsapp")
        abgleich(layout)
        #expect(layout.orderIDs.firstIndex(of: "service:slack")! < layout.orderIDs.firstIndex(of: "service:whatsapp")!)
        #expect(layout.folders.isEmpty, "der Rest löst den Ordner auf")
    }

    @Test func pullingAChildOntoItsOwnFolderRowKeepsItAtTheFolderPlace() {
        let layout = scratchLayout()
        layout.setOrder(["service:x", "service:slack", "service:signal", "service:whatsapp"])
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let folder = layout.folders.first!
        // Sideways pull-out at the folder's own row: the anchor is the marker, which disappears with the dissolve.
        layout.detachFromFolder("service:slack", before: marker(folder.id))
        abgleich(layout)
        #expect(layout.orderIDs == ["service:x", "service:signal", "service:slack", "service:whatsapp"],
                "das Kind bleibt an der Ordnerstelle, statt ans Leistenende zu springen")
    }

    @Test func addingAChildFromAnotherFolderDissolvesTheOldFolder() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let alt = layout.folders.first!
        let ziel = layout.createFolder(containing: ["service:telegram", "service:whatsapp"])!
        let platz = layout.orderIDs.firstIndex(of: marker(alt.id))!
        layout.add("service:slack", to: ziel)
        abgleich(layout)

        #expect(layout.folder(alt.id) == nil)
        #expect(layout.orderIDs.firstIndex(of: "service:signal") == platz)
        #expect(layout.folder(ziel)?.slotIDs == ["service:telegram", "service:whatsapp", "service:slack"])
        #expect(layout.folders.flatMap(\.slotIDs).filter { $0 == "service:slack" }.count == 1)
    }

    @Test func creatingAFolderAroundAMemberRemovesItFromItsOldFolder() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let alt = layout.folders.first!
        layout.createFolder(containing: ["service:slack", "service:whatsapp"])
        abgleich(layout)

        #expect(layout.folder(alt.id) == nil, "der alte Ordner hat nur einen Rest und löst sich auf")
        #expect(layout.orderIDs.contains("service:signal"))
        #expect(layout.folders.flatMap(\.slotIDs).filter { $0 == "service:slack" }.count == 1)
    }

    @Test func deleteFolderAtTheEndPutsEveryMemberAfterTheLastRow() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack", "service:signal"])
        let folder = layout.folders.first!
        layout.deleteFolder(folder.id, atEnd: true)
        abgleich(layout)
        #expect(layout.folders.isEmpty)
        #expect(layout.orderIDs.suffix(2) == ["service:slack", "service:signal"])
    }

    @Test func removingAGoneLoginDissolvesTheFolder() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack:TA1-U1", "service:slack:TA2-U2"])
        layout.removeSlots(["service:slack:TA1-U1"])
        abgleich(layout)
        #expect(layout.folders.isEmpty)
        #expect(!layout.orderIDs.contains("service:slack:TA1-U1"))
        #expect(layout.orderIDs.contains("service:slack:TA2-U2"))
    }

    // MARK: - Keine Doppelten

    @Test func duplicatedIDsAreMergedAtTheirFirstPlace() {
        let defaults = scratchDefaults()
        defaults.set("service:slack,service:signal,service:slack,service:whatsapp,service:signal",
                     forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Arbeit","slotIDs":["service:slack","service:slack","service:signal"]}]"#,
                     forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)

        #expect(layout.orderIDs == [marker(a), "service:slack", "service:signal", "service:whatsapp"])
        #expect(layout.folders.first?.slotIDs == ["service:slack", "service:signal"])
        #expect(layout.folders.flatMap(\.slotIDs).filter { $0 == "service:slack" }.count == 1)
    }

    @Test func aServiceInTwoFoldersStaysInTheFirstOneOnly() {
        let defaults = scratchDefaults()
        defaults.set("folder:\(a.uuidString),service:slack,service:signal,folder:\(b.uuidString),service:slack,service:whatsapp",
                     forKey: RailLayout.orderKey)
        defaults.set("""
        [{"id":"\(a.uuidString)","name":"Arbeit","slotIDs":["service:slack","service:signal"]},\
        {"id":"\(b.uuidString)","name":"Andere","slotIDs":["service:slack","service:whatsapp"]}]
        """, forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)

        #expect(layout.folder(a)?.slotIDs == ["service:slack", "service:signal"])
        #expect(layout.folder(b) == nil, "der zweite Ordner hatte nur den Doppelten und löst sich auf")
        #expect(layout.folders.flatMap(\.slotIDs).filter { $0 == "service:slack" }.count == 1)
        #expect(layout.orderIDs.filter { $0 == "service:slack" }.count == 1)
        #expect(layout.orderIDs.contains("service:whatsapp"), "der übrige Dienst bleibt als Kachel")
    }

    @Test func aOneServiceFolderFromTheOldStandDissolvesOnLoad() {
        let defaults = scratchDefaults()
        defaults.set("folder:\(a.uuidString),service:signal,service:whatsapp", forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Slack","slotIDs":["service:signal"]}]"#, forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)
        #expect(layout.folders.isEmpty)
        #expect(layout.orderIDs == ["service:signal", "service:whatsapp"])
    }

    @Test func aRenameBeforeTheOldNameIsClassifiedStays() {
        let defaults = scratchDefaults()
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Arbeit","slotIDs":["service:telegram","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:telegram,service:whatsapp", forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        // The document still waits for its first labelled pass; the user clears the name in that window.
        layout.rename(a, to: "")
        layout.normalisiere(displayName: namen)
        #expect(layout.folder(a)?.name == "Ordner")
        #expect(layout.folder(a)?.istAutomatisch == false)
        layout.add("service:signal", to: a)
        layout.normalisiere(displayName: namen)
        #expect(layout.folder(a)?.name == "Ordner", "ein Nutzername wird nie nachgeführt")
    }

    @Test func anUnclassifiedLegacyNameSurvivesACleanupSave() {
        let defaults = scratchDefaults()
        // B has one service, so the first load repairs and saves the document before any label is known.
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Arbeit","slotIDs":["service:telegram","service:whatsapp"]},"#
                     + #"{"id":"\#(b.uuidString)","name":"X","slotIDs":["service:signal"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:telegram,service:whatsapp,folder:\(b.uuidString),service:signal",
                     forKey: RailLayout.orderKey)
        // First start: cleanup saves, but the still-unchecked folder must not write a guessed flag.
        _ = RailLayout(defaults: defaults)
        // Second start (or the same session's labelled pass): the stored name is still the user's name.
        let layout = RailLayout(defaults: defaults)
        layout.normalisiere(displayName: namen)
        #expect(layout.folder(a)?.name == "Arbeit")
        #expect(layout.folder(a)?.istAutomatisch == false)
    }

    @Test func anOrphanFolderMarkerIsDroppedOnLoad() {
        let defaults = scratchDefaults()
        defaults.set("service:x,folder:\(b.uuidString),service:signal", forKey: RailLayout.orderKey)
        defaults.set("[]", forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)
        #expect(layout.orderIDs == ["service:x", "service:signal"], "eine Marke ohne Ordner ist keine Zeile")
    }

    @Test func theStartupCleanupIsIdempotent() {
        let defaults = scratchDefaults()
        defaults.set("service:slack,service:slack,service:signal", forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Arbeit","slotIDs":["service:slack","service:signal","service:signal"]}]"#,
                     forKey: RailLayout.foldersKey)
        _ = RailLayout(defaults: defaults)
        let ersterAuftrag = defaults.string(forKey: RailLayout.orderKey)
        let ersteOrdner = defaults.string(forKey: RailLayout.foldersKey)
        _ = RailLayout(defaults: defaults)
        #expect(defaults.string(forKey: RailLayout.orderKey) == ersterAuftrag)
        #expect(defaults.string(forKey: RailLayout.foldersKey) == ersteOrdner)
    }

    // MARK: - Namen

    @Test func anAutomaticNameFollowsItsMembers() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:x", "service:slack"])
        abgleich(layout)
        let folder = layout.folders.first!
        #expect(layout.folder(folder.id)?.name == "X & Slack")

        layout.add("service:signal", to: folder.id)
        abgleich(layout)
        #expect(layout.folder(folder.id)?.name == "X & Slack & Signal",
                "der automatische Name folgt dem Inhalt")

        layout.removeSlot("service:x", from: folder.id)
        abgleich(layout)
        #expect(layout.folder(folder.id)?.name == "Slack & Signal")
    }

    @Test func aFolderOfOneServiceIsNamedAfterTheService() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:slack:TA1-U1", "service:slack:TA2-U2"])
        abgleich(layout)
        #expect(layout.folders.first?.name == "Slack")
    }

    @Test func aRenamedFolderKeepsItsName() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:x", "service:slack"])
        abgleich(layout)
        let folder = layout.folders.first!
        layout.rename(folder.id, to: "Arbeit")
        layout.add("service:signal", to: folder.id)
        abgleich(layout)
        #expect(layout.folder(folder.id)?.name == "Arbeit")
        #expect(layout.folder(folder.id)?.istAutomatisch == false)
    }

    @Test func anOldAutomaticNameFollowsTheMembersAfterUpgrade() {
        let defaults = scratchDefaults()
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Telegram & WhatsApp","slotIDs":["service:telegram","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:telegram,service:whatsapp,service:signal", forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        // Without labels the old name is left alone; the first labelled pass classifies it as automatic.
        abgleich(layout)
        #expect(layout.folder(a)?.istAutomatisch == true, "der alte automatische Name wird erkannt")
        layout.add("service:signal", to: a)
        abgleich(layout)
        #expect(layout.folder(a)?.name == "Telegram & WhatsApp & Signal",
                "der automatische Name folgt dem Inhalt")
    }

    @Test func anOldUserChosenNameStaysAfterUpgrade() {
        let defaults = scratchDefaults()
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Arbeit","slotIDs":["service:telegram","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:telegram,service:whatsapp,service:signal", forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        abgleich(layout)
        #expect(layout.folder(a)?.istAutomatisch == false)
        layout.add("service:signal", to: a)
        abgleich(layout)
        #expect(layout.folder(a)?.name == "Arbeit")
    }

    @Test func anOldAutomaticNameWithLoginAndAccountLabelsIsRecognised() {
        let defaults = scratchDefaults()
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Acme & WhatsApp","slotIDs":["service:slack:TA1-U1","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:slack:TA1-U1,service:whatsapp,service:signal",
                     forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        // The old stand named the folder after the login's chosen name; the classification needs that label.
        layout.normalisiere(displayName: { id in id == "service:slack:TA1-U1" ? "Acme" : namen(id) })
        #expect(layout.folder(a)?.istAutomatisch == true)
        layout.add("service:signal", to: a)
        layout.normalisiere(displayName: { id in id == "service:slack:TA1-U1" ? "Acme" : namen(id) })
        #expect(layout.folder(a)?.name == "Acme & WhatsApp & Signal")
    }

    @Test func aLegacyNameWaitsForTheLoginLabelBeforeItIsClassified() {
        let defaults = scratchDefaults()
        defaults.set(#"[{"id":"\#(a.uuidString)","name":"Acme & WhatsApp","slotIDs":["service:slack:TA1-U1","service:whatsapp"]}]"#,
                     forKey: RailLayout.foldersKey)
        defaults.set("folder:\(a.uuidString),service:slack:TA1-U1,service:whatsapp,service:signal",
                     forKey: RailLayout.orderKey)
        let layout = RailLayout(defaults: defaults)
        // The real start runs before the bridge answered: no login label yet, so nothing may be frozen as a user name.
        layout.normalisiere(displayName: { _ in nil })
        #expect(layout.folder(a)?.name == "Acme & WhatsApp")
        #expect(layout.folder(a)?.nameUngeprueft == true)
        layout.normalisiere(displayName: { id in id == "service:slack:TA1-U1" ? "Acme" : namen(id) })
        #expect(layout.folder(a)?.nameUngeprueft == false)
        #expect(layout.folder(a)?.istAutomatisch == true)
    }

    @Test func namesAreNeverRewrittenWithoutTheViewsLabels() {
        let layout = scratchLayout()
        layout.createFolder(containing: ["service:x", "service:slack"])
        abgleich(layout)
        let folder = layout.folders.first!
        #expect(layout.folder(folder.id)?.name == "X & Slack")
        // A bridge answer or a reload has no labels; the stored automatic name must survive unchanged.
        layout.normalisiere()
        #expect(layout.folder(folder.id)?.name == "X & Slack")
    }

    @Test func aFolderWithoutVisibleMembersLoadsThenHides() {
        let ordner = RailFolder(name: "Slack", slotIDs: ["service:slack:TA1-U1", "service:slack:TB2-U2"])
        let keiner: (String) -> Bool = { _ in false }
        #expect(RailLayout.ordnerAnzeige(ordner, sichtbar: keiner, antwortpassFertig: false) == .laedt)
        #expect(RailLayout.ordnerAnzeige(ordner, sichtbar: keiner, antwortpassFertig: true) == .verborgen)
        let einer: (String) -> Bool = { $0 == "service:slack:TB2-U2" }
        #expect(RailLayout.ordnerAnzeige(ordner, sichtbar: einer, antwortpassFertig: false) == .mitglieder(1))
        #expect(RailLayout.ordnerAnzeige(ordner, sichtbar: einer, antwortpassFertig: true) == .mitglieder(1))
    }

    // MARK: - Hilfen

    private func scratchDefaults() -> UserDefaults {
        let name = Testsuite.name("messingno.rail")
        let defaults = Testsuite.defaults(name: name)
        Testsuite.entferne(name)
        return defaults
    }

    private func scratchLayout() -> RailLayout {
        RailLayout(defaults: scratchDefaults())
    }
}
