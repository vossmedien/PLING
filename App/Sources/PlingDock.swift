#if os(macOS)
import AppKit

/// One Pling in the Dock: the app icon with the animated mark, then the static symbol again.
///
/// Only when the app is not in front; a message that arrives in the open window plays the sidebar mark instead.
/// The tile's own content view draws the icon, so nothing of the installed app is read or captured.
@MainActor
enum PlingDock {
    private static var laeuft = false

    static func pling() {
        guard !laeuft else { return }
        let kachel = NSApp.dockTile
        let groesse = kachel.size.width > 0 ? kachel.size : NSSize(width: 128, height: 128)
        laeuft = true
        let ansicht = PlingDockAnsicht(frame: NSRect(origin: .zero, size: groesse))
        kachel.contentView = ansicht
        kachel.display()
        ansicht.starten {
            kachel.contentView = nil
            kachel.display()
            laeuft = false
        }
    }
}

/// Draws the icon tile and the mark's frames from the same keyframes as the in-app view.
private final class PlingDockAnsicht: NSView {
    private var timer: Timer?
    private var start = Date()
    private var fertig: (() -> Void)?

    override var isFlipped: Bool { true }

    func starten(_ fertig: @escaping () -> Void) {
        self.fertig = fertig
        start = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.024, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.needsDisplay = true
                if Date().timeIntervalSince(self.start) >= PlingAblauf.dauer {
                    self.timer?.invalidate()
                    self.timer = nil
                    self.fertig?()
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let kante = bounds.width * 0.09
        let flaeche = bounds.insetBy(dx: kante, dy: kante)
        let ecken = flaeche.width * 0.225
        NSColor(srgbRed: 0x0B / 255, green: 0x0C / 255, blue: 0x10 / 255, alpha: 1).setFill()
        NSBezierPath(roundedRect: flaeche, xRadius: ecken, yRadius: ecken).fill()

        let rahmen = PlingAblauf.rahmen(zeit: Date().timeIntervalSince(start),
                                        plingSeit: Date().timeIntervalSince(start))
        // The icon's composition: 15 cells across 80 % of the tile, the trail included.
        let zellGroesse = max(1, (flaeche.width * 0.80 / 15).rounded())
        let minX = -5, maxX = 8, minY = -3, maxY = 6
        let breite = CGFloat(maxX - minX + 1) * zellGroesse
        let hoehe = CGFloat(maxY - minY + 1) * zellGroesse
        let startX = (flaeche.midX - breite / 2).rounded()
        let startY = (flaeche.midY - hoehe / 2).rounded()

        for zelle in rahmen.zellen {
            let deckung = rahmen.deckung(zelle)
            guard deckung > 0 else { continue }
            let farbe: NSColor = switch zelle.farbe {
            case .weiss: NSColor(srgbRed: 0xF4 / 255, green: 0xF6 / 255, blue: 0xFA / 255, alpha: deckung)
            case .cyan: NSColor(srgbRed: 0x3F / 255, green: 0xE6 / 255, blue: 0xF2 / 255, alpha: deckung)
            case .magenta: NSColor(srgbRed: 0xFF / 255, green: 0x4F / 255, blue: 0xA3 / 255, alpha: deckung)
            }
            farbe.setFill()
            NSRect(x: startX + CGFloat(zelle.x - minX) * zellGroesse,
                   y: startY + CGFloat(zelle.y - minY) * zellGroesse,
                   width: zellGroesse, height: zellGroesse).fill()
        }
    }
}
#endif
