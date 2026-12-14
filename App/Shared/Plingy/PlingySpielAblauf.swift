import MNCore
import SwiftUI

/// The run's course in the view: start, resume, pause, end, the other device's stand, and the events of a
/// simulation step turned into tones, haptics and announcements.
extension PlingySpielView {
    func starten() {
        let saat = labor == nil ? UInt64.random(in: 1 ... UInt64.max) : 20_261_103
        lauf = PlingyDurchlauf(saat: saat, sterne: sterneStand)
        lauf.setzeRuhig(ruhig)
        lauf.starten()
        #if LABOR
        // UI test of the round rule: a real start that lands in a duel with the last life (`--duellabgrund`).
        // `--duellziele` adds a ready card of one's own, for the VoiceOver targets.
        if CommandLine.arguments.contains("--duellabgrund") {
            lauf.laborDuellAmAbgrund(punkte: 4321, eigeneKarte: CommandLine.arguments.contains("--duellziele"))
        }
        #endif
        laufAufgenommen()
        laufendenStandSchreiben()
    }

    /// Gemeinsamer Abschluss von Start und Fortsetzen: Eingaben, Wechselbild, Ton und Musik auf den neuen Lauf.
    func laufAufgenommen() {
        fortsetzbar = nil
        anderswoFortgesetzt = false
        klappeAnforderung = false
        zielX = nil
        zielY = nil
        wechselAlt = nil; wechselNeu = nil
        fremdPruefungIn = 2
        zuletztGesehenerModus = lauf.modus
        PlingyToene.shared.warmlaufen()
        ereignisseVerarbeiten()
        if musikAn { PlingyMusik.shared.wechsle(zu: lauf.modus) }
    }

    /// Ein laufender Durchlauf wird sofort als „läuft“ veröffentlicht, damit das andere Gerät ihn nicht
    /// als pausierten Stand ein zweites Mal anbietet.
    func laufendenStandSchreiben() {
        guard labor == nil, imLauf else { return }
        ablage.schreiben(lauf.spielstand(geraet: spielstandGeraet))
        beiBestwert?()
    }

    /// Nimmt einen pausierten Stand auf, lokal oder vom anderen Gerät.
    func fortsetzen(_ stand: PlingySpielstand) {
        sterneStand.uebernehmen(PlingySterne(verdient: stand.verdienteSterne,
                                             ausgegeben: PlingySterne.summe(stand.sterneStufen),
                                             stufen: stand.sterneStufen))
        // Ein Kauf in der Pause steht nur im Gerätekonto; er geht mit in den Lauf (Review P3).
        guard lauf.fortsetzen(stand, sterne: sterneStand) else { fortsetzbar = nil; return }
        lauf.setzeRuhig(ruhig)
        laufAufgenommen()
        laufendenStandSchreiben()
    }

    /// Jederzeit pausieren: der Stand wird gespeichert und über den Weg des Bestwerts synchronisiert.
    func pausieren() {
        guard imLauf else { return }
        abrechnen(PlingyDurchlauf.Abrechnung(punkte: lauf.punkte, sterne: lauf.sterne))
        let stand = lauf.pausieren(geraet: spielstandGeraet)
        if labor == nil {
            sterneStand.speichern()
            ablage.schreiben(stand)
            beiBestwert?()
        }
        fortsetzbar = stand
        wechselAlt = nil; wechselNeu = nil
        PlingyToene.shared.anhalten()
        PlingyMusik.shared.anhalten()
    }

    /// Was ein Lauf eingebracht hat, sichern: Bestwert und verdiente Sterne (beim Pausieren und bevor ein fremder
    /// Stand den Lauf ersetzt).
    func abrechnen(_ abrechnung: PlingyDurchlauf.Abrechnung) {
        let vorher = beste
        _ = bestwert.merken(abrechnung.punkte, geraet: geraetTyp)
        beste = bestwert.eintrag
        if beste != vorher, beste != nil { PlingyToene.shared.spiele(.bestwert) }
        sterneStand.uebernehmen(abrechnung.sterne)
    }

    /// Alle Leben sind weg (Vertrag A7): Bestwert und Sterne sichern, keinen Stand zum Fortsetzen hinterlassen.
    func durchlaufVorbei() {
        endeSeit = ProcessInfo.processInfo.systemUptime
        abrechnen(PlingyDurchlauf.Abrechnung(punkte: lauf.punkte, sterne: lauf.sterne))
        if labor == nil {
            sterneStand.speichern()
            ablage.schreiben(nil)
            beiBestwert?()
        }
        fortsetzbar = nil
        wechselAlt = nil; wechselNeu = nil
        steuerung.loslassen()
        PlingyMusik.shared.anhalten()
        // The tone engine goes quiet once the last tones (fall, best score) have played, unless a new run began.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if !imLauf { PlingyToene.shared.anhalten() }
        }
        ansage(PlingyText.wert("plingy.einblendung.niederlage") + ", "
               + PlingyText.format("plingy.ende.punkte", "\(lauf.punkte)"))
    }

    /// Verlassen: pausieren, speichern, schließen.
    func verlassen() {
        pausieren()
        dismiss()
    }

    /// Liest den gespeicherten Stand. Ein pausierter Stand lässt sich fortsetzen; ein laufender Stand eines anderen
    /// Geräts gilt als dort fortgesetzt und wird hier nicht ein zweites Mal gespielt.
    func standLesen() {
        guard let stand = ablage.lesen() else {
            fortsetzbar = nil
            return
        }
        if stand.geraet != spielstandGeraet, stand.zustand == .laeuft {
            anderswoFortgesetzt = true
            lauf.alsAnderswoFortgesetztUebernehmen(stand)
            fortsetzbar = nil
        } else {
            fortsetzbar = stand
        }
    }

    /// Ein neuerer laufender Stand eines anderen Geräts beendet den lokalen Lauf, statt ihn doppelt zu spielen.
    func fremdenStandPruefen() {
        guard labor == nil, !anderswoFortgesetzt, let stand = ablage.lesen(),
              stand.geraet != spielstandGeraet, stand.zustand == .laeuft else { return }
        anderswoFortgesetzt = true
        // Der eigene Lauf endet hier: Bestwert und Sterne sichern, ohne einen eigenen Stand zu schreiben (Review P2).
        abrechnen(lauf.alsAnderswoFortgesetztUebernehmen(stand))
        sterneStand.speichern()
        beiBestwert?()
        fortsetzbar = nil
        wechselAlt = nil; wechselNeu = nil
        PlingyToene.shared.anhalten()
        PlingyMusik.shared.anhalten()
        ansage(PlingyText.wert("plingy.runde.anderswo"))
    }

    /// Turns the events of one simulation call into exactly one tone, haptic or announcement each.
    func ereignisseVerarbeiten() {
        // The banners of the run and those of a mode's own layer (the Rauschkönig in the defence): source, key and
        // start moment name one banner, so each is announced once when it begins.
        var sichtbar: [(quelle: String, einblendung: PlingyEffekte.Einblendung, zeit: Double)] = []
        if let laufend = lauf.spiel, let einblendung = laufend.effekte.einblendung {
            sichtbar.append(("modus", einblendung, laufend.effektZeit))
        }
        if let einblendung = lauf.effekte.einblendung { sichtbar.append(("lauf", einblendung, lauf.effektZeit)) }
        var jetzt = Set<String>()
        for eintrag in sichtbar {
            let e = eintrag.einblendung
            let beginn = Int(((eintrag.zeit - (e.dauer - e.rest)) * 10).rounded())
            let kennung = "\(eintrag.quelle)|\(e.schluessel)|\(e.argumente)|\(beginn)"
            jetzt.insert(kennung)
            if !angesagteEinblendungen.contains(kennung) { ansage(e.text) }
        }
        if jetzt != angesagteEinblendungen { angesagteEinblendungen = jetzt }
        let ereignisse = lauf.nimmEreignisse()
        guard !ereignisse.isEmpty else { return }
        #if LABOR
        if PlingyLaborMessung.aktiv { PlingyLaborMessung.shared.letzteEreignisse = ereignisse.map(\.rawValue).joined(separator: ",") }
        #endif
        for ereignis in ereignisse {
            // Der Ton kommt aus der einen Zuordnung im Kern (`PlingyEreignis.ton`); hier nur Haptik und Ansage.
            if let name = ereignis.ton, let ton = PlingyToene.Ton(rawValue: name) { PlingyToene.shared.spiele(ton) }
            switch ereignis {
            case .fluegel:
                PlingyHaptik.schlag()
            case .powerUp:
                if let art = lauf.spiel?.durchbruch.letzterPowerUp {
                    ansage(PlingyText.format("plingy.ansage.powerup", art.name))
                }
            case .kombo:
                ansage(PlingyText.format("plingy.ansage.kombo", "\(spiel.durchbruch.kombo)"))
            case .leben:
                PlingyHaptik.absturz()
                ansage(PlingyText.format("plingy.ansage.leben", "\(lebenImModus)"))
            case .modusWechsel:
                if let ziel = lauf.wechsel?.ziel {
                    ansage(PlingyText.format("plingy.ansage.modus", ziel.name))
                }
            // The round bonus (#25): its banner is announced with the other banners above.
            case .bonusLeben:
                PlingyHaptik.schlag()
            // Die Ansagen der Inhaltsereignisse (U5) kommen mit den Bannern ihres Modus, wie beim Rundenbonus.
            case .start, .schlag, .schlaeger, .ziegel, .harterZiegel, .ziegelZerbricht, .funke, .bossTreffer,
                 .bossBesiegt, .herzSplitter, .bonusPunkte, .spielende, .itemGenommen, .itemAbgelaufen,
                 .schildGebrochen, .bossPhase, .sonderGegner, .karteSchluesselwort, .truhe, .horde:
                break
            }
        }
    }

    /// VoiceOver reads mode changes, lost lives and the end of the run aloud.
    func ansage(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}
