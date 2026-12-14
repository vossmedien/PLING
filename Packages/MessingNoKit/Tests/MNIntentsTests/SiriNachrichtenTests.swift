import Foundation
import Testing
import MNAccess
@testable import MNIntents
@testable import MNMatrix

/// A port that answers from invented pages and records which rooms were read. It has no receipt method to call: the
/// protocol has none, so a read through it cannot acknowledge anything.
final class FakeLesePort: MessageReadPort, @unchecked Sendable {
    var seiten: [String: [ReadMessage]] = [:]
    var fehlerRaeume: Set<String> = []
    private(set) var gelesen: [(String, Int)] = []

    func status() async throws -> PortStatus {
        PortStatus(appVersion: "labor", startedAt: Date(timeIntervalSince1970: 0), stores: [:], roomsByNetwork: [:],
                   roomsTotal: 0, unreadableRooms: 0)
    }
    func rooms() async throws -> [ReadRoom] { [] }
    func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage {
        gelesen.append((roomID, limit))
        if fehlerRaeume.contains(roomID) { throw ReadPortError.roomUnavailable }
        return PortPage(messages: Array((seiten[roomID] ?? []).prefix(limit)))
    }
    func event(roomID: String, eventID: String) async throws -> ReadMessage? { nil }
    func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage { PortPage(messages: []) }
}

/// A-35 and A-38: the SiriKit message rules with invented chats, without the system and without a server.
@Suite @MainActor struct SiriNachrichtenTests {
    static let annaWA = SiriKandidat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istDirekt: true,
                                     letzteAktivitaet: Date(timeIntervalSince1970: 300))
    static let annaTG = SiriKandidat(roomID: "!tg-anna", anzeigename: "Anna", netzwerk: .telegram, istDirekt: true,
                                     letzteAktivitaet: Date(timeIntervalSince1970: 200))
    static let familie = SiriKandidat(roomID: "!sig-familie", anzeigename: "Familie", netzwerk: .signal,
                                      istDirekt: false, letzteAktivitaet: Date(timeIntervalSince1970: 100))

    final class Anbindung: KurzbefehlAnbindung {
        var zustand: KurzbefehlZustand = .bereit
        var verzeichnis: SiriVerzeichnis
        var ungelesen: [UngelesenerChat] = []
        var gesendet: [(String, String)] = []
        var sendenGelingt = true
        var markiert: [String] = []
        var markiertBis: [String?] = []
        let port = FakeLesePort()
        var eigeneKennung: String? { "@ich:labor.invalid" }

        init(kandidaten: [SiriKandidat] = [SiriNachrichtenTests.annaWA, SiriNachrichtenTests.annaTG,
                                           SiriNachrichtenTests.familie]) {
            verzeichnis = SiriVerzeichnis(kandidaten: kandidaten)
        }

        var nochUnterwegs = false
        var schonGesendet = false
        var fristen: [Duration] = []

        func bereitmachen() async {}
        func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand {
            fristen.append(frist)
            guard sendenGelingt else { return .fehlgeschlagen }
            if schonGesendet { return .schonGesendet }
            gesendet.append((text, roomID))
            return nochUnterwegs ? .unterwegs : .gesendet
        }
        func oeffne(_ roomID: String) {}
        var markiertFrist: [Duration] = []
        func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool {
            markiert.append(roomID); markiertBis.append(ereignis); markiertFrist.append(frist); return true
        }
        func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T { await arbeit(port) }
    }

    private func bereit(_ anbindung: Anbindung) -> SiriNachrichtenAblauf.Bereit { { anbindung } }

    /// Room and event of a message identifier, without time and completeness.
    static func kurz(_ nachricht: SiriGeleseneNachricht) -> String {
        guard let teile = SiriNachrichtenAblauf.zerlege(kennung: nachricht.kennung) else { return "kaputt" }
        return "\(teile.raum)|\(teile.ereignis)"
    }

    // MARK: - A-35 Empfänger

    @Test func mehrdeutigerNameWirdAuswahlJeDienstOhneZusammenfuehren() {
        let anbindung = Anbindung()
        let ergebnis = SiriNachrichtenAblauf.empfaenger([.init(name: "Anna", kennung: nil)], gruppe: nil, dienst: nil,
                                                        in: anbindung.verzeichnis)
        guard case .auswahl(let optionen) = ergebnis else { Issue.record("keine Auswahl: \(ergebnis)"); return }
        #expect(optionen.map(\.roomID) == ["!wa-anna", "!tg-anna"], "zwei Chats, nie zu einer Person verschmolzen")
        #expect(optionen.map(\.auswahllabel) == ["Anna · WhatsApp", "Anna · Telegram"])
    }

    @Test func dienstAusSiriEngtEinUndPlingSelbstNicht() {
        let anbindung = Anbindung()
        #expect(SiriNachrichtenAblauf.dienst("Pling") == nil)
        #expect(SiriNachrichtenAblauf.dienst("Telegram") == .telegram)
        let ergebnis = SiriNachrichtenAblauf.empfaenger([.init(name: "Anna", kennung: nil)], gruppe: nil,
                                                        dienst: SiriNachrichtenAblauf.dienst("Telegram"),
                                                        in: anbindung.verzeichnis)
        #expect(ergebnis == .erfolg(Self.annaTG))
    }

    @Test func gewaehlterChatKommtUeberDieKennungZurueck() {
        let anbindung = Anbindung()
        // After the choice Siri hands back the person Pling built, with the room ID as custom identifier.
        let ergebnis = SiriNachrichtenAblauf.empfaenger([.init(name: "Anna · WhatsApp", kennung: "!wa-anna")],
                                                        gruppe: nil, dienst: nil, in: anbindung.verzeichnis)
        #expect(ergebnis == .erfolg(Self.annaWA))
    }

    @Test func archivierterChatWirdNieAngeboten() {
        var archiviert = RoomSummary(id: "!wa-anna-alt", name: "Anna", network: .whatsapp, preview: "", unread: 0)
        archiviert.isArchived = true
        let aktiv = RoomSummary(id: "!wa-anna", name: "Anna", network: .whatsapp, preview: "", unread: 0)
        let verzeichnis = SiriVerzeichnis(rooms: [archiviert, aktiv])
        #expect(SiriNachrichtenAblauf.empfaenger([.init(name: "Anna", kennung: nil)], gruppe: nil, dienst: nil,
                                                 in: verzeichnis) == .erfolg(verzeichnis.kandidaten[0]))
        #expect(verzeichnis.kandidaten.map(\.roomID) == ["!wa-anna"])
        // Not even a room ID from an earlier answer reaches an archived chat.
        #expect(SiriNachrichtenAblauf.empfaenger([.init(name: "Anna", kennung: "!wa-anna-alt")], gruppe: nil,
                                                 dienst: nil, in: verzeichnis)
                == .abgelehnt(KurzbefehlFehler.chatUnbekannt.text))
    }

    @Test func mehrereEmpfaengerOderKeinerWerdenNichtGeraten() {
        let anbindung = Anbindung()
        #expect(SiriNachrichtenAblauf.empfaenger([.init(name: "Anna", kennung: nil), .init(name: "Familie", kennung: nil)],
                                                 gruppe: nil, dienst: nil, in: anbindung.verzeichnis)
                == .abgelehnt("Pling sendet an genau einen Chat."))
        #expect(SiriNachrichtenAblauf.empfaenger([], gruppe: nil, dienst: nil, in: anbindung.verzeichnis) == .fehlt)
        #expect(SiriNachrichtenAblauf.empfaenger([], gruppe: "Familie", dienst: nil, in: anbindung.verzeichnis)
                == .erfolg(Self.familie))
    }

    // MARK: - A-35 Bestätigen und Senden

    @Test func bestaetigenSendetNichtUndSendenGenauEinmal() async {
        let anbindung = Anbindung()
        let angabe = [SiriEmpfaengerAngabe(name: "Anna", kennung: "!wa-anna")]
        let geprueft = await SiriNachrichtenAblauf.senden("  Bin gleich da  ", an: angabe, gruppe: nil, dienst: nil,
                                                         pruefe: true, bereit: bereit(anbindung))
        #expect(geprueft == .bereit(Self.annaWA))
        #expect(anbindung.gesendet.isEmpty, "confirm sendet nichts")
        let gesendet = await SiriNachrichtenAblauf.senden("  Bin gleich da  ", an: angabe, gruppe: nil, dienst: nil,
                                                         pruefe: false, bereit: bereit(anbindung))
        #expect(gesendet == .gesendet(Self.annaWA))
        #expect(anbindung.gesendet.map(\.0) == ["Bin gleich da"])
        #expect(anbindung.gesendet.map(\.1) == ["!wa-anna"])
    }

    @Test func mehrdeutigOderLeerSendetNie() async {
        let anbindung = Anbindung()
        let auswahl = await SiriNachrichtenAblauf.senden("Hallo", an: [.init(name: "Anna", kennung: nil)], gruppe: nil,
                                                        dienst: nil, pruefe: false, bereit: bereit(anbindung))
        #expect(auswahl == .fehlgeschlagen("Bitte wähle zuerst einen Chat."))
        let leer = await SiriNachrichtenAblauf.senden("   ", an: [.init(name: "Anna", kennung: "!wa-anna")], gruppe: nil,
                                                     dienst: nil, pruefe: false, bereit: bereit(anbindung))
        #expect(leer == .fehlgeschlagen(KurzbefehlFehler.leererText.text))
        #expect(anbindung.gesendet.isEmpty)
    }

    /// Review S1 carried over: a send the app path refused is reported, never "Gesendet".
    @Test func fehlgeschlagenesSendenWirdEhrlichGemeldet() async {
        let anbindung = Anbindung()
        anbindung.sendenGelingt = false
        let ergebnis = await SiriNachrichtenAblauf.senden("Hallo", an: [.init(name: "Anna", kennung: "!wa-anna")],
                                                         gruppe: nil, dienst: nil, pruefe: false, bereit: bereit(anbindung))
        #expect(ergebnis == .fehlgeschlagen(KurzbefehlFehler.sendenFehlgeschlagen.text))
    }

    /// A cold start whose chats do not arrive within the deadline ends in "open Pling", for every step, and sends
    /// nothing. The deadline itself is `KurzbefehlZentrale.bereit` (see `zentraleWartetUndStartetEinmal`).
    @Test func kaltstartOhneFristVerlangtDieApp() async {
        let anbindung = Anbindung()
        let zuSpaet: SiriNachrichtenAblauf.Bereit = { throw KurzbefehlFehler.nichtBereit }
        let abgemeldet: SiriNachrichtenAblauf.Bereit = { throw KurzbefehlFehler.nichtAngemeldet }
        let angabe = [SiriEmpfaengerAngabe(name: "Anna", kennung: "!wa-anna")]
        #expect(await SiriNachrichtenAblauf.senden("Hallo", an: angabe, gruppe: nil, dienst: nil, pruefe: true,
                                                   bereit: zuSpaet) == .appStarten(KurzbefehlFehler.nichtBereit.text))
        #expect(await SiriNachrichtenAblauf.senden("Hallo", an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                   bereit: abgemeldet) == .appStarten(KurzbefehlFehler.nichtAngemeldet.text))
        #expect(await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(), bereit: zuSpaet)
                == .appStarten(KurzbefehlFehler.nichtBereit.text))
        #expect(await SiriNachrichtenAblauf.markieren(["!wa-anna|$1|300000|1"], bereit: zuSpaet)
                == .appStarten(KurzbefehlFehler.nichtBereit.text))
        #expect(anbindung.gesendet.isEmpty)
    }

    // MARK: - A-38 Vorlesen

    private func nachricht(_ id: String, raum: String, von: String, name: String, zeit: Double, text: String,
                           art: MNAccess.MessageKind = .text) -> ReadMessage {
        ReadMessage(eventID: id, roomID: raum, senderID: von, senderName: name,
                    timestamp: Date(timeIntervalSince1970: zeit), body: text, kind: art, isEdited: false,
                    isEncrypted: false)
    }

    @Test func liestNurUngeleseneFremdeNachrichtenGesaeubert() async {
        let anbindung = Anbindung()
        anbindung.ungelesen = [UngelesenerChat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp,
                                               istGruppe: false, anzahl: 2)]
        anbindung.port.seiten["!wa-anna"] = [
            // Newest first, as the port answers.
            nachricht("$3", raum: "!wa-anna", von: "@wa_anna:labor.invalid", name: "Anna\u{202E}", zeit: 30,
                      text: "Zweite\nZeile\u{200F} erfunden"),
            nachricht("$2", raum: "!wa-anna", von: "@wa_anna:labor.invalid", name: "Anna", zeit: 20, text: "Bild.jpg",
                      art: .image),
            nachricht("$1", raum: "!wa-anna", von: "@wa_anna:labor.invalid", name: "Anna", zeit: 10, text: "alt"),
        ]
        anbindung.port.seiten["!tg-anna"] = [nachricht("$9", raum: "!tg-anna", von: "@tg:labor.invalid", name: "Anna",
                                                       zeit: 40, text: "gelesen")]
        let ergebnis = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(), bereit: bereit(anbindung))
        guard case .nachrichten(let liste) = ergebnis else { Issue.record("\(ergebnis)"); return }
        #expect(liste.map(Self.kurz) == ["!wa-anna|$2", "!wa-anna|$3"], "nur die zwei ungelesenen, älteste zuerst")
        #expect(liste.map(\.text) == ["Bild", "Zweite Zeile erfunden"], "Fremdtext gesäubert, Anhang nur als Art")
        #expect(liste.map(\.absender) == ["Anna", "Anna"])
        #expect(liste.allSatisfy { $0.chat == Self.annaWA })
        #expect(anbindung.port.gelesen.map(\.0) == ["!wa-anna"], "kein gelesener Chat wird abgefragt")
        #expect(anbindung.markiert.isEmpty, "Vorlesen markiert nichts")
    }

    @Test func eigeneNachrichtenUndArchivWerdenNichtVorgelesen() async {
        let anbindung = Anbindung(kandidaten: [Self.annaWA])
        anbindung.ungelesen = [
            UngelesenerChat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istGruppe: false, anzahl: 2),
            // An unread chat outside the directory (archived): never read.
            UngelesenerChat(roomID: "!archiv", anzeigename: "Archiv", netzwerk: .whatsapp, istGruppe: false, anzahl: 1),
        ]
        anbindung.port.seiten["!wa-anna"] = [
            nachricht("$2", raum: "!wa-anna", von: "@ich:labor.invalid", name: "Ich", zeit: 20, text: "meins"),
            nachricht("$1", raum: "!wa-anna", von: "@wa_anna:labor.invalid", name: "Anna", zeit: 10, text: "ihrs"),
        ]
        anbindung.port.seiten["!archiv"] = [nachricht("$5", raum: "!archiv", von: "@x:labor.invalid", name: "X",
                                                      zeit: 5, text: "archiviert")]
        let ergebnis = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(), bereit: bereit(anbindung))
        #expect(ergebnis == .nachrichten([SiriGeleseneNachricht(kennung: "!wa-anna|$1|10000|0", chat: Self.annaWA, absender: "Anna",
                                                                zeit: Date(timeIntervalSince1970: 10), text: "ihrs",
                                                                art: .text)]))
        #expect(!anbindung.port.gelesen.contains { $0.0 == "!archiv" })
    }

    @Test func absenderUndGruppeEngenEinUndEinFehlerSchweigtNurSeinenChat() async {
        let anbindung = Anbindung()
        anbindung.ungelesen = [
            UngelesenerChat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istGruppe: false, anzahl: 1),
            UngelesenerChat(roomID: "!tg-anna", anzeigename: "Anna", netzwerk: .telegram, istGruppe: false, anzahl: 1),
            UngelesenerChat(roomID: "!sig-familie", anzeigename: "Familie", netzwerk: .signal, istGruppe: true, anzahl: 2),
        ]
        anbindung.port.fehlerRaeume = ["!tg-anna"]
        anbindung.port.seiten["!wa-anna"] = [nachricht("$a", raum: "!wa-anna", von: "@wa:labor.invalid", name: "Anna",
                                                       zeit: 10, text: "direkt")]
        anbindung.port.seiten["!sig-familie"] = [
            nachricht("$f2", raum: "!sig-familie", von: "@sig-bert:labor.invalid", name: "Bert", zeit: 30, text: "Bert"),
            nachricht("$f1", raum: "!sig-familie", von: "@sig-anna:labor.invalid", name: "Anna Berg", zeit: 20, text: "Gruppe"),
        ]
        let vonAnna = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(absender: ["Anna"]), bereit: bereit(anbindung))
        guard case .nachrichten(let anna) = vonAnna else { Issue.record("\(vonAnna)"); return }
        #expect(anna.map(Self.kurz) == ["!wa-anna|$a", "!sig-familie|$f1"])
        let familie = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(gruppen: ["Familie"]), bereit: bereit(anbindung))
        guard case .nachrichten(let gruppe) = familie else { Issue.record("\(familie)"); return }
        #expect(gruppe.map(Self.kurz) == ["!sig-familie|$f1", "!sig-familie|$f2"])
    }

    // MARK: - A-38 Als gelesen

    @Test func alsGelesenWirktNurInPlingJeChatEinmal() async {
        let anbindung = Anbindung()
        let ergebnis = await SiriNachrichtenAblauf.markieren(["!wa-anna|$1|200000|1", "!wa-anna|$2|300000|1",
                                                              "!archiv|$3|1|1", "kaputt"],
                                                             bereit: bereit(anbindung))
        #expect(ergebnis == .gesetzt([Self.annaWA]))
        #expect(anbindung.markiert == ["!wa-anna"], "nur über markiereGelesen (lokal), einmal je Chat")
        #expect(anbindung.markiertBis == ["$2"], "Review L2: quittiert wird die jüngste vorgelesene Nachricht")
        #expect(await SiriNachrichtenAblauf.markieren(["!archiv|$3|1|1"], ueber: anbindung) == .nichtGefunden)
    }

    /// Review W4 M3: "als gelesen" is one Siri step of 8.5 s. The wait for the inbox counts, and the mark gets only
    /// what is left, never an open-ended wait for the network.
    @Test func alsGelesenBekommtNurDieRestfristDesSchritts() async {
        let anbindung = Anbindung()
        var jetzt = ContinuousClock.now
        let start = jetzt
        let langsam: SiriNachrichtenAblauf.Bereit = { jetzt = jetzt.advanced(by: .seconds(6)); return anbindung }
        let ergebnis = await SiriNachrichtenAblauf.markieren(["!wa-anna|$2|300000|1"], bereit: langsam, uhr: { jetzt })
        #expect(ergebnis == .gesetzt([Self.annaWA]))
        #expect(anbindung.markiertFrist == [SiriNachrichtenAblauf.schrittBudget - start.duration(to: jetzt)])
        #expect(anbindung.markiertFrist.allSatisfy { $0 <= .milliseconds(2500) })
        jetzt = jetzt.advanced(by: .seconds(5))  // past the budget: no time for the server, never negative
        _ = await SiriNachrichtenAblauf.markieren(["!wa-anna|$2|300000|1"], ueber: anbindung, beginn: start, uhr: { jetzt })
        #expect(anbindung.markiertFrist.last == .zero)
    }

    /// Review M2: 25 unread, Siri reads 10; "als gelesen" must not hide the 15 nobody heard. A chat read completely
    /// is marked, one with a newer message since the read-out is not.
    @Test func alsGelesenNurFuerVollstaendigVorgeleseneChats() async {
        let anbindung = Anbindung()
        anbindung.ungelesen = [UngelesenerChat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp,
                                               istGruppe: false, anzahl: 25)]
        anbindung.port.seiten["!wa-anna"] = (1...25).reversed().map {
            nachricht("$\($0)", raum: "!wa-anna", von: "@wa:labor.invalid", name: "Anna", zeit: Double($0), text: "n\($0)")
        }
        guard case .nachrichten(let liste) = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(), bereit: bereit(anbindung))
        else { Issue.record("kein Vorlesen"); return }
        #expect(liste.count == 10)
        #expect(liste.allSatisfy { SiriNachrichtenAblauf.zerlege(kennung: $0.kennung)?.vollstaendig == false })
        #expect(await SiriNachrichtenAblauf.markieren(liste.map(\.kennung), ueber: anbindung)
                == .teilweise(gesetzt: [], offen: [Self.annaWA]))
        #expect(anbindung.markiert.isEmpty, "15 ungehörte Nachrichten bleiben ungelesen")

        // Complete read-out, but a newer message arrived since (the chat's activity is later than the newest read).
        let neuer = SiriNachrichtenAblauf.kennung(roomID: "!wa-anna", eventID: "$1",
                                                  zeit: Date(timeIntervalSince1970: 299), vollstaendig: true)
        #expect(await SiriNachrichtenAblauf.markieren([neuer], ueber: anbindung) == .teilweise(gesetzt: [], offen: [Self.annaWA]))
        let ganz = SiriNachrichtenAblauf.kennung(roomID: "!tg-anna", eventID: "$1",
                                                 zeit: Date(timeIntervalSince1970: 200), vollstaendig: true)
        #expect(await SiriNachrichtenAblauf.markieren([ganz, neuer], ueber: anbindung)
                == .teilweise(gesetzt: [Self.annaTG], offen: [Self.annaWA]))
        #expect(anbindung.markiert == ["!tg-anna"])
    }

    @Test func kennungTraegtRaumEreignisZeitUndVollstaendigkeit() {
        let kennung = SiriNachrichtenAblauf.kennung(roomID: "!raum:labor.invalid", eventID: "$ereignis",
                                                    zeit: Date(timeIntervalSince1970: 1.5), vollstaendig: true)
        #expect(kennung == "!raum:labor.invalid|$ereignis|1500|1")
        #expect(SiriNachrichtenAblauf.zerlege(kennung: kennung)
                == .init(raum: "!raum:labor.invalid", ereignis: "$ereignis", zeitMs: 1500, vollstaendig: true))
        #expect(SiriNachrichtenAblauf.raum(ausKennung: kennung) == "!raum:labor.invalid")
        #expect(SiriNachrichtenAblauf.raum(ausKennung: "ohne") == nil)
        #expect(SiriNachrichtenAblauf.raum(ausKennung: "|$x|1|1") == nil)
        #expect(SiriNachrichtenAblauf.raum(ausKennung: "!r|$x") == nil, "alte Kennung ohne Zeit markiert nichts")
    }

    // MARK: - Review M1, N1: Antwort und Dienst

    /// Review M1: "Antworten" on Bob's message in the group goes to the group, even though Bob has a direct chat.
    @Test func antwortGehtInDenChatDerVorgelesenenNachricht() async {
        let bob = SiriKandidat(roomID: "!sig-bob", anzeigename: "Bob", netzwerk: .signal, istDirekt: true,
                               letzteAktivitaet: Date(timeIntervalSince1970: 50))
        let anbindung = Anbindung(kandidaten: [Self.familie, bob])
        let angabe = [SiriEmpfaengerAngabe(name: "Bob", kennung: nil)]
        #expect(SiriNachrichtenAblauf.empfaenger(angabe, gruppe: nil, dienst: nil, konversation: "!sig-familie",
                                                 in: anbindung.verzeichnis) == .erfolg(Self.familie))
        let gesendet = await SiriNachrichtenAblauf.senden("Bin dabei", an: angabe, gruppe: nil, dienst: nil,
                                                          konversation: "!sig-familie", pruefe: false,
                                                          bereit: bereit(anbindung))
        #expect(gesendet == .gesendet(Self.familie))
        #expect(anbindung.gesendet.map(\.1) == ["!sig-familie"], "nie in Bobs Direktchat")
        #expect(SiriNachrichtenAblauf.empfaenger(angabe, gruppe: nil, dienst: nil, konversation: "!weg",
                                                 in: anbindung.verzeichnis)
                == .abgelehnt(KurzbefehlFehler.chatUnbekannt.text), "kein Rückfall auf den Namen")
    }

    /// Review N1: a remembered WhatsApp person with "auf Telegram" in the sentence goes to Telegram, never silently
    /// to the remembered WhatsApp chat.
    @Test func kennungswegPrueftDenGenanntenDienst() {
        let anbindung = Anbindung()
        let angabe = [SiriEmpfaengerAngabe(name: "Anna · WhatsApp", kennung: "!wa-anna")]
        #expect(SiriNachrichtenAblauf.empfaenger(angabe, gruppe: nil, dienst: .telegram, in: anbindung.verzeichnis)
                == .erfolg(Self.annaTG))
        #expect(SiriNachrichtenAblauf.empfaenger(angabe, gruppe: nil, dienst: .signal, in: anbindung.verzeichnis)
                != .erfolg(Self.annaWA))
        #expect(SiriNachrichtenAblauf.empfaenger(angabe, gruppe: nil, dienst: .whatsapp, in: anbindung.verzeichnis)
                == .erfolg(Self.annaWA))
    }

    /// Review W2-G4b N4: a named service wins over the remembered conversation, too.
    @Test func genannterDienstGewinntAuchUeberDieKonversation() {
        let anbindung = Anbindung()
        #expect(SiriNachrichtenAblauf.empfaenger([], gruppe: nil, dienst: .telegram, konversation: "!wa-anna",
                                                 in: anbindung.verzeichnis) == .erfolg(Self.annaTG))
        #expect(SiriNachrichtenAblauf.empfaenger([], gruppe: nil, dienst: nil, konversation: "!wa-anna",
                                                 in: anbindung.verzeichnis) == .erfolg(Self.annaWA))
    }

    // MARK: - Review M3: Fristen

    /// A clock the test moves forward.
    final class Uhr {
        var jetzt = ContinuousClock.now
    }

    /// A send that could not start in time is not started; Siri hears "open Pling", nothing goes out.
    @Test func zuWenigRestzeitSendetNicht() async {
        let anbindung = Anbindung()
        let uhr = Uhr()
        let langsam: SiriNachrichtenAblauf.Bereit = {
            uhr.jetzt = uhr.jetzt.advanced(by: SiriNachrichtenAblauf.schrittBudget - .seconds(1))
            return anbindung
        }
        let ergebnis = await SiriNachrichtenAblauf.senden("Hallo", an: [.init(name: "Anna", kennung: "!wa-anna")],
                                                         gruppe: nil, dienst: nil, pruefe: false, bereit: langsam,
                                                         uhr: { uhr.jetzt })
        #expect(ergebnis == .appStarten(KurzbefehlFehler.nichtBereit.text))
        #expect(anbindung.gesendet.isEmpty)
    }

    /// Review W2-G4b M3: a send that finished after Siri's own limit is not repeated within 30 s, and the user hears
    /// that it already went out (never a silent "sent"). One that finished in time leaves nothing behind: the same
    /// short text a minute later goes out again.
    @Test func verspaeteteSendungWirdNichtWiederholt() async {
        let anbindung = Anbindung()
        let uhr = Uhr()
        final class Spaet: KurzbefehlAnbindung {
            let innen: Anbindung
            let uhr: Uhr
            var dauer: Duration = .seconds(10)
            init(_ innen: Anbindung, _ uhr: Uhr) { self.innen = innen; self.uhr = uhr }
            var zustand: KurzbefehlZustand { innen.zustand }
            var verzeichnis: SiriVerzeichnis { innen.verzeichnis }
            var ungelesen: [UngelesenerChat] { [] }
            var eigeneKennung: String? { nil }
            func bereitmachen() async {}
            func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand {
                uhr.jetzt = uhr.jetzt.advanced(by: dauer)
                return await innen.sende(text, an: roomID, frist: frist)
            }
            func oeffne(_ roomID: String) {}
            func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool { false }
            func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T { await arbeit(innen.port) }
        }
        let spaet = Spaet(anbindung, uhr)
        let text = "Einmalig \(UUID().uuidString)"
        let angabe = [SiriEmpfaengerAngabe(name: "Anna", kennung: "!wa-anna")]
        _ = await SiriNachrichtenAblauf.senden(text, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                               bereit: { spaet }, uhr: { uhr.jetzt })
        let nochmal = await SiriNachrichtenAblauf.senden(text, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                         bereit: { spaet }, uhr: { uhr.jetzt })
        #expect(nochmal == .fehlgeschlagen("Diese Nachricht ging eben schon raus."))
        #expect(anbindung.gesendet.count == 1, "nie doppelt gesendet")

        spaet.dauer = .seconds(6)
        let kurz = "Ok \(UUID().uuidString)"
        #expect(await SiriNachrichtenAblauf.senden(kurz, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                   bereit: { spaet }, uhr: { uhr.jetzt }) == .gesendet(Self.annaWA))
        uhr.jetzt = uhr.jetzt.advanced(by: .seconds(60))
        #expect(await SiriNachrichtenAblauf.senden(kurz, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                   bereit: { spaet }, uhr: { uhr.jetzt }) == .gesendet(Self.annaWA))
        #expect(anbindung.gesendet.filter { $0.0 == kurz }.count == 2, "eine gewollte Wiederholung geht raus")
    }

    /// Review W2-G4b M2: no server answer within the step: Siri hears "open Pling", never "sent". Siri keeps no memory
    /// of it (W2-G4c M2): a repeat goes to the app's send path, which refuses a duplicate while the first is open and
    /// lets it through after a late failure. The send gets only what is left of the budget.
    @Test func ohneAntwortInDerFristNieGesendet() async {
        let anbindung = Anbindung()
        anbindung.nochUnterwegs = true
        let text = "Unterwegs \(UUID().uuidString)"
        let angabe = [SiriEmpfaengerAngabe(name: "Anna", kennung: "!wa-anna")]
        let ergebnis = await SiriNachrichtenAblauf.senden(text, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                         bereit: bereit(anbindung))
        #expect(ergebnis == .appStarten(KurzbefehlFehler.nochUnterwegs.text))
        anbindung.nochUnterwegs = false
        #expect(await SiriNachrichtenAblauf.senden(text, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                   bereit: bereit(anbindung)) == .gesendet(Self.annaWA),
                "eine Wiederholung nach einem späten Fehlschlag wird nicht blockiert")
        #expect(anbindung.gesendet.count == 2)
        anbindung.schonGesendet = true
        #expect(await SiriNachrichtenAblauf.senden(text, an: angabe, gruppe: nil, dienst: nil, pruefe: false,
                                                   bereit: bereit(anbindung))
                == .fehlgeschlagen("Diese Nachricht ging eben schon raus."))
        #expect(anbindung.fristen.allSatisfy { $0 <= SiriNachrichtenAblauf.schrittBudget && $0 >= SiriNachrichtenAblauf.mindestRest })
    }

    /// A chat whose page hangs costs at most the read deadline; the others are still read out.
    @Test func haengenderChatKostetNurDieLesefrist() async {
        final class HaengenderPort: MessageReadPort, @unchecked Sendable {
            let innen: FakeLesePort
            init(_ innen: FakeLesePort) { self.innen = innen }
            func status() async throws -> PortStatus { try await innen.status() }
            func rooms() async throws -> [ReadRoom] { [] }
            func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage {
                if roomID == "!tg-anna" { try await Task.sleep(for: .seconds(60)) } // warte-ok: simuliert einen hängenden Chat
                return try await innen.messages(roomID: roomID, limit: limit, before: before)
            }
            func event(roomID: String, eventID: String) async throws -> ReadMessage? { nil }
            func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage {
                PortPage(messages: [])
            }
        }
        let anbindung = Anbindung()
        anbindung.ungelesen = [
            UngelesenerChat(roomID: "!tg-anna", anzeigename: "Anna", netzwerk: .telegram, istGruppe: false, anzahl: 1),
            UngelesenerChat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istGruppe: false, anzahl: 1),
        ]
        anbindung.port.seiten["!wa-anna"] = [nachricht("$a", raum: "!wa-anna", von: "@wa:labor.invalid", name: "Anna",
                                                       zeit: 10, text: "da")]
        let port = HaengenderPort(anbindung.port)
        let start = ContinuousClock.now
        let liste = await SiriNachrichtenAblauf.lesen(SiriLeseanfrage(), verzeichnis: anbindung.verzeichnis,
                                                      ungelesen: anbindung.ungelesen, eigene: nil, port: port,
                                                      rest: { max(.zero, .milliseconds(300) - start.duration(to: .now)) })
        #expect(start.duration(to: .now) < .seconds(5), "die Frist hält, auch wenn ein Chat hängt")
        #expect(liste.map(Self.kurz).allSatisfy { $0.hasPrefix("!wa-anna") })
        #expect(liste.allSatisfy { SiriNachrichtenAblauf.zerlege(kennung: $0.kennung)?.vollstaendig == true })
    }
}
