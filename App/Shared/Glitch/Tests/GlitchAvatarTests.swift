import AppKit
import SwiftUI
import XCTest

/// The room avatar carries exactly one silhouette. Picture, initials and the ring of a status story or an unread
/// row run on the same stepped form; as a circle over the tile, the tile's corners stood out of the ring.
nonisolated final class GlitchAvatarTests: XCTestCase {
    /// Avatar and ring in one common box, both centred.
    @MainActor private func formen(groesse: CGFloat, abstand: CGFloat = 1, band: CGFloat = 2)
        -> (avatar: CGPath, ring: CGPath, aussen: CGFloat) {
        let ring = GlitchAvatarRing(groesse: groesse, abstand: abstand, band: band, farbe: .white)
        let aussen = ring.aussen
        let avatar = GlitchForm.kachel(groesse)
            .path(in: CGRect(x: (aussen - groesse) / 2, y: (aussen - groesse) / 2, width: groesse, height: groesse))
        let ringPfad = ring.form
            .path(in: CGRect(x: band / 2, y: band / 2, width: aussen - band, height: aussen - band))
        return (avatar.cgPath, ringPfad.cgPath, aussen)
    }

    /// The path's outline, sampled so that a single protruding corner cannot slip through.
    private func proben(_ pfad: CGPath, schritt: CGFloat = 0.5) -> [CGPoint] {
        var ecken: [CGPoint] = []
        pfad.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: ecken.append(element.pointee.points[0])
            default: break
            }
        }
        guard let erstes = ecken.first else { return [] }
        var punkte: [CGPoint] = []
        for (start, ende) in zip(ecken, ecken.dropFirst() + [erstes]) {
            let laenge = hypot(ende.x - start.x, ende.y - start.y)
            let schritte = max(1, Int(laenge / schritt))
            for index in 0 ..< schritte {
                let anteil = CGFloat(index) / CGFloat(schritte)
                punkte.append(CGPoint(x: start.x + (ende.x - start.x) * anteil,
                                      y: start.y + (ende.y - start.y) * anteil))
            }
        }
        return punkte
    }

    /// Every size the app draws: list rows, chat rows, status stories and the profile header.
    @MainActor func testRingUmschliesstDenAvatar() {
        RuhigeDarstellung.shared.setzen(false)
        // (abstand, band): the unread row uses 1/2, the status ring 0/2.5.
        for (abstand, band) in [(1.0, 2.0), (0.0, 2.5)] {
            for groesse in [16.0, 28, 34, 40, 46, 96] {
                let (avatar, ring, aussen) = formen(groesse: groesse, abstand: abstand, band: band)
                let proben = proben(avatar)
                XCTAssertFalse(proben.isEmpty, "Der Avatar bei Größe \(groesse) hat keinen Pfad")
                for punkt in proben {
                    XCTAssertTrue(ring.contains(punkt, using: .winding),
                                  "Avatar bei Größe \(groesse) ragt aus dem Ring (\(abstand)/\(band)): \(punkt) im Feld \(aussen)")
                }
            }
        }
    }

    /// Calm mode replaces the steps with a rounded rectangle; ring and avatar must still share it.
    @MainActor func testRingUndAvatarTeilenDieRuhigeForm() {
        RuhigeDarstellung.shared.setzen(true)
        defer { RuhigeDarstellung.shared.setzen(false) }
        for groesse in [40.0, 46] {
            let (avatar, ring, aussen) = formen(groesse: groesse)
            let proben = proben(avatar)
            XCTAssertFalse(proben.isEmpty)
            for punkt in proben {
                XCTAssertTrue(ring.contains(punkt, using: .winding),
                              "Avatar bei Größe \(groesse) ragt in ruhiger Darstellung aus dem Ring: \(punkt) im Feld \(aussen)")
            }
        }
    }

    /// Sensitivity check: the old circle ring around the stepped tile let the corners through. A test that cannot
    /// fail on the reported state proves nothing.
    @MainActor func testAlterKreisringLiesDieEckenDraussen() {
        RuhigeDarstellung.shared.setzen(false)
        let (avatar, _, aussen) = formen(groesse: 40)
        // The old ring: a 44-pt circle around the 40-pt tile.
        let kreis = CGPath(ellipseIn: CGRect(x: (aussen - 44) / 2, y: (aussen - 44) / 2, width: 44, height: 44),
                           transform: nil)
        let draussen = proben(avatar).filter { !kreis.contains($0, using: .winding) }
        XCTAssertFalse(draussen.isEmpty, "Der Vergleich muss die alte Überlagerung erkennen")
    }

    /// Snapshot of the real views, without colour guessing: whatever the avatar paints must lie inside the closed
    /// ring. The check floods the picture from the border; a corner sticking out of the ring becomes reachable.
    @MainActor func testGerendertRagtKeinAvatarPixelAusDemRing() throws {
        RuhigeDarstellung.shared.setzen(false)
        for groesse in [40.0, 46] {
            let bild = try raster(Avatar(name: "Demo Mira", seed: "demo", size: groesse))
            let ring = try raster(GlitchAvatarRing(groesse: groesse, abstand: 1, band: 2, farbe: .white))
            let avatarPunkte = try pruefeRing(bild: bild, ring: ring, aussen: groesse + 6, name: "Größe \(groesse)")
            XCTAssertGreaterThan(avatarPunkte, 400, "Der Vergleich braucht echte Avatarpixel")
        }
    }

    /// The same check on the old circle ring: it must find the tile's corner outside, otherwise the snapshot test
    /// would stay green on the reported defect.
    @MainActor func testAlterKreisringFaelltImBildAuf() throws {
        RuhigeDarstellung.shared.setzen(false)
        let bild = try raster(Avatar(name: "Demo Mira", seed: "demo", size: 40))
        let ring = try raster(
            ZStack {
                Circle().stroke(Color.white, lineWidth: 2).frame(width: 46, height: 46)
            }
            .frame(width: 60, height: 60)
        )
        XCTAssertThrowsError(try pruefeRing(bild: bild, ring: ring, aussen: 46, name: "alter Kreisring"))
    }

    // MARK: - Bildvergleich

    private struct Bild {
        let daten: [UInt8]
        let breite: Int
        let hoehe: Int
        let bytesProZeile: Int

        /// Black is the test's background; every painted pixel is brighter.
        func gemalt(_ x: Int, _ y: Int) -> Bool {
            let i = y * bytesProZeile + x * 4
            return max(daten[i], daten[i + 1], daten[i + 2]) > 24
        }
    }

    /// Renders the view on black at its natural size.
    @MainActor private func raster<Inhalt: View>(_ inhalt: Inhalt) throws -> Bild {
        _ = NSApplication.shared
        let seite: CGFloat = 60
        let fenster = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: seite, height: seite),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        fenster.isReleasedWhenClosed = false
        fenster.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: ZStack { Color.black; inhalt }.frame(width: seite, height: seite))
        host.frame = CGRect(x: 0, y: 0, width: seite, height: seite)
        fenster.contentView = host
        fenster.orderFrontRegardless()
        defer { fenster.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(seite), pixelsHigh: Int(seite),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        host.cacheDisplay(in: host.bounds, to: rep)
        let quelle = try XCTUnwrap(rep.bitmapData)
        let laenge = rep.bytesPerRow * rep.pixelsHigh
        var daten = [UInt8](repeating: 0, count: laenge)
        daten.withUnsafeMutableBytes { ziel in
            ziel.copyMemory(from: UnsafeRawBufferPointer(start: quelle, count: laenge))
        }
        return Bild(daten: daten, breite: rep.pixelsWide, hoehe: rep.pixelsHigh, bytesProZeile: rep.bytesPerRow)
    }

    /// Floods the free space from the border. Returns the ring's outer size and the number of avatar pixels; throws
    /// as soon as one of them is reachable from outside, or when the ring does not close.
    @MainActor private func pruefeRing(bild: Bild, ring: Bild, aussen: CGFloat, name: String) throws -> Int {
        var erreichbar = [Bool](repeating: false, count: bild.breite * bild.hoehe)
        var stapel: [(Int, Int)] = []
        for x in 0 ..< bild.breite {
            for y in [0, bild.hoehe - 1] where !ring.gemalt(x, y) && !erreichbar[y * bild.breite + x] {
                erreichbar[y * bild.breite + x] = true
                stapel.append((x, y))
            }
        }
        for y in 0 ..< bild.hoehe {
            for x in [0, bild.breite - 1] where !ring.gemalt(x, y) && !erreichbar[y * bild.breite + x] {
                erreichbar[y * bild.breite + x] = true
                stapel.append((x, y))
            }
        }
        while let (x, y) = stapel.popLast() {
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
            where nx >= 0 && ny >= 0 && nx < bild.breite && ny < bild.hoehe {
                let i = ny * bild.breite + nx
                guard !erreichbar[i], !ring.gemalt(nx, ny) else { continue }
                erreichbar[i] = true
                stapel.append((nx, ny))
            }
        }
        // A closed ring keeps the flood out of its middle; otherwise the comparison proves nothing.
        XCTAssertFalse(erreichbar[(bild.hoehe / 2) * bild.breite + bild.breite / 2], "\(name): Der Ring ist nicht geschlossen")
        var avatarpunkte = 0
        for y in 0 ..< bild.hoehe {
            for x in 0 ..< bild.breite where bild.gemalt(x, y) {
                avatarpunkte += 1
                if erreichbar[y * bild.breite + x] {
                    throw NSError(domain: "GlitchAvatarTests", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "\(name): Avatarpixel außerhalb des Rings bei \(x),\(y)"])
                }
            }
        }
        return avatarpunkte
    }
}
