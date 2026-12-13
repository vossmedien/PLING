import Foundation

/// Die drei Funde der Bahn S2 (Konzept C.4): Bombe, Magnetkern und Truhe. Die Truhe fällt nur von Elite-Gegnern.
extension PlingySchwarm {
    // MARK: Bombe

    /// Räumt alle Gegner im Umkreis von 30 Einheiten; der Boss verliert 10 % seines Höchstlebens.
    mutating func bombeZuenden() {
        let imRadius = Set(gegner.filter {
            hypot($0.x - spieler.x, $0.y - spieler.y) <= Self.bombenRadius
        }.map(\.kennung))
        if !imRadius.isEmpty { besiegen(imRadius) }
        guard let aktuellerBoss = boss else { return }
        bossTreffer(max(1, Int((Double(aktuellerBoss.maxLeben) * Self.bombenBossAnteil).rounded())))
    }

    // MARK: Magnetkern

    /// Zieht ab jetzt für 6 s alle Funde an, egal wie weit sie entfernt sind.
    mutating func magnetkernNehmen() {
        spieler.magnetkernBis = zeit + Self.magnetkernDauer
    }

    // MARK: Truhe

    /// Sofortige Gabenwahl 1 aus 3 ohne Erfahrung. Sie pausiert den Schwarm wie ein Aufstieg.
    mutating func truheOeffnen() {
        guard zustand == .laeuft else { return }
        oeffneWahl()
    }
}
