import Foundation

/// Die sechs Gaben der Bahn S2 (Konzept C.4): Kettenblitz, Orbit, Rückstoß, Splitterschuss, Zweite Luft und Wagnis.
/// Die Zahlen stehen als Konstanten in `PlingySchwarm`; hier stehen ihre Wirkungen im Ablauf.
extension PlingySchwarm {
    // MARK: Wahl

    /// Sind die drei Plätze für verschiedene Gaben belegt (Schwarm 2.0)?
    public var gabenplaetzeVoll: Bool { perks.count >= Self.hoechstensGaben }

    /// Steht die Gabe in dieser Stufe zur Wahl und ist noch Platz für einen Stapel? Sind drei Gaben belegt, wachsen
    /// nur noch deren Stapel.
    public func istWaehlbar(_ perk: Perk) -> Bool {
        let gehalten = stapel(perk)
        return stufe >= perk.abStufe && gehalten < perk.stapelGrenze && (gehalten > 0 || !gabenplaetzeVoll)
    }

    /// Öffnet eine Gabenwahl ohne Erfahrung. Die Truhe nutzt sie, der normale Aufstieg ebenso. Sind drei Gaben belegt,
    /// stehen nur noch ihre Stapel zur Wahl (dann auch weniger als drei); ist auch das voll, bietet sie „+1 Splitter“
    /// oder „+50 Punkte“ an (Konzept D.3).
    mutating func oeffneWahl() {
        var pool = Perk.allCases.filter { istWaehlbar($0) }
        wahl = []
        bonusWahl = nil
        if pool.isEmpty {
            bonusWahl = true
        } else {
            while wahl.count < 3, !pool.isEmpty {
                let index = min(pool.count - 1, Int(zufall.doppel() * Double(pool.count)))
                wahl.append(pool.remove(at: index))
            }
        }
        zustand = .aufstieg
    }

    // MARK: Kettenblitz

    /// Ein Treffer springt auf bis zu `kettenblitzSpruenge` weitere Gegner im Umkreis von 14 Einheiten; jeder nimmt
    /// 60 % des Schadens. Die Kette läuft vom zuletzt getroffenen Gegner weiter.
    mutating func kettenblitz(von start: Int, schaden: Int, bereits getroffen: Set<Int>,
                              tote: inout Set<Int>) {
        guard gegner.indices.contains(start), kettenblitzSpruenge > 0 else { return }
        var quelle = gegner[start]
        var besucht = getroffen
        besucht.insert(quelle.kennung)
        let sprungSchaden = max(1, Int((Double(schaden) * Self.kettenblitzAnteil).rounded()))
        for _ in 0 ..< kettenblitzSpruenge {
            let kandidat = gegner.indices
                .filter { index in
                    gegner[index].leben > 0 && !besucht.contains(gegner[index].kennung)
                        && !tote.contains(gegner[index].kennung)
                        && hypot(gegner[index].x - quelle.x, gegner[index].y - quelle.y) <= Self.kettenblitzRadius
                }
                .min {
                    hypot(gegner[$0].x - quelle.x, gegner[$0].y - quelle.y)
                        < hypot(gegner[$1].x - quelle.x, gegner[$1].y - quelle.y)
                }
            guard let naechster = kandidat else { return }
            gegner[naechster].leben -= sprungSchaden
            spur(.kette, von: (quelle.x, quelle.y), nach: (gegner[naechster].x, gegner[naechster].y))
            besucht.insert(gegner[naechster].kennung)
            if gegner[naechster].leben <= 0 { tote.insert(gegner[naechster].kennung) }
            quelle = gegner[naechster]
        }
    }

    // MARK: Rückstoß

    /// Treffer schieben den Gegner von Plingy weg: 4 Einheiten, je weiterem Stapel 2 mehr (Konzept C.4).
    mutating func rueckstossAnwenden(_ index: Int) {
        let laenge = rueckstoss
        guard laenge > 0, gegner.indices.contains(index) else { return }
        let dx = gegner[index].x - spieler.x
        let dy = gegner[index].y - spieler.y
        let abstand = hypot(dx, dy)
        guard abstand > 0.001 else { return }
        gegner[index].x += dx / abstand * laenge
        gegner[index].y += dy / abstand * laenge
        // Ein laufendes Zucken läuft erst aus; unter Dauerfeuer zuckt der Gegner so wiederholt, statt versetzt zu stehen.
        if gegner[index].zucken == nil { gegner[index].zucken = Self.zuckBilder }
    }

    // MARK: Orbit

    /// Funken kreisen in 1,6 s einmal um Plingy und treffen bei Berührung für 1 Schaden (Konzept C.4).
    mutating func orbitSchritt() {
        let anzahl = orbitFunken
        guard anzahl > 0, zustand == .laeuft else { return }
        var bereit = orbitBereit ?? []
        if bereit.count != anzahl {
            bereit = Array(repeating: 0, count: anzahl)
            orbitBereit = bereit
        }
        var tote = Set<Int>()
        for index in 0 ..< anzahl {
            guard zeit >= bereit[index] else { continue }
            let winkel = zeit / Self.orbitUmlauf * 2 * .pi + Double(index) * 2 * .pi / Double(anzahl)
            let x = spieler.x + cos(winkel) * Self.orbitRadius
            let y = spieler.y + sin(winkel) * Self.orbitRadius
            guard let treffer = gegner.indices.first(where: { kandidat in
                gegner[kandidat].leben > 0 && !tote.contains(gegner[kandidat].kennung)
                    && hypot(gegner[kandidat].x - x, gegner[kandidat].y - y)
                    <= gegner[kandidat].halbmesser + 1.5
            }) else { continue }
            gegner[treffer].leben -= Self.orbitSchaden
            bereit[index] = zeit + Self.orbitKontakt
            if gegner[treffer].leben <= 0 { tote.insert(gegner[treffer].kennung) }
        }
        orbitBereit = bereit
        besiegen(tote)
    }

    /// Die Orte der Funken für die Ansicht (Konzept C.4: Funken 3 × 3 Cyan).
    public func orbitOrte() -> [(x: Double, y: Double)] {
        let anzahl = orbitFunken
        return (0 ..< anzahl).map { index in
            let winkel = zeit / Self.orbitUmlauf * 2 * .pi + Double(index) * 2 * .pi / Double(max(1, anzahl))
            return (spieler.x + cos(winkel) * Self.orbitRadius, spieler.y + sin(winkel) * Self.orbitRadius)
        }
    }

    // MARK: Splitterschuss

    /// Ein besiegter Gegner wirft 3 bis 5 Splitter; sie treffen die nächsten Gegner im Umkreis von 18 Einheiten mit
    /// halbem Schaden. Splitter lösen keine neuen Splitter aus.
    mutating func splitterTreffer(von quelle: Gegner) {
        let anzahl = splitterschussSplitter
        guard anzahl > 0 else { return }
        let splitterSchaden = max(1, Int((Double(schaden) * Self.splitterschussAnteil).rounded()))
        let ziele = gegner.indices
            .filter { index in
                gegner[index].leben > 0
                    && hypot(gegner[index].x - quelle.x, gegner[index].y - quelle.y)
                    <= Self.splitterschussReichweite
            }
            .sorted {
                hypot(gegner[$0].x - quelle.x, gegner[$0].y - quelle.y)
                    < hypot(gegner[$1].x - quelle.x, gegner[$1].y - quelle.y)
            }
            .prefix(anzahl)
        for index in ziele {
            gegner[index].leben -= splitterSchaden
            spur(.splitter, von: (quelle.x, quelle.y), nach: (gegner[index].x, gegner[index].y))
        }
    }

    // MARK: Zweite Luft

    /// Nach einem Treffer wird Plingy je Stapel 1 s länger unverwundbar; eine Stoßwelle schiebt Gegner im Umkreis von
    /// 16 Einheiten nach außen (Konzept C.4).
    mutating func stossWelle() {
        spur(.welle, von: (spieler.x, spieler.y), nach: (spieler.x, spieler.y))
        for index in gegner.indices where gegner[index].leben > 0 {
            let dx = gegner[index].x - spieler.x
            let dy = gegner[index].y - spieler.y
            let abstand = hypot(dx, dy)
            guard abstand > 0.001, abstand <= Self.zweiteLuftRadius + gegner[index].halbmesser else { continue }
            gegner[index].x += dx / abstand * Self.zweiteLuftStoss
            gegner[index].y += dy / abstand * Self.zweiteLuftStoss
        }
    }
}

// MARK: Spuren für die Ansicht

extension PlingySchwarm {
    /// Eine kurzlebige Spur einer Gabe (Konzept C.4, Spalte Darstellung). Sie wirkt nicht auf das Spiel.
    public nonisolated struct Spur: Codable, Sendable, Equatable {
        public nonisolated enum Art: String, Codable, Sendable, Equatable {
            /// Kettenblitz: Cyan-Linie zwischen zwei Zielen.
            case kette
            /// Splitterschuss: ein Splitter 2 × 2 Weiß fliegt vom Besiegten zum Ziel.
            case splitter
            /// Zweite Luft: ein Cyan-Ring, der sich bis zum Stoßwellen-Radius weitet.
            case welle
        }

        public internal(set) var art: Art
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var zielX: Double
        public internal(set) var zielY: Double
        public internal(set) var rest: Double
        public internal(set) var dauer: Double

        /// 0 am Anfang, 1 am Ende der Spur.
        public var fortschritt: Double { dauer > 0 ? min(1, max(0, 1 - rest / dauer)) : 1 }
    }

    /// Der Gegner, wie die Ansicht ihn zeichnet: Nach einem Rückstoß zuckt er zwei Bilder lang um eine Einheit hin
    /// und her (Konzept C.4).
    public static func gezeichnet(_ gegner: Gegner) -> Gegner {
        guard let zucken = gegner.zucken else { return gegner }
        var bild = gegner
        bild.x += zucken % 2 == 0 ? 1 : -1
        return bild
    }

    /// So viele Bilder zuckt ein Gegner nach einem Rückstoß (Konzept C.4).
    public static let zuckBilder = 2
    static let hoechstensSpuren = 48

    static func spurDauer(_ art: Spur.Art) -> Double {
        switch art {
        case .kette: 0.14
        case .splitter: 0.22
        case .welle: 0.4
        }
    }

    mutating func spur(_ art: Spur.Art, von: (x: Double, y: Double), nach: (x: Double, y: Double)) {
        var liste = spuren ?? []
        if liste.count >= Self.hoechstensSpuren { liste.removeFirst() }
        let dauer = Self.spurDauer(art)
        liste.append(Spur(art: art, x: von.x, y: von.y, zielX: nach.x, zielY: nach.y, rest: dauer, dauer: dauer))
        spuren = liste
    }

    /// Spuren altern, das Zucken des Rückstoßes zählt je Bild herunter.
    mutating func spurenSchritt(dt: Double) {
        if var liste = spuren {
            for index in liste.indices { liste[index].rest -= dt }
            liste.removeAll { $0.rest <= 0 }
            spuren = liste.isEmpty ? nil : liste
        }
        for index in gegner.indices {
            guard let rest = gegner[index].zucken else { continue }
            gegner[index].zucken = rest > 1 ? rest - 1 : nil
        }
    }
}
