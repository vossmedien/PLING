import Foundation

/// Schwarm 2.0 (`docs/design/plingy-kurzspiele/SCHWARM2.md`): Ereignisse und Wände der Wellenphase. Beide werden beim
/// Start aus dem Seed geplant und stehen im Spielstand; ihr Ablauf hängt danach allein an der Uhr. Sie nutzen einen
/// eigenen Zufallsstrom, damit der Plan nicht vom Spielverlauf abhängt.
extension PlingySchwarm {
    // MARK: Ereignisse

    /// Die vier Ereignisse: Je Durchgang kommen drei davon, etwa alle 10 s, jedes 1,5 s vorher angekündigt.
    public nonisolated enum Ereignis: String, Codable, Sendable, Equatable, CaseIterable {
        /// Ein Ring aus Kriechern erscheint um Plingy und zieht sich zu.
        case einkreisen
        /// Der Nachschub besteht nur aus schnellen Läufern und kommt dichter.
        case spurt
        /// Besiegte Gegner teilen sich in zwei kleine Teilstücke.
        case splitter
        /// Nur ein Lichtkegel um Plingy; er zielt nur auf das, was darin liegt.
        case dunkel

        public var name: String { PlingySchwarmText.wert(textSchluessel) }
        var textSchluessel: String { "plingy.schwarm.ereignis.\(rawValue)" }
    }

    /// Ein geplantes Ereignis: welches und ab wann es wirkt. Ein Treffer auf Plingy beendet es vorzeitig (`abgebrochen`).
    public nonisolated struct Ereignisslot: Codable, Sendable, Equatable {
        public internal(set) var art: Ereignis
        public internal(set) var ab: Double
        public internal(set) var abgebrochen: Double? = nil

        public var bis: Double { min(ab + PlingySchwarm.ereignisDauer, abgebrochen ?? .infinity) }
        public var ankuendigungAb: Double { ab - PlingySchwarm.ereignisAnkuendigung }
    }

    /// So lange vorher wird ein Ereignis angekündigt (Einblendung und Zeichen im Feld).
    public static let ereignisAnkuendigung = 1.5
    /// So lange wirkt ein Ereignis.
    public static let ereignisDauer = 3.5
    /// Die Startzeiten der drei Ereignisse vor dem Versatz. Sie lassen die Horde (19,2 bis 25,2 s) frei.
    static let ereignisZeiten = [5.5, 15.0, 26.0]
    /// Seeded Versatz jeder Startzeit: bis zu ±0,5 s.
    static let ereignisVersatz = 0.5
    /// Einkreisen: Radius des Rings um Plingy, Breite der Lücke und Tempo der Ringgegner.
    public static let einkreisRadius = 46.0
    /// Die Lücke ist auf Stufe 1 und 2 90° breit, auf Stufe 3 und 4 60°, danach 45°.
    public static func einkreisLueckeBreite(stufe: Int) -> Double {
        (stufe < 3 ? 90.0 : stufe < 5 ? 60.0 : 45.0) * .pi / 180
    }
    static let einkreisTempo = 0.7  // Stufe 1 und 2; Stufe 3 und 4 0,8; danach 0,85
    /// Spurt: um diesen Faktor dichterer Nachschub.
    static let spurtNachschub = 1.5

    /// Spurt: der Nachschub wird mit der Stufe dichter, von 1 (Stufe 1) bis `spurtNachschub` (ab Stufe 6).
    var spurtDichte: Double { 1 + (Self.spurtNachschub - 1) * min(1, Double(max(0, stufe - 1)) / 5) }
    /// Splitter: Tempo der Teilstücke.
    static let splitterTempo = 0.6
    /// Dunkel: Radius des Lichtkegels.
    public static let lichtRadius = 34.0

    /// Der übrige Nachschub, solange ein Ereignis wirkt: Das Ereignis ist der Druck, nicht ein Zusatz zur Welle. Faktor
    /// auf die Wartezeit bis zum nächsten Gegner; Einkreisen lässt ihn ganz aus, Spurt macht ihn dichter.
    var ereignisNachschub: Double {
        switch aktivesEreignis?.art {
        case .spurt: 1 / spurtDichte
        case .splitter: 2.5
        case .dunkel: 1.5
        case .einkreisen, nil: 1
        }
    }

    /// Fällt Plingy während einer Ankündigung auf das letzte Leben, bleibt auch dieses Ereignis aus.
    mutating func ankuendigungAbbrechen() {
        guard let an = angekuendigtesEreignis, let index = ereignisplan?.firstIndex(of: an.slot) else { return }
        ereignisplan?[index].abgebrochen = zeit
    }

    /// Ein Treffer auf Plingy beendet das laufende Ereignis: Es soll fordern, aber keine Kette von Treffern auslösen.
    mutating func ereignisAbbrechen() {
        guard let aktiv = aktivesEreignis, let index = ereignisplan?.firstIndex(of: aktiv) else { return }
        ereignisplan?[index].abgebrochen = zeit
    }

    /// Drei der vier Ereignisse in gemischter Reihenfolge, je Seed fest.
    static func ereignisplan(saat: UInt64) -> [Ereignisslot] {
        var zufall = SchwarmZufall(saat: saat ^ 0x5348_5741_524D_4552)
        var arten = Ereignis.allCases
        var plan: [Ereignisslot] = []
        for zeit in ereignisZeiten {
            let art = arten.remove(at: min(arten.count - 1, Int(zufall.doppel() * Double(arten.count))))
            plan.append(Ereignisslot(art: art, ab: zeit + (zufall.doppel() * 2 - 1) * ereignisVersatz))
        }
        return plan
    }

    /// Das Ereignis, das gerade wirkt; nur in der Wellenphase.
    public var aktivesEreignis: Ereignisslot? {
        guard boss == nil, ergebnis == nil else { return nil }
        return (ereignisplan ?? []).first { zeit >= $0.ab && zeit < $0.bis }
    }

    /// Das Ereignis, das gerade angekündigt wird, und der Anteil der Ankündigung (0 am Anfang, 1 beim Beginn).
    public var angekuendigtesEreignis: (slot: Ereignisslot, anteil: Double)? {
        guard boss == nil, ergebnis == nil,
              let slot = (ereignisplan ?? []).first(where: {
                  $0.abgebrochen == nil && zeit >= $0.ankuendigungAb && zeit < $0.ab
              }) else { return nil }
        return (slot, (zeit - slot.ankuendigungAb) / Self.ereignisAnkuendigung)
    }

    /// Was beim Beginn eines Ereignisses einmal geschieht: Beim Einkreisen erscheint der Ring.
    /// Mit dem letzten Leben bleibt ein Ereignis aus: Es wird nicht angekündigt und wirkt nicht. So endet ein
    /// Durchgang selten an einer Kette aus Pech, und die Anzeige bleibt ehrlich.
    mutating func ereignisSchritt(dt: Double) {
        guard boss == nil else { return }
        for index in (ereignisplan ?? []).indices {
            let slot = ereignisplan![index]
            if leben <= 1, slot.abgebrochen == nil, zeit - dt < slot.ankuendigungAb, zeit >= slot.ankuendigungAb {
                ereignisplan![index].abgebrochen = slot.ankuendigungAb
            }
        }
        for slot in ereignisplan ?? [] where zeit - dt < slot.ab && zeit >= slot.ab && slot.art == .einkreisen
            && slot.abgebrochen == nil {
            einkreisen()
        }
    }

    /// Ein Ring aus 6 (Stufe 1 und 2) oder 7 Kriechern um Plingy; sie laufen langsamer als sonst auf ihn zu, der
    /// Ring zieht sich zu. Eine Lücke (90°, ab Stufe 3 60°, ab Stufe 5 45°) zeigt zur Feldmitte: Wer sie findet, entkommt. Solange er wirkt, kommt
    /// kein anderer Nachschub.
    mutating func einkreisen() {
        let anzahl = stufe < 3 ? 6 : 7
        let luecke = Self.einkreisLuecke(spieler: (spieler.x, spieler.y))
        let breite = Self.einkreisLueckeBreite(stufe: stufe)
        let bogen = 2 * .pi - breite
        for index in 0 ..< anzahl {
            let winkel = luecke + breite / 2 + bogen * Double(index) / Double(anzahl - 1)
            spawne(art: .kriecher, x: spieler.x + cos(winkel) * Self.einkreisRadius,
                   y: spieler.y + sin(winkel) * Self.einkreisRadius)
            gegner[gegner.count - 1].tempo *= stufe < 3 ? Self.einkreisTempo : stufe < 5 ? 0.8 : 0.85
        }
    }

    /// Die Mitte der Lücke im Ring: der Winkel von Plingy zur Feldmitte.
    public static func einkreisLuecke(spieler: (x: Double, y: Double)) -> Double {
        atan2(feldHoehe / 2 - spieler.y, feldBreite / 2 - spieler.x)
    }

    /// Splitter: Ein besiegter Gegner zerfällt in zwei Teilstücke mit einem Drittel seines Lebens. Sie springen 6
    /// Einheiten von Plingy weg auseinander und laufen langsamer. Brut, Teilstücke, Sprengling und Spalter (er zerfällt
    /// ohnehin) teilen sich nicht.
    mutating func splitterTeile(von gefallener: Gegner) -> [Gegner] {
        guard !(gefallener.brut ?? false), !(gefallener.geteilt ?? false), gefallener.art != .spalter,
              gefallener.art != .sprengling else { return [] }
        let vorher = gegner
        let dx = gefallener.x - spieler.x, dy = gefallener.y - spieler.y
        let laenge = max(0.001, hypot(dx, dy))
        let weg = (dx / laenge, dy / laenge)
        // Auf Stufe 1 und 2 nur ein Teilstück, danach zwei.
        for seite in stufe < 3 ? [0.0] : [-1.0, 1.0] {
            // Weg von Plingy, dazu quer auseinander.
            spawne(art: .kriecher, x: gefallener.x + weg.0 * 6 - weg.1 * seite * 4,
                   y: gefallener.y + weg.1 * 6 + weg.0 * seite * 4)
        }
        var teile = Array(gegner.dropFirst(vorher.count))
        gegner = vorher
        for index in teile.indices {
            let leben = max(1, gefallener.maxLeben / 4)
            teile[index].leben = leben
            teile[index].maxLeben = leben
            teile[index].halbmesser = 3.5
            teile[index].tempo *= Self.splitterTempo
            teile[index].punkte = 1
            teile[index].geteilt = true
        }
        return teile
    }

    // MARK: Wände

    /// Ein Wandsegment: ein achsparalleles Rechteck um seine Mitte, das von `ab` bis `bis` steht.
    public nonisolated struct Wand: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var halbBreite: Double
        public internal(set) var halbHoehe: Double
        public internal(set) var ab: Double
        public internal(set) var bis: Double

        public var waagrecht: Bool { halbBreite >= halbHoehe }

        var istPlausibel: Bool {
            [x, y, halbBreite, halbHoehe, ab, bis].allSatisfy(\.isFinite)
                && halbBreite > 0 && halbHoehe > 0 && halbBreite <= 30 && halbHoehe <= 30 && ab <= bis
        }
    }

    /// So lange vorher zeigt sich eine Wand als Umriss.
    public static let wandVorwarnung = 1.0
    static let wandDicke = 1.6

    /// Zwei oder drei Wände, je Seed fest: abwechselnd waagrecht und senkrecht, innerhalb des Felds, weg von Plingys
    /// Start; jede steht 8 bis 11 s, die letzte ist vor dem Boss wieder fort.
    static func waende(saat: UInt64) -> [Wand] {
        var zufall = SchwarmZufall(saat: saat ^ 0x5741_4E44_5741_4E44)
        let anzahl = zufall.doppel() < 0.5 ? 2 : 3
        var waagrecht = zufall.doppel() < 0.5
        var liste: [Wand] = []
        for index in 0 ..< anzahl {
            let halb = 10 + 4 * zufall.doppel()
            let ab = 3 + Double(index) * (anzahl == 2 ? 13 : 9) + 2 * zufall.doppel()
            let bis = min(bossAb - 1.5, ab + 8 + 3 * zufall.doppel())
            let x = 24 + 52 * zufall.doppel()
            let y = 40 + 80 * zufall.doppel()
            liste.append(Wand(x: x, y: y, halbBreite: waagrecht ? halb : wandDicke,
                              halbHoehe: waagrecht ? wandDicke : halb, ab: ab, bis: bis))
            waagrecht.toggle()
        }
        return liste
    }

    /// Die Wände, die gerade stehen; nur in der Wellenphase.
    public var stehendeWaende: [Wand] {
        guard boss == nil else { return [] }
        return (waende ?? []).filter { zeit >= $0.ab && zeit < $0.bis }
    }

    /// Die Wände, die gleich auftauchen (Umriss im Feld).
    public var kommendeWaende: [Wand] {
        guard boss == nil else { return [] }
        return (waende ?? []).filter { zeit >= $0.ab - Self.wandVorwarnung && zeit < $0.ab }
    }

    /// Schiebt einen Kreis aus der Wand. Liefert, ob er sie berührt hat.
    static func ausWand(_ x: inout Double, _ y: inout Double, radius: Double, wand: Wand) -> Bool {
        let naechsterX = min(max(x, wand.x - wand.halbBreite), wand.x + wand.halbBreite)
        let naechsterY = min(max(y, wand.y - wand.halbHoehe), wand.y + wand.halbHoehe)
        let dx = x - naechsterX
        let dy = y - naechsterY
        let abstand = hypot(dx, dy)
        if abstand >= radius { return false }
        if abstand > 0.0001 {
            x = naechsterX + dx / abstand * radius
            y = naechsterY + dy / abstand * radius
            return true
        }
        // Die Mitte liegt in der Wand: auf kürzestem Weg hinaus.
        let rechts = wand.x + wand.halbBreite - x, links = x - (wand.x - wand.halbBreite)
        let unten = wand.y + wand.halbHoehe - y, oben = y - (wand.y - wand.halbHoehe)
        switch min(rechts, links, unten, oben) {
        case rechts: x = wand.x + wand.halbBreite + radius
        case links: x = wand.x - wand.halbBreite - radius
        case unten: y = wand.y + wand.halbHoehe + radius
        default: y = wand.y - wand.halbHoehe - radius
        }
        return true
    }

    /// Ein Gegner an einer Wand wird hinausgeschoben und läuft an ihr entlang zum näheren Ende, statt festzuhängen.
    mutating func wandAusweichen(_ index: Int, dt: Double) {
        for wand in stehendeWaende {
            var x = gegner[index].x
            var y = gegner[index].y
            guard Self.ausWand(&x, &y, radius: gegner[index].halbmesser, wand: wand) else { continue }
            let schub = max(gegner[index].tempo, 12) * dt
            if wand.waagrecht {
                x += (x >= wand.x ? 1 : -1) * schub
            } else {
                y += (y >= wand.y ? 1 : -1) * schub
            }
            gegner[index].x = x
            gegner[index].y = y
        }
    }

    /// Liegt der Punkt (mit Abstand `rand`) in einer stehenden Wand? Der Bot meidet solche Wege.
    public func inWand(_ x: Double, _ y: Double, rand: Double) -> Bool {
        stehendeWaende.contains {
            abs(x - $0.x) < $0.halbBreite + rand && abs(y - $0.y) < $0.halbHoehe + rand
        }
    }
}
