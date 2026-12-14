import AppKit
import SwiftUI
import XCTest

/// The edge mass between list and chat: it stays inside its strip in every state, also in a rift.
nonisolated final class GlitchKanteTests: XCTestCase {
    private static let streifen = 80 ..< 96

    func testKanteEndetVorDemChatInhalt() {
        XCTAssertLessThan(GlitchVorgaben.kanteBreiteChat, GlitchVorgaben.chatInhaltAbstand)
        XCTAssertLessThanOrEqual(GlitchVorgaben.kanteListenkante + GlitchVorgaben.kanteBreiteChat, GlitchMasse.kante.groesse.width)
    }

    /// Pixels of the view's real layer tree, top to bottom. `cacheDisplay` would leave out the tile layers.
    @MainActor private func pixel(_ ansicht: NSView) throws -> (daten: [UInt8], breite: Int, hoehe: Int) {
        let breite = Int(ansicht.bounds.width), hoehe = Int(ansicht.bounds.height)
        var daten = [UInt8](repeating: 0, count: breite * hoehe * 4)
        let kontext = try XCTUnwrap(CGContext(data: &daten, width: breite, height: hoehe, bitsPerComponent: 8, bytesPerRow: breite * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try XCTUnwrap(ansicht.layer).render(in: kontext)
        return (daten, breite, hoehe)
    }

    @MainActor func testKachelnBleibenImStreifenAuchImRiss() throws {
        try XCTSkipIf(RuhigeDarstellung.shared.istAktiv, "Ohne Effekte gibt es keine Kacheln")
        _ = NSApplication.shared
        let groesse = CGSize(width: 200, height: 600)
        let fenster = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: groesse), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        fenster.isReleasedWhenClosed = false
        fenster.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: Color.clear.overlay(alignment: .topLeading) {
            GlitchKantenKacheln(seite: .chat).frame(maxHeight: .infinity).offset(x: CGFloat(Self.streifen.lowerBound))
        }.frame(width: groesse.width, height: groesse.height))
        host.frame = CGRect(origin: .zero, size: groesse)
        host.wantsLayer = true
        fenster.contentView = host
        fenster.orderFrontRegardless()
        defer { GlitchSystem.shared.abbrechen(); fenster.orderOut(nil) }

        var kacheln = 0
        for runde in 0 ..< 6 {
            if runde > 0 { GlitchSystem.shared.rissAbspielen(stark: true) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            host.layoutSubtreeIfNeeded()
            let bild = try pixel(host)
            for y in 0 ..< bild.hoehe {
                for x in 0 ..< bild.breite where bild.daten[(y * bild.breite + x) * 4 + 3] != 0 {
                    XCTAssertTrue(Self.streifen.contains(x), "Kachelpixel außerhalb des Streifens bei x=\(x), y=\(y)")
                    kacheln += 1
                }
            }
            GlitchSystem.shared.abbrechen()
        }
        XCTAssertGreaterThan(kacheln, 1000, "Der Vergleich braucht echte Kacheln")
    }
}
