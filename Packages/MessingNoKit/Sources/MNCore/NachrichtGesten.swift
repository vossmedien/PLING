import CoreGraphics

/// The reply swipe on one message: the bubble follows a rightward pull, an arrow grows to its left, and past
/// `schwelle` letting go starts the reply. Beyond the threshold the bubble only gives way like a rubber band, so it
/// never leaves the screen.
///
/// Only a rightward, clearly horizontal pull becomes a reply swipe, like WhatsApp on the iPhone. A pull that starts in
/// the screen's left edge stays with the system's back swipe, vertical ones with the chat's scrolling, and a finger
/// that does not move stays with the long press.
public enum AntwortWisch {
    /// Pull in points that starts the reply on release.
    public static let schwelle: CGFloat = 56
    /// The bubble never moves further than this.
    public static let anschlag: CGFloat = 88
    /// A pull counts as horizontal when its sideways part is at least this many times its vertical part.
    public static let richtung: CGFloat = 1.6
    /// Screen's left edge in points: exactly the strip where the interactive pop gesture starts. A touch there
    /// belongs to going back, never to a reply.
    public static let randzone: CGFloat = 20

    /// Whether a pan with this start (translation or velocity) becomes a reply swipe.
    public static func beginnt(dx: CGFloat, dy: CGFloat) -> Bool {
        dx > 0 && abs(dx) >= abs(dy) * richtung
    }

    /// Whether a touch that starts at `startX` (window coordinates) belongs to the back swipe at the left edge.
    public static func imRandbereich(startX: CGFloat) -> Bool {
        startX < randzone
    }

    /// Visible offset of the bubble for a finger pull `dx` (positive = right). Never negative.
    public static func versatz(_ dx: CGFloat) -> CGFloat {
        guard dx > 0 else { return 0 }
        let zug = dx
        if zug <= schwelle { return zug }
        let rest = anschlag - schwelle
        let ueber = zug - schwelle
        return schwelle + rest * (1 - 1 / (ueber / rest + 1))
    }

    /// Visible offset of an own, right-aligned bubble: only the free room up to the screen's edge, never more, so the
    /// bubble is not cut off there. The arrow still grows with the whole pull (`fortschritt` takes the uncapped offset).
    public static func eigenerVersatz(_ versatz: CGFloat, freiraum: CGFloat) -> CGFloat {
        min(max(0, versatz), max(0, freiraum))
    }

    /// 0 … 1 on the way to the threshold, for the arrow's size and opacity.
    public static func fortschritt(_ versatz: CGFloat) -> CGFloat {
        min(1, max(0, versatz / schwelle))
    }

    /// Letting go at this offset starts the reply.
    public static func ausgeloest(_ versatz: CGFloat) -> Bool {
        versatz >= schwelle - 0.5
    }

    /// The haptic tick fires once when the pull crosses the threshold outward, not on every frame beyond it.
    public static func ueberschreitet(vorher: CGFloat, jetzt: CGFloat) -> Bool {
        !ausgeloest(vorher) && ausgeloest(jetzt)
    }
}

/// Placement of the long-press overlay: the reaction bar above the highlighted message, the action menu below it.
/// Everything floats over the chat; the chat itself never moves. A message near the top or bottom edge is shifted
/// inside the overlay until bar and menu fit, and a message taller than the room left is cut to that room.
public enum NachrichtOverlayLayout {
    public struct Ergebnis: Equatable, Sendable {
        /// Where the highlighted copy of the message stands (may differ from the original near an edge).
        public let blase: CGRect
        /// The message is taller than the room left; the copy shows its beginning and fades out.
        public let gekuerzt: Bool
        public let leiste: CGRect
        /// May be lower than the measured menu; the view scrolls the menu inside this frame then.
        public let menue: CGRect
    }

    /// Distance between message, bar and menu.
    public static let abstand: CGFloat = 8
    /// Free room kept to the container edges.
    public static let rand: CGFloat = 12
    /// The strip of the message that always stays visible between bar and menu.
    public static let mindestBlase: CGFloat = 44

    /// - Parameters:
    ///   - blase: the message's frame in the overlay's coordinate space.
    ///   - bereich: the usable area (safe area of the chat, without the keyboard).
    ///   - leiste, menue: measured sizes of bar and menu.
    ///   - eigen: own messages align to the trailing edge, others to the leading edge.
    public static func platziere(blase: CGRect, bereich: CGRect, leiste: CGSize, menue: CGSize,
                                 eigen: Bool) -> Ergebnis {
        // A very tall menu (large accessibility text) is capped so bar, a strip of the message and the menu still fit;
        // the view scrolls the menu then. Without the cap the clamp below pushed the bar off the top.
        let verfuegbar = bereich.height - 2 * rand - leiste.height - 2 * abstand
        let menueHoehe = min(menue.height, max(0, verfuegbar - mindestBlase))
        let platzFuerBlase = max(mindestBlase, verfuegbar - menueHoehe)
        let hoehe = min(blase.height, platzFuerBlase)
        let gesamt = leiste.height + abstand + hoehe + abstand + menueHoehe
        let wunschOben = blase.minY - abstand - leiste.height
        let oben = min(max(wunschOben, bereich.minY + rand), bereich.maxY - rand - gesamt)
        let blasenY = oben + leiste.height + abstand
        let neueBlase = CGRect(x: blase.minX, y: blasenY, width: blase.width, height: hoehe)

        func xPosition(_ breite: CGFloat) -> CGFloat {
            let wunsch = eigen ? blase.maxX - breite : blase.minX
            return min(max(wunsch, bereich.minX + rand), bereich.maxX - rand - breite)
        }
        let leistenRahmen = CGRect(x: xPosition(leiste.width), y: oben, width: leiste.width, height: leiste.height)
        let menueRahmen = CGRect(x: xPosition(menue.width), y: neueBlase.maxY + abstand,
                                 width: menue.width, height: menueHoehe)
        return Ergebnis(blase: neueBlase, gekuerzt: hoehe < blase.height, leiste: leistenRahmen, menue: menueRahmen)
    }
}
