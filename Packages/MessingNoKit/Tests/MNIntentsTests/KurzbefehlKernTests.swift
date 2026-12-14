import Foundation
import Testing
import MNAccess
@testable import MNIntents
@testable import MNMatrix

/// A-40: the App Intents core with invented chats. The intents themselves run through the simulator lab
/// (`Scripts/siri-intents-sim.sh`); here the rules they call are pinned without the system. Serialized: several tests
/// register a binding in the one global `KurzbefehlZentrale`.
@Suite(.serialized) @MainActor struct KurzbefehlKernTests {
    static let annaWA = SiriKandidat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istDirekt: true,
                                     letzteAktivitaet: Date(timeIntervalSince1970: 300))
    static let annaTG = SiriKandidat(roomID: "!tg-anna", anzeigename: "Anna", netzwerk: .telegram, istDirekt: true,
                                     letzteAktivitaet: Date(timeIntervalSince1970: 200))
    static let bert = SiriKandidat(roomID: "!slack-bert", anzeigename: "Bert", netzwerk: .slack, istDirekt: true,
                                   letzteAktivitaet: Date(timeIntervalSince1970: 100))

    final class FakeAnbindung: KurzbefehlAnbindung {
        var zustand: KurzbefehlZustand = .bereit
        var verzeichnis = SiriVerzeichnis(kandidaten: [KurzbefehlKernTests.annaWA, KurzbefehlKernTests.annaTG,
                                                       KurzbefehlKernTests.bert])
        var ungelesen: [UngelesenerChat] = []
        var gesendet: [(String, String)] = []
        var sendenGelingt = true
        /// What a send that got through reports; `unterwegs` and `schonGesendet` still record it as handed over.
        var sendeausgang: Sendestand = .gesendet
        var fristen: [Duration] = []
        var gestartet = 0
        var startHaengt = false
        /// A cold start: loading until `bereitmachen` ran, like `InboxKurzbefehle` with a stored session.
        var bereitErstNachStart = false
        func bereitmachen() async {
            gestartet += 1
            if bereitErstNachStart { zustand = .bereit }
            if startHaengt { try? await Task.sleep(for: .seconds(60)) } // warte-ok: simuliert einen hängenden Start
        }
        func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand {
            fristen.append(frist)
            guard sendenGelingt else { return .fehlgeschlagen }
            gesendet.append((text, roomID))
            return sendeausgang
        }
        func oeffne(_ roomID: String) {}
        func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool { true }
        var eigeneKennung: String? { nil }
        func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T { await arbeit(FakeLesePort()) }
    }

    struct Nein: Error {}

    @Test func annaLiefertBeideDienste() {
        let fake = FakeAnbindung()
        let treffer = KurzbefehlAblauf.treffer("Anna", in: fake.verzeichnis)
        #expect(Set(treffer.map(\.netzwerk)) == [.whatsapp, .telegram])
        #expect(KurzbefehlAblauf.treffer("Anna über Telegram", in: fake.verzeichnis).map(\.roomID) == ["!tg-anna"])
        #expect(KurzbefehlAblauf.treffer("Clara", in: fake.verzeichnis).isEmpty)
    }

    @Test func entityTraegtDienstUndKeinenText() {
        let entity = ChatEntity(Self.annaWA)
        #expect(entity.id == "!wa-anna")
        #expect(entity.name == "Anna")
        #expect(entity.dienst == "WhatsApp")
        #expect(entity.istGruppe == false)
    }

    @Test func sendenErstNachBestaetigung() async throws {
        let fake = FakeAnbindung()
        var zeile: String?
        var gesendetBeiBestaetigung = -1
        let antwort = try await KurzbefehlAblauf.senden("  Ich komme später  ", an: "!wa-anna", ueber: fake) {
            zeile = $0
            gesendetBeiBestaetigung = fake.gesendet.count
        }
        #expect(gesendetBeiBestaetigung == 0, "die Bestätigung kommt vor dem Senden")
        #expect(zeile == "An Anna · WhatsApp: „Ich komme später“")
        #expect(fake.gesendet.map(\.0) == ["Ich komme später"])
        #expect(fake.gesendet.map(\.1) == ["!wa-anna"])
        #expect(antwort == "Gesendet an Anna · WhatsApp.")
    }

    @Test func abgelehnteBestaetigungSendetNichts() async {
        let fake = FakeAnbindung()
        await #expect(throws: Nein.self) {
            try await KurzbefehlAblauf.senden("Hallo", an: "!wa-anna", ueber: fake) { _ in throw Nein() }
        }
        #expect(fake.gesendet.isEmpty)
    }

    @Test func leererTextUndUnbekannterChatFragenNichtErst() async {
        let fake = FakeAnbindung()
        var gefragt = false
        await #expect(throws: KurzbefehlFehler.leererText) {
            try await KurzbefehlAblauf.senden("   ", an: "!wa-anna", ueber: fake) { _ in gefragt = true }
        }
        await #expect(throws: KurzbefehlFehler.chatUnbekannt) {
            try await KurzbefehlAblauf.senden("Hallo", an: "!archiv", ueber: fake) { _ in gefragt = true }
        }
        #expect(!gefragt)
        #expect(fake.gesendet.isEmpty)
    }

    @Test func fehlgeschlagenesSendenWirdNichtAlsErfolgGemeldet() async {
        let fake = FakeAnbindung()
        fake.sendenGelingt = false
        await #expect(throws: KurzbefehlFehler.sendenFehlgeschlagen) {
            try await KurzbefehlAblauf.senden("Hallo", an: "!wa-anna", ueber: fake) { _ in }
        }
    }

    /// A-37: a notification reply goes through the binding's send, trimmed, into exactly the notification's room.
    @Test func mitteilungsAntwortSendetInDenRaum() async {
        let fake = FakeAnbindung()
        let stand = await KurzbefehlAblauf.antworten("  Erfundene Antwort \n", an: "!slack-bert", bereit: { fake })
        #expect(stand == .gesendet)
        #expect(KurzbefehlAblauf.antwortHinweis(stand) == nil)
        #expect(fake.gesendet.map(\.0) == ["Erfundene Antwort"])
        #expect(fake.gesendet.map(\.1) == ["!slack-bert"])
    }

    /// A-37: success only when the server took it; a refused send, an empty text and a binding that never got ready
    /// all report failure, so the caller shows „Antwort nicht gesendet“.
    @Test func mitteilungsAntwortMeldetErstEchtenErfolg() async {
        let fake = FakeAnbindung()
        fake.sendenGelingt = false
        #expect(await KurzbefehlAblauf.antworten("Hallo", an: "!wa-anna", bereit: { fake }) == .fehlgeschlagen)
        fake.sendenGelingt = true
        #expect(await KurzbefehlAblauf.antworten("   ", an: "!wa-anna", bereit: { fake }) == .fehlgeschlagen)
        #expect(await KurzbefehlAblauf.antworten("Hallo", an: "!wa-anna", bereit: { throw KurzbefehlFehler.nichtBereit })
            == .fehlgeschlagen)
        #expect(fake.gesendet.isEmpty)
        #expect(KurzbefehlAblauf.antwortHinweis(.fehlgeschlagen)?.titel == "Antwort nicht gesendet")
    }

    /// W2 integration: the reply waits as long as every background send (20 s) and reports honestly. Still under way
    /// is „wird noch gesendet“, never „nicht gesendet“ (it stays queued); a repeat of one that went out late says it
    /// already went out. No notice ever carries the text.
    @Test func mitteilungsAntwortMeldetUnterwegsUndSchonGesendetEhrlich() async {
        let fake = FakeAnbindung()
        fake.sendeausgang = .unterwegs
        let unterwegs = await KurzbefehlAblauf.antworten("Erfundene Antwort", an: "!wa-anna", bereit: { fake })
        #expect(unterwegs == .unterwegs)
        #expect(fake.fristen == [InboxModel.sendequittungsFrist])
        #expect(InboxModel.sendequittungsFrist == .seconds(20))
        let hinweisUnterwegs = KurzbefehlAblauf.antwortHinweis(unterwegs)
        #expect(hinweisUnterwegs?.titel == "Antwort wird noch gesendet")
        fake.sendeausgang = .schonGesendet
        let schon = await KurzbefehlAblauf.antworten("Erfundene Antwort", an: "!wa-anna", bereit: { fake })
        #expect(schon == .schonGesendet)
        #expect(KurzbefehlAblauf.antwortHinweis(schon)?.titel == "Antwort schon gesendet")
        for stand in [Sendestand.fehlgeschlagen, .unterwegs, .schonGesendet] {
            let hinweis = KurzbefehlAblauf.antwortHinweis(stand)
            #expect(hinweis?.titel.contains("nicht gesendet") == (stand == .fehlgeschlagen))
            #expect(hinweis.map { !($0.titel + $0.text).contains("Erfundene Antwort") } == true)
        }
    }

    /// A-37, cold start in the background: the default path goes through the registered binding and starts it first
    /// (the iPhone's `start` switches to background mode before the restore, Review S2). Since Review M3 the start
    /// is only kicked off, so the binding is loading until it ran, as on a real cold start.
    @Test func mitteilungsAntwortStartetDieAnbindungZuerst() async {
        let fake = FakeAnbindung()
        fake.zustand = .laedt
        fake.bereitErstNachStart = true
        KurzbefehlZentrale.registriere(fake)
        defer { KurzbefehlZentrale.entferne() }
        #expect(await KurzbefehlAblauf.antworten("Hallo", an: "!wa-anna") == .gesendet)
        #expect(fake.gestartet == 1)
        #expect(fake.gesendet.map(\.1) == ["!wa-anna"])
    }

    @Test func ungelesenNenntNamenUndDienst() {
        let chats = (1...7).map {
            UngelesenerChat(roomID: "!r\($0)", anzeigename: "Chat \($0)", netzwerk: .signal, istGruppe: $0 == 1, anzahl: 2)
        }
        #expect(KurzbefehlAblauf.ungelesenAntwort([]) == "Keine ungelesenen Chats in Pling.")
        #expect(KurzbefehlAblauf.ungelesenAntwort(Array(chats.prefix(1))) == "1 ungelesener Chat: Chat 1 (Signal, Gruppe).")
        #expect(KurzbefehlAblauf.ungelesenAntwort(chats)
            == "7 ungelesene Chats: Chat 1 (Signal, Gruppe), Chat 2 (Signal), Chat 3 (Signal), Chat 4 (Signal), Chat 5 (Signal) und 2 weitere.")
    }

    @Test func vorschlaegeSindBegrenzt() {
        let viele = (0..<100).map { SiriKandidat(roomID: "!r\($0)", anzeigename: "Person \($0)", netzwerk: .whatsapp, istDirekt: true) }
        #expect(KurzbefehlAblauf.vorschlaege(SiriVerzeichnis(kandidaten: viele)).count == KurzbefehlAblauf.vorschlagsgrenze)
    }

    @Test func zentraleWartetUndStartetEinmal() async throws {
        let fake = FakeAnbindung()
        fake.zustand = .laedt
        KurzbefehlZentrale.registriere(fake)
        defer { KurzbefehlZentrale.entferne() }
        await #expect(throws: KurzbefehlFehler.nichtBereit) {
            _ = try await KurzbefehlZentrale.bereit(frist: .milliseconds(50), takt: .milliseconds(10))
        }
        #expect(fake.gestartet == 1)
        fake.zustand = .abgemeldet
        await #expect(throws: KurzbefehlFehler.nichtAngemeldet) {
            _ = try await KurzbefehlZentrale.bereit(frist: .milliseconds(50), takt: .milliseconds(10))
        }
        fake.zustand = .bereit
        _ = try await KurzbefehlZentrale.bereit(frist: .milliseconds(50), takt: .milliseconds(10))
    }

    /// Review M3: a start that hangs (restore, keychain, network) does not hold the step past its deadline.
    @Test func haengenderStartHaeltDieFristEin() async {
        let fake = FakeAnbindung()
        fake.zustand = .laedt
        fake.startHaengt = true
        KurzbefehlZentrale.registriere(fake)
        defer { KurzbefehlZentrale.entferne() }
        let start = ContinuousClock.now
        await #expect(throws: KurzbefehlFehler.nichtBereit) {
            _ = try await KurzbefehlZentrale.bereit(frist: .milliseconds(100), takt: .milliseconds(10))
        }
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(fake.gestartet == 1)
    }
}
