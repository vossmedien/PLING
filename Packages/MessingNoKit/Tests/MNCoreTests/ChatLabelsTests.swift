import Foundation
import Testing
@testable import MNCore

/// Labels as the account holds them: invented names only.
@Suite struct ChatLabelsTests {
    private func beispiel() -> (LabelBestand, arbeit: ChatLabel, familie: ChatLabel, verein: ChatLabel) {
        var bestand = LabelBestand()
        let arbeit = bestand.anlegen(name: "Arbeit", farbe: .cyan, id: "l-arbeit")!
        let familie = bestand.anlegen(name: "Familie", farbe: .magenta, id: "l-familie")!
        let verein = bestand.anlegen(name: "Verein", farbe: .lime, id: "l-verein")!
        return (bestand, arbeit, familie, verein)
    }

    @Test func anlegenBereinigtDenNamenUndDoppelteNamenBleibenEinLabel() {
        var bestand = LabelBestand()
        #expect(bestand.anlegen(name: "   ", farbe: .cyan) == nil)
        let arbeit = bestand.anlegen(name: "  Arbeit ", farbe: .cyan, id: "a")
        #expect(arbeit?.name == "Arbeit")
        // The same name again (other case) is the same label, not a second one.
        #expect(bestand.anlegen(name: "arbeit", farbe: .blau, id: "b")?.id == "a")
        #expect(bestand.labels.count == 1)
        let lang = bestand.anlegen(name: String(repeating: "x", count: 50), farbe: .blau, id: "c")
        #expect(lang?.name.count == ChatLabel.hoechsteLaenge)
    }

    @Test func dieListeIstNachNamenSortiertAuchNachDemUmbenennen() {
        var (bestand, arbeit, _, _) = beispiel()
        #expect(bestand.labels.map(\.name) == ["Arbeit", "Familie", "Verein"])
        let ergebnis1 = bestand.umbenennen(arbeit.id, in: "Zuhause")
        #expect(ergebnis1)
        #expect(bestand.labels.map(\.name) == ["Familie", "Verein", "Zuhause"])
        let ergebnis2 = bestand.umbenennen(arbeit.id, in: "Zuhause")
        #expect(!ergebnis2)
        let ergebnis3 = bestand.umbenennen(arbeit.id, in: "  ")
        #expect(!ergebnis3)
    }

    @Test func umbenennenAufEinenVorhandenenNamenWirdAbgelehnt() {
        var (bestand, arbeit, _, _) = beispiel()
        let ergebnis4 = bestand.umbenennen(arbeit.id, in: "familie")
        #expect(!ergebnis4)
        #expect(bestand.label(arbeit.id)?.name == "Arbeit")
        let ergebnis5 = bestand.umbenennen(arbeit.id, in: "ARBEIT")
        #expect(ergebnis5)
    }

    /// Mac and iPhone created "Arbeit" at the same time: two IDs, one name. Both devices keep the smaller ID and move
    /// the other's chats onto it, so they converge without a second "Arbeit".
    @Test func gleicheNamenZweierGeraeteWerdenEinLabel() {
        let bestand = LabelBestand(labels: [ChatLabel(id: "bbbb", name: "Arbeit", farbe: .blau),
                                            ChatLabel(id: "aaaa", name: "arbeit", farbe: .cyan),
                                            ChatLabel(id: "cccc", name: "Verein", farbe: .lime)],
                                   zuordnungen: ["!a": ["bbbb"], "!b": ["aaaa", "bbbb"], "!c": ["cccc"]])
        #expect(bestand.labels.map(\.id) == ["aaaa", "cccc"])
        #expect(bestand.zuordnungen == ["!a": ["aaaa"], "!b": ["aaaa"], "!c": ["cccc"]])
        // The same result whatever order the entries came in.
        let andersherum = LabelBestand(labels: bestand.labels.reversed() + [ChatLabel(id: "bbbb", name: "Arbeit", farbe: .blau)],
                                       zuordnungen: ["!a": ["bbbb"], "!b": ["bbbb", "aaaa"], "!c": ["cccc"]])
        #expect(andersherum == bestand)
    }

    @Test func dieSchaetzungIstNieKleinerAlsDieEchteKodierung() throws {
        var bestand = LabelBestand()
        let angelegt = bestand.anlegen(name: "Ä\"/\\ äöü Ünïcødé", farbe: .bernstein)
        let label = try #require(angelegt)
        bestand.setze(label.id, an: "!raum/mit:schraegstrich.example", true)
        struct Eintrag: Encodable { let t: Int64; let v: [String: String] }
        let def = try JSONEncoder().encode(["label." + label.id: Eintrag(t: 1_731_234_567_890, v: ["name": label.name, "farbe": label.farbe.rawValue])])
        struct Liste: Encodable { let t: Int64; let v: [String] }
        let raum = try JSONEncoder().encode(["labelRaum.!raum/mit:schraegstrich.example": Liste(t: 1_731_234_567_890, v: [label.id])])
        #expect(bestand.geschaetzteBytes >= def.count + raum.count)
    }

    /// Characters are not bytes: 32 family emoji would be 800 bytes. The name stops at 64 bytes, on a whole character.
    @Test func einNameBleibtAuchInBytesBegrenzt() {
        let familie = "👨‍👩‍👧‍👦"
        let name = ChatLabel.bereinigt(String(repeating: familie, count: 32))
        #expect(name.map { $0.utf8.count <= ChatLabel.hoechsteBytes } == true)
        #expect(name.map { $0.allSatisfy { $0 == Character(familie) } } == true)
        let akzente = "a" + String(repeating: "\u{0301}", count: 200)
        #expect((ChatLabel.bereinigt(akzente)?.utf8.count ?? 0) <= ChatLabel.hoechsteBytes)
    }

    @Test func umfaerbenAendertNurDieFarbe() {
        var (bestand, arbeit, _, _) = beispiel()
        let ergebnis6 = bestand.umfaerben(arbeit.id, in: .koralle)
        #expect(ergebnis6)
        #expect(bestand.label(arbeit.id)?.farbe == .koralle)
        #expect(bestand.label(arbeit.id)?.name == "Arbeit")
        let ergebnis7 = bestand.umfaerben(arbeit.id, in: .koralle)
        #expect(!ergebnis7)
    }

    @Test func mehrereLabelsJeChatUndLoeschenNimmtSieVonAllenChats() {
        var (bestand, arbeit, familie, verein) = beispiel()
        let ergebnis8 = bestand.setze(arbeit.id, an: "!garten", true)
        #expect(ergebnis8)
        let ergebnis9 = bestand.setze(familie.id, an: "!garten", true)
        #expect(ergebnis9)
        let ergebnis10 = bestand.setze(arbeit.id, an: "!team", true)
        #expect(ergebnis10)
        let ergebnis11 = bestand.setze(verein.id, an: "!team", true)
        #expect(ergebnis11)
        let ergebnis12 = bestand.setze(arbeit.id, an: "!team", true)
        #expect(!ergebnis12)
        #expect(bestand.anzahlChats(arbeit.id) == 2)

        let ergebnis13 = bestand.loeschen(arbeit.id)
        #expect(ergebnis13)
        #expect(bestand.label(arbeit.id) == nil)
        #expect(bestand.labels(fuer: "!garten").map(\.id) == [familie.id])
        #expect(bestand.labels(fuer: "!team").map(\.id) == [verein.id])
        #expect(bestand.anzahlChats(arbeit.id) == 0)
        // A chat whose last label goes keeps no empty entry.
        let ergebnis14 = bestand.setze(verein.id, an: "!team", false)
        #expect(ergebnis14)
        #expect(bestand.zuordnungen["!team"] == nil)
    }

    @Test func einUnbekanntesLabelLaesstSichNichtZuordnen() {
        var (bestand, _, _, _) = beispiel()
        let ergebnis15 = bestand.setze("weg", an: "!garten", true)
        #expect(!ergebnis15)
        #expect(bestand.zuordnungen.isEmpty)
    }

    @Test func hoechstensZweiMarkenDannPlusN() {
        var (bestand, arbeit, familie, verein) = beispiel()
        #expect(bestand.marken(fuer: "!leer") == .leer)
        bestand.setze(arbeit.id, an: "!a", true)
        #expect(bestand.marken(fuer: "!a").sichtbar.map(\.name) == ["Arbeit"])
        #expect(bestand.marken(fuer: "!a").mehrText == nil)
        bestand.setze(familie.id, an: "!a", true)
        bestand.setze(verein.id, an: "!a", true)
        let marken = bestand.marken(fuer: "!a")
        #expect(marken.sichtbar.map(\.name) == ["Arbeit", "Familie"])
        #expect(marken.weitere == 1)
        #expect(marken.mehrText == "+1")
    }

    @Test func gespeicherteDatenNennenNurVorhandeneLabels() throws {
        let roh = """
        {"labels":[{"id":"x","name":"Verein","farbe":"lime"},{"id":"y","name":"Arbeit","farbe":"cyan"}],
         "zuordnungen":{"!a":["x","weg"],"!b":["weg"]}}
        """
        let bestand = try JSONDecoder().decode(LabelBestand.self, from: Data(roh.utf8))
        #expect(bestand.labels.map(\.name) == ["Arbeit", "Verein"])
        #expect(bestand.zuordnungen == ["!a": ["x"]])
        let zurueck = try JSONDecoder().decode(LabelBestand.self, from: JSONEncoder().encode(bestand))
        #expect(zurueck == bestand)
    }

    /// WCAG 4.5:1 for the mark's text on its own background, light and dark, for all seven colours.
    @Test func alleSiebenFarbenHaltenDenKontrastInHellUndDunkel() {
        #expect(LabelFarbe.allCases.count == 7)
        func leuchtdichte(_ hex: UInt32) -> Double {
            let kanal = { (wert: UInt32) -> Double in
                let c = Double(wert & 0xFF) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * kanal(hex >> 16) + 0.7152 * kanal(hex >> 8) + 0.0722 * kanal(hex)
        }
        func verhaeltnis(_ a: UInt32, _ b: UInt32) -> Double {
            let (x, y) = (leuchtdichte(a), leuchtdichte(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for farbe in LabelFarbe.allCases {
            #expect(verhaeltnis(farbe.dunkel.text, farbe.dunkel.grund) >= 4.5, "\(farbe) dunkel")
            #expect(verhaeltnis(farbe.hell.text, farbe.hell.grund) >= 4.5, "\(farbe) hell")
        }
        // Seven different colours, not seven names for the same one.
        #expect(Set(LabelFarbe.allCases.map(\.dunkel.text)).count == 7)
        #expect(Set(LabelFarbe.allCases.map(\.hell.text)).count == 7)
    }
}
