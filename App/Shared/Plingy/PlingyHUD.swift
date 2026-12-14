import MNCore
import SwiftUI

/// Lab-only geometry probe for the top-right controls: their frames in the game's own coordinate space.
struct PlingyEckenSchluessel: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Lab only: records a control's frame so `--eckenprobe` can print the alignment instead of only showing it.
extension View {
    @ViewBuilder
    func plingyEckenMessung(_ name: String) -> some View {
        #if LABOR
        background(GeometryReader { geo in
            Color.clear.preference(key: PlingyEckenSchluessel.self,
                                   value: [name: geo.frame(in: .named("plingy"))])
        })
        #else
        self
        #endif
    }
}

extension PlingySpielView {
    // MARK: HUD and overlays

    @ViewBuilder
    var zustandEbene: some View {
        switch lauf.zustand {
        case .bereit, .pausiert, .vorbei: GeometryReader { geo in startEbene(in: geo) }
        case .laeuft, .wechsel: laufEbene
        case .bilanz: laufEbene.overlay { bilanzEbene }
        }
    }

    /// The start texts end above the floor strip, which grows with the field: its height is 9 field units.
    func startEbene(in geo: GeometryProxy) -> some View {
        let voll = CGSize(width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                          height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
        let feld = feldRahmen(in: voll)
        let streifen = feld.height / PlingySpiel.feldHoehe * 9
        let unten = max(20, voll.height - feld.maxY + streifen - geo.safeAreaInsets.bottom + 12)
        return VStack(spacing: 0) {
            HStack(spacing: knopfAbstand) {
                bestwertText
                Spacer()
                musikKnopf
                tonKnopf
                schliessenKnopf
            }
            Spacer(minLength: 8)
            titel(PlingyText.wert(lauf.zustand == .vorbei ? "plingy.einblendung.niederlage" : "plingy.start.titel"),
                  stil: .largeTitle)
            Text(lauf.zustand == .vorbei ? PlingyText.format("plingy.ende.punkte", "\(lauf.punkte)")
                                         : PlingyText.wert("plingy.start.untertitel"))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(farben.sekundaer)
                .padding(.top, 10)
            PlingMark(breite: 132)
                .padding(.top, 24)
                .accessibilityHidden(true)
            Spacer(minLength: 10)
            VStack(spacing: 8) {
                if let stand = fortsetzbar {
                    Button { fortsetzen(stand) } label: {
                        Text(PlingyText.wert("plingy.runde.fortsetzen"))
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .tracking(2)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(farben.cyan)
                            .foregroundStyle(farben.aufAkzent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plingy.fortsetzen")
                    Text(PlingyRundeText.format("plingy.runde.wert", "\(stand.gespielteRunde)"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(farben.sekundaer)
                } else {
                    Text(PlingyText.wert(lauf.zustand == .vorbei ? "plingy.ende.neu" : "plingy.start.tippen"))
                        .font(.system(.title3, design: .monospaced).weight(.bold))
                        .foregroundStyle(farben.cyan)
                }
                Text(PlingyText.wert("plingy.start.modi"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(farben.sekundaer)
                Text(hinweis)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(farben.sekundaer)
                if anderswoFortgesetzt {
                    Text(PlingyText.wert("plingy.runde.anderswo"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(farben.magenta)
                }
                sterneLaden
                    .padding(.top, 6)
            }
            .padding(.bottom, 8)
        }
        .padding(.horizontal, knopfRand)
        .padding(.top, 20)
        .padding(.bottom, unten)
        .contentShape(Rectangle())
        // The same path as a tap on the field: after the end it keeps the short breath before a new run.
        .onTapGesture { tippen() }
    }

    /// Die dauerhaften Startvorteile: Verdienst aus gewonnenen Modi, Kauf mit steigenden Kosten.
    var sterneLaden: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Text(PlingyRundeText.wert("plingy.sterne"))
                Text(PlingyRundeText.format("plingy.sterne.guthaben", "\(sterneStand.guthaben)"))
            }
            .font(.system(.caption2, design: .monospaced).weight(.semibold))
            .foregroundStyle(farben.sekundaer)
            ForEach(PlingySterne.Vorteil.imLaden, id: \.self) { vorteil in
                HStack(spacing: 8) {
                    Text(vorteil.name)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(farben.text)
                    Spacer(minLength: 6)
                    if let kosten = sterneStand.naechsteKosten(vorteil) {
                        Button { kaufe(vorteil) } label: {
                            Text("\(PlingyRundeText.wert("plingy.sterne.kaufen")) \(kosten)")
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(kosten <= sterneStand.guthaben ? farben.cyan : farben.flaeche)
                                .foregroundStyle(kosten <= sterneStand.guthaben ? farben.aufAkzent : farben.sekundaer)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("plingy.sterne.kaufen.\(vorteil.rawValue)")
                    } else {
                        Text(PlingyRundeText.wert("plingy.sterne.voll"))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(farben.sekundaer)
                    }
                }
            }
        }
        .padding(6)
        .background(farben.flaeche)
        .overlay(Rectangle().stroke(farben.linie))
    }

    func kaufe(_ vorteil: PlingySterne.Vorteil) {
        guard sterneStand.kaufe(vorteil) else { return }
        sterneStand.speichern()
    }

    var laufEbene: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                // Pause oben links, gegenüber Schließen und mit derselben Größe und Oberkante; die Spalte rechts bleibt
                // bei drei Knöpfen, damit sie keine Ziegel der oberen Reihen verdeckt.
                VStack(alignment: .leading, spacing: knopfAbstand) {
                    pauseKnopf
                    lebenAnzeige
                }
                Spacer()
                VStack(spacing: 1) {
                    Text("\(lauf.punkte)")
                        .font(.system(.largeTitle, design: .monospaced).weight(.heavy))
                        .foregroundStyle(farben.text)
                        .modifier(PlingyVersatz(aktiv: !ruhig))
                        .accessibilityLabel(PlingyText.format("plingy.signal.wert", "\(lauf.punkte)"))
                    Text(lauf.modusName)
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .tracking(2)
                        .foregroundStyle(farben.sekundaer)
                    Text(lauf.fortschrittText)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(farben.sekundaer)
                    zielLeiste
                    HStack(spacing: 5) {
                        Text(PlingyRundeText.format("plingy.runde.wert", "\(lauf.runde)"))
                            .foregroundStyle(farben.sekundaer)
                        // Sturmrunde (Konzept D.2 Nr. 3): die Marke steht die ganze Runde neben der Rundenzahl.
                        if lauf.istSturmrunde {
                            Text(PlingyText.wert("plingy.runde.sturm"))
                                .fontWeight(.bold)
                                .foregroundStyle(farben.magenta)
                                .accessibilityIdentifier("plingy.runde.sturm")
                        }
                    }
                    .font(.system(.caption2, design: .monospaced))
                    Text(PlingyRundeText.format("plingy.sterne.wert", "\(lauf.sterne.guthaben)"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(farben.sekundaer)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: knopfAbstand) {
                    schliessenKnopf
                    musikKnopf
                    tonKnopf
                }
                .frame(width: knopfGroesse)
            }
            .padding(.horizontal, knopfRand)
            .padding(.top, knopfRand)
            // Nur wenn der Modus etwas liefert: ohne Inhalt bleibt das HUD wie es war.
            let inhalt = hudInhalt
            if !inhalt.istLeer {
                inhaltLeiste(inhalt)
                    .padding(.horizontal, knopfRand)
                    .padding(.top, 6)
            }
            Spacer()
            PlingyModusBedienung(lauf: $lauf, farben: farben)
                .padding(.horizontal, knopfRand)
                .padding(.bottom, 14)
        }
    }

    /// Wirkzeiten und Gabenleiste des laufenden Modus (U5); im Labor auch feste Testdaten.
    var hudInhalt: PlingyHUDInhalt { laborHUDInhalt ?? lauf.hudInhalt }

    /// Die Zeile unter dem HUD (Konzept D.2 Nr. 1): oben die Gabenleiste (Kurzzeichen, darunter ein Punkt je Stapel),
    /// darunter bis zu drei laufende Wirkzeiten mit Restbalken.
    func inhaltLeiste(_ inhalt: PlingyHUDInhalt) -> some View {
        VStack(spacing: 4) {
            if !inhalt.gaben.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(inhalt.gaben.enumerated()), id: \.offset) { _, gabe in
                        VStack(spacing: 2) {
                            Text(gabe.kurz)
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(farben.text)
                            HStack(spacing: 2) {
                                ForEach(0 ..< min(max(gabe.stapel, 0), 5), id: \.self) { _ in
                                    Rectangle().fill(farben.cyan).frame(width: 3, height: 3)
                                }
                            }
                            .frame(height: 3)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(farben.flaeche)
                        .overlay(Rectangle().stroke(farben.linie))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(gabe.stapel > 1 ? "\(gabe.name) ×\(gabe.stapel)" : gabe.name)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("plingy.gaben")
            }
            if !inhalt.wirkzeiten.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(inhalt.wirkzeiten.enumerated()), id: \.offset) { _, wirkung in
                        HStack(spacing: 4) {
                            Text(wirkung.kurz)
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(farben.magenta)
                            ZStack(alignment: .leading) {
                                Rectangle().fill(farben.linie).frame(width: 36, height: 3)
                                Rectangle().fill(farben.magenta).frame(width: 36 * CGFloat(wirkung.anteil), height: 3)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(wirkung.name)
                        .accessibilityValue("\(Int(wirkung.rest.rounded(.up))) s")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("plingy.wirkzeiten")
            }
        }
    }

    /// The mode's goal bar and what the mode shows with it (Durchbruch: its combo); each mode builds its own.
    @ViewBuilder
    var zielLeiste: some View {
        switch lauf.modus {
        case .flug: flugZielLeiste
        case .abwehr: abwehrZielLeiste
        case .durchbruch: durchbruchZielLeiste
        case .schwarm: schwarmZielLeiste
        case .duell: duellZielLeiste
        case .gewoelbe: gewoelbeZielLeiste
        case .turmwacht: turmwachtZielLeiste
        case .kartenzug: kartenzugZielLeiste
        }
    }

    /// The mode's goal as a thin bar under its counter (contract A7): full means the next mode follows.
    var zielBalken: some View {
        let anteil = CGFloat(lauf.zielAnteil)
        return ZStack(alignment: .leading) {
            Rectangle().fill(farben.linie).frame(width: 64, height: 3)
            Rectangle().fill(farben.cyan).frame(width: 64 * anteil, height: 3)
        }
        .padding(.vertical, 2)
        .accessibilityElement()
        .accessibilityLabel(PlingyEffektSchichtText.ziel(lauf.modus))
        .accessibilityValue("\(Int((anteil * 100).rounded())) %")
    }

    /// Fünf Felder, eines je Leben bis zur Lebensgrenze des Durchlaufs (#25), daneben die Herz-Splitter zum nächsten
    /// Bonusleben. Mehr Leben (das Heldenleben im Duell, bis 30) stehen als Zahl neben einem Feld.
    @ViewBuilder
    var lebenAnzeige: some View {
        let leben = lebenImModus
        let splitter = lauf.herzSplitter
        HStack(spacing: 8) {
            if leben > PlingyDurchlauf.lebenGrenze {
                HStack(spacing: 5) {
                    Rectangle().fill(farben.text).frame(width: Self.lebenFeldBreite, height: 8)
                    Text("\(leben)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(farben.text)
                }
            } else {
                HStack(spacing: 5) {
                    ForEach(0 ..< PlingyDurchlauf.lebenGrenze, id: \.self) { index in
                        Rectangle()
                            .fill(index < leben ? farben.text : farben.linie)
                            .frame(width: Self.lebenFeldBreite, height: 8)
                    }
                }
            }
            HStack(spacing: 3) {
                ForEach(0 ..< PlingyDurchlauf.splitterJeLeben, id: \.self) { index in
                    Rectangle()
                        .fill(index < splitter ? farben.cyan : farben.linie)
                        .frame(width: 4, height: 8)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlingyText.format("plingy.ansage.leben", "\(leben)") + ", "
            + PlingyText.format("plingy.ansage.splitter", "\(splitter)", "\(PlingyDurchlauf.splitterJeLeben)"))
        .accessibilityIdentifier("plingy.leben")
    }

    static let lebenFeldBreite: CGFloat = 12

    /// Die Leben des laufenden Modus (Duell: Heldenleben).
    var lebenImModus: Int {
        // During a change the run's lives count: the round bonus (#25) shows at once, not at the cut.
        // The round's balance shows the run's lives too: the last mode is over.
        if lauf.wechsel != nil || lauf.zustand == .bilanz { return lauf.leben }
        return switch lauf.modus {
        case .flug, .abwehr, .durchbruch: lauf.spiel?.leben ?? 0
        case .schwarm: lauf.schwarm?.leben ?? 0
        case .gewoelbe: lauf.gewoelbe?.leben ?? 0
        case .duell: lauf.duell?.spielerLeben ?? 0
        // Durchlässe kosten sofort Splitter und Leben des Durchlaufs.
        case .turmwacht: lauf.leben
        // Der Held hat eigene Kampfleben auf dem Tisch; das Herz zählt die Leben des Durchlaufs.
        case .kartenzug: lauf.leben
        }
    }

    @ViewBuilder
    var bestwertText: some View {
        if let anzeige = PlingyBestwert.anzeige(beste) {
            Text(anzeige)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(farben.sekundaer)
                .accessibilityIdentifier("plingy.bestwert")
        } else {
            Text(PlingyText.wert("plingy.beste.leer"))
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(farben.sekundaer)
        }
    }

    func titel(_ text: String, stil: Font.TextStyle) -> some View {
        let schrift = Font.system(stil, design: .monospaced).weight(.heavy)
        return ZStack {
            if !ruhig {
                Text(text).font(schrift).foregroundStyle(Color(hex: 0xFF4F9A)).offset(x: -2.5)
                Text(text).font(schrift).foregroundStyle(Color(hex: 0x3ED6C8)).offset(x: 2.5)
            }
            Text(text).font(schrift).foregroundStyle(farben.text)
        }
        .multilineTextAlignment(.center)
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(text.replacingOccurrences(of: "\n", with: " "))
    }

    func wert(_ titel: String, _ wert: String, farbe: Color) -> some View {
        VStack(spacing: 6) {
            Text(titel)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .tracking(2)
                .foregroundStyle(farben.sekundaer)
            Text(wert)
                .font(.system(.largeTitle, design: .monospaced).weight(.heavy))
                .foregroundStyle(farbe)
        }
    }

    var schliessenKnopf: some View {
        Button { verlassen() } label: {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .frame(width: knopfGroesse, height: knopfGroesse)
                .background(farben.flaeche)
                .overlay(Rectangle().stroke(farben.linie))
                .foregroundStyle(farben.text)
        }
        .buttonStyle(.plain)
        .frame(width: knopfGroesse, height: knopfGroesse)
        .accessibilityLabel(PlingyText.wert("plingy.schliessen"))
        .accessibilityIdentifier("plingy.schliessen")
        .plingyEckenMessung("schliessen")
    }

    /// Pausieren speichert den Stand und zeigt die Startebene mit „Fortsetzen“.
    var pauseKnopf: some View {
        Button { pausieren() } label: {
            Image(systemName: "pause.fill")
                .font(.subheadline.weight(.semibold))
                .frame(width: knopfGroesse, height: knopfGroesse)
                .background(farben.flaeche)
                .overlay(Rectangle().stroke(farben.linie))
                .foregroundStyle(farben.text)
        }
        .buttonStyle(.plain)
        .frame(width: knopfGroesse, height: knopfGroesse)
        .accessibilityLabel(PlingyText.wert("plingy.runde.pause"))
        .accessibilityIdentifier("plingy.pause")
        .plingyEckenMessung("pause")
    }

    var tonKnopf: some View {
        Button {
            tonAn.toggle()
            PlingyKlang.setzeTon(tonAn)
            // The engine only runs during a run; on the start and end screens it stays off (audio session too).
            if tonAn, imLauf { PlingyToene.shared.warmlaufen() } else { PlingyToene.shared.anhalten() }
        } label: {
            Image(systemName: tonAn ? "speaker.wave.2" : "speaker.slash")
                .font(.subheadline.weight(.semibold))
                .frame(width: knopfGroesse, height: knopfGroesse)
                .background(farben.flaeche)
                .overlay(Rectangle().stroke(farben.linie))
                .foregroundStyle(tonAn ? farben.text : farben.sekundaer)
        }
        .buttonStyle(.plain)
        .frame(width: knopfGroesse, height: knopfGroesse)
        .accessibilityLabel(PlingyText.wert(tonAn ? "plingy.ton.aus" : "plingy.ton.an"))
        .accessibilityIdentifier("plingy.ton")
        .plingyEckenMessung("ton")
    }

    var musikKnopf: some View {
        Button {
            musikAn.toggle()
            PlingyKlang.setzeMusik(musikAn)
        } label: {
            Image(systemName: musikAn ? "music.note" : "music.note.slash")
                .font(.subheadline.weight(.semibold))
                .frame(width: knopfGroesse, height: knopfGroesse)
                .background(farben.flaeche)
                .overlay(Rectangle().stroke(farben.linie))
                .foregroundStyle(musikAn ? farben.text : farben.sekundaer)
        }
        .buttonStyle(.plain)
        .frame(width: knopfGroesse, height: knopfGroesse)
        .accessibilityLabel(PlingyText.wert(musikAn ? "plingy.musik.aus" : "plingy.musik.an"))
        .accessibilityIdentifier("plingy.musik")
        .plingyEckenMessung("musik")
    }

    /// Mac keyboard: space starts, flaps or shoots; Escape saves the run and closes. Invisible buttons keep the
    /// shortcuts alive in a sheet.
    var shortcuts: some View {
        ZStack {
            // In der Rundenbilanz gehört die Leertaste ihrem „WEITER“.
            if lauf.zustand != .bilanz {
                Button("") { tippen() }
                    .keyboardShortcut(.space, modifiers: [])
            }
            Button("") { verlassen() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .accessibilityHidden(true)
    }
}

/// The board's RGB offset on headings: magenta to the left, cyan to the right. Calm mode drops it.
struct PlingyVersatz: ViewModifier {
    let aktiv: Bool

    func body(content: Content) -> some View {
        if aktiv {
            content
                .shadow(color: Color(hex: 0xFF4F9A).opacity(0.9), radius: 0, x: -2.5, y: 0)
                .shadow(color: Color(hex: 0x3ED6C8).opacity(0.9), radius: 0, x: 2.5, y: 0)
        } else {
            content
        }
    }
}

/// The logo as the game's start button. Label and hit area are one control.
struct PlingyLogoKnopf: View {
    var breite: CGFloat = 56
    var pling: Int = 0
    var aktion: () -> Void

    var body: some View {
        Button(action: aktion) {
            PlingMark(breite: breite, pling: pling)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PlingyText.wert("plingy.spielen"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("plingy.oeffnen")
    }
}

/// Die Bedienelemente der neuen Modi unter dem Feld: Deck bestätigen, Karten, Held, Zug beenden, Belohnung und die
/// Perk-Wahl des Schwarms. Sie ändern den Durchlauf nur über dessen öffentliche Methoden; im Wechsel sind sie aus.
/// Jeder Modus baut seine Bedienung in `Plingy<Modus>Bedienung.swift`.
struct PlingyModusBedienung: View {
    @Binding var lauf: PlingyDurchlauf
    let farben: PlingyFarben

    var body: some View {
        // In the first part of a cut the controls of the old mode fade out instead of vanishing on its first frame;
        // they take no input once the cut runs.
        // A cut into the next round follows the round's balance, where the controls were already gone.
        if lauf.zustand == .laeuft || lauf.wechsel.map({ !$0.umgeschaltet && $0.zielRunde == lauf.runde }) == true {
            bedienung
                .opacity(ausblenden)
                .allowsHitTesting(lauf.wechsel == nil)
        }
    }

    private var ausblenden: Double {
        guard let wechsel = lauf.wechsel else { return 1 }
        return 1 - PlingySpiel.Uebergang.sanft(wechsel.fortschritt / 0.3)
    }

    @ViewBuilder
    private var bedienung: some View {
        switch lauf.modus {
        case .duell:
            duellBedienung
        case .schwarm:
            schwarmBedienung
        case .gewoelbe:
            gewoelbeBedienung
        case .turmwacht:
            turmwachtBedienung
        case .kartenzug:
            kartenzugBedienung
        case .flug, .abwehr, .durchbruch:
            EmptyView()
        }
    }
}
