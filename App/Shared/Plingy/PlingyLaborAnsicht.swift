import MNCore
import SwiftUI

/// Lab-only presets: the visual check shows the same view the players use, only with a fixed seed and a pre-played
/// state. Every mode registers its own variants (name and pre-play) in its picture file (`Plingy<Modus>Bild.swift`);
/// the variants that belong to no single mode are here. `--variante <Name>` picks one in the lab apps.
struct PlingyLabor: Hashable, Sendable {
    /// How a variant behaves after its pre-play.
    enum Takt: Sendable {
        /// The picture stands still.
        case steht
        /// The mode keeps ticking, steered by the autopilot (the flight's frame series).
        case autopilot
        /// The bot plays live, also through the turn-based choices (`liveBotHandelt`).
        case lebt
    }

    let rawValue: String
    let takt: Takt
    /// Pre-plays the state on the lab's view (`PlingySpielView.vorlauf`).
    let vorlauf: @MainActor @Sendable (PlingySpielView) -> Void

    init(_ name: String, takt: Takt = .steht, vorlauf: @escaping @MainActor @Sendable (PlingySpielView) -> Void) {
        rawValue = name
        self.takt = takt
        self.vorlauf = vorlauf
    }

    init?(rawValue: String) {
        guard let variante = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = variante
    }

    /// All registered variants: the frame's own, then each mode's.
    static var allCases: [PlingyLabor] {
        rahmenVarianten + flugVarianten + abwehrVarianten + durchbruchVarianten + schwarmVarianten
            + duellVarianten + gewoelbeVarianten + turmwachtVarianten + kartenzugVarianten
            + bilanzVarianten
    }

    static func == (a: PlingyLabor, b: PlingyLabor) -> Bool { a.rawValue == b.rawValue }

    func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
}

extension PlingyLabor {
    static let start = PlingyLabor("start") { v in v.lauf = PlingyDurchlauf(saat: 20_261_103) }

    static let rahmenVarianten: [PlingyLabor] = [
        start,
        /// Flug kurz vor der Schwelle; im Labor folgt die Abwehr (feste Laborreihenfolge).
        PlingyLabor("wechsel") { v in
            v.laborModus(.flug)
            v.lauf.laborSpiel { $0.labKurzVorDemWechsel() }
            for _ in 0 ..< 2 {
                v.lauf.schritt(dt: 1.0 / 60)
                v.wechselBildMerken()
            }
            if !v.tasten { v.wechselEinfrieren() }
        },
        /// Eine Runde, vom Bot bis zum Modus `--modus-nr` (1 … 6) gespielt; mit `--anteil` steht das Bild im Wechsel
        /// nach diesem Modus.
        PlingyLabor("runde") { v in v.rundeVorspielen() },
        /// Pause mit gespeichertem Stand.
        PlingyLabor("pause") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten()
            for _ in 0 ..< 120 { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true)) }
            v.fortsetzbar = v.lauf.pausieren(geraet: v.spielstandGeraet)
        },
        /// Das Fortsetzen eines Stands aus einer Datei (`--stand`).
        PlingyLabor("fortsetzen") { v in
            // Labor: genau den Stand aus der Datei aufnehmen (der Weg, den auch der Gerätesync liefert).
            if let pfad = v.standPfad, let daten = FileManager.default.contents(atPath: pfad),
               let stand = PlingySpielstand(spielstand: daten) {
                v.fortsetzen(stand)
            } else {
                v.lauf.starten()
            }
        },
        /// Das HUD mit festen Testdaten für Wirkzeiten und Gabenleiste (U5), über der laufenden Abwehr. Die Daten sind
        /// Platzhalter des Labors; echte Inhalte liefern die Modi selbst.
        PlingyLabor("hud") { v in
            v.laborModus(.abwehr)
            for _ in 0 ..< 60 { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50)) }
            v.laborHUDInhalt = PlingyHUDInhalt(
                wirkzeiten: [
                    .init(kurz: "SCH", name: "Schild", rest: 6, dauer: 8),
                    .init(kurz: "×2", name: "Doppelte Punkte", rest: 2.5, dauer: 10),
                    .init(kurz: "MAG", name: "Magnet", rest: 9, dauer: 10),
                    .init(kurz: "ZU", name: "Zu viel", rest: 1, dauer: 1),
                ],
                gaben: [
                    .init(kurz: "FEU", name: "Feuerrate", stapel: 3),
                    .init(kurz: "TEM", name: "Tempo", stapel: 1),
                    .init(kurz: "KLI", name: "Klinge", stapel: 1),
                    .init(kurz: "K12", name: "Zwölf Karten", stapel: 0),
                ])
        },
        /// Ein echter Lauf ab Runde 1, live vom Bot gespielt (Seed 20 261 103): für Messungen über Modi und Wechsel.
        PlingyLabor("live", takt: .lebt) { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten()
            v.laufAufgenommen()
        },
    ]
}

extension PlingySpielView {
    /// Lab only: keeps a run alive so the visual check can capture it.
    func autopilotTipp() -> Bool {
        #if LABOR
        if PlingyLaborMessung.tippprobe { return false }
        #endif
        guard labor != nil, !tasten, lauf.modus == .flug, let spiel = lauf.spiel else { return false }
        return autopilotFlug(spiel)
    }

    func autopilotZiel() -> Double? {
        // `--tasten` is a real input run: the bot must not steer underneath the keys.
        guard labor != nil, !tasten else { return nil }
        switch lauf.modus {
        case .flug, .duell, .turmwacht, .kartenzug: return nil
        case .abwehr:
            if let boss = spiel.abwehr.boss, spiel.abwehr.fortschritt >= PlingySpiel.schwelleAbwehr {
                return boss.x
            }
            return spiel.abwehr.gegner.min { $0.y > $1.y }?.x ?? 50
        case .durchbruch:
            return spiel.durchbruch.baelle.max { $0.y < $1.y }?.x ?? 50
        case .schwarm, .gewoelbe:
            return PlingyRundeBot.eingabe(fuer: lauf).zielX
        }
    }

    func autopilotZielY() -> Double? {
        guard labor != nil, !tasten, lauf.modus.zieltSenkrecht else { return nil }
        return PlingyRundeBot.eingabe(fuer: lauf).zielY
    }

    /// Lab only: a number argument such as `--modus-nr 3` or `--anteil 0.6`.
    func laborZahl(_ name: String) -> Double? {
        let argumente = CommandLine.arguments
        guard let stelle = argumente.firstIndex(of: name), argumente.indices.contains(stelle + 1) else { return nil }
        return Double(argumente[stelle + 1])
    }

    /// Lab only: pre-plays a state so every mode is capturable in one run.
    func vorlauf() {
        guard let labor else { return }
        labor.vorlauf(self)
        // `--leben N` / `--splitter M`: the life row at any state (0 … 5 lives, 0 … 2 shards) for a lab picture.
        if let leben = laborZahl("--leben") {
            lauf.laborSetzeLeben(Int(leben), splitter: Int(laborZahl("--splitter") ?? 0))
        }
        zuletztGesehenerModus = lauf.modus
        ereignisseVerarbeiten()
    }

    /// Lab only: `--anteil` freezes the cut at a phase, so a frame series shows the blend instead of the new mode.
    func wechselEinfrieren() {
        let anteil = min(0.95, max(0.05, laborZahl("--anteil") ?? 0.5))
        var schritte = 0
        while let wechsel = lauf.wechsel, wechsel.fortschritt < anteil, schritte < 1_000 {
            lauf.schritt(dt: PlingySpiel.festerSchritt)
            wechselBildMerken()
            schritte += 1
        }
    }

    /// Lab only: the bot plays a real round (seed 20 261 103) until mode `--modus-nr` runs, then a few seconds of it.
    /// With `--anteil` the picture stands in the cut that ends this mode instead.
    func rundeVorspielen() {
        lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.setzeRuhig(ruhig)
        lauf.starten()
        let ziel = Int(min(Double(PlingyModus.spielbar.count), max(1, laborZahl("--modus-nr") ?? 1)))
        var schritte = 0
        while lauf.verlauf.count < ziel - 1 || lauf.wechsel != nil, schritte < 2_000_000 {
            PlingyRundeBot.schritt(&lauf)
            schritte += 1
        }
        if laborZahl("--anteil") != nil {
            while lauf.verlauf.count < ziel, schritte < 4_000_000 {
                PlingyRundeBot.schritt(&lauf)
                wechselBildMerken()
                schritte += 1
            }
            wechselEinfrieren()
        } else {
            // Drei Sekunden im Modus (im Duell drei Züge), damit das Bild Figuren zeigt; der Modus endet dabei nicht.
            for _ in 0 ..< (lauf.modus == .duell ? 3 : 180) where lauf.wechsel == nil && lauf.verlauf.count < ziel {
                PlingyRundeBot.schritt(&lauf)
            }
        }
        print("plingy.runde modus=\(lauf.modus.rawValue) nr=\(ziel) runde=\(lauf.runde) "
              + "verlauf=\(lauf.verlauf.map(\.modus.rawValue).joined(separator: ",")) punkte=\(lauf.punkte) "
              + "wechsel=\(lauf.wechsel.map { "\($0.von.rawValue)>\($0.ziel.rawValue)@\(String(format: "%.2f", $0.fortschritt))" } ?? "-")")
    }

    /// Lab only: setzt den Durchlauf auf einen Modus, ohne ihn zu spielen.
    func laborModus(_ modus: PlingyModus) {
        lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.setzeRuhig(ruhig)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
    }

    #if LABOR
    /// Lab only (`--variante live`, `--lebendig`): the round bot's turn-based moves (duel actions, perk picks) at a
    /// readable pace. The run's clock keeps going in between, so flashes and numbers fade as in the real game. In the
    /// player's duel turn the bot acts like a player, one action at a time: play a card, pick an attacker (the
    /// arrows show), attack, end the turn. Returns true when it handled the frame.
    func liveBotHandelt(dt: Double) -> Bool {
        // Die Bilanz bleibt gut zwei Sekunden stehen, dann wählt der Bot seine Rundengabe.
        if lauf.zustand == .bilanz {
            lauf.schritt(dt: dt)
            PlingyLaborMessung.shared.botWarten -= dt
            if PlingyLaborMessung.shared.botWarten <= -2 {
                PlingyRundeBot.bilanz(&lauf)
                PlingyLaborMessung.shared.botWarten = 0
            }
            return true
        }
        let schwarmWahl = lauf.modus == .schwarm && lauf.schwarm?.zustand == .aufstieg
        let turmAufbau = lauf.modus == .turmwacht && lauf.turmwacht?.phase == .aufbau
        let kartenzugHand = lauf.modus == .kartenzug && lauf.kartenzug?.phase != .gegner
        guard lauf.zustand == .laeuft, lauf.modus == .duell || schwarmWahl || turmAufbau || kartenzugHand else {
            return false
        }
        lauf.schritt(dt: dt)
        PlingyLaborMessung.shared.botWarten -= dt
        guard PlingyLaborMessung.shared.botWarten <= 0 else { return true }
        PlingyLaborMessung.shared.botWarten = lauf.modus == .duell ? 0.75 : 0.4
        if let d = lauf.duell, lauf.modus == .duell, d.phase == .laeuft, d.amZug == .spieler {
            if let karte = PlingyDuellBot.besteKarte(d) {
                _ = lauf.duellKarteSpielen(karte)
            } else if let auswahl = duellAuswahl, let ziel = PlingyDuellBot.naechstesZiel(d, angreifer: auswahl) {
                _ = lauf.duellAngreifen(auswahl, ziel: ziel)
                duellAuswahl = nil
            } else if let bereit = d.feld(.spieler).indices.first(where: {
                PlingyDuellBot.naechstesZiel(d, angreifer: $0) != nil
            }) {
                duellAuswahl = bereit
            } else {
                lauf.duellZugBeenden()
            }
        } else {
            PlingyRundeBot.schritt(&lauf)
        }
        ereignisseVerarbeiten()
        return true
    }

    /// Lab only (`--tippprobe`): the autopilot's flaps arrive as real input events through `tippen()`, between frames
    /// like a click or a touch, at most five per second.
    func tippprobeStarten() {
        #if os(macOS)
        PlingyLaborMessung.shared.tastenprobeStarten()
        // `--video` without a key probe records the whole measurement (a live variant such as `bossanflug`).
        if !PlingyLaborMessung.tastenprobe, let dauer = PlingyLaborMessung.dauer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { PlingyLaborMessung.shared.videoStarten(dauer: dauer) }
        }
        if PlingyLaborMessung.klickprobe {
            PlingyLaborMessung.shared.neuStart()
            PlingyLaborMessung.shared.klickprobeStarten()
        }
        #endif
        guard PlingyLaborMessung.tippprobe else { return }
        PlingyLaborMessung.shared.neuStart()
        PlingyLaborMessung.shared.probeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 240, repeats: true) { _ in
            MainActor.assumeIsolated {
                // The probe ends with its report; afterwards the timer would only burn CPU.
                if PlingyLaborMessung.shared.gemeldet {
                    PlingyLaborMessung.shared.probeTimer?.invalidate()
                    PlingyLaborMessung.shared.probeTimer = nil
                    return
                }
                let jetzt = PlingyLaborMessung.jetzt
                guard jetzt - PlingyLaborMessung.shared.letzterProbeTipp >= 0.2, lauf.zustand == .laeuft, lauf.modus == .flug,
                      let spiel = lauf.spiel, autopilotFlug(spiel) else { return }
                PlingyLaborMessung.shared.letzterProbeTipp = jetzt
                tippen()
            }
        }
    }
    #endif

    /// Lab only: prints width, common edge and the two gaps of the three top-right controls.
    func eckenPruefen(_ rahmen: [String: CGRect]) {
        #if LABOR
        guard CommandLine.arguments.contains("--eckenprobe"),
              let s = rahmen["schliessen"], let m = rahmen["musik"], let t = rahmen["ton"] else { return }
        let reihe = abs(s.minY - m.minY) < 0.5 && abs(m.minY - t.minY) < 0.5
        let gleichBreit = abs(s.width - m.width) < 0.5 && abs(m.width - t.width) < 0.5
        let geordnet = reihe
            ? [s, m, t].sorted { $0.minX < $1.minX }
            : [s, m, t].sorted { $0.minY < $1.minY }
        let abstand1 = reihe ? geordnet[1].minX - geordnet[0].maxX : geordnet[1].minY - geordnet[0].maxY
        let abstand2 = reihe ? geordnet[2].minX - geordnet[1].maxX : geordnet[2].minY - geordnet[1].maxY
        let gleicheKante = reihe
            ? abs(s.midY - m.midY) < 0.5 && abs(m.midY - t.midY) < 0.5
            : abs(s.maxX - m.maxX) < 0.5 && abs(m.maxX - t.maxX) < 0.5
        print("plingy.ecken \(reihe ? "reihe" : "spalte") schliessen=\(s) musik=\(m) ton=\(t)")
        print("plingy.ecken gleichBreit=\(gleichBreit) gleicheKante=\(gleicheKante) "
              + "abstand1=\(abstand1) abstand2=\(abstand2)")
        // Im Spiel steht Pause oben links: gleiche Größe und gleiche Oberkante wie Schließen, gleicher Randabstand.
        if let p = rahmen["pause"] {
            print("plingy.ecken pause=\(p) gleicheGroesse=\(abs(p.width - s.width) < 0.5 && abs(p.height - s.height) < 0.5) "
                  + "gleicheOberkante=\(abs(p.minY - s.minY) < 0.5)")
        }
        #endif
    }
}
