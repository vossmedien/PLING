import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

private let ich = "@ich:labor"
private let anna = "@anna:labor"
private let bob = "@bob:labor"
private let bot = "@whatsappbot:labor"
private let geist = "@whatsapp_4915111:labor"

private func quittung(_ userID: String, _ sekunden: TimeInterval?) -> Lesequittung {
    Lesequittung(userID: userID, timestamp: sekunden.map { Date(timeIntervalSince1970: $0) })
}

private func eigene(_ id: String, quittungen: [Lesequittung] = [], zustand: SendState = .sent) -> ChatMessage {
    ChatMessage(id: id, eventID: id, senderID: ich, senderName: "Ich", body: "Text", kind: .text,
                timestamp: Date(timeIntervalSince1970: 0), isOwn: true, sendState: zustand, readBy: quittungen)
}

private func fremde(_ id: String, quittungen: [Lesequittung] = []) -> ChatMessage {
    ChatMessage(id: id, eventID: id, senderID: anna, senderName: "Anna", body: "Hallo", kind: .text,
                timestamp: Date(timeIntervalSince1970: 0), isOwn: false, readBy: quittungen)
}

private let mitglieder: [String: ChatMitglied] = [
    ich: ChatMitglied(userID: ich, name: "Ich"),
    anna: ChatMitglied(userID: anna, name: "Anna"),
    bob: ChatMitglied(userID: bob, name: "Bob"),
    bot: ChatMitglied(userID: bot, name: "WhatsApp-Bot", istDienstnutzer: true),
    geist: ChatMitglied(userID: geist, name: "Mira (WhatsApp)"),
]

@Suite struct LesehakenTests {
    @Test func ohneQuittungNurGesendet() {
        #expect(Lesequittungsregel.haken(eigene("a"), eigeneKennung: ich) == .gesendet)
    }

    @Test func quittungEinesKontaktsIstGelesen() {
        #expect(Lesequittungsregel.haken(eigene("a", quittungen: [quittung(anna, 10)]), eigeneKennung: ich) == .gelesen)
    }

    @Test func dieEigeneQuittungZaehltNicht() {
        // The own account's `m.read.private` syncs devices; it is no proof that someone else read.
        #expect(Lesequittungsregel.haken(eigene("a", quittungen: [quittung(ich, 10)]), eigeneKennung: ich) == .gesendet)
    }

    @Test func einDienstnutzerMachtKeinGelesen() {
        #expect(Lesequittungsregel.haken(eigene("a", quittungen: [quittung(bot, 10)]), eigeneKennung: ich,
                                         dienstNutzer: [bot]) == .gesendet)
    }

    @Test func nochUnterwegsBleibtUnterwegs() {
        #expect(Lesequittungsregel.haken(eigene("a", quittungen: [quittung(anna, 10)], zustand: .sending),
                                         eigeneKennung: ich) == .unterwegs)
    }

    @Test func fremdeNachrichtHatKeinenHaken() {
        #expect(Lesequittungsregel.haken(fremde("a"), eigeneKennung: ich) == .fremd)
    }
}

@Suite struct LeseInfoTests {
    @Test func leserMitNamenUndZeitNeuesteZuerst() {
        let info = Lesequittungsregel.info(quittungen: [quittung(bob, 100), quittung(anna, 300)],
                                           mitglieder: mitglieder, eigeneKennung: ich, istGruppe: true,
                                           fallbackName: { $0 })
        #expect(info.gelesen.map(\.name) == ["Anna", "Bob"])
        #expect(info.gelesen.map(\.zeit) == [Date(timeIntervalSince1970: 300), Date(timeIntervalSince1970: 100)])
    }

    @Test func eigeneUndDienstnutzerFehlenInDerListe() {
        let info = Lesequittungsregel.info(quittungen: [quittung(ich, 10), quittung(bot, 20), quittung(geist, 30)],
                                           mitglieder: mitglieder, eigeneKennung: ich, istGruppe: true,
                                           fallbackName: { $0 })
        #expect(info.gelesen.map(\.name) == ["Mira (WhatsApp)"])
        #expect(!info.offen.contains { $0.userID == ich || $0.userID == bot })
    }

    @Test func einGeistOhneLesebestaetigungStehtBeiNochNichtGelesen() {
        let info = Lesequittungsregel.info(quittungen: [quittung(anna, 10)], mitglieder: mitglieder,
                                           eigeneKennung: ich, istGruppe: true, fallbackName: { $0 })
        #expect(info.gelesen.map(\.name) == ["Anna"])
        #expect(info.offen.map(\.name) == ["Bob", "Mira (WhatsApp)"])
    }

    @Test func einzelchatZeigtKeineOffenListe() {
        let info = Lesequittungsregel.info(quittungen: [quittung(anna, 10)], mitglieder: mitglieder,
                                           eigeneKennung: ich, istGruppe: false, fallbackName: { $0 })
        #expect(info.gelesen.map(\.name) == ["Anna"])
        #expect(info.offen.isEmpty)
    }

    @Test func ohneMitgliedSlaesstSichDerNameTrotzdemLesen() {
        let info = Lesequittungsregel.info(quittungen: [quittung("@unbekannt:labor", 10)], mitglieder: [:],
                                           eigeneKennung: ich, istGruppe: false,
                                           fallbackName: { $0.dropFirst().split(separator: ":").first.map(String.init) ?? $0 })
        #expect(info.gelesen.map(\.name) == ["unbekannt"])
    }

    @Test func ohneQuittungNenntDieInfoDenEhrlichenGrund() {
        let info = Lesequittungsregel.info(quittungen: [], mitglieder: mitglieder, eigeneKennung: ich,
                                           istGruppe: false, fallbackName: { $0 })
        #expect(info.gelesen.isEmpty)
        #expect(!info.hatGelesen)
    }
}

@Suite struct QuittungsausbreitungTests {
    @Test func eineQuittungDecktAllesDarueberAbUndBehaeltIhreZeit() {
        var rows: [TimelineRow] = [.message(eigene("a")), .message(eigene("b")), .message(fremde("c")),
                                   .message(eigene("d", quittungen: [quittung(anna, 500)])), .message(eigene("e"))]
        ReadSpread.apply(to: &rows)
        let quittungen = rows.map { row -> [String] in
            if case .message(let message) = row { return message.readBy.map(\.userID) } else { return [] }
        }
        #expect(quittungen == [[anna], [anna], [], [anna], []])
        guard case .message(let oberste) = rows[0] else { fatalError() }
        #expect(oberste.readBy.first?.timestamp == Date(timeIntervalSince1970: 500))
    }

    @Test func dieNeuereQuittungGewinnt() {
        // The receipt below is the read position that moved last: it covers the message above with its own time.
        var rows: [TimelineRow] = [.message(eigene("a")), .message(eigene("b", quittungen: [quittung(anna, 100)])),
                                   .message(fremde("c")), .message(eigene("d", quittungen: [quittung(anna, 900)]))]
        ReadSpread.apply(to: &rows)
        guard case .message(let oberste) = rows[0], case .message(let zweite) = rows[1] else { fatalError() }
        #expect(oberste.readBy.first?.timestamp == Date(timeIntervalSince1970: 900))
        #expect(zweite.readBy.first?.timestamp == Date(timeIntervalSince1970: 900))
    }

    @Test func zweiLeserAddierenSich() {
        var rows: [TimelineRow] = [.message(eigene("a", quittungen: [quittung(bob, 50)])),
                                   .message(eigene("b", quittungen: [quittung(anna, 90)]))]
        ReadSpread.apply(to: &rows)
        guard case .message(let oberste) = rows[0] else { fatalError() }
        #expect(oberste.readBy.map(\.userID) == [anna, bob].sorted())
    }

    @Test func einDienstnutzerWirdNichtAusgebreitet() {
        var rows: [TimelineRow] = [.message(eigene("a")),
                                   .message(eigene("b", quittungen: [quittung(bot, 10), quittung(anna, 20)]))]
        ReadSpread.apply(to: &rows, dienstNutzer: [bot])
        guard case .message(let oberste) = rows[0] else { fatalError() }
        #expect(oberste.readBy.map(\.userID) == [anna])
    }

    @Test func zehntausendZeilenMitQuittungenWachsenLinear() {
        // Complexity promise instead of a wall-clock bound: 1 000 and 10 000 rows are built in the same run, so a
        // slow host scales both and only a superlinear build (back on the main actor, a nested loop) pushes the
        // factor towards 100. The absolute budget stays in `Zeilenaufbau.blockGrenze`; it is measured by
        // Scripts/perf/zeilenaufbau-budget.sh on a quiet host.
        func posten(_ anzahl: Int) -> [Zeilenposten] {
            (0..<anzahl).map { index in
                let eigen = index % 3 != 0
                let quittungen = index % 500 == 0 ? [quittung(anna, Double(index)), quittung(bob, Double(index))] : []
                let message = eigen
                    ? eigene("e\(index)", quittungen: quittungen)
                    : fremde("f\(index)", quittungen: quittungen)
                return Zeilenposten(row: .message(message), day: nil)
            }
        }
        let klein = posten(1_000)
        let gross = posten(10_000)
        _ = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, dienstNutzer: [bot]) // warm-up
        let kleinDauer = Zeitverhaeltnis.beste {
            _ = Zeilenaufbau.baue(klein, unread: 0, ersterUngelesener: nil, dienstNutzer: [bot])
        }
        let grossDauer = Zeitverhaeltnis.beste {
            _ = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, dienstNutzer: [bot])
        }
        let faktor = Zeitverhaeltnis.faktor(klein: kleinDauer, gross: grossDauer)
        #expect(faktor < 40, "10 000 Zeilen brauchten \(faktor)× so lange wie 1 000 (\(kleinDauer) zu \(grossDauer))")

        let bild = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, dienstNutzer: [bot])
        #expect(bild.zeilen.count == 10_000)
        // A receipt far below still reaches the oldest own message above it.
        guard case .message(let erste) = bild.rows.first(where: { row in
            if case .message(let m) = row { return m.isOwn } else { return false }
        }) ?? .readMarker else { fatalError() }
        #expect(!erste.readBy.isEmpty)
    }
}
