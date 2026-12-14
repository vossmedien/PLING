import Foundation
import Testing
import MNCore
import MNTestSupport
@testable import MNMatrix

private final class LabelScratch {
    let name = Testsuite.name("messingno.labeltests")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-label-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}

/// The account-data document both fake clients read and write: one account, two devices.
private final class FakeKonto {
    var text: String?
}

private func labelRoom(_ id: String, network: Network = .whatsapp, group: Bool = false, direct: Bool = false,
                       unread: Int = 0, archived: Bool = false) -> RoomSummary {
    var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "", unread: unread, mentions: 0,
                           isDirect: direct, isInvite: false, isFavourite: false, isArchived: archived)
    room.isGroup = group
    return room
}

@Suite struct LabelFilterTests {
    /// Labels per room, written out here instead of taken from the code under test.
    private static let traeger: [String: Set<String>] = [
        "l1": ["a", "b", "f"],
        "l2": ["b", "c", "g"],
        "l3": ["d"],
    ]

    private var rooms: [RoomSummary] {
        [
            labelRoom("a", direct: true, unread: 2),
            labelRoom("b", group: true, unread: 1),
            labelRoom("c", group: true),
            labelRoom("d", direct: true),
            labelRoom("e", group: true, unread: 3),
            labelRoom("f", direct: true, unread: 1, archived: true),
            labelRoom("g", group: true, archived: true),
        ]
    }

    private var bestand: LabelBestand {
        var bestand = LabelBestand()
        for id in ["l1", "l2", "l3"] { _ = bestand.anlegen(name: "Label \(id)", farbe: .cyan, id: id) }
        for (label, raeume) in Self.traeger { for room in raeume { bestand.setze(label, an: room, true) } }
        return bestand
    }

    /// Every subset of three labels with every subset of Ungelesen, Gruppen, Direkt and Archiv: labels OR among
    /// themselves, AND with the rest. 128 combinations.
    @Test func labelsOderUntereinanderUndMitDenAnderenFilternUnd() {
        let rooms = rooms
        let bestand = bestand
        let labelIDs = ["l1", "l2", "l3"]
        let chips: [InboxFilter] = [.unread, .groups, .direct, .archived]
        for labelBits in 0 ..< 8 {
            let labels = Set(labelIDs.enumerated().filter { labelBits & (1 << $0.offset) != 0 }.map(\.element))
            for chipBits in 0 ..< 16 {
                let gewaehlt = Set(chips.enumerated().filter { chipBits & (1 << $0.offset) != 0 }.map(\.element))
                let auswahl = InboxFilterSelection(gewaehlt, labels: labels)
                let erwartet = rooms.filter { room in
                    guard room.isArchived == gewaehlt.contains(.archived) else { return false }
                    if gewaehlt.contains(.unread), !room.hasUnread { return false }
                    let arten = gewaehlt.intersection([.groups, .direct])
                    if !arten.isEmpty, !((arten.contains(.groups) && room.isGroup) || (arten.contains(.direct) && room.isDirect)) {
                        return false
                    }
                    if !labels.isEmpty, !labels.contains(where: { Self.traeger[$0]?.contains(room.id) ?? false }) { return false }
                    return true
                }.map(\.id)
                #expect(Set(auswahl.apply(rooms, labels: bestand).map(\.id)) == Set(erwartet),
                        "Labels \(labels.sorted()) Filter \(gewaehlt.map(\.rawValue).sorted())")
            }
        }
    }

    @Test func einGeloeschtesLabelSchraenktNichtsEin() {
        var bestand = bestand
        bestand.loeschen("l3")
        let auswahl = InboxFilterSelection([], labels: ["l3"])
        #expect(auswahl.apply(rooms, labels: bestand).count == rooms.filter { !$0.isArchived }.count)
        #expect(auswahl.nurBekannteLabels(bestand).isEmpty)
    }

    @Test func alleHebtAuchDieLabelsAuf() {
        var auswahl = InboxFilterSelection([.unread], labels: ["l1"])
        #expect(!auswahl.contains(.all))
        auswahl.choose(.all)
        #expect(auswahl.isEmpty)
        #expect(auswahl.contains(.all))
        auswahl.chooseLabel("l2")
        #expect(!auswahl.contains(.all))
        #expect(auswahl.key == "label:l2")
        auswahl.chooseLabel("l2")
        #expect(auswahl.isEmpty)
    }

    @MainActor @Test func labelUndDienstFilterSindUnd() {
        let scratch = LabelScratch()
        let inbox = scratch.inbox()
        inbox.show([labelRoom("a", network: .telegram, group: true), labelRoom("b", network: .slack, group: true),
                    labelRoom("c", network: .slack, group: true)])
        let arbeit = inbox.preferences.legeLabelAn("Arbeit", farbe: .cyan)!
        inbox.preferences.setzeLabel(arbeit.id, an: "a", true)
        inbox.preferences.setzeLabel(arbeit.id, an: "b", true)
        inbox.filter = InboxFilterSelection([], labels: [arbeit.id])
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["a", "b"])
        inbox.networkFilter = [.slack]
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
        // The choice survives a restart of the model like the other chips.
        #expect(inbox.preferences.selectedLabels == [arbeit.id])

        // Deleted while chosen: nothing restricts, "Alle" shows as chosen, and the dead ID is not stored again.
        inbox.preferences.loescheLabel(arbeit.id)
        #expect(inbox.filter.nurBekannteLabels(inbox.preferences.labels).contains(.all))
        inbox.networkFilter = []
        #expect(inbox.visibleRooms.count == 3)
        inbox.filter.choose(.unread)
        #expect(inbox.preferences.selectedLabels.isEmpty)
    }
}

@Suite @MainActor struct LabelFilterInboxTests {
    @Test func labelUndFokusprofilUndSucheSindUnd() {
        let scratch = LabelScratch()
        let inbox = scratch.inbox()
        inbox.show([labelRoom("a", network: .telegram, group: true), labelRoom("b", network: .slack, group: true),
                    labelRoom("c", network: .slack, group: true)])
        let arbeit = inbox.preferences.legeLabelAn("Arbeit", farbe: .cyan)!
        for id in ["a", "b"] { inbox.preferences.setzeLabel(arbeit.id, an: id, true) }
        inbox.filter = InboxFilterSelection([], labels: [arbeit.id])

        // A focus profile that shows Slack only: label AND profile.
        inbox.preferences.updateProfile(FocusProfile(id: "nur-slack", name: "Nur Slack", networks: [.slack]))
        inbox.preferences.activeProfileID = "nur-slack"
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
        inbox.preferences.activeProfileID = nil

        // A search: label AND search.
        inbox.search = "Raum a"
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
        inbox.search = "Raum c"
        #expect(inbox.visibleRooms.isEmpty)
    }
}

/// The labels keep to their half of the account document, so they never crowd out the other settings.
@Suite @MainActor struct LabelBudgetTests {
    private let scratch = LabelScratch()

    /// Fills labels and chats with long names and room IDs until the model refuses, then measures the real encoding.
    @Test func vollBelegtBleibenDieLabelsUnterIhremAnteil() async throws {
        let konto = FakeKonto()
        let prefs = InboxPreferences(defaults: scratch.defaults, key: "labels.budget.\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: prefs, defaults: scratch.defaults, deviceID: "MAC",
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in })
        let sync = SettingsSync(host: host, load: { konto.text }, save: { text in konto.text = text; return true })
        await sync.start()

        var nummer = 0
        while prefs.labels.kannLabelAnlegen {
            _ = prefs.legeLabelAn(String(format: "Label %02d \"/\\ ", nummer) + String(repeating: "ä", count: 20), farbe: .bernstein)
            nummer += 1
        }
        #expect(prefs.labels.labels.count == LabelBestand.hoechstensLabels)
        let ids = prefs.labels.labels.map(\.id)
        var raum = 0
        var voll = false
        while !voll {
            let roomID = "!r\(raum)/" + String(repeating: "x", count: 60) + ":pling.example.org"
            for id in ids.prefix(3) {
                guard prefs.labels.kannZuordnen(roomID, id) else { voll = true; break }
                prefs.setzeLabel(id, an: roomID, true)
            }
            raum += 1
        }
        #expect(raum > 50)
        await sync.pollNow()
        sync.stop()

        let dokument = try #require(SettingsSync.decode(konto.text ?? ""))
        let nurLabels = SyncedDocument(entries: dokument.entries.filter { $0.key.hasPrefix("label.") || $0.key.hasPrefix("labelRaum.") })
        let echt = try JSONEncoder().encode(nurLabels).count
        #expect(echt <= LabelBestand.budgetBytes)
        #expect(prefs.labels.geschaetzteBytes >= echt)
        #expect(SettingsSync.labelBestand(aus: dokument) == prefs.labels)
    }

    /// With full labels and many read marks the document still fits; the labels stay and the rest keeps room.
    @Test func trimHaeltDieLabelsUndLaesstDenAnderenPlatz() {
        var bestand = LabelBestand()
        var nummer = 0
        while bestand.kannLabelAnlegen {
            _ = bestand.anlegen(name: "Label \(nummer) " + String(repeating: "y", count: 22), farbe: .violett)
            nummer += 1
        }
        let ids = bestand.labels.map(\.id)
        var raum = 0
        while bestand.kannZuordnen("!r\(raum):" + String(repeating: "z", count: 40), ids[0]) {
            bestand.setze(ids[0], an: "!r\(raum):" + String(repeating: "z", count: 40), true)
            raum += 1
        }
        var dokument = SyncedDocument()
        for label in bestand.labels {
            dokument.set("label." + label.id, SettingsSync.labelWert(label, bisher: nil), at: 1_000)
        }
        for (roomID, satz) in bestand.zuordnungen {
            dokument.set("labelRaum." + roomID, .list(satz.sorted().map { .string($0) }), at: 1_000)
        }
        dokument.set("filterOrder", .list([.string("Alle")]), at: 1_000)
        let jetzt = Int64(Date().timeIntervalSince1970 * 1000)
        for i in 0 ..< Geraetesync.maxReadMarks {
            dokument.set("reading.!lese\(i):" + String(repeating: "q", count: 40),
                         .map(["kind": .string("read"), "at": .int(jetzt - Int64(i))]), at: jetzt - Int64(i))
        }
        let vorher = Set(dokument.entries.keys.filter { $0.hasPrefix("label") })
        dokument.trim()
        #expect((try? JSONEncoder().encode(dokument).count) ?? .max <= Geraetesync.maxBytes)
        #expect(Set(dokument.entries.keys.filter { $0.hasPrefix("label") }) == vorher)
        #expect(dokument.entries["filterOrder"] != nil)
        // The labels took at most half: a good part of the read marks survives next to them.
        #expect(dokument.entries.keys.filter { $0.hasPrefix("reading.") }.count >= 100)
    }

    @Test func einNameMitSteuerzeichenWirdEineZeile() {
        #expect(ChatLabel.bereinigt("Ar\u{0001}beit\nNeu") == "ArbeitNeu")
    }
}

@Suite @MainActor struct LabelSyncTests {
    private let scratch = LabelScratch()

    private func geraet(_ name: String, konto: FakeKonto, preferences vorhandene: InboxPreferences? = nil,
                        waehrendDesLesens: @escaping (InboxPreferences) -> Void = { _ in }) -> (SettingsSync, InboxPreferences) {
        let preferences = vorhandene ?? InboxPreferences(defaults: scratch.defaults, key: "labels.\(name).\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: name,
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in })
        let sync = SettingsSync(host: host, load: {
            waehrendDesLesens(preferences)
            return konto.text
        }, save: { text in konto.text = text; return true })
        return (sync, preferences)
    }

    /// A build from before labels reads only format 1 and would write tombstones for entries it does not know. The
    /// document carries format 2 as soon as it holds labels, so such a build pauses instead of deleting them.
    @Test func einDokumentMitLabelsTraegtFormatZwei() async throws {
        let konto = FakeKonto()
        let (sync, prefs) = geraet("MAC", konto: konto)
        await sync.start()
        prefs.setFollowChoice("!a", true)
        await sync.pollNow()
        let ohneLabels = try #require(SettingsSync.decode(konto.text ?? ""))
        #expect(ohneLabels.v == 1)

        let arbeit = try #require(prefs.legeLabelAn("Arbeit", farbe: .cyan))
        await sync.pollNow()
        let mitLabels = try #require(SettingsSync.decode(konto.text ?? ""))
        #expect(mitLabels.v == 2)
        #expect(arbeit.id.count == 8)
        sync.stop()
        #expect(Geraetesync.format(fuer: [:]) == 1)
    }

    /// The user ticks a label while the beat's read is on its way and the other device changed something else: the
    /// merge must not put the older label state back.
    @Test func eineAenderungWaehrendDesLesensGehtNichtVerloren() async throws {
        let konto = FakeKonto()
        let (phone, phonePrefs) = geraet("IPHONE", konto: konto)
        var scharf = false
        var labelID = ""
        let (mac, macPrefs) = geraet("MAC", konto: konto) { prefs in
            guard scharf else { return }
            scharf = false
            prefs.setzeLabel(labelID, an: "!b", true)
        }
        await mac.start()
        await phone.start()
        labelID = try #require(macPrefs.legeLabelAn("Arbeit", farbe: .cyan)).id
        macPrefs.setzeLabel(labelID, an: "!a", true)
        await mac.pollNow()
        await phone.pollNow()

        phonePrefs.setFollowChoice("!x", true) // another entry changes on the other device
        await phone.pollNow()
        scharf = true
        await mac.pollNow()
        await phone.pollNow()
        mac.stop()
        phone.stop()

        #expect(macPrefs.labels.traegt("!b", labelID))
        #expect(phonePrefs.labels.traegt("!b", labelID))
        #expect(macPrefs.followChoices["!x"] == true)
    }

    /// Right after the app starts, the user takes a label off a chat while the first read is on its way. The account
    /// still has the chat labelled; the start must not put the label back.
    @Test func eineAenderungWaehrendDesErstenLesensGehtNichtVerloren() async throws {
        let konto = FakeKonto()
        let (mac, macPrefs) = geraet("MAC", konto: konto)
        await mac.start()
        let arbeit = try #require(macPrefs.legeLabelAn("Arbeit", farbe: .cyan))
        macPrefs.setzeLabel(arbeit.id, an: "!a", true)
        await mac.pollNow()
        mac.stop()

        var scharf = true
        let (neuerStart, _) = geraet("MAC", konto: konto, preferences: macPrefs) { prefs in
            guard scharf else { return }
            scharf = false
            prefs.setzeLabel(arbeit.id, an: "!a", false)
        }
        await neuerStart.start()
        neuerStart.stop()
        #expect(!macPrefs.labels.traegt("!a", arbeit.id))

        let (phone, phonePrefs) = geraet("IPHONE", konto: konto)
        await phone.start()
        phone.stop()
        #expect(phonePrefs.labels.label(arbeit.id) != nil)
        #expect(!phonePrefs.labels.traegt("!a", arbeit.id))
    }

    /// The E2E journey of A-16 with two clients on one fake account, without a restart of either.
    @Test func macLegtAnIphoneBenenntUmLoeschenNimmtDieMarkenAufBeiden() async throws {
        let konto = FakeKonto()
        let (mac, macPrefs) = geraet("MAC", konto: konto)
        let (phone, phonePrefs) = geraet("IPHONE", konto: konto)
        await mac.start()
        await phone.start()

        // 1. "Arbeit" on the Mac, two chats.
        let arbeit = try #require(macPrefs.legeLabelAn("Arbeit", farbe: .bernstein))
        macPrefs.setzeLabel(arbeit.id, an: "!garten", true)
        macPrefs.setzeLabel(arbeit.id, an: "!team", true)
        await mac.pollNow()

        // 2. The iPhone has chip and marks after its next beat.
        await phone.pollNow()
        #expect(phonePrefs.labels.labels == [ChatLabel(id: arbeit.id, name: "Arbeit", farbe: .bernstein)])
        #expect(phonePrefs.labels.marken(fuer: "!garten").sichtbar.map(\.name) == ["Arbeit"])
        #expect(phonePrefs.labels.marken(fuer: "!team").sichtbar.map(\.name) == ["Arbeit"])

        // 3. Renamed on the iPhone; the Mac follows.
        phonePrefs.benenneLabel(arbeit.id, in: "Job")
        await phone.pollNow()
        await mac.pollNow()
        #expect(macPrefs.labels.label(arbeit.id)?.name == "Job")

        // 4. The "Job" filter shows exactly the two chats.
        let rooms = ["!garten", "!team", "!familie"].map { labelRoom($0) }
        let job = InboxFilterSelection([], labels: [arbeit.id])
        #expect(Set(job.apply(rooms, labels: macPrefs.labels).map(\.id)) == ["!garten", "!team"])
        #expect(Set(job.apply(rooms, labels: phonePrefs.labels).map(\.id)) == ["!garten", "!team"])

        // 5. Deleted on the Mac; the marks are gone on both.
        macPrefs.loescheLabel(arbeit.id)
        await mac.pollNow()
        await phone.pollNow()
        mac.stop()
        phone.stop()
        #expect(macPrefs.labels.istLeer)
        #expect(phonePrefs.labels.istLeer)
        #expect(phonePrefs.labels.marken(fuer: "!garten") == .leer)
        #expect(phonePrefs.labels.zuordnungen.isEmpty)
    }

    @Test func dasKontodatumBildetDefinitionenUndZuordnungenAb() async throws {
        let konto = FakeKonto()
        let (sync, prefs) = geraet("MAC", konto: konto)
        await sync.start()
        let verein = try #require(prefs.legeLabelAn("Verein", farbe: .violett))
        prefs.setzeLabel(verein.id, an: "!sport", true)
        await sync.pollNow()
        sync.stop()

        let dokument = try #require(SettingsSync.decode(konto.text ?? ""))
        #expect(dokument.value("label." + verein.id) == .map(["name": .string("Verein"), "farbe": .string("violett")]))
        #expect(dokument.value("labelRaum.!sport") == .list([.string(verein.id)]))
        #expect(SettingsSync.labelBestand(aus: dokument) == prefs.labels)
        // Labels never leave the account document: no tag, no state event, no other family.
        #expect(dokument.entries.keys.filter { $0.contains(verein.id) } == ["label." + verein.id])
    }

    @Test func eineUnbekannteFarbeEinesNeuerenGeraetsBleibtErhalten() {
        let label = ChatLabel(id: "x", name: "Neu", farbe: SettingsSync.labelFarbeErsatz)
        let fremd = SyncValue.map(["name": .string("Neu"), "farbe": .string("gold")])
        #expect(SettingsSync.labelWert(label, bisher: fremd) == fremd)
        var dokument = SyncedDocument()
        dokument.set("label.x", fremd, at: 5)
        #expect(SettingsSync.labelBestand(aus: dokument).label("x")?.farbe == SettingsSync.labelFarbeErsatz)
    }

    @Test func eineZuordnungZuEinemAnderswoGeloeschtenLabelEntfaellt() {
        var dokument = SyncedDocument()
        dokument.set("label.a", .map(["name": .string("Arbeit"), "farbe": .string("cyan")]), at: 1)
        dokument.set("labelRaum.!x", .list([.string("a"), .string("weg")]), at: 2)
        dokument.set("label.weg", nil, at: 3)
        let bestand = SettingsSync.labelBestand(aus: dokument)
        #expect(bestand.zuordnungen == ["!x": ["a"]])
    }

    /// The same while the write is on its way: the change is stamped before the read-back merge and sent next.
    @Test func eineAenderungWaehrendDesSchreibensGehtNichtVerloren() async throws {
        let konto = FakeKonto()
        let prefs = InboxPreferences(defaults: scratch.defaults, key: "labels.schreiben.\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: prefs, defaults: scratch.defaults, deviceID: "MAC",
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in })
        var scharf = false
        var labelID = ""
        let sync = SettingsSync(host: host, load: { konto.text }, save: { text in
            konto.text = text
            if scharf {
                scharf = false
                prefs.setzeLabel(labelID, an: "!b", true)
            }
            return true
        })
        await sync.start()
        labelID = try #require(prefs.legeLabelAn("Arbeit", farbe: .cyan)).id
        prefs.setzeLabel(labelID, an: "!a", true)
        scharf = true
        await sync.pollNow()
        sync.stop()

        #expect(prefs.labels.traegt("!b", labelID))
        let dokument = try #require(SettingsSync.decode(konto.text ?? ""))
        #expect(SettingsSync.labelBestand(aus: dokument).traegt("!b", labelID))
        #expect(SettingsSync.labelBestand(aus: dokument).traegt("!a", labelID))
    }

    /// The idle state of #21: a beat that brings nothing new writes nothing and bumps no version, so the list's
    /// caches and the equatable rows stay as they are.
    @Test func einTaktOhneAenderungBautKeineZeileNeu() async throws {
        let konto = FakeKonto()
        let (mac, macPrefs) = geraet("MAC", konto: konto)
        let (phone, phonePrefs) = geraet("IPHONE", konto: konto)
        await mac.start()
        await phone.start()
        let arbeit = try #require(macPrefs.legeLabelAn("Arbeit", farbe: .cyan))
        macPrefs.setzeLabel(arbeit.id, an: "!a", true)
        await mac.pollNow()
        await phone.pollNow()

        let version = phonePrefs.version
        let markenB = phonePrefs.labels.marken(fuer: "!b")
        await phone.pollNow()
        await phone.pollNow()
        #expect(phonePrefs.version == version)

        // A label on another chat changes that chat's marks only.
        macPrefs.setzeLabel(arbeit.id, an: "!c", true)
        await mac.pollNow()
        await phone.pollNow()
        mac.stop()
        phone.stop()
        #expect(phonePrefs.version == version + 1)
        #expect(phonePrefs.labels.marken(fuer: "!b") == markenB)
        #expect(phonePrefs.labels.marken(fuer: "!c").sichtbar.map(\.id) == [arbeit.id])
    }

    @Test func dasGleicheLabelStandBautNichtsNeu() {
        let prefs = InboxPreferences(defaults: scratch.defaults, key: "labels.gleich.\(UUID().uuidString)")
        let arbeit = prefs.legeLabelAn("Arbeit", farbe: .cyan)!
        let version = prefs.version
        prefs.uebernehmeLabels(prefs.labels)
        prefs.setzeLabel(arbeit.id, an: "!a", false)
        prefs.faerbeLabel(arbeit.id, in: .cyan)
        prefs.benenneLabel(arbeit.id, in: "Arbeit")
        #expect(prefs.version == version)
    }

    @Test func labelsUeberlebenDenNeustartUndGehenBeimAbmelden() {
        let key = "labels.neustart.\(UUID().uuidString)"
        let prefs = InboxPreferences(defaults: scratch.defaults, key: key)
        let arbeit = prefs.legeLabelAn("Arbeit", farbe: .blau)!
        prefs.setzeLabel(arbeit.id, an: "!a", true)
        prefs.selectedLabels = [arbeit.id]
        let wieder = InboxPreferences(defaults: scratch.defaults, key: key)
        #expect(wieder.labels == prefs.labels)
        #expect(wieder.selectedLabels == [arbeit.id])

        wieder.forgetRoom("!a")
        #expect(wieder.labels.zuordnungen.isEmpty)
        wieder.clearAccountData()
        #expect(wieder.labels.istLeer)
        #expect(wieder.selectedLabels.isEmpty)
    }
}
