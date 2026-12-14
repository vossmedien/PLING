import Foundation
import Testing
import MNAccess
@testable import MNIntents
@testable import MNMatrix

/// A-41: "Standort senden" refuses a service that cannot carry a location before anything opens, and otherwise only
/// hands the open chat a request for Pling's own sheet. It never sends by itself.
@Suite @MainActor struct StandortKurzbefehlTests {
    final class Anbindung: KurzbefehlAnbindung {
        var zustand: KurzbefehlZustand = .bereit
        var verzeichnis = SiriVerzeichnis(kandidaten: [
            SiriKandidat(roomID: "!wa-anna", anzeigename: "Anna", netzwerk: .whatsapp, istDirekt: true),
            SiriKandidat(roomID: "!slack-bert", anzeigename: "Bert", netzwerk: .slack, istDirekt: true),
        ])
        var ungelesen: [UngelesenerChat] = []
        var geoeffnet: [String] = []
        var gesendet = 0
        func bereitmachen() async {}
        func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand { gesendet += 1; return .gesendet }
        func oeffne(_ roomID: String) { geoeffnet.append(roomID) }
        func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool { true }
        var eigeneKennung: String? { nil }
        func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T { await arbeit(FakeLesePort()) }
    }

    @Test func slackLehntMitGrundAbUndOeffnetNichts() {
        let anbindung = Anbindung()
        let auftraege = KurzbefehlAuftraege()
        #expect {
            _ = try KurzbefehlAblauf.standortZeigen("!slack-bert", ueber: anbindung, auftraege: auftraege)
        } throws: { fehler in
            guard case KurzbefehlFehler.abgelehnt(let grund) = fehler else { return false }
            return grund == TeilenKatalog.faehigkeit(.standort, netzwerk: .slack).empfehlung && !grund.isEmpty
        }
        #expect(anbindung.geoeffnet.isEmpty)
        #expect(auftraege.standortRaum == nil)
    }

    @Test func whatsappOeffnetDasBlattEinmalUndSendetNicht() throws {
        let anbindung = Anbindung()
        let auftraege = KurzbefehlAuftraege()
        let antwort = try KurzbefehlAblauf.standortZeigen("!wa-anna", ueber: anbindung, auftraege: auftraege)
        #expect(anbindung.geoeffnet == ["!wa-anna"])
        #expect(anbindung.gesendet == 0)
        #expect(antwort.contains("Anna · WhatsApp"))
        #expect(!auftraege.nimmStandort(fuer: "!slack-bert"), "ein anderer Chat nimmt den Auftrag nicht")
        #expect(auftraege.nimmStandort(fuer: "!wa-anna"))
        #expect(!auftraege.nimmStandort(fuer: "!wa-anna"), "der Auftrag gilt genau einmal")
    }
}
