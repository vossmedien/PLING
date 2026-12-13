import MNCore
import SwiftUI

// MARK: Bedienung unter dem Feld

extension PlingyModusBedienung {
    /// Die drei Turmarten zur Wahl, „LOS“ im Aufbau und was bisher durchkam. Gesetzt wird über die Plätze im Feld.
    @ViewBuilder
    var turmwachtBedienung: some View {
        if let t = lauf.turmwacht, t.phase != .vorbei {
            VStack(spacing: 6) {
                if t.durchgelassen > 0 {
                    Text(PlingyTurmwachtText.format("plingy.turmwacht.durch", "\(t.durchgelassen)"))
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .foregroundStyle(farben.magenta)
                        .accessibilityIdentifier("plingy.turmwacht.durch")
                }
                if t.freieTuerme > 0 {
                    HStack(spacing: 6) {
                        ForEach(PlingyTurmwacht.Turmart.allCases, id: \.self) { art in
                            turmKnopf(art, gewaehlt: t.gewaehlteArt == art)
                        }
                        if t.phase == .aufbau { losKnopf }
                    }
                }
            }
        }
    }

    private func turmKnopf(_ art: PlingyTurmwacht.Turmart, gewaehlt: Bool) -> some View {
        let farbe = turmFarbe(art)
        return Button { lauf.turmwachtArt(art) } label: {
            VStack(spacing: 2) {
                Text(art.name).font(.system(.caption, design: .monospaced).weight(.bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(art.beschreibung).font(.system(.caption2, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.vertical, 6).padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(gewaehlt ? farbe : farben.flaeche)
            .overlay(alignment: .top) { farbe.frame(height: 3) }
            .overlay(Rectangle().stroke(gewaehlt ? farben.text : farbe, lineWidth: gewaehlt ? 2 : 1))
            .foregroundStyle(gewaehlt ? farben.aufAkzent : farben.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(art.name)
        .accessibilityValue(art.beschreibung)
        .accessibilityAddTraits(gewaehlt ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("plingy.turmwacht.art.\(art.rawValue)")
    }

    private var losKnopf: some View {
        Button { lauf.turmwachtLos() } label: {
            Text(PlingyTurmwachtText.wert("plingy.turmwacht.los"))
                .font(.system(.subheadline, design: .monospaced).weight(.bold))
                .frame(minWidth: 56, minHeight: 44)
                .background(farben.cyan).foregroundStyle(farben.aufAkzent)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plingy.turmwacht.los")
    }

    func turmFarbe(_ art: PlingyTurmwacht.Turmart) -> Color {
        switch art {
        case .netz: farben.stahl
        case .funke: farben.cyan
        case .welle: farben.magenta
        }
    }
}

// MARK: Plätze im Feld

extension PlingySpielView {
    /// Ein Knopf über jedem freien Platz, solange noch ein Turm frei ist. Neben dem Feld wie die Ziele des Duells:
    /// Das Feld ist ein einziges VoiceOver-Element, das sie sonst verschluckte. Maus und Finger treffen dieselbe Fläche.
    @ViewBuilder
    func turmwachtPlaetze(feld: CGRect) -> some View {
        if lauf.modus == .turmwacht, lauf.wechsel == nil, lauf.zustand == .laeuft, let t = lauf.turmwacht,
           t.phase != .vorbei, t.freieTuerme > 0 {
            let u = feld.width / PlingySpiel.feldBreite
            let seite = max(44, 12 * u)
            ZStack(alignment: .topLeading) {
                ForEach(Array(t.plaetze.enumerated()), id: \.offset) { index, platz in
                    if t.istFrei(index) {
                        Button {
                            if lauf.turmwachtSetzen(index) { ereignisseVerarbeiten() }
                        } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: seite, height: seite)
                        .offset(x: feld.minX + platz.x * u - seite / 2, y: feld.minY + platz.y * u - seite / 2)
                        .accessibilityIdentifier("plingy.turmwacht.platz.\(index)")
                        .accessibilityLabel(PlingyTurmwachtText.format("plingy.turmwacht.platz", "\(index + 1)"))
                        .accessibilityValue(PlingyTurmwachtText.wert("plingy.turmwacht.platz.frei") + ", "
                            + t.gewaehlteArt.name)
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
        }
    }
}
