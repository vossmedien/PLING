import Foundation
import Testing
@testable import MNMatrix

/// P1: the pure Siri core. Only invented rooms, no store, no SDK, no system framework.
@Suite struct SiriVerzeichnisTests {
    /// Every room carries the same invented last-message text so the snapshot test can prove it never leaves the row.
    private static let geheimerText = "GEHEIMER-NACHRICHTENTEXT-42"

    private func raum(_ id: String, _ name: String, _ netzwerk: Network, direkt: Bool = true,
                      stumm: Bool = false, archiviert: Bool = false, statusFeed: Bool = false,
                      minute: Int = 0) -> RoomSummary {
        var room = RoomSummary(id: id, name: name, network: netzwerk, preview: Self.geheimerText,
                               lastSender: name, timestamp: Date(timeIntervalSince1970: 1_760_000_000 + Double(minute * 60)),
                               isDirect: direkt, isArchived: archiviert, isMuted: stumm)
        room.isStatusFeed = statusFeed
        return room
    }

    private var zweiAnnas: [RoomSummary] {
        [raum("wa-anna", "Anna", .whatsapp, minute: 10),
         raum("sig-anna", "Anna", .signal, minute: 5)]
    }

    // MARK: - Kandidaten

    @Test func candidatesCarryWhatSiriNeeds() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp, minute: 7)])
        let kandidat = try #require(verzeichnis.kandidaten.first)
        #expect(kandidat.roomID == "wa-anna")
        #expect(kandidat.anzeigename == "Anna")
        #expect(kandidat.netzwerk == .whatsapp)
        #expect(kandidat.istDirekt)
        #expect(kandidat.letzteAktivitaet == Date(timeIntervalSince1970: 1_760_000_000 + 7 * 60))
        #expect(verzeichnis.kandidaten.count == 1)
    }

    @Test func archivedRoomsAndStatusFeedsAreNoCandidates() {
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("archiv", "Anna", .whatsapp, archiviert: true),
            raum("status", "Status", .whatsapp, statusFeed: true),
            raum("einladung", "Ben", .telegram).settingInvite(),
            raum("aktiv", "Clara", .telegram),
        ])
        #expect(verzeichnis.kandidaten.map(\.roomID) == ["aktiv"])
    }

    // MARK: - Auflösen

    @Test func twoAnnasAreDisambiguatedWithTheirService() throws {
        let verzeichnis = SiriVerzeichnis(rooms: zweiAnnas)
        guard case let .auswahl(optionen) = verzeichnis.aufloesen("Anna") else {
            Issue.record("Erwartet: Auswahl für zwei Personen gleichen Namens")
            return
        }
        #expect(optionen.map(\.roomID) == ["wa-anna", "sig-anna"])
        #expect(optionen.map(\.auswahllabel) == ["Anna · WhatsApp", "Anna · Signal"])
    }

    @Test func spokenOrSeparateServiceResolvesTheDisambiguation() throws {
        let verzeichnis = SiriVerzeichnis(rooms: zweiAnnas)
        #expect(try ziel(verzeichnis.aufloesen("Anna", dienst: .whatsapp)).roomID == "wa-anna")
        #expect(try ziel(verzeichnis.aufloesen("Anna WhatsApp")).roomID == "wa-anna")
        #expect(try ziel(verzeichnis.aufloesen("Anna über Signal")).roomID == "sig-anna")
    }

    @Test func serviceWithoutThatChatIsRefusedInsteadOfGuessed() {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp)])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Anna Telegram") else {
            Issue.record("Erwartet: Ablehnung ohne Chat bei Telegram")
            return
        }
        #expect(ablehnung.art == .keinRaumBeiDienst)
        #expect(ablehnung.grund.contains("Telegram"))
    }

    @Test func unknownNameIsRefused() {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp)])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Zoe") else {
            Issue.record("Erwartet: Ablehnung für unbekannten Namen")
            return
        }
        #expect(ablehnung.art == .unbekannterEmpfaenger)
    }

    @Test func aGroupIsOnlyFoundByItsOwnName() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("anna", "Anna", .telegram),
            raum("gruppe", "Anna Geburtstag", .telegram, direkt: false),
            raum("familie", "Familie", .telegram, direkt: false),
        ])
        // "Anna" is the direct chat; the group's name merely starts with it and must not compete.
        #expect(try ziel(verzeichnis.aufloesen("Anna")).roomID == "anna")
        #expect(try ziel(verzeichnis.aufloesen("Anna Geburtstag")).roomID == "gruppe")
        #expect(try ziel(verzeichnis.aufloesen("Familie")).roomID == "familie")
    }

    @Test func aFullNameMayResolveToTheOnlyDirectChat() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("anna-schmidt", "Anna Schmidt", .whatsapp)])
        #expect(try ziel(verzeichnis.aufloesen("Anna")).roomID == "anna-schmidt")
        // Two people of that first name are a choice, never a silent pick.
        let zwei = SiriVerzeichnis(rooms: [raum("a1", "Anna Schmidt", .whatsapp),
                                           raum("a2", "Anna Weber", .signal)])
        guard case .auswahl = zwei.aufloesen("Anna") else {
            Issue.record("Erwartet: Auswahl bei zwei passenden Direktchats")
            return
        }
    }

    @Test func mutedRoomsComeLastInTheChoice() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("still", "Anna", .telegram, stumm: true, minute: 99),
            raum("laut", "Anna", .whatsapp, minute: 1),
        ])
        guard case let .auswahl(optionen) = verzeichnis.aufloesen("Anna") else {
            Issue.record("Erwartet: Auswahl")
            return
        }
        #expect(optionen.map(\.roomID) == ["laut", "still"])
    }

    @Test func locationChoosesNothingBetweenEqualNames() throws {
        // A location must not silently pick the service that can carry it: the user may have meant the other Anna.
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("slack-anna", "Anna", .slack, minute: 5),
            raum("wa-anna", "Anna", .whatsapp, minute: 10),
        ])
        guard case let .auswahl(optionen) = verzeichnis.aufloesen("Anna", absicht: .standort) else {
            Issue.record("Erwartet: Auswahl statt stiller Wahl des Standort-fähigen Dienstes")
            return
        }
        #expect(optionen.map(\.roomID) == ["wa-anna", "slack-anna"])
        // Only the chosen service is judged: Slack is then refused with TeilenKatalog's reason.
        guard case .abgelehnt = verzeichnis.aufloesen("Anna", dienst: .slack, absicht: .standort) else {
            Issue.record("Erwartet: Ablehnung für Standort bei Slack")
            return
        }
        #expect(try ziel(verzeichnis.aufloesen("Anna", dienst: .whatsapp, absicht: .standort)).roomID == "wa-anna")
    }

    @Test func equalLabelsAreRefusedInsteadOfBlindChoice() {
        // Two chats with the same name on the same service read identically to Siri; a blind pick could mis-send.
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("wa-anna-1", "Anna", .whatsapp, minute: 20),
            raum("wa-anna-2", "Anna", .whatsapp, minute: 10),
        ])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Anna") else {
            Issue.record("Erwartet: Ablehnung bei zwei nicht unterscheidbaren Chats")
            return
        }
        #expect(ablehnung.art == .mehrdeutigGleich)
        #expect(ablehnung.grund.contains("nicht auseinanderhalten"))
    }

    @Test func refusalNamesTheServiceOfTheIdenticalChats() {
        // The refusal must not name the top-ranked service: only WhatsApp has two identical "Anna"s here.
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("sig-anna", "Anna", .signal, minute: 30),
            raum("wa-anna-1", "Anna", .whatsapp, minute: 20),
            raum("wa-anna-2", "Anna", .whatsapp, minute: 10),
        ])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Anna") else {
            Issue.record("Erwartet: Ablehnung bei zwei nicht unterscheidbaren Chats")
            return
        }
        #expect(ablehnung.art == .mehrdeutigGleich)
        #expect(ablehnung.grund.contains("bei WhatsApp"))
        #expect(!ablehnung.grund.contains("Signal"))
    }

    @Test func aChosenCandidateIsCheckedAgain() throws {
        // P3 receives a candidate from a choice and must ask the same core before sending a location.
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("slack-anna", "Anna", .slack, minute: 5),
            raum("wa-anna", "Anna", .whatsapp, minute: 10),
        ])
        let slack = try #require(verzeichnis.kandidaten.first { $0.roomID == "slack-anna" })
        let whatsapp = try #require(verzeichnis.kandidaten.first { $0.roomID == "wa-anna" })
        let ablehnung = try #require(verzeichnis.faehigkeit(slack, fuer: .standort))
        #expect(ablehnung.art == .faehigkeitFehlt)
        #expect(ablehnung.grund == TeilenKatalog.faehigkeit(.standort, netzwerk: .slack).empfehlung)
        #expect(verzeichnis.faehigkeit(whatsapp, fuer: .standort) == nil)
        #expect(verzeichnis.faehigkeit(slack, fuer: .nachricht) == nil)
    }

    @Test func aRoomTheUserLeftOrWasRemovedFromIsNoCandidate() {
        var links = raum("links", "Anna", .whatsapp)
        links.membership = .left
        var entfernt = raum("entfernt", "Ben", .telegram)
        entfernt.removalNotice = "Du bist nicht mehr Mitglied"
        let verzeichnis = SiriVerzeichnis(rooms: [links, entfernt, raum("aktiv", "Clara", .telegram)])
        #expect(verzeichnis.kandidaten.map(\.roomID) == ["aktiv"])
    }

    @Test func sameSoundingLabelsAreRefusedInsteadOfBlindChoice() {
        // Siri reads the label, not the spelling: "René" and "Rene" sound the same, so the choice would be blind.
        let verzeichnis = SiriVerzeichnis(rooms: [
            raum("wa-rene-1", "René", .whatsapp, minute: 20),
            raum("wa-rene-2", "Rene", .whatsapp, minute: 10),
        ])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Rene") else {
            Issue.record("Erwartet: Ablehnung bei gleich klingenden Labels")
            return
        }
        #expect(ablehnung.art == .mehrdeutigGleich)
        // Words in parentheses are spoken and keep the labels apart.
        let mitKlammer = SiriVerzeichnis(rooms: [
            raum("arbeit", "Anna (Arbeit)", .whatsapp),
            raum("privat", "Anna (privat)", .whatsapp),
        ])
        guard case .auswahl = mitKlammer.aufloesen("Anna") else {
            Issue.record("Erwartet: Auswahl bei sprechbar unterschiedlichen Labels")
            return
        }
    }

    // MARK: - Fähigkeit des Dienstes

    @Test func locationIsRefusedWithTheReasonFromTeilenKatalog() {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("slack-anna", "Anna", .slack)])
        guard case let .abgelehnt(ablehnung) = verzeichnis.aufloesen("Anna", absicht: .standort) else {
            Issue.record("Erwartet: Ablehnung für Standort bei Slack")
            return
        }
        #expect(ablehnung.art == .faehigkeitFehlt)
        #expect(ablehnung.grund == TeilenKatalog.faehigkeit(.standort, netzwerk: .slack).empfehlung)
        #expect(ablehnung.grund.contains("keinen Standort"))
    }

    @Test func locationWorksWhereTeilenKatalogAllowsIt() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp)])
        #expect(try ziel(verzeichnis.aufloesen("Anna", absicht: .standort)).roomID == "wa-anna")
    }

    // MARK: - Bestätigung

    @Test func confirmationNamesRecipientServiceAndShortText() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp)])
        let kandidat = try ziel(verzeichnis.aufloesen("Anna"))
        let zeile = verzeichnis.bestaetigung(kandidat, text: "  ich komme heute\netwas später  ")
        #expect(zeile == "An Anna · WhatsApp: „ich komme heute etwas später“")
        let standort = verzeichnis.bestaetigung(kandidat, text: "", absicht: .standort)
        #expect(standort == "Standort an Anna · WhatsApp senden.")
    }

    @Test func confirmationShortensLongText() throws {
        let verzeichnis = SiriVerzeichnis(rooms: [raum("wa-anna", "Anna", .whatsapp)])
        let kandidat = try ziel(verzeichnis.aufloesen("Anna"))
        let zeile = verzeichnis.bestaetigung(kandidat, text: String(repeating: "Wort ", count: 40))
        #expect(zeile.hasSuffix("…“"))
        #expect(zeile.count < 120)
        #expect(!zeile.contains("Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort Wort"))
    }

    // MARK: - Schnappschuss

    @Test func snapshotCarriesRoomsButNoMessageText() throws {
        let verzeichnis = SiriVerzeichnis(rooms: zweiAnnas + [
            raum("gruppe", "Familie", .telegram, direkt: false),
            raum("status", "Status", .whatsapp, statusFeed: true),
        ])
        let schnappschuss = verzeichnis.schnappschuss(erstellt: Date(timeIntervalSince1970: 1_760_000_100))
        let daten = try JSONEncoder().encode(schnappschuss)
        let json = String(decoding: daten, as: UTF8.self)

        #expect(json.contains("wa-anna"))
        #expect(json.contains("Familie"))
        #expect(!json.contains(Self.geheimerText))
        #expect(!json.contains("preview"))
        #expect(!json.contains("body"))

        // A cold start reads exactly the rooms it wrote, ranked the same way.
        let wieder = try JSONDecoder().decode(SiriVerzeichnisSchnappschuss.self, from: daten)
        #expect(wieder == schnappschuss)
        let ausSchnappschuss = SiriVerzeichnis(schnappschuss: wieder)
        #expect(ausSchnappschuss.kandidaten == verzeichnis.kandidaten)
        #expect(ausSchnappschuss.aufloesen("Familie").ziel?.roomID == "gruppe")
        #expect(ausSchnappschuss.aufloesen("Status").ziel == nil)
    }

    // MARK: - Helfer

    private func ziel(_ aufloesung: SiriAufloesung) throws -> SiriKandidat {
        guard case let .erfolg(kandidat) = aufloesung else {
            Issue.record("Erwartet: Erfolg, bekommen: \(aufloesung)")
            throw AufloesungFehler.keinErfolg
        }
        return kandidat
    }

    private enum AufloesungFehler: Error { case keinErfolg }
}

private extension RoomSummary {
    func settingInvite() -> RoomSummary {
        var kopie = self
        kopie.isInvite = true
        kopie.membership = .invited
        return kopie
    }
}

private extension SiriAufloesung {
    var ziel: SiriKandidat? {
        if case let .erfolg(kandidat) = self { return kandidat }
        return nil
    }
}
