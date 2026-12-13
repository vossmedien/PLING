import Foundation

extension PlingyRundeBot {
    /// So weit spielt der Bot im Flug seine Wahl voraus: gut eine Säule bei jedem Tempo.
    static let flugVorausblick = 1.2
    /// Zusätzlicher Abstand zur unteren Lückenkante.
    static let flugSicherheit = 16.0

    /// Der Bot im Flug blickt eine Säule voraus. Er wählt wie ein Mensch zwischen Klappen und Fallenlassen: Zuerst
    /// nach der Faustregel (`flugFaustregel`), dann spielt er diese Wahl auf einer Kopie des Spiels voraus. Stürzt
    /// die Kopie innerhalb des Vorausblicks ab, versucht er dieselbe Regel mit verschobener Schwelle und zuletzt die
    /// andere Wahl, wenn eine davon ihn durchbringt.
    static func flugEingabe(_ spiel: PlingySpiel) -> PlingyEingabe {
        let regel = flugFaustregel(spiel)
        for versatz in flugVersaetze {
            let tipp = flugFaustregel(spiel, versatz: versatz)
            if flugUeberlebt(spiel, ersterTipp: tipp, versatz: versatz) { return PlingyEingabe(tipp: tipp) }
        }
        if flugUeberlebt(spiel, ersterTipp: !regel) { return PlingyEingabe(tipp: !regel) }
        return PlingyEingabe(tipp: regel)
    }

    /// Die Verschiebungen der Klappschwelle, die der Bot nacheinander vorausspielt (0 zuerst).
    static let flugVersaetze: [Double] = [0, 4, -4, 8, -8]

    /// Spielt eine Kopie mit dem ersten Tipp und danach der Faustregel voraus; wahr, wenn sie kein Leben verliert.
    static func flugUeberlebt(_ spiel: PlingySpiel, ersterTipp: Bool, versatz: Double = 0) -> Bool {
        var probe = spiel
        let leben = probe.leben
        var tipp = ersterTipp
        var zeit = 0.0
        while zeit < flugVorausblick {
            probe.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: tipp))
            zeit += 1.0 / 60
            guard probe.leben == leben, probe.zustand == .laeuft else { return false }
            // Ein abgeschlossener Flug (der Schnitt beginnt) ist geschafft.
            if probe.wechsel != nil || probe.modus != .flug { return true }
            tipp = flugFaustregel(probe, versatz: versatz)
        }
        return true
    }

    /// Die Faustregel: die Höhe halten, die in der nächsten Lücke sicher ist und der übernächsten am nächsten liegt.
    /// `versatz` schiebt die Schwelle nach unten (positiv) oder oben; im Bosskampf dreifach, um Störblöcken
    /// auszuweichen.
    static func flugFaustregel(_ spiel: PlingySpiel, versatz: Double = 0) -> Bool {
        let flug = spiel.flug
        let vor = flug.saeulen
            .filter { $0.x + $0.breite >= PlingySpiel.vogelX - PlingySpiel.halbBreite }
            .sorted { $0.x < $1.x }
        guard let naechste = vor.first else {
            // Im Kampf mit dem Rauschfalken: dem nächsten Funken entgegen, sonst in der Feldmitte warten.
            let funke = flug.falke?.funken.filter { $0.x > PlingySpiel.vogelX - 4 }.min { $0.x < $1.x }
            return flug.hoehe > (funke.map { $0.y + 3 } ?? PlingySpiel.feldHoehe / 2) + 3 * versatz
        }
        let bereich = flugBereich(naechste, tempo: spiel.tempo)
        let folgende = vor.dropFirst().first.map { flugBereich($0, tempo: spiel.tempo) } ?? bereich
        let wunsch = (folgende.lowerBound + folgende.upperBound) / 2
        // Unter der Schwelle klappt der Bot; darüber lässt er fallen.
        return flug.hoehe > min(max(wunsch, bereich.lowerBound), bereich.upperBound) + versatz
    }

    /// Die Klappschwellen, mit denen Plingy eine Lücke sicher durchfliegt. Ein Klapp hebt ihn um gut 11 Einheiten
    /// über die Schwelle (66² / (2 · 200)), darunter sackt er höchstens um einen Schritt durch; dazu kommen der
    /// Halbmesser der Figur und 2 Einheiten Abstand zu beiden Kanten.
    /// Bei einer Pendelsäule zählt die Lage der Lücke, solange Plingy in ihr ist: die tiefste Oberkante und die
    /// höchste Unterkante zwischen Ankunft und Austritt.
    static func flugBereich(_ saeule: PlingySpiel.Saeule, tempo: Double) -> ClosedRange<Double> {
        let schnell = max(tempo, 1)
        let ankunft = max(0, (saeule.x - PlingySpiel.vogelX - PlingySpiel.halbBreite) / schnell)
        let austritt = max(0, (saeule.x + saeule.breite - PlingySpiel.vogelX + PlingySpiel.halbBreite) / schnell)
        let mitten = saeule.pendel > 0
            ? (0 ... 4).map { saeule.mitte(nach: ankunft + (austritt - ankunft) * Double($0) / 4) }
            : [saeule.lueckeMitte]
        let oben = (mitten.max() ?? saeule.lueckeMitte) - saeule.luecke / 2 + 18
        // Unten hält er mehr Abstand, wenn die Lücke es erlaubt: ein ausgelassener Klapp kostet so kein Leben.
        let kante = (mitten.min() ?? saeule.lueckeMitte) + saeule.luecke / 2 - 7
        let unten = max(oben, kante - flugSicherheit)
        if oben <= unten { return oben ... unten }
        let schnitt = min(oben, kante)
        return schnitt ... schnitt
    }
}
