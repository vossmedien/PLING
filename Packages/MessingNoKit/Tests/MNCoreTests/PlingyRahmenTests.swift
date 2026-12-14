import Foundation
import Testing
@testable import MNCore

/// Der Rahmen für Inhalte (U5): allgemeine Ereignisse mit ihren Tönen, das HUD je Modus, die ganze Eingabe in den
/// Bestandsmodi und die duldsame Dekodierung des Spielstands.
@Suite struct PlingyRahmenTests {
    private static let toene = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Shared/Sounds")

    // MARK: Ereignisse und Töne

    /// Die acht Inhaltsereignisse tragen je ihren Ton aus T1.
    @Test(arguments: [
        (PlingyEreignis.itemGenommen, "item"),
        (.itemAbgelaufen, "itemende"),
        (.schildGebrochen, "schildbruch"),
        (.bossPhase, "bossphase"),
        (.sonderGegner, "sondergegner"),
        (.karteSchluesselwort, "schluesselwort"),
        (.truhe, "truhe"),
        (.horde, "horde"),
    ])
    func inhaltsereignisHatSeinenTon(_ ereignis: PlingyEreignis, _ ton: String) {
        #expect(ereignis.ton == ton)
        let datei = Self.toene.appendingPathComponent("ton-plingy-\(ton).caf")
        #expect(FileManager.default.fileExists(atPath: datei.path), "Die Tondatei aus T1 fehlt: \(datei.lastPathComponent)")
    }

    /// Die ganze Zuordnung: jedes Ereignis außer dem Ende hat einen Ton, und jeder Ton liegt als Datei vor. Die
    /// bisherigen Ereignisse behalten ihre Töne.
    @Test func jedesEreignisHatEinenVorhandenenTon() {
        let bisher: [PlingyEreignis: String] = [
            .start: "start", .fluegel: "fluegel", .schlag: "schlag", .schlaeger: "schlaeger", .ziegel: "ziegel",
            .harterZiegel: "hart", .ziegelZerbricht: "zerbricht", .powerUp: "powerup", .funke: "funke",
            .kombo: "kombo", .leben: "leben", .bossTreffer: "bosstreffer", .bossBesiegt: "bossbesiegt",
            .modusWechsel: "wechsel", .bonusLeben: "powerup", .herzSplitter: "funke", .bonusPunkte: "kombo",
        ]
        for (ereignis, ton) in bisher { #expect(ereignis.ton == ton, "\(ereignis)") }
        #expect(PlingyEreignis.spielende.ton == nil)
        for ereignis in PlingyEreignis.allCases where ereignis != .spielende {
            guard let ton = ereignis.ton else {
                Issue.record("\(ereignis) ohne Ton")
                continue
            }
            let datei = Self.toene.appendingPathComponent("ton-plingy-\(ton).caf")
            #expect(FileManager.default.fileExists(atPath: datei.path), "\(ereignis): \(datei.lastPathComponent)")
        }
    }

    // MARK: HUD

    /// Ohne Inhalt der Modi liefert jede der sechs Funktionen nichts, und das HUD zeigt nichts Neues.
    @Test(arguments: PlingyModus.spielbar)
    func hudIstOhneModusinhaltLeer(_ modus: PlingyModus) {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60) }
        #expect(lauf.hudInhalt == .leer)
        #expect(lauf.hudInhalt.istLeer)
    }

    @Test func hudZeigtHoechstensDreiWirkzeiten() {
        let wirkung = PlingyHUDInhalt.Wirkzeit(kurz: "A", name: "A", rest: 3, dauer: 4)
        let inhalt = PlingyHUDInhalt(wirkzeiten: Array(repeating: wirkung, count: 5),
                                     gaben: [.init(kurz: "G", name: "G", stapel: 2)])
        #expect(inhalt.wirkzeiten.count == 3)
        #expect(inhalt.wirkzeiten[0].anteil == 0.75)
        #expect(PlingyHUDInhalt.Wirkzeit(kurz: "B", name: "B", rest: 9, dauer: 0).anteil == 0)
        #expect(!inhalt.istLeer)
    }

    // MARK: Ganze Eingabe

    /// Jeder Bestandsmodus bekommt im festen Schritt die ganze Eingabe: Tipp und beide Ziele.
    @Test(arguments: PlingySpiel.Modus.allCases)
    func bestandsmodusBekommtDieGanzeEingabe(_ modus: PlingySpiel.Modus) {
        var spiel = PlingySpiel(saat: 3)
        spiel.starten()
        spiel.springe(zu: modus)
        // Kürzer als ein fester Schritt: die Eingabe bleibt gepuffert und wird hier genau so abgeholt.
        spiel.schritt(dt: PlingySpiel.festerSchritt / 4, eingabe: PlingyEingabe(tipp: true, zielX: 31, zielY: 77))
        let erste = spiel.nimmEingabe()
        #expect(erste == PlingyEingabe(tipp: true, zielX: 31, zielY: 77))
        // Der Tipp gilt einmal, die Ziele bleiben stehen.
        let zweite = spiel.nimmEingabe()
        #expect(zweite == PlingyEingabe(tipp: false, zielX: 31, zielY: 77))
    }

    /// Flug und Abwehr wirken auf den Tipp (Flügelschlag, Extraschuss); Durchbruch bekommt ihn mit, lenkt aber
    /// weiter nur mit dem Ziel.
    @Test func tippWirktInFlugUndAbwehrUndReichtInDenDurchbruch() {
        var flug = PlingySpiel(saat: 3)
        flug.starten()
        flug.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(tipp: true))
        let flugEreignisse = flug.nimmEreignisse()
        #expect(flugEreignisse.contains(.fluegel))

        var abwehr = PlingySpiel(saat: 3)
        abwehr.starten()
        abwehr.springe(zu: .abwehr)
        abwehr.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(tipp: true, zielX: 40))
        let abwehrEreignisse = abwehr.nimmEreignisse()
        #expect(abwehrEreignisse.contains(.schlag))

        var durchbruch = PlingySpiel(saat: 3)
        durchbruch.starten()
        durchbruch.springe(zu: .durchbruch)
        var ohneTipp = durchbruch
        durchbruch.schritt(dt: PlingySpiel.festerSchritt * 2, eingabe: PlingyEingabe(tipp: true, zielX: 30, zielY: 10))
        ohneTipp.schritt(dt: PlingySpiel.festerSchritt * 2, eingabe: PlingyEingabe(zielX: 30, zielY: 10))
        #expect(durchbruch.durchbruch.x < 50, "Das Ziel lenkt den Schläger")
        #expect(durchbruch.durchbruch == ohneTipp.durchbruch, "Der Tipp ändert im Durchbruch (noch) nichts")
    }

    /// Ein Tipp beendet die Trefferpause nur, wo er wirkt (Flug, Abwehr); in den anderen Modi bleibt sie stehen.
    @Test(arguments: [(PlingyModus.flug, true), (.abwehr, true), (.durchbruch, false), (.schwarm, false),
                      (.duell, false), (.gewoelbe, false)])
    func tippBeendetDieTrefferpauseNurWoErWirkt(_ modus: PlingyModus, _ beendet: Bool) {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        lauf.effekte.trefferPause = 0.5
        lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true, zielX: 50))
        #expect((lauf.effekte.trefferPause == 0) == beendet)
    }

    // MARK: Duldsame Dekodierung

    private static func stand(spiel: PlingySpiel? = nil) -> PlingySpielstand {
        PlingySpielstand(kennung: UUID(), saat: 20_261_103, runde: 2, modus: .flug, punkte: 120, leben: 2,
                         durchlaufLeben: 2, verdienteSterne: 9, sterneStufen: [.startLeben: 1],
                         perks: [PlingySchwarm.PerkStufe(perk: .takt, stapel: 2)], deck: [.funke, .schild],
                         waffen: [.stakkato, .bumerang], spiel: spiel, schwarm: nil, duell: nil, gewoelbe: nil,
                         geraet: .iPhone, stand: 1_794_400_000_000, zustand: .pausiert, waffe: .bumerang,
                         staerkungen: [.leben: 1], herzSplitter: 1, rundeOhneVerlust: true)
    }

    private static func json(_ stand: PlingySpielstand) throws -> String {
        let daten = try #require(stand.daten)
        return try #require(String(data: daten, encoding: .utf8))
    }

    /// Ein heutiger Stand liest sich wie zuvor, Feld für Feld.
    @Test func heutigerStandLiestSichUnveraendert() throws {
        let alt = Self.stand()
        let daten = try #require(alt.daten)
        let gelesen = try #require(PlingySpielstand(spielstand: daten))
        #expect(gelesen == alt)
    }

    /// Ein heutiger Stand mit eingebetteter Simulation liest sich ebenso unverändert, die Simulation eingeschlossen.
    @Test(arguments: PlingyModus.allCases)
    func standMitSimulationLiestSichUnveraendert(_ modus: PlingyModus) throws {
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 90)) }
        let stand = lauf.spielstand(geraet: .mac)
        let simulationen = [stand.spiel != nil, stand.schwarm != nil, stand.duell != nil, stand.gewoelbe != nil,
                            stand.turmwacht != nil, stand.kartenzug != nil]
        #expect(simulationen.filter { $0 }.count == 1, "Der Stand trägt die Simulation des Modus")
        let daten = try #require(stand.daten)
        let gelesen = try #require(PlingySpielstand(spielstand: daten))
        #expect(gelesen == stand)
    }

    /// Ein älterer Stand ohne die später hinzugekommenen optionalen Felder liest sich wie zuvor.
    @Test func standOhneOptionaleFelderLiestSichWieZuvor() throws {
        let alt = Self.stand()
        let daten = try #require(alt.daten)
        var objekt = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        for feld in ["durchlaufLeben", "herzSplitter", "rundeOhneVerlust", "spiel"] { objekt[feld] = nil }
        let ohne = try JSONSerialization.data(withJSONObject: objekt)
        let gelesen = try #require(PlingySpielstand(spielstand: ohne))
        #expect(gelesen.durchlaufLeben == nil && gelesen.herzSplitter == nil && gelesen.rundeOhneVerlust == nil)
        #expect(gelesen.kennung == alt.kennung && gelesen.saat == alt.saat && gelesen.perks == alt.perks)
    }

    /// Geduldet wird nur der unbekannte Rohwert: ein falscher Typ oder `null` verwirft den Stand wie zuvor.
    @Test(arguments: [
        ("\"stapel\":2", "\"stapel\":\"x\""),
        ("\"waffe\":\"bumerang\"", "\"waffe\":null"),
        ("\"deck\":[", "\"deck\":[3,"),
    ])
    func falscherTypBleibtVerworfen(_ feld: String, _ falsch: String) throws {
        let text = try Self.json(Self.stand())
        #expect(text.contains(feld), "Feld \(feld) im JSON")
        #expect(PlingySpielstand(spielstand: Data(text.replacingOccurrences(of: feld, with: falsch).utf8)) == nil)
    }

    /// Ein unbekannter Rohwert in einem der fünf Felder: der Stand wird gelesen, nur dieser Eintrag fehlt.
    @Test(arguments: [
        ("\"perks\":[", "\"perks\":[{\"perk\":\"neueGabe\",\"stapel\":3},"),
        ("\"deck\":[", "\"deck\":[\"neueKarte\","),
        ("\"waffen\":[", "\"waffen\":[\"neueWaffe\","),
        ("\"staerkungen\":[", "\"staerkungen\":[\"neueStaerkung\",2,"),
        ("\"sterneStufen\":[", "\"sterneStufen\":[\"neuerVorteil\",1,"),
    ])
    func unbekannterRohwertFaelltWeg(_ feld: String, _ mitNeuem: String) throws {
        let alt = Self.stand()
        let text = try Self.json(alt)
        #expect(text.contains(feld), "Feld \(feld) im JSON")
        let neu = text.replacingOccurrences(of: feld, with: mitNeuem)
        // Die Fassung vor U5 hätte diesen Stand verworfen.
        #expect((try? JSONDecoder().decode(PlingySpielstandStreng.self, from: Data(neu.utf8))) == nil)
        let gelesen = try #require(PlingySpielstand(spielstand: Data(neu.utf8)), "Stand mit \(mitNeuem) gelesen")
        #expect(gelesen == alt, "Nur der unbekannte Eintrag fehlt")
    }

    /// Eine unbekannte getragene Waffe wird zur ersten bekannten Waffe; der Rest des Stands bleibt.
    @Test func unbekannteGetrageneWaffeWirdDieErsteBekannte() throws {
        let text = try Self.json(Self.stand()).replacingOccurrences(of: "\"waffe\":\"bumerang\"",
                                                                    with: "\"waffe\":\"neueWaffe\"")
        let gelesen = try #require(PlingySpielstand(spielstand: Data(text.utf8)))
        #expect(gelesen.waffe == .stakkato)
        #expect(gelesen.waffen == [.stakkato, .bumerang])
    }

    /// Ein Stand, der auch ohne den unbekannten Eintrag nicht plausibel ist, bleibt verworfen.
    @Test func duldsamHeisstNichtUnplausibel() throws {
        let text = try Self.json(Self.stand()).replacingOccurrences(of: "\"punkte\":120", with: "\"punkte\":-5")
        #expect(PlingySpielstand(spielstand: Data(text.utf8)) == nil)
        let ohneKennung = try Self.json(Self.stand()).replacingOccurrences(of: "\"kennung\"", with: "\"kennungX\"")
        #expect(PlingySpielstand(spielstand: Data(ohneKennung.utf8)) == nil)
    }

    /// Eine nicht lesbare eingebettete Simulation: der Stand wird gelesen, der Modus beginnt frisch, Punkte, Leben
    /// und die Werte des Durchlaufs bleiben.
    @Test(arguments: [(PlingyModus.abwehr, "spiel"), (.schwarm, "schwarm")])
    func kaputteSimulationLaesstDenModusFrischBeginnen(_ modus: PlingyModus, _ feld: String) throws {
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 90)) }
        let stand = lauf.spielstand(geraet: .mac)
        let daten = try #require(stand.daten)
        var objekt = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        #expect(objekt[feld] is [String: Any], "Der Stand trägt die Simulation \(feld)")
        objekt[feld] = ["unbekannt": "aus einer neueren Fassung"]
        let kaputt = try JSONSerialization.data(withJSONObject: objekt)

        let gelesen = try #require(PlingySpielstand(spielstand: kaputt), "Stand mit kaputter Simulation gelesen")
        #expect(gelesen.spiel == nil && gelesen.schwarm == nil && gelesen.duell == nil && gelesen.gewoelbe == nil)
        #expect(gelesen.kennung == stand.kennung && gelesen.punkte == stand.punkte && gelesen.modus == modus)
        #expect(gelesen.perks == stand.perks && gelesen.deck == stand.deck && gelesen.waffen == stand.waffen)

        var weiter = PlingyDurchlauf(saat: 1)
        let fortgesetzt = weiter.fortsetzen(gelesen)
        #expect(fortgesetzt)
        #expect(weiter.modus == modus && weiter.punkte == stand.punkte && weiter.leben == lauf.leben)
        let frisch = weiter.spiel != nil || weiter.schwarm != nil || weiter.duell != nil || weiter.gewoelbe != nil
            || weiter.turmwacht != nil || weiter.kartenzug != nil
        #expect(frisch, "Der Modus beginnt mit einer frischen Simulation")
    }

    /// Seit 26.11.2026 sind Durchbruch, Duell und Gewölbe aus dem Spielfluss. Ein gespeicherter Stand mitten in einem
    /// davon setzt mit dem ersten Modus der Runde frisch fort, ohne die alte Simulation; Punkte und Leben bleiben.
    @Test(arguments: [PlingyModus.durchbruch, .duell, .gewoelbe])
    func einStandInEinemEntferntenModusSetztImSpielflussFort(_ modus: PlingyModus) throws {
        #expect(!PlingyModus.spielbar.contains(modus))
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 90)) }
        let daten = try #require(lauf.spielstand(geraet: .mac).daten)
        let stand = try #require(PlingySpielstand(spielstand: daten))
        #expect(stand.modus == modus)

        var weiter = PlingyDurchlauf(saat: 1)
        let fortgesetzt = weiter.fortsetzen(stand)
        #expect(fortgesetzt)
        #expect(weiter.modus == weiter.reihenfolge.first && PlingyModus.spielbar.contains(weiter.modus))
        #expect(weiter.duell == nil && weiter.gewoelbe == nil, "Keine Simulation eines entfernten Modus")
        let frisch = weiter.spiel != nil || weiter.schwarm != nil || weiter.turmwacht != nil
            || weiter.kartenzug != nil
        #expect(frisch, "Der Modus im Spielfluss beginnt mit einer frischen Simulation")
        if weiter.modus.istBestand { #expect(weiter.spiel?.modus == weiter.modus.bestandsModus) }
        #expect(weiter.punkte == stand.punkte && weiter.leben == lauf.leben)
    }
}

/// Die strenge Lesart vor U5 (synthetisiertes `Decodable`), als Vergleich für die Tests oben.
private struct PlingySpielstandStreng: Decodable {
    var perks: [PlingySchwarm.PerkStufe]
    var deck: [PlingyDuell.Kartenart]
    var waffen: [PlingyGewoelbe.Waffe]
    var staerkungen: [PlingyGewoelbe.Staerkung: Int]
    var sterneStufen: [PlingySterne.Vorteil: Int]
}
