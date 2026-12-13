import Foundation

// MARK: - Items des Flugs (C.1)

/// Die vier Items des Flugs: Schildfunke, Magnet, Doppelfunke und Ruhepuls. Sie erscheinen in der Lücke an der
/// Stelle des Funkens; eine Säule trägt höchstens eines von beidem.
public nonisolated enum FlugItem: String, Sendable, Equatable, Codable, CaseIterable {
    case schildfunke, magnet, doppelfunke, ruhepuls

    /// Chance je Säule (C.1). Der Ruhepuls kommt erst ab Stufe 3 vor.
    public var chance: Double {
        switch self {
        case .schildfunke: 0.08
        case .magnet: 0.06
        case .doppelfunke: 0.06
        case .ruhepuls: 0.05
        }
    }

    /// Ab dieser Flugstufe kann das Item erscheinen.
    public var abStufe: Int {
        switch self {
        case .schildfunke, .magnet, .doppelfunke: 1
        case .ruhepuls: 3
        }
    }

    /// Magnet: Wirkdauer und Reichweite (C.1).
    public static let magnetDauer = 8.0
    public static let magnetReichweite = 30.0
    /// Doppelfunke: so viele Funken zählen doppelt.
    public static let doppelfunkeFunken = 5
    /// Ruhepuls: Wirkdauer und Tempofaktor (C.1).
    public static let ruhepulsDauer = 4.0
    public static let ruhepulsFaktor = 0.7
    /// Knappflug: so nah am Lückenrand gilt eine Passage als knapp (C.1/D.1).
    public static let knappGrenze = 3.0
    /// Startwert für ein aufgenommenes Item: Es trägt zu den 60–100 Punkten je Durchgang bei (B.3).
    public static let punkte = 9
    /// Schildfunke: so lange ist Plingy nach einem abgefangenen Treffer geschützt, damit er nicht im selben
    /// Körper erneut trifft.
    public static let schildSchutz = 1.0

    /// Der Kurzname für HUD und Pop-up.
    public var kurz: String {
        switch self {
        case .schildfunke: "SCH"
        case .magnet: "MAG"
        case .doppelfunke: "DF"
        case .ruhepuls: "RUH"
        }
    }

    /// Der Textschlüssel des ganzen Namens.
    public var nameSchluessel: String {
        switch self {
        case .schildfunke: "plingy.gabe.schildfunke"
        case .magnet: "plingy.gabe.magnet"
        case .doppelfunke: "plingy.gabe.doppelfunke"
        case .ruhepuls: "plingy.gabe.ruhepuls"
        }
    }

    /// Würfelt das Item einer Säule: eine Chance je Art, gefiltert nach der Flugstufe; ohne Treffer `nil`. `faktor`
    /// hebt jede Chance („Sammler“, „Item-Glück“).
    static func wurf(stufe: Int, faktor: Double = 1, zufall: inout PlingyZufall) -> FlugItem? {
        let moeglich = allCases.filter { stufe >= $0.abStufe }
        guard !moeglich.isEmpty else { return nil }
        let wurf = zufall.doppel()
        var summe = 0.0
        for item in moeglich {
            summe += item.chance * faktor
            if wurf < summe { return item }
        }
        return nil
    }
}

extension PlingySpiel {
    /// Das Tempo, mit dem die Säulen jetzt laufen: der Ruhepuls bremst sie auf 70 % (C.1).
    public var flugTempo: Double { tempo * flug.tempoFaktor }
}

extension PlingySpiel.Flug {
    /// 1, solange kein Ruhepuls läuft; sonst 0,7.
    public var tempoFaktor: Double { ruhepuls > 0 ? FlugItem.ruhepulsFaktor : 1 }
}
