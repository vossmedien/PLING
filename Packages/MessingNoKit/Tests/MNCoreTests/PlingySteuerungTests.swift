import Foundation
import Testing
@testable import MNCore

/// The shared input layer: immediate start, top speed within the run-up, a short stop without sliding, a true
/// diagonal, a dead zone for the touch stick, and no stored speed against a wall.
@Suite struct PlingySteuerungTests {
    private let dt = 1.0 / 120
    private let tempo = 60.0

    /// Simulates holding the key for `halten` seconds and then releasing it; returns run-up time, braking distance and
    /// braking time.
    private func fahren(halten: Double) -> (bisHoechst: Double, bremsweg: Double, bremszeit: Double, ersteBewegung: Double) {
        var s = PlingySteuerung()
        s.rechts = true
        var zeit = 0.0
        var x = 0.0
        var bisHoechst = -1.0
        var ersteBewegung = -1.0
        while zeit < halten {
            let (vx, _) = s.schritt(dt: dt, hoechstTempo: tempo)
            x += vx * dt
            zeit += dt
            if ersteBewegung < 0, x > 0 { ersteBewegung = zeit }
            if bisHoechst < 0, vx >= tempo - 1e-9 { bisHoechst = zeit }
        }
        s.rechts = false
        let losX = x
        var bremszeit = 0.0
        while s.vx > 0, bremszeit < 1 {
            let (vx, _) = s.schritt(dt: dt, hoechstTempo: tempo)
            x += vx * dt
            bremszeit += dt
        }
        return (bisHoechst, x - losX, bremszeit, ersteBewegung)
    }

    @Test func anlaufUndBremsungSindKurz() {
        let fahrt = fahren(halten: 0.5)
        // Moving in the very first frame, top speed within the run-up, rest within the braking time.
        #expect(abs(fahrt.ersteBewegung - dt) < 1e-9)
        #expect(fahrt.bisHoechst > 0 && fahrt.bisHoechst <= PlingySteuerung.anlaufZeit + dt)
        #expect(fahrt.bremszeit <= PlingySteuerung.bremsZeit + dt)
        // Braking distance about v·t/2: under two field units at 60 units/s, no sliding.
        #expect(fahrt.bremsweg < 0.5 * tempo * PlingySteuerung.bremsZeit + 0.6)
        #expect(fahrt.bremsweg < 2)
    }

    @Test func kurzerTippBewegtNurWenig() {
        // A single quick key press (one frame) is a precise nudge, not a jump of several units.
        let fahrt = fahren(halten: dt)
        #expect(fahrt.bremsweg < 0.2)
        #expect(fahrt.bremszeit <= 2 * dt)
    }

    @Test func umkehrBremstErstUndBeschleunigtDann() {
        var s = PlingySteuerung()
        s.rechts = true
        for _ in 0 ..< 60 { s.schritt(dt: dt, hoechstTempo: tempo) }
        s.rechts = false
        s.links = true
        var schritte = 0
        while s.vx > -tempo + 1e-9, schritte < 200 {
            s.schritt(dt: dt, hoechstTempo: tempo)
            schritte += 1
        }
        // Full reversal within braking plus run-up.
        #expect(Double(schritte) * dt <= PlingySteuerung.bremsZeit + PlingySteuerung.anlaufZeit + 2 * dt)
    }

    @Test func diagonaleIstNichtSchneller() {
        var s = PlingySteuerung()
        s.rechts = true
        s.unten = true
        for _ in 0 ..< 60 { s.schritt(dt: dt, hoechstTempo: tempo) }
        #expect(abs(hypot(s.vx, s.vy) - tempo) < 1e-6)
        #expect(abs(s.vx - s.vy) < 1e-9)
    }

    @Test func stickHatTotzoneUndVollausschlag() {
        let r = PlingySteuerung.stickRadius
        let ruhe = PlingySteuerung.stickRichtung(dx: r * PlingySteuerung.totzone * 0.9, dy: 0)
        #expect(ruhe.x == 0 && ruhe.y == 0)
        let voll = PlingySteuerung.stickRichtung(dx: 0, dy: -3 * r)
        #expect(abs(voll.y + 1) < 1e-9 && abs(voll.x) < 1e-9)
        let halb = PlingySteuerung.stickRichtung(dx: r * (PlingySteuerung.totzone + 1) / 2, dy: 0)
        #expect(abs(halb.x - 0.5) < 1e-9)
    }

    @Test func stickGehtVorTasten() {
        var s = PlingySteuerung()
        s.rechts = true
        s.stick = (x: 0, y: -1)
        #expect(s.wunsch.x == 0 && s.wunsch.y == -1)
    }

    @Test func anschlagUndLoslassenLoeschenDasTempo() {
        var s = PlingySteuerung()
        s.rechts = true
        s.unten = true
        for _ in 0 ..< 30 { s.schritt(dt: dt, hoechstTempo: tempo) }
        s.anschlag(x: true, y: false)
        #expect(s.vx == 0 && s.vy > 0)
        s.loslassen()
        #expect(!s.aktiv)
    }
}
