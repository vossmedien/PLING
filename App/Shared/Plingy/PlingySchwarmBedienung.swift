import MNCore
import SwiftUI

extension PlingyModusBedienung {
    /// The perk pick after a level-up.
    @ViewBuilder
    var schwarmBedienung: some View {
        if let schwarm = lauf.schwarm, schwarm.bietetBonus {
            bonusWahl
        } else if let schwarm = lauf.schwarm, schwarm.zustand == .aufstieg {
            perkWahl(schwarm)
        }
    }

    /// All perks full (Konzept D.3): a shard for the run's heart or points instead of a perk.
    private var bonusWahl: some View {
        VStack(spacing: 6) {
            Text(PlingySchwarmText.wert("plingy.schwarm.bonus.wahl"))
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(farben.cyan)
            HStack(spacing: 6) {
                ForEach(0 ..< 2, id: \.self) { index in
                    Button { _ = lauf.schwarmBonusWaehlen(index) } label: {
                        Text(PlingySchwarmText.wert(index == 0 ? "plingy.schwarm.bonus.splitter"
                                                    : "plingy.schwarm.bonus.punkte"))
                            .font(.system(.caption, design: .monospaced).weight(.bold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .padding(6).frame(maxWidth: .infinity, minHeight: 44)
                            .background(farben.flaeche)
                            .overlay(Rectangle().stroke(index == 0 ? farben.magenta : farben.cyan))
                            .foregroundStyle(farben.text)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plingy.schwarm.bonus.\(index)")
                }
            }
        }
    }

    private func perkWahl(_ schwarm: PlingySchwarm) -> some View {
        VStack(spacing: 6) {
            Text(PlingySchwarmText.wert("plingy.schwarm.perk.wahl"))
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(farben.cyan)
            HStack(spacing: 6) {
                ForEach(Array(schwarm.wahl.enumerated()), id: \.offset) { index, perk in
                    Button { _ = lauf.schwarmPerkWaehlen(index) } label: {
                        VStack(spacing: 3) {
                            Text(perk.name.uppercased()).font(.system(.caption, design: .monospaced).weight(.bold))
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(perk.beschreibung).font(.system(.caption2, design: .monospaced))
                                .lineLimit(2)
                            // Schwarm 2.0: every gift shows its price, in magenta under the description.
                            Text(perk.hakenText).font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(farben.magenta)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .accessibilityLabel(perk.hakenText)
                            // The stack as pips: what is held, plus the one this pick adds. Each gift has its own limit.
                            HStack(spacing: 2) {
                                ForEach(0 ..< perk.stapelGrenze, id: \.self) { stufe in
                                    let gehalten = schwarm.stapel(perk)
                                    Rectangle()
                                        .fill(stufe < gehalten ? farben.cyan
                                            : stufe == gehalten ? farben.magenta : farben.linie)
                                        .frame(width: 5, height: 3)
                                }
                            }
                        }
                        .padding(6).frame(maxWidth: .infinity, minHeight: 54)
                        .background(farben.flaeche)
                        .overlay(Rectangle().stroke(farben.cyan))
                        .overlay(alignment: .topTrailing) {
                            // Wagnis trägt seinen Preis sichtbar: eine Magenta-Ecke (Konzept C.4).
                            if perk == .wagnis {
                                Rectangle().fill(farben.magenta).frame(width: 9, height: 9)
                            }
                        }
                        .foregroundStyle(farben.text)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plingy.schwarm.perk.\(index)")
                }
            }
            if lauf.sterne.perkNeuwurf {
                Button { _ = lauf.schwarmPerkNeuwurf() } label: {
                    Text(PlingyRundeText.wert("plingy.sterne.vorteil.perkNeuwurf"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(farben.sekundaer)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
