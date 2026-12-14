import Foundation
import Testing
@testable import MNIntents
@testable import MNMatrix

/// A-36: the names Siri may learn. Invented chats only.
@Suite struct SiriVokabularRegelTests {
    private func k(_ id: String, _ name: String, _ netz: Network = .whatsapp, direkt: Bool = true,
                   minute: Int, stumm: Bool = false) -> SiriKandidat {
        SiriKandidat(roomID: id, anzeigename: name, netzwerk: netz, istDirekt: direkt,
                     letzteAktivitaet: Date(timeIntervalSince1970: TimeInterval(minute * 60)), istStumm: stumm)
    }

    @Test func aktivsteZuerstJederNameEinmalGruppenGetrennt() {
        let verzeichnis = SiriVerzeichnis(kandidaten: [
            k("!a1", "Anna", minute: 9), k("!a2", "Anna", .telegram, minute: 8), k("!b", "Bert", .slack, minute: 7),
            k("!f", "Familie", direkt: false, minute: 6), k("!s", "Stumm", minute: 10, stumm: true),
        ])
        let namen = SiriVokabularRegel.namen(verzeichnis)
        #expect(namen.kontakte == ["Anna", "Bert"])
        #expect(namen.gruppen == ["Familie"])
    }

    @Test func grenzeGiltJeTyp() {
        let viele = (0..<50).map { k("!p\($0)", "Person \($0)", minute: $0) }
        let namen = SiriVokabularRegel.namen(SiriVerzeichnis(kandidaten: viele), grenze: 5)
        #expect(namen.kontakte == ["Person 49", "Person 48", "Person 47", "Person 46", "Person 45"])
        #expect(namen.gruppen.isEmpty)
    }
}
