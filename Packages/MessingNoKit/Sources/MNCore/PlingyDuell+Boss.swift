import Foundation

// MARK: - Gegner, Boss und Sperrplatz (Konzept C.5)

extension PlingyDuell {
    /// Die vier Gegner des Duells. Die Stille tritt auf Duellstufe 1 immer an, ab Stufe 3 einer der drei normalen;
    /// der Nullsender ist der Boss jeder dritten Runde.
    public nonisolated enum Gegner: String, Sendable, Codable, Equatable, CaseIterable {
        case stille, rauschen, schwarmgeist, nullsender

        public var name: String { PlingyDuellText.wert("plingy.duell.gegner." + rawValue) }

        public var istBoss: Bool { self == .nullsender }

        /// Ab dieser Duellstufe kann der Gegner antreten (C.5, Spalte „ab Stufe“).
        public var abStufe: Int { self == .rauschen || self == .schwarmgeist ? 3 : 1 }

        /// Leben gegen den Normalgegner der Stufe: 2 weniger für den Schwarmgeist, 8 mehr für den Nullsender.
        public var lebensVersatz: Int {
            switch self {
            case .stille, .rauschen: 0
            case .schwarmgeist: -2
            case .nullsender: 8
            }
        }
    }

    /// Wie viele Züge der Sperrplatz hält (C.5).
    public static let sperrplatzZuege = 3

    /// Der Gegner aus Seed und Stufe; `boss` erzwingt den Nullsender.
    public static func gegner(saat: UInt64, stufe: Int, boss: Bool) -> Gegner {
        if boss { return .nullsender }
        guard stufe >= 3 else { return .stille }
        let wahl: [Gegner] = [.stille, .rauschen, .schwarmgeist]
        let index = Int(zufall(saat: saat, zweck: 0x6E11, index: 0) * Double(wahl.count))
        return wahl[min(wahl.count - 1, index)]
    }

    /// Das Startleben eines Gegners: die Stufenkurve (24 auf den Stufen 1 bis 3) mit dem Versatz aus C.5.
    public static func startLeben(gegner: Gegner, stufe: Int) -> Int {
        max(1, stufenWerte(stufe: stufe).heldLeben + gegner.lebensVersatz)
    }

    // MARK: Nullsender

    /// Die zweite Phase des Nullsenders: ab der Hälfte seines Lebens schlagen alle seine Karten +1 zu (C.5).
    public var kiPhase2: Bool {
        gegner == .nullsender && kiLeben * 2 <= Self.startLeben(gegner: .nullsender, stufe: stufe)
    }

    // MARK: Sperrplatz

    /// Ein Feldplatz weniger je Seite, solange der Sperrplatz steht (C.5 sperrt je Seite einen).
    public func platzGrenze(_ seite: Seite) -> Int {
        sperrplatzRest > 0 ? Self.feldGrenze - 1 : Self.feldGrenze
    }

    /// Der Sperrplatz zählt je Zug herunter: nach `sperrplatzZuege` Zügen ist wieder frei.
    mutating func sperrplatzTakt() {
        if sperrplatzRest > 0 { sperrplatzRest -= 1 }
    }

    // MARK: Aufstellung und Eigenschaften

    /// Die Aufstellung vor dem ersten Zug: Der Schwarmgeist beginnt mit zwei Karten 1 / 1 auf dem Feld, das Bossduell
    /// stellt den Sperrplatz.
    mutating func gegnerAufstellen() {
        if gegner == .schwarmgeist {
            for _ in 0 ..< 2 where kiFeld.count < platzGrenze(.ki) {
                var karte = Karte(id: naechsteID, art: .funke)
                naechsteID += 1
                // Auch seine Startkarten sind neu auf dem Feld: Sie greifen erst in seinem zweiten Zug an.
                karte.wartet = true
                kiFeld.append(karte)
            }
        }
        if boss { sperrplatzRest = Self.sperrplatzZuege }
    }

    /// FUNKSTILLE der Stille: jeden dritten Zug 1 Schaden auf eine zufällige Karte des Spielers.
    mutating func funkstille() -> Bool {
        guard gegner == .stille, zug % 3 == 0, !spielerFeld.isEmpty else { return false }
        let index = min(spielerFeld.count - 1, Int(zufall() * Double(spielerFeld.count)))
        spielerFeld[index].schaden(1)
        if !spielerFeld[index].lebt { karteFaellt(spielerFeld.remove(at: index), seite: .spieler) }
        return true
    }

    /// Das Rauschen: eine Karte ist in dem Zug, in dem sie kommt, geschützt (+1 Rüstung bis zum nächsten Zug).
    mutating func rauschenSchutz(_ index: Int) {
        guard gegner == .rauschen, kiFeld.indices.contains(index) else { return }
        kiFeld[index].schutz = true
        kiFeld[index].ruestung += 1
    }

    /// Der Schutz fällt zu Beginn des nächsten Zugs seiner Seite.
    mutating func schutzAblegen(_ seite: Seite) {
        for index in feld(seite).indices where feld(seite)[index].schutz {
            switch seite {
            case .spieler:
                spielerFeld[index].ruestung = max(0, spielerFeld[index].ruestung - 1)
                spielerFeld[index].schutz = false
            case .ki:
                kiFeld[index].ruestung = max(0, kiFeld[index].ruestung - 1)
                kiFeld[index].schutz = false
            }
        }
    }

    /// Der Nullsender legt in seiner zweiten Phase je Zug zusätzlich einen Rauschsplitter 1 / 1 aufs Feld.
    @discardableResult
    mutating func rauschsplitter() -> Bool {
        guard kiPhase2, kiFeld.count < platzGrenze(.ki) else { return false }
        var karte = Karte(id: naechsteID, art: .funke)
        naechsteID += 1
        karte.wartet = true
        kiFeld.append(karte)
        return true
    }
}
