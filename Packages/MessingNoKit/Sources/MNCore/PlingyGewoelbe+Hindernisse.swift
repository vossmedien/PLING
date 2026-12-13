import Foundation

/// Säulen und Stachelfelder (Konzept C.6), dazu die Geometrie, die alle damit teilen: Herausschieben aus einem Block,
/// freie Sicht und der Wegpunkt um einen Block herum. Gegner, Plingy und der Bot gehen über dieselben Funktionen,
/// deshalb bleibt niemand an einer Säule hängen.
extension PlingyGewoelbe {
    // MARK: Regeln

    /// Die halbe Kantenlänge einer Säule (10 × 10) und eines Stachelfelds (12 × 12).
    public static let saeuleHalb = 5.0
    public static let stachelHalb = 6.0
    /// Ein Stachelfeld ist so lange harmlos und danach so lange scharf.
    public static let stachelWechsel = 1.0
    /// So lange vor dem Scharfwerden blinkt das Feld.
    public static let stachelWarnung = 0.5
    /// Stachelfelder gibt es ab dieser Stufe, Säulen und Stachelfelder ab dem zweiten Raum.
    public static let stachelAbStufe = 3

    /// Ein achsparalleles Quadrat um einen Mittelpunkt: die gemeinsame Form von Säule, Stachelfeld und Mine für die
    /// Wegsuche.
    nonisolated struct Kasten: Sendable, Equatable {
        var x: Double
        var y: Double
        var halb: Double
    }

    /// Die Säulen eines Raums als Kästen.
    static func kaesten(_ saeulen: [Saeule]) -> [Kasten] {
        saeulen.map { Kasten(x: $0.x, y: $0.y, halb: saeuleHalb) }
    }

    // MARK: Geometrie

    /// Schiebt einen Kreis aus allen Kästen heraus, auf dem kürzesten Weg. Wer an einer Fläche entlangläuft, gleitet.
    static func schiebeHeraus(x: inout Double, y: inout Double, halb: Double, aus kaesten: [Kasten]) {
        for kasten in kaesten {
            let dx = x - kasten.x
            let dy = y - kasten.y
            let innenX = abs(dx) < kasten.halb
            let innenY = abs(dy) < kasten.halb
            if innenX, innenY {
                // Der Mittelpunkt steckt im Block: über die nähere Kante hinaus.
                if kasten.halb - abs(dx) < kasten.halb - abs(dy) {
                    x = kasten.x + (dx < 0 ? -1 : 1) * (kasten.halb + halb)
                } else {
                    y = kasten.y + (dy < 0 ? -1 : 1) * (kasten.halb + halb)
                }
                continue
            }
            let naheX = kasten.x + min(max(dx, -kasten.halb), kasten.halb)
            let naheY = kasten.y + min(max(dy, -kasten.halb), kasten.halb)
            let abstand = hypot(x - naheX, y - naheY)
            guard abstand < halb, abstand > 0.0001 else { continue }
            x = naheX + (x - naheX) / abstand * halb
            y = naheY + (y - naheY) / abstand * halb
        }
    }

    /// Berührt ein Kreis einen der Kästen?
    static func trifft(x: Double, y: Double, halb: Double, kaesten: [Kasten]) -> Bool {
        kaesten.contains { kasten in
            let naheX = kasten.x + min(max(x - kasten.x, -kasten.halb), kasten.halb)
            let naheY = kasten.y + min(max(y - kasten.y, -kasten.halb), kasten.halb)
            return hypot(x - naheX, y - naheY) <= halb
        }
    }

    /// Wo die Strecke den um `rand` vergrößerten Kasten betritt (0 … 1), oder `nil`, wenn sie ihn nicht schneidet.
    static func eintritt(vonX: Double, vonY: Double, nachX: Double, nachY: Double,
                         kasten: Kasten, rand: Double) -> Double? {
        let halb = kasten.halb + rand
        guard halb > 0 else { return nil }
        var anfang = 0.0
        var ende = 1.0
        for (start, weg, mitte) in [(vonX, nachX - vonX, kasten.x), (vonY, nachY - vonY, kasten.y)] {
            if abs(weg) < 1e-9 {
                if abs(start - mitte) >= halb { return nil }
                continue
            }
            var a = (mitte - halb - start) / weg
            var b = (mitte + halb - start) / weg
            if a > b { swap(&a, &b) }
            anfang = max(anfang, a)
            ende = min(ende, b)
            if anfang >= ende { return nil }
        }
        return anfang
    }

    /// Freie Sicht: Die Strecke schneidet keinen Kasten. `rand` ist der halbe Durchmesser dessen, was fliegt oder läuft.
    static func sichtFrei(vonX: Double, vonY: Double, nachX: Double, nachY: Double,
                          kaesten: [Kasten], rand: Double = 0) -> Bool {
        !kaesten.contains {
            eintritt(vonX: vonX, vonY: vonY, nachX: nachX, nachY: nachY, kasten: $0, rand: rand) != nil
        }
    }

    /// Der nächste Punkt auf dem Weg von hier zum Ziel. Ist der gerade Weg frei, ist es das Ziel; sonst die Ecke
    /// des ersten Kastens im Weg, über die der Umweg am kürzesten ist. Die Ecken liegen 2 Einheiten außerhalb der
    /// Fläche, an der ein Läufer mit `halb` gleitet; geprüft wird knapp innerhalb davon. So wechselt die Wahl nicht,
    /// während er an einer Kante entlangläuft.
    static func wegpunkt(vonX startX: Double, vonY startY: Double, nachX: Double, nachY: Double, halb: Double,
                         kaesten: [Kasten]) -> (x: Double, y: Double) {
        let pruef = halb - 0.2
        // Wer schon an einem Kasten lehnt (näher, als die Prüfung annimmt), rechnet von der Stelle knapp davor:
        // sonst läge sein Start im geprüften Rand und jeder Weg gälte als versperrt. Dasselbe gilt für ein Ziel,
        // das an einem Kasten lehnt: sonst käme niemand an Plingy heran, der sich an eine Säule drückt.
        func vorDenRand(_ x: inout Double, _ y: inout Double) {
            for kasten in kaesten {
                let weite = kasten.halb + pruef + 0.05
                let dx = x - kasten.x
                let dy = y - kasten.y
                guard abs(dx) < weite, abs(dy) < weite else { continue }
                if weite - abs(dx) < weite - abs(dy) {
                    x = kasten.x + (dx < 0 ? -weite : weite)
                } else {
                    y = kasten.y + (dy < 0 ? -weite : weite)
                }
            }
        }
        var vonX = startX
        var vonY = startY
        vorDenRand(&vonX, &vonY)
        var nachX = nachX
        var nachY = nachY
        vorDenRand(&nachX, &nachY)
        var erster: (kasten: Kasten, t: Double)?
        for kasten in kaesten {
            guard let t = eintritt(vonX: vonX, vonY: vonY, nachX: nachX, nachY: nachY, kasten: kasten, rand: pruef)
            else { continue }
            if erster == nil || t < erster!.t { erster = (kasten, t) }
        }
        guard let kasten = erster?.kasten else { return (nachX, nachY) }

        let aussen = kasten.halb + halb + 2
        let untere = rand + 1 + halb
        let obereX = raumBreite - untere
        let obereY = raumHoehe - untere
        // Im Uhrzeigersinn; Nachbarn in der Liste sind Nachbarn am Kasten.
        let ecken = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)].map {
            (x: min(max(kasten.x + $0.0 * aussen, untere), obereX),
             y: min(max(kasten.y + $0.1 * aussen, untere), obereY))
        }
        func frei(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Bool {
            eintritt(vonX: ax, vonY: ay, nachX: bx, nachY: by, kasten: kasten, rand: pruef) == nil
        }
        var beste: (x: Double, y: Double)?
        var besteKosten = Double.infinity
        for (nummer, ecke) in ecken.enumerated() {
            let hin = hypot(ecke.x - vonX, ecke.y - vonY)
            guard frei(vonX, vonY, ecke.x, ecke.y) else { continue }
            var rest = hypot(nachX - ecke.x, nachY - ecke.y)
            if !frei(ecke.x, ecke.y, nachX, nachY) {
                // Von dieser Ecke geht es erst über eine Nachbarecke weiter; wer schon dort steht, nimmt die nächste.
                guard hin > 1 else { continue }
                rest = [ecken[(nummer + 1) % 4], ecken[(nummer + 3) % 4]].map {
                    hypot($0.x - ecke.x, $0.y - ecke.y) + hypot(nachX - $0.x, nachY - $0.y)
                }.min() ?? rest
            }
            if hin + rest < besteKosten {
                besteKosten = hin + rest
                beste = ecke
            }
        }
        return beste ?? (nachX, nachY)
    }

    // MARK: Stachelfelder im Schritt

    /// Ein scharfes Stachelfeld kostet ein Leben, solange Plingy mit seiner Mitte darauf steht.
    mutating func stachelSchritt() {
        guard verwundbar, let raum = aktuellerRaum else { return }
        let getroffen = raum.stachelfelder.contains {
            $0.scharf(zeit) && abs(spieler.x - $0.x) < Self.stachelHalb && abs(spieler.y - $0.y) < Self.stachelHalb
        }
        if getroffen { verletzen() }
    }

    // MARK: Erzeugung

    /// Zwei bis vier Säulen, je eine in einem Viertel des Raums. So bleiben die Mitte und die vier Türen frei, und
    /// zwischen zwei Säulen und zwischen Säule und Mauer passt jeder Gegner hindurch.
    static func erzeugeSaeulen(zufall: inout GewoelbeZufall) -> [Saeule] {
        let anzahl = 2 + Int(zufall.naechste() % 3)
        var viertel = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)]
        var saeulen: [Saeule] = []
        for _ in 0 ..< anzahl {
            let wahl = viertel.remove(at: Int(zufall.naechste() % UInt64(viertel.count)))
            let abstandX = 24 + 10 * zufall.doppel()
            let abstandY = 24 + 10 * zufall.doppel()
            saeulen.append(Saeule(x: raumBreite / 2 + wahl.0 * abstandX, y: raumHoehe / 2 + wahl.1 * abstandY))
        }
        return saeulen
    }

    /// Ein oder zwei Stachelfelder an freien Stellen: nicht in der Mitte, nicht vor einer Tür, nicht an einer Säule
    /// und nicht aneinander.
    static func erzeugeStachelfelder(zufall: inout GewoelbeZufall, saeulen: [Saeule]) -> [Stachelfeld] {
        let anzahl = 1 + Int(zufall.naechste() % 2)
        let tueren = Seite.allCases.map { Tuer(seite: $0).mitte }
        var felder: [Stachelfeld] = []
        var versuche = 0
        while felder.count < anzahl, versuche < 40 {
            versuche += 1
            let x = 22 + (raumBreite - 44) * zufall.doppel()
            let y = 22 + (raumHoehe - 44) * zufall.doppel()
            let versatz = 2 * stachelWechsel * zufall.doppel()
            guard hypot(x - raumBreite / 2, y - raumHoehe / 2) >= 22,
                  tueren.allSatisfy({ hypot(x - $0.x, y - $0.y) >= 26 }),
                  saeulen.allSatisfy({ max(abs(x - $0.x), abs(y - $0.y)) >= saeuleHalb + stachelHalb + 9 }),
                  felder.allSatisfy({ max(abs(x - $0.x), abs(y - $0.y)) >= 2 * stachelHalb + 12 })
            else { continue }
            felder.append(Stachelfeld(x: x, y: y, versatz: versatz))
        }
        return felder
    }
}
