import MNCore
import SwiftUI

// MARK: Bedienung unter dem Feld

extension PlingyModusBedienung {
    /// Die Hand mit „ZUG BEENDEN“, im Gegnerzug ein Weiter-Knopf, danach die Kartenwahl und bei vollem Deck der Tausch.
    @ViewBuilder
    var kartenzugBedienung: some View {
        if let k = lauf.kartenzug {
            switch k.phase {
            case .zug:
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(Array(k.handkarten.enumerated()), id: \.offset) { index, karte in
                            Button { _ = lauf.kartenzugSpielen(index) } label: {
                                kartenzugKarte(karte, spielbar: k.kannSpielen(index))
                            }
                            .buttonStyle(.plain)
                            .disabled(!k.kannSpielen(index))
                            .accessibilityIdentifier("plingy.kartenzug.karte.\(index)")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    breiterKnopf(PlingyKartenzugText.wert("plingy.kartenzug.zug.beenden"),
                                 hervorgehoben: !k.handkarten.indices.contains(where: k.kannSpielen),
                                 kennung: "plingy.kartenzug.beenden") { lauf.kartenzugZugBeenden() }
                }
            case .gegner:
                breiterKnopf(PlingyKartenzugText.wert("plingy.kartenzug.ueberspringen"), hervorgehoben: false,
                             kennung: "plingy.kartenzug.weiter") { lauf.kartenzugUeberspringen() }
            case .wahl:
                kartenzugWahl(k)
            case .vorbei:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func kartenzugWahl(_ k: PlingyKartenzug) -> some View {
        VStack(spacing: 6) {
            if let neu = k.gewaehlt {
                Text(PlingyKartenzugText.format("plingy.kartenzug.tausch", neu.name))
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(farben.magenta)
                    .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                    ForEach(Array(k.deck.enumerated()), id: \.offset) { index, karte in
                        Button { _ = lauf.kartenzugTauschen(index) } label: {
                            kartenzugKarte(karte, spielbar: true, klein: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("plingy.kartenzug.tausch.\(index)")
                    }
                }
            } else {
                Text(PlingyKartenzugText.format("plingy.kartenzug.wahl", "\(k.deck.count)",
                                                "\(PlingyKartenzug.deckGrenze)"))
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(farben.cyan)
                HStack(spacing: 6) {
                    ForEach(Array(k.angebot.enumerated()), id: \.offset) { index, karte in
                        Button { _ = lauf.kartenzugWaehlen(index) } label: {
                            kartenzugKarte(karte, spielbar: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("plingy.kartenzug.angebot.\(index)")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            breiterKnopf(PlingyKartenzugText.wert("plingy.kartenzug.auslassen"), hervorgehoben: false,
                         kennung: "plingy.kartenzug.auslassen") { lauf.kartenzugAuslassen() }
        }
    }

    /// Eine Karte: Kosten, Name, das Kartenbild des Duells und die Wirkung in wenigen Worten.
    private func kartenzugKarte(_ karte: PlingyKartenzug.Karte, spielbar: Bool, klein: Bool = false) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text("◆\(karte.kosten)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .padding(.horizontal, 2)
                    .background(spielbar ? farben.cyan : farben.flaeche)
                    .foregroundStyle(spielbar ? farben.aufAkzent : farben.magenta)
                Text(karte.name)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            if !klein {
                PlingyKartenbild(muster: PlingyMuster.kartenzug(karte), farben: farben)
                    .frame(width: 25, height: 15)
                Text(karte.wirkung)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(farben.sekundaer)
                    .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            }
        }
        .padding(klein ? 4 : 6)
        .frame(maxWidth: .infinity, minHeight: klein ? 44 : 64)
        // Cards in a row share the height of the tallest one (the row is fixed to its ideal height).
        .frame(maxHeight: klein ? nil : .infinity)
        .background(spielbar ? farben.cyan.opacity(0.14) : farben.flaeche)
        // Opaque underneath: on the iPhone the hand reaches over the field's floor line.
        .background(farben.grund)
        .overlay(Rectangle().stroke(spielbar ? farben.cyan : farben.linie, lineWidth: spielbar ? 2 : 1))
        .foregroundStyle(farben.text)
        .opacity(spielbar ? 1 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(karte.name)
        .accessibilityValue(PlingyKartenzugText.format("plingy.kartenzug.energie", "\(karte.kosten)") + ", "
            + karte.wirkung)
        .accessibilityAddTraits(.isButton)
    }

    private func breiterKnopf(_ titel: String, hervorgehoben: Bool, kennung: String,
                              aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            Text(titel)
                .font(.system(.subheadline, design: .monospaced).weight(.bold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(hervorgehoben ? farben.cyan : farben.flaeche)
                .overlay(Rectangle().stroke(hervorgehoben ? farben.cyan : farben.linie))
                .foregroundStyle(hervorgehoben ? farben.aufAkzent : farben.text)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(kennung)
    }
}

/// Ein Kartenbild als Pixelmuster (`PlingyMuster`), A in Cyan, W weiß, S Stahl.
struct PlingyKartenbild: View {
    let muster: [String]
    let farben: PlingyFarben
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Canvas { ctx, groesse in
            let spalten = CGFloat(muster.first?.count ?? 1)
            let zeilen = CGFloat(muster.count)
            let zelle = min(groesse.width / spalten, groesse.height / zeilen).rounded(.down)
            let x0 = (groesse.width - zelle * spalten) / 2
            let y0 = (groesse.height - zelle * zeilen) / 2
            for (reihe, zeile) in muster.enumerated() {
                for (spalte, zeichen) in zeile.enumerated() {
                    let farbe: Color? = switch zeichen {
                    case "A": farben.cyan
                    case "W": Color(hex: PlingFarbe.weiss.hex(dunkel: schema == .dark))
                    case "S": farben.stahl
                    default: nil
                    }
                    guard let farbe else { continue }
                    ctx.fill(Path(CGRect(x: x0 + CGFloat(spalte) * zelle, y: y0 + CGFloat(reihe) * zelle,
                                         width: zelle, height: zelle)), with: .color(farbe))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
