import SwiftUI

/// One voice note on Mac and iPhone: total length before playing, position while playing, a waveform that
/// seeks by tap and drag, and the speed menu. Both platforms share this view; only the bubble around it differs.
struct SprechnachrichtAnsicht: View {
    let id: String
    let dauer: TimeInterval?
    let wellenform: [UInt16]?
    let name: String
    var eigen = false
    /// Resolves the next note of a run; nil keeps this note a single playback.
    var folge: (@MainActor (String) async -> Sprachfolgeeintrag?)? = nil
    /// Loads the decrypted file on demand; nil keeps the note visible but not playable.
    var datei: @MainActor () async -> URL?

    @State private var zeigeTempo = false
    @State private var ziehen: Double?
    @State private var eigeneWelle: [UInt16]?
    @State private var eigeneDauer: TimeInterval?
    @State private var zeigeRueckmeldung = false
    @State private var unterdrueckeTippen = false
    @State private var rueckmeldungTask: Task<Void, Never>?

    private var spieler: Sprachwiedergabe { .shared }
    private var aktiv: Bool { spieler.meldungID == id }
    private var spielt: Bool { aktiv && spieler.spielt }
    private var laedt: Bool { aktiv && spieler.laedt }
    private var fortschritt: Double { ziehen ?? (aktiv ? spieler.fortschritt : 0) }
    private var balken: [Double] {
        if aktiv { return spieler.balken }
        return Sprachbalken.reihe(aus: eigeneWelle ?? wellenform ?? [])
    }
    private var metafarbe: Color { eigen ? Theme.metaOwn : Theme.textSecondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                abspielknopf
                Text(aktiv ? spieler.positionstext : "0:00")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(metafarbe)
                    .monospacedDigit()
                    .frame(minWidth: 30, alignment: .trailing)
                    .accessibilityHidden(true)
                tonspur
                Text(Sprachzeit.text(aktiv ? spieler.dauer ?? dauer : (dauer ?? eigeneDauer)))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(metafarbe)
                    .monospacedDigit()
                    .frame(minWidth: 30, alignment: .leading)
                    .accessibilityHidden(true)
                tempoknopf
            }
            if aktiv, let fehler = spieler.fehler {
                Text(fehler).font(.system(size: 11)).foregroundStyle(Theme.error)
                    .accessibilityIdentifier("voice.error")
            } else if !aktiv {
                EmptyView()
            }
        }
        .task(id: id) {
            // Fast scrolling through many notes must not download each one just for its bars.
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            if let ergebnis = await spieler.wellenformErmitteln(id: id, ereignis: wellenform, datei: datei) {
                eigeneWelle = ergebnis.roh
                if let gemessen = ergebnis.dauer { eigeneDauer = gemessen }
            }
        }
        .onChange(of: spieler.rueckmeldung) { _, _ in zeigeFeedback() }
    }

    private var abspielknopf: some View {
        Group {
            if laedt {
                ProgressView().controlSize(.small).frame(width: 24, height: 24)
            } else {
                Button {
                    Task { await spieler.umschalten(id: id, dauer: dauer, wellenform: wellenform, folge: folge, datei: datei) }
                } label: {
                    Image(systemName: spielt ? "pause.circle.fill"
                          : (aktiv && spieler.zustand == .fertig ? "arrow.counterclockwise.circle.fill" : "play.circle.fill"))
                        .font(.system(size: 24))
                        .foregroundStyle(Theme.cyan)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spielt ? "Pause" : "Sprachnachricht abspielen")
                .accessibilityIdentifier("voice.play")
                .help(spielt ? "Pause" : "Abspielen")
            }
        }
    }

    private var tonspur: some View {
        GeometryReader { raum in
            HStack(alignment: .center, spacing: 1.6) {
                ForEach(balken.indices, id: \.self) { index in
                    let anteil = Double(index + 1) / Double(max(1, balken.count))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(anteil <= fortschritt + 0.0001 ? Theme.cyan : Theme.textSecondary.opacity(0.32))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, balken[index] * raum.size.height))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { wert in
                        ziehen = Sprachbalken.anteil(x: wert.location.x, breite: raum.size.width)
                    }
                    .onEnded { wert in
                        let anteil = Sprachbalken.anteil(x: wert.location.x, breite: raum.size.width)
                        ziehen = nil
                        if aktiv {
                            spieler.springen(zu: anteil)
                        } else {
                            Task {
                                await spieler.umschalten(id: id, dauer: dauer, wellenform: wellenform,
                                                         startAnteil: anteil, folge: folge, datei: datei)
                            }
                        }
                    }
            )
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("Tonspur")
        .accessibilityValue("\(Sprachzeit.gesprochen(aktiv ? spieler.position : 0)) von \(Sprachzeit.gesprochen(aktiv ? spieler.dauer ?? dauer ?? 0 : dauer ?? 0))")
        .accessibilityHint("Nach links oder rechts anpassen, um zu springen. Tippen oder ziehen springt.")
        .accessibilityAdjustableAction { richtung in
            guard let gesamtdauer = (aktiv ? spieler.dauer ?? dauer : dauer ?? eigeneDauer), gesamtdauer > 0 else { return }
            let ziel = aktiv ? spieler.position : 0
            let schritt: TimeInterval = 5
            let neu = richtung == .increment ? min(gesamtdauer, ziel + schritt) : max(0, ziel - schritt)
            let anteil = neu / gesamtdauer
            if aktiv {
                spieler.springen(zu: anteil)
            } else {
                Task { await spieler.umschalten(id: id, dauer: dauer, wellenform: wellenform,
                                               startAnteil: anteil, folge: folge, datei: datei) }
            }
        }
    }

    private var tempoknopf: some View {
        Text(zeigeRueckmeldung ? "✓ 1×" : spieler.tempotext)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.cyan)
            .padding(.horizontal, 6)
            .frame(minWidth: 42, minHeight: 22)
            .background(Capsule().fill(zeigeRueckmeldung ? Theme.selection : Theme.bgElevated))
            .overlay(Capsule().stroke(zeigeRueckmeldung ? Theme.cyan : Theme.line))
            .contentShape(Capsule())
            .scaleEffect(zeigeRueckmeldung ? 1.06 : 1)
            .onTapGesture {
                // A long press must not also open the menu when the finger lifts.
                if unterdrueckeTippen { unterdrueckeTippen = false; return }
                zeigeTempo.toggle()
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    unterdrueckeTippen = true
                    zuruecksetzen()
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        unterdrueckeTippen = false
                    }
                }
            )
            .accessibilityElement()
            .accessibilityLabel("Geschwindigkeit")
            .accessibilityValue(spieler.tempotext)
            .accessibilityHint("Tippen öffnet alle Stufen. Langes Drücken setzt auf 1× zurück.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAdjustableAction { richtung in
                spieler.tempoUmstellen(richtung == .increment ? 1 : -1)
                zeigeTempo = false
            }
            .accessibilityAction(named: "Auf 1× zurücksetzen") { zuruecksetzen() }
            .popover(isPresented: $zeigeTempo, arrowEdge: .bottom) {
                Tempoauswahl(aktuell: spieler.tempo) { stufe in
                    spieler.tempoSetzen(stufe)
                    zeigeTempo = false
                }
                .presentationCompactAdaptation(.popover)
            }
            #if os(macOS)
            .contextMenu {
                Button("Auf 1× zurücksetzen") { zuruecksetzen() }
            }
            #endif
            .help("Geschwindigkeit – langes Klicken setzt auf 1× zurück")
    }

    /// Resets to 1× and shows a short, themed acknowledgement without moving the row.
    private func zuruecksetzen() {
        spieler.tempoZuruecksetzen()
        AccessibilityNotification.Announcement("Geschwindigkeit 1×").post()
    }

    private func zeigeFeedback() {
        rueckmeldungTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { zeigeRueckmeldung = true }
        // The lab holds the acknowledgement longer so a screenshot can catch it; the app keeps 1,2 s.
        #if DEBUG
        let dauer = CommandLine.arguments.contains("--rueckmeldung-halten") ? 5000 : 1200
        #else
        let dauer = 1200
        #endif
        rueckmeldungTask = Task {
            try? await Task.sleep(for: .milliseconds(dauer))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { zeigeRueckmeldung = false }
        }
    }
}

/// Compact, themed list of all speeds. The current one is marked; choosing keeps playback running.
struct Tempoauswahl: View {
    let aktuell: Double
    let waehlen: (Double) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("Geschwindigkeit")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(Sprachtempo.stufen, id: \.self) { stufe in
                Button { waehlen(stufe) } label: {
                    HStack(spacing: 8) {
                        Text(Sprachtempo.text(stufe))
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 12)
                        if stufe == Sprachtempo.gueltig(aktuell) {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.cyan)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(stufe == Sprachtempo.gueltig(aktuell) ? Theme.selection : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Sprachtempo.text(stufe))
                .accessibilityAddTraits(stufe == Sprachtempo.gueltig(aktuell) ? [.isSelected] : [])
            }
        }
        .padding(.bottom, 5)
        .frame(width: 164)
        .background(Theme.bgElevated)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        .accessibilityIdentifier("voice.speedMenu")
    }
}
