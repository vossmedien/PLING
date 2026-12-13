import MNCore
import SwiftUI

/// Die Rundenbilanz (Konzept D.2 Nr. 2): Nach dem letzten Modus einer Runde stehen hier die Punkte je Modus, die
/// verlorenen Leben, die perfekten Modi und der Bonus der Runde. Darunter wählt man eine Rundengabe; trägt der
/// Durchlauf schon alle, schließt „WEITER“ die Bilanz. Auf dem Mac wählen die Tasten 1 bis 3, die Leertaste geht weiter.
struct PlingyBilanzAnsicht: View {
    let bilanz: PlingyRundenbilanz
    let farben: PlingyFarben
    let waehlen: (Int) -> Void
    let weiter: () -> Void
    /// Die Bilanz erscheint mitten im Spiel: Ein Tipp oder Tastendruck, der noch dem letzten Modus galt, wählt nichts.
    @State private var offenSeit = ProcessInfo.processInfo.systemUptime
    private var nimmtEingabe: Bool { ProcessInfo.processInfo.systemUptime - offenSeit > 0.8 }

    /// Passt die Bilanz nicht in die Höhe (kleines Fenster, große Schrift), lässt sie sich rollen: die Wahl bleibt
    /// erreichbar.
    var body: some View {
        ViewThatFits(in: .vertical) {
            inhalt
            ScrollView { inhalt }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("plingy.bilanz")
        // VoiceOver: Die Bilanz erscheint ohne Zutun; sie sagt sich an, statt stumm über dem Feld zu liegen.
        .onAppear {
            let wahl = bilanz.angebot.isEmpty ? "plingy.bilanz.weiter" : "plingy.bilanz.wahl"
            AccessibilityNotification.Announcement(
                PlingyText.format("plingy.bilanz.titel", "\(bilanz.runde)") + ". " + PlingyText.wert(wahl)).post()
        }
    }

    private var inhalt: some View {
        VStack(spacing: 8) {
            Text(PlingyText.format("plingy.bilanz.titel", "\(bilanz.runde)"))
                .font(.system(.headline, design: .monospaced).weight(.heavy))
                .foregroundStyle(farben.text)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 3) {
                ForEach(bilanz.zeilen) { zeile(for: $0) }
                Rectangle().fill(farben.linie).frame(height: 1)
                HStack {
                    Text(PlingyText.wert("plingy.bilanz.summe"))
                    Spacer()
                    Text("\(bilanz.punkte)")
                }
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(farben.text)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                Text(PlingyText.format("plingy.bilanz.verloren", "\(bilanz.verloren)"))
                Text(PlingyText.format("plingy.bilanz.perfekt", "\(bilanz.perfekteModi)", "\(bilanz.zeilen.count)"))
            }
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(farben.sekundaer)
            .lineLimit(1).minimumScaleFactor(0.7)
            Text(bonusText)
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(farben.cyan)
                .lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityIdentifier("plingy.bilanz.bonus")
            if bilanz.sturmFolgt {
                Text(PlingyText.wert("plingy.bilanz.sturm"))
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(farben.magenta)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("plingy.bilanz.sturm")
            }
            if bilanz.angebot.isEmpty { weiterKnopf } else { gabenWahl }
        }
        .padding(12)
        .frame(maxWidth: 340)
        .background(farben.grund.opacity(0.94))
        .overlay(Rectangle().stroke(farben.cyan))
        .padding(.horizontal, 12)
    }

    private func zeile(for zeile: PlingyRundenbilanz.Zeile) -> some View {
        let stand = zeile.perfekt ? PlingyText.wert("plingy.bilanz.modus.perfekt")
            : PlingyText.format("plingy.bilanz.modus.verloren", "\(zeile.verloren)")
        return HStack(spacing: 6) {
            Text(zeile.modus.name.uppercased())
                .foregroundStyle(farben.text)
            Spacer(minLength: 4)
            Text(stand)
                .foregroundStyle(zeile.perfekt ? farben.cyan : farben.magenta)
            Text("\(zeile.punkte)")
                .foregroundStyle(farben.text)
                .frame(minWidth: 44, alignment: .trailing)
        }
        .font(.system(.caption, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlingyText.format("plingy.bilanz.zeile", zeile.modus.name, "\(zeile.punkte)", stand))
    }

    /// Der Bonus der Runde in den Worten, die auch die Einblendung nach der Bilanz trägt.
    private var bonusText: String {
        switch bilanz.bonus {
        case .leben: PlingyText.wert("plingy.einblendung.perfekt")
        case .lebenAusSplittern: PlingyText.wert("plingy.einblendung.herzvoll")
        case .splitter(let anzahl):
            PlingyText.format("plingy.einblendung.splitter", "\(anzahl)", "\(PlingyDurchlauf.splitterJeLeben)")
        case .punkte(let punkte): PlingyText.format("plingy.einblendung.lebenvoll", "\(punkte)")
        }
    }

    private var gabenWahl: some View {
        VStack(spacing: 5) {
            Text(PlingyText.wert("plingy.bilanz.wahl"))
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(farben.cyan)
            ForEach(Array(bilanz.angebot.enumerated()), id: \.offset) { index, gabe in
                Button { if nimmtEingabe { waehlen(index) } } label: {
                    HStack(spacing: 8) {
                        Text(gabe.kurz)
                            .font(.system(.caption, design: .monospaced).weight(.heavy))
                            .foregroundStyle(farben.cyan)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(gabe.name.uppercased())
                                .font(.system(.caption, design: .monospaced).weight(.bold))
                            Text(gabe.beschreibung)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(farben.sekundaer)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        #if os(macOS)
                        Text("\(index + 1)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(farben.sekundaer)
                        #endif
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(farben.flaeche)
                    .overlay(Rectangle().stroke(farben.cyan))
                    .foregroundStyle(farben.text)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                .accessibilityLabel("\(gabe.name). \(gabe.beschreibung)")
                .accessibilityIdentifier("plingy.bilanz.gabe.\(index)")
            }
        }
    }

    private var weiterKnopf: some View {
        Button { if nimmtEingabe { weiter() } } label: {
            Text(PlingyText.wert("plingy.bilanz.weiter"))
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(farben.cyan)
                .foregroundStyle(farben.aufAkzent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityIdentifier("plingy.bilanz.weiter")
    }
}

extension PlingySpielView {
    /// Die Bilanz liegt über dem stehenden Bild des letzten Modus; das HUD darüber bleibt lesbar.
    @ViewBuilder
    var bilanzEbene: some View {
        if let bilanz = lauf.bilanz {
            PlingyBilanzAnsicht(bilanz: bilanz, farben: farben,
                                waehlen: { lauf.rundengabeWaehlen($0) },
                                weiter: { lauf.bilanzWeiter() })
        }
    }
}

// MARK: Labor

extension PlingyLabor {
    static let bilanzVarianten: [PlingyLabor] = [
        /// Die Bilanz nach Runde `--runde` (Standard 1) mit drei Gaben zur Wahl. `--gaben N` gibt dem Durchlauf schon
        /// N Rundengaben mit: mit 4 bleibt nur „WEITER“. Nach Runde 4 kündigt sie die Sturmrunde an.
        PlingyLabor("bilanz") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: max(1, Int(v.laborZahl("--runde") ?? 1)))
            let anzahl = Int(v.laborZahl("--gaben") ?? 1)
            v.lauf.laborBilanz(gaben: Array(PlingyRundengabe.allCases.prefix(max(0, anzahl))),
                               verloren: Int(v.laborZahl("--verloren") ?? 1))
        },
        /// Der erste Modus einer Sturmrunde (Runde 5) mit zwei Rundengaben: das HUD trägt die Sturmmarke und die Gaben.
        PlingyLabor("sturm") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: PlingyDurchlauf.sturmJede)
            v.lauf.laborRundengaben([.starkerStart, .zaehler])
            for _ in 0 ..< 40 { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true)) }
        },
    ]
}
