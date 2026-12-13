import MNCore
import SwiftUI

// MARK: Bedienung unter dem Feld

extension PlingyModusBedienung {
    @ViewBuilder
    var duellBedienung: some View {
        if let echt = lauf.duell {
            // During a turn end the controls show the step on the table, so hand and button match the picture.
            let duell = echt.anzeige
            switch duell.phase {
            case .deckwahl:
                Button { _ = lauf.duellStarten() } label: {
                    Text(PlingyDuellText.wert("plingy.duell.deck.bestaetigen"))
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(farben.cyan).foregroundStyle(farben.aufAkzent)
                }
                .buttonStyle(.plain)
            case .laeuft:
                duellImZug(duell, echt: echt)
                    .task(id: echt.saat) { duellEinfuehrungPruefen() }
            case .belohnung:
                HStack(spacing: 6) {
                    ForEach(Array(duell.belohnung.enumerated()), id: \.offset) { index, art in
                        Button { _ = lauf.duellBelohnungWaehlen(index) } label: {
                            VStack(spacing: 2) {
                                Text(PlingyDuellText.wert("plingy.duell.belohnung"))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(farben.sekundaer)
                                Text(art.name.uppercased()).font(.system(.caption, design: .monospaced).weight(.bold))
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                Text("◆\(art.kosten) · ⚔\(art.angriff) ♥\(art.leben)")
                                    .font(.system(.caption2, design: .monospaced))
                            }
                            .padding(6).frame(maxWidth: .infinity)
                            .background(farben.flaeche)
                            .overlay(alignment: .top) { farben.cyan.frame(height: 3) }
                            .overlay(Rectangle().stroke(farben.cyan))
                            .foregroundStyle(farben.text)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(art.name)
                        .accessibilityValue(PlingyDuellText.format("plingy.duell.handkarte.wert", "\(art.kosten)",
                                                                   "\(art.angriff)", "\(art.leben)"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("plingy.duell.belohnung.\(index)")
                    }
                }
            case .vorbei:
                EmptyView()
            }
        }
    }

    /// The player's turn (or the enemy's turn being shown): one hint sentence, the hand, the rules and the main button.
    private func duellImZug(_ duell: PlingyDuell, echt: PlingyDuell) -> some View {
        let abspielend = echt.spieltAb
        let fuehrung = abspielend || echt.regelkarte ? nil : echt.fuehrung
        let gesperrt = abspielend || echt.regelkarte
        return VStack(spacing: 6) {
            duellHinweis(duell, abspielend: abspielend, fuehrung: fuehrung)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(duell.hand(.spieler).enumerated()), id: \.element.id) { index, karte in
                        let spielbar = !gesperrt && duell.kannSpielen(index)
                        let erlaubt = fuehrung == nil || (fuehrung == .karteSpielen && index == echt.fuehrungsKarte)
                        Button { _ = lauf.duellKarteSpielen(index) } label: {
                            handKarte(karte, bezahlbar: karte.kosten <= duell.energie(.spieler),
                                      leuchtet: spielbar && erlaubt)
                        }
                        .buttonStyle(.plain)
                        .disabled(!spielbar || !erlaubt)
                        .opacity(fuehrung != nil && !erlaubt ? 0.35 : 1)
                        .accessibilityIdentifier("plingy.duell.karte.\(index)")
                    }
                }
            }
            HStack(spacing: 8) {
                Button { lauf.duellRegelkarte(true) } label: {
                    Text("?")
                        .font(.system(.body, design: .monospaced).weight(.bold))
                        .frame(width: 44, height: 36)
                        .background(farben.flaeche)
                        .overlay(Rectangle().stroke(farben.linie))
                        .foregroundStyle(farben.text)
                }
                .buttonStyle(.plain)
                .disabled(gesperrt || fuehrung != nil)
                .accessibilityLabel(PlingyDuellText.wert("plingy.duell.regel.oeffnen"))
                .accessibilityIdentifier("plingy.duell.regeln")
                duellHauptknopf(duell, abspielend: abspielend, gesperrt: gesperrt, fuehrung: fuehrung)
            }
        }
        // A tap anywhere on the controls skips the enemy's turn as well (R3).
        .contentShape(Rectangle())
        .onTapGesture { if lauf.duell?.spieltAb == true { lauf.duellAbspielenUeberspringen() } }
    }

    /// Exactly one sentence for the next useful step; during the guidance its text, during the enemy's turn how to
    /// skip it.
    private func duellHinweis(_ duell: PlingyDuell, abspielend: Bool, fuehrung: PlingyDuell.Fuehrung?) -> some View {
        let text: String?
        if abspielend {
            text = PlingyDuellText.wert("plingy.duell.hinweis.ueberspringen")
        } else if let fuehrung {
            text = PlingyDuellText.wert(fuehrung.textSchluessel)
        } else {
            text = duell.hinweisSchluessel.map { PlingyDuellText.wert($0) }
        }
        return HStack(spacing: 6) {
            if let text {
                Text(text)
                    .font(.system(fuehrung == nil ? .caption2 : .caption, design: .monospaced).weight(.semibold))
                    .tracking(fuehrung == nil ? 1 : 0)
                    .foregroundStyle(fuehrung != nil ? farben.aufAkzent : abspielend ? farben.magenta : farben.cyan)
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, fuehrung == nil ? 0 : 4)
                    .background(fuehrung == nil ? Color.clear : farben.cyan)
                    .accessibilityIdentifier("plingy.duell.hinweis")
            }
            if fuehrung != nil {
                Button { lauf.duellFuehrungBeenden() } label: {
                    Text(PlingyDuellText.wert("plingy.duell.fuehrung.ueberspringen"))
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .padding(.horizontal, 8).frame(minHeight: 32)
                        .overlay(Rectangle().stroke(farben.linie))
                        .foregroundStyle(farben.text)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plingy.duell.fuehrung.ueberspringen")
            }
        }
    }

    /// „ZUG BEENDEN“ when nothing else is left (highlighted), „ANGRIFF + ZUG BEENDEN (n)“ while ready cards would
    /// attack by themselves (R4), plain while a card can still be played, „WARTEN“ during the enemy's turn.
    private func duellHauptknopf(_ duell: PlingyDuell, abspielend: Bool, gesperrt: Bool,
                                 fuehrung: PlingyDuell.Fuehrung?) -> some View {
        let bereit = duell.angriffsbereit
        let text: String
        if abspielend {
            text = PlingyDuellText.wert("plingy.duell.knopf.warten")
        } else if bereit > 0 {
            text = PlingyDuellText.format("plingy.duell.knopf.angriffende", "\(bereit)")
        } else {
            text = PlingyDuellText.wert("plingy.duell.zug.beenden")
        }
        let nochSpielbar = duell.hand(.spieler).indices.contains(where: duell.kannSpielen)
        let hervor = !gesperrt && (fuehrung == .zugBeenden || (fuehrung == nil && !nochSpielbar && bereit == 0))
        let erlaubt = !gesperrt && (fuehrung == nil || fuehrung == .zugBeenden)
        return Button { lauf.duellZugBeenden() } label: {
            Text(text)
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(hervor ? farben.cyan : farben.flaeche)
                .overlay(Rectangle().stroke(hervor ? farben.cyan : farben.linie))
                .foregroundStyle(hervor ? farben.aufAkzent : erlaubt ? farben.text : farben.sekundaer)
        }
        .buttonStyle(.plain)
        .disabled(!erlaubt)
        .opacity(fuehrung != nil && !erlaubt ? 0.35 : 1)
        .accessibilityLabel(text)
        .accessibilityIdentifier("plingy.duell.zug")
    }

    /// A hand card: cost diamond and name, sword + attack and heart + life. A playable card glows; one that costs
    /// too much is dimmed and shows its cost in magenta.
    private func handKarte(_ karte: PlingyDuell.Karte, bezahlbar: Bool, leuchtet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("◆\(karte.kosten)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .padding(.horizontal, 2)
                    .frame(minHeight: 14)
                    .background(bezahlbar ? farben.cyan : farben.flaeche)
                    .foregroundStyle(bezahlbar ? farben.aufAkzent : farben.magenta)
                Text(karte.art.name.uppercased())
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text("⚔\(karte.angriff)").foregroundStyle(farben.magenta)
                Text("♥\(karte.leben)").foregroundStyle(farben.text)
                if karte.ruestung > 0 { Text("⛨\(karte.ruestung)").foregroundStyle(farben.sekundaer) }
            }
            .font(.system(.caption2, design: .monospaced))
            // Jede neue Karte trägt ihr Schlüsselwort als ein Wort (C.5).
            if let wort = karte.art.schluesselwort {
                Text(wort.wort)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(farben.sekundaer)
            }
        }
        .padding(6)
        .background(leuchtet ? farben.cyan.opacity(0.16) : farben.flaeche)
        .overlay(Rectangle().stroke(leuchtet ? farben.cyan : farben.linie, lineWidth: leuchtet ? 2 : 1))
        .foregroundStyle(farben.text)
        .opacity(bezahlbar ? 1 : 0.55)
        // VoiceOver reads the plain values, not the glyphs.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(karte.art.name)
        .accessibilityValue(PlingyDuellText.format("plingy.duell.handkarte.wert", "\(karte.kosten)",
                                                   "\(karte.angriff)", "\(karte.leben)")
            + (karte.art.schluesselwort.map { ", " + $0.wort } ?? "")
            + (bezahlbar ? "" : ", " + PlingyDuellText.wert("plingy.duell.handkarte.teuer")))
    }

    /// The first duel of a device opens the rule card and then guides the first turn, exactly once
    /// (`PlingyDuell.gefuehrtSchluessel`). Never in the lab, whose builds also run the UI tests.
    private func duellEinfuehrungPruefen() {
        #if !LABOR
        let ablage = UserDefaults.standard
        guard !ablage.bool(forKey: PlingyDuell.gefuehrtSchluessel) else { return }
        if lauf.duellEinfuehrungStarten() { ablage.set(true, forKey: PlingyDuell.gefuehrtSchluessel) }
        #endif
    }
}

// MARK: Tippziele auf dem Tisch

extension PlingySpielView {

    /// Touch targets over the drawn duel table (same layout as the drawing): tap an own card to choose it as attacker,
    /// then an enemy card or the enemy hero. Tapping the chosen card again lets it go. During the guidance only the
    /// meant element takes a tap; the rule card lies over the table while it is open.
    @ViewBuilder
    func duellZiele(feld: CGRect) -> some View {
        if lauf.modus == .duell, lauf.wechsel == nil, lauf.zustand == .laeuft, let d = lauf.duell,
           d.phase == .laeuft {
            if d.regelkarte {
                duellRegelkarte(feld: feld)
            } else if d.amZug == .spieler, !d.spieltAb {
                duellTischZiele(d, feld: feld)
            }
        }
    }

    @ViewBuilder
    private func duellTischZiele(_ d: PlingyDuell, feld: CGRect) -> some View {
        let u = feld.width / PlingySpiel.feldBreite
        let flaeche = { (r: (x: Double, y: Double, breite: Double, hoehe: Double)) -> CGRect in
            CGRect(x: feld.minX + r.x * u, y: feld.minY + r.y * u, width: r.breite * u, height: r.hoehe * u)
        }
        // Guidance step 1, 2 and 4 keep the table still; step 3 lets only the ready card and then the hero through.
        let fuehrung = d.fuehrung
        let tischFrei = fuehrung == nil || fuehrung == .angreifen
        // Eine gewählte AKTION (C.5) wartet auf ihr Ziel: dann sind nur die gegnerischen Ziele zu tippen.
        let aktion = d.aktion != nil
        ZStack(alignment: .topLeading) {
            ForEach(Array(d.feld(.spieler).enumerated()), id: \.element.id) { index, karte in
                let rect = flaeche(PlingyDuellLayout.karte(index, von: d.feld(.spieler).count, seite: .spieler))
                duellKnopf(rect, kennung: "spieler.\(index)", name: karte.art.name,
                           wert: duellKartenWert(karte) + ", " + duellKartenZustand(karte),
                           aktiv: tischFrei && !aktion && d.kannAngreifen(index),
                           gewaehlt: duellAuswahl == index) {
                    duellAuswahl = duellAuswahl == index || !d.kannAngreifen(index) ? nil : index
                    if duellAuswahl != nil { PlingyToene.shared.spiele(.schlaeger) }
                }
            }
            if tischFrei, aktion {
                ForEach(Array(d.feld(.ki).enumerated()), id: \.element.id) { index, karte in
                    let rect = flaeche(PlingyDuellLayout.karte(index, von: d.feld(.ki).count, seite: .ki))
                    duellKnopf(rect, kennung: "ki.\(index)", name: karte.art.name, wert: duellKartenWert(karte),
                               aktiv: d.zielErlaubt(.karte(index)), gewaehlt: false) {
                        duellAktionZielen(.karte(index))
                    }
                }
                duellKnopf(flaeche(PlingyDuellLayout.kiHeld), kennung: "held",
                           name: PlingyDuellText.wert("plingy.duell.gegner"),
                           wert: PlingyDuellText.format("plingy.duell.ziel.held", "\(d.heldLeben(.ki))"),
                           aktiv: d.zielErlaubt(.held), gewaehlt: false) {
                    duellAktionZielen(.held)
                }
            }
            if tischFrei, let auswahl = duellAuswahl, d.kannAngreifen(auswahl) {
                if fuehrung == nil {
                    ForEach(Array(d.feld(.ki).enumerated()), id: \.element.id) { index, karte in
                        let rect = flaeche(PlingyDuellLayout.karte(index, von: d.feld(.ki).count, seite: .ki))
                        duellKnopf(rect, kennung: "ki.\(index)", name: karte.art.name, wert: duellKartenWert(karte),
                                   aktiv: d.zielErlaubt(.karte(index)), gewaehlt: false) {
                            duellAngriff(auswahl, ziel: .karte(index))
                        }
                    }
                }
                duellKnopf(flaeche(PlingyDuellLayout.kiHeld), kennung: "held",
                           name: PlingyDuellText.wert("plingy.duell.gegner"),
                           wert: PlingyDuellText.format("plingy.duell.ziel.held", "\(d.heldLeben(.ki))"),
                           aktiv: d.zielErlaubt(.held), gewaehlt: false) {
                    duellAngriff(auswahl, ziel: .held)
                }
            }
        }
        .frame(width: feld.maxX, height: feld.maxY, alignment: .topLeading)
    }

    /// The rule card (concept E.3): four lines, one screen, „LOS“. Over the table, so the table rests behind it.
    private func duellRegelkarte(feld: CGRect) -> some View {
        let zeilen: [(String, String)] = [("♥", "plingy.duell.regel.1"), ("◆", "plingy.duell.regel.2"),
                                          ("⚔", "plingy.duell.regel.3"), ("⛨", "plingy.duell.regel.4")]
        let u = feld.width / PlingySpiel.feldBreite
        return VStack(alignment: .leading, spacing: 10) {
            Text(PlingyDuellText.wert("plingy.duell.regel.titel"))
                .font(.system(.headline, design: .monospaced).weight(.heavy))
                .foregroundStyle(farben.cyan)
                .accessibilityAddTraits(.isHeader)
            ForEach(zeilen, id: \.1) { zeichen, schluessel in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(zeichen).foregroundStyle(zeichen == "⛨" ? farben.stahl : farben.magenta)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(PlingyDuellText.wert(schluessel))
                        .foregroundStyle(farben.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(.footnote, design: .monospaced))
            }
            Button { lauf.duellRegelkarte(false) } label: {
                Text(PlingyDuellText.wert("plingy.duell.regel.los"))
                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(farben.cyan).foregroundStyle(farben.aufAkzent)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("plingy.duell.regel.los")
        }
        .padding(16)
        .frame(width: 88 * u)
        .background(farben.grund)
        .overlay(Rectangle().stroke(farben.cyan, lineWidth: 1.5))
        .position(x: feld.midX, y: feld.minY + 96 * u)
        .frame(width: feld.maxX, height: feld.maxY, alignment: .topLeading)
    }

    /// Attack and the life it still has, read by VoiceOver after the card's name.
    func duellKartenWert(_ karte: PlingyDuell.Karte) -> String {
        PlingyDuellText.format("plingy.duell.ziel.wert", "\(karte.angriff)", "\(karte.wirksamesLeben)")
    }

    /// Whether an own card is ready, waits for the next turn or has attacked: the rule a sighted player reads from
    /// the frame and the dimming.
    func duellKartenZustand(_ karte: PlingyDuell.Karte) -> String {
        if karte.wartet { return PlingyDuellText.wert("plingy.duell.karte.wartet") }
        if karte.hatAngegriffen { return PlingyDuellText.wert("plingy.duell.karte.erledigt") }
        return PlingyDuellText.wert("plingy.duell.karte.bereit")
    }

    func duellKnopf(_ rect: CGRect, kennung: String, name: String, wert: String, aktiv: Bool, gewaehlt: Bool,
                            aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
        .accessibilityIdentifier("plingy.duell.ziel." + kennung)
        .accessibilityLabel(name)
        .accessibilityValue(gewaehlt ? wert + ", " + PlingyDuellText.wert("plingy.duell.gewaehlt") : wert)
        .accessibilityAddTraits(gewaehlt ? [.isButton, .isSelected] : .isButton)
        .disabled(!aktiv)
    }

    func duellAngriff(_ angreifer: Int, ziel: PlingyDuell.Angriffsziel) {
        guard lauf.duellAngreifen(angreifer, ziel: ziel) else { return }
        // Straight on to the next card that may still attack, so a turn is tap, tap, tap.
        if let d = lauf.duell {
            duellAuswahl = d.feld(.spieler).indices.first(where: d.kannAngreifen)
        } else {
            duellAuswahl = nil
        }
        ereignisseVerarbeiten()
    }

    /// Das getippte Ziel einer gewählten AKTION (C.5); danach ist der Tisch wieder frei.
    func duellAktionZielen(_ ziel: PlingyDuell.Angriffsziel) {
        guard lauf.duellAktionZielen(ziel) else { return }
        ereignisseVerarbeiten()
    }
}
