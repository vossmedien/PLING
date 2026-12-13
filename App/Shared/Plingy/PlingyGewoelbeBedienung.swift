import MNCore
import SwiftUI

extension PlingyModusBedienung {
    /// Die Waffenwahl des Gewölbes (Konzept D.1): Eine gefundene Waffe rüstet nicht mehr sofort aus, sondern fragt
    /// „NEHMEN“ oder „BEHALTEN“. Die Knöpfe sind unter dem Feld: mit der Maus, dem Finger und auf dem Mac mit N und B.
    @ViewBuilder
    var gewoelbeBedienung: some View {
        if let angebot = lauf.gewoelbe?.waffenwahl, lauf.zustand == .laeuft {
            GewoelbeWaffenwahl(angebot: angebot, farben: farben) { nehmen in
                lauf.gewoelbeWaffenwahl(nehmen: nehmen)
            }
        }
    }
}

/// Eigene Ansicht für die Waffenwahl: Der Rumpf bleibt klein und bekommt nur Werte und einen Abschluss, damit die
/// Bedienung des Durchlaufs nicht bei jedem Bild neu gebaut wird (und im Labor nicht abstürzt).
private struct GewoelbeWaffenwahl: View {
    let angebot: PlingyGewoelbe.Waffe
    let farben: PlingyFarben
    let waehlen: (Bool) -> Void

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button { waehlen(true) } label: {
                    Text(PlingyGewoelbeText.wert("plingy.gewoelbe.waffenwahl.nehmen") + " · " + angebot.name + " (N)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(farben.cyan)
                        .foregroundStyle(farben.aufAkzent)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: [])
                .accessibilityIdentifier("plingy.gewoelbe.waffenwahl.nehmen")
                Button { waehlen(false) } label: {
                    Text(PlingyGewoelbeText.wert("plingy.gewoelbe.waffenwahl.behalten") + " (B)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(farben.flaeche)
                        .overlay(Rectangle().stroke(farben.linie))
                        .foregroundStyle(farben.text)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("b", modifiers: [])
                .accessibilityIdentifier("plingy.gewoelbe.waffenwahl.behalten")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plingy.gewoelbe.waffenwahl")
    }
}
