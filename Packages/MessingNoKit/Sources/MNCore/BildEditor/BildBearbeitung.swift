import CoreGraphics
import Foundation

/// Quarter turns to the left. Free angles are not part of the editor.
public enum Vierteldrehung: Int, Sendable, CaseIterable {
    case null = 0, links90, links180, links270

    public var naechsteLinks: Vierteldrehung { Vierteldrehung(rawValue: (rawValue + 1) % 4) ?? .null }

    /// Angle in a y-down coordinate system (negative = to the left on screen).
    public var winkel: Double { -Double(rawValue) * .pi / 2 }

    public var vertauschtSeiten: Bool { self == .links90 || self == .links270 }

    /// A normalised point of the upright original, seen in the turned picture.
    public func gedreht(_ p: CGPoint) -> CGPoint {
        switch self {
        case .null: p
        case .links90: CGPoint(x: p.y, y: 1 - p.x)
        case .links180: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case .links270: CGPoint(x: 1 - p.y, y: p.x)
        }
    }

    public func zurueck(_ p: CGPoint) -> CGPoint {
        switch self {
        case .null: p
        case .links90: CGPoint(x: 1 - p.y, y: p.x)
        case .links180: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case .links270: CGPoint(x: p.y, y: 1 - p.x)
        }
    }
}

public struct Strich: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var farbe: EditorFarbe
    /// Share of the original's shorter edge.
    public var staerke: Double
    /// Normalised in the upright original, before turn and crop.
    public var punkte: [CGPoint]

    public init(id: UUID = UUID(), farbe: EditorFarbe, staerke: Double, punkte: [CGPoint]) {
        self.id = id
        self.farbe = farbe
        self.staerke = staerke
        self.punkte = punkte
    }
}

public enum TextStil: Sendable {
    case ohneFlaeche, mitFlaeche
}

/// A text or an emoji sticker. Both share the geometry; a sticker is a text without a background.
public struct TextEbene: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var inhalt: String
    public var farbe: EditorFarbe
    public var stil: TextStil
    /// Normalised centre in the upright original.
    public var mitte: CGPoint
    /// Font size as a share of the original's shorter edge.
    public var hoehe: Double
    /// Radians in the original's y-down space.
    public var winkel: Double

    public init(id: UUID = UUID(), inhalt: String, farbe: EditorFarbe = .weiss, stil: TextStil = .ohneFlaeche,
                mitte: CGPoint = CGPoint(x: 0.5, y: 0.5), hoehe: Double = 0.07, winkel: Double = 0) {
        self.id = id
        self.inhalt = inhalt
        self.farbe = farbe
        self.stil = stil
        self.mitte = mitte
        self.hoehe = hoehe
        self.winkel = winkel
    }

    public static let kleinsteHoehe = 0.02
    public static let groessteHoehe = 0.6
}

public enum BildEbene: Equatable, Sendable, Identifiable {
    case strich(Strich)
    case text(TextEbene)
    case emoji(TextEbene)

    public var id: UUID {
        switch self {
        case .strich(let strich): strich.id
        case .text(let text), .emoji(let text): text.id
        }
    }

    /// The movable part of a text or sticker; strokes have none.
    public var text: TextEbene? {
        switch self {
        case .strich: nil
        case .text(let text), .emoji(let text): text
        }
    }

    public var istEmoji: Bool {
        if case .emoji = self { return true }
        return false
    }

    public func mit(_ text: TextEbene) -> BildEbene {
        switch self {
        case .strich: self
        case .text: .text(text)
        case .emoji: .emoji(text)
        }
    }
}

/// Everything the editor changes, as a value: cheap to copy, so the undo history keeps whole states.
public struct BildBearbeitung: Equatable, Sendable {
    public static let einheit = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Drawing order, last on top.
    public var ebenen: [BildEbene]
    public var drehung: Vierteldrehung
    /// Normalised in the turned picture.
    public var zuschnitt: CGRect

    public init(ebenen: [BildEbene] = [], drehung: Vierteldrehung = .null, zuschnitt: CGRect = BildBearbeitung.einheit) {
        self.ebenen = ebenen
        self.drehung = drehung
        self.zuschnitt = zuschnitt
    }

    public var istUnveraendert: Bool { ebenen.isEmpty && drehung == .null && zuschnitt == Self.einheit }

    /// What „Fertig“ means for this state when the editor was opened with `start`.
    public func ausgang(seit start: BildBearbeitung) -> BildAusgang {
        if self == start { return .unveraendert }
        return istUnveraendert ? .original : .export
    }

    /// Turns the picture left and carries the crop frame with it, so the same content stays selected.
    public mutating func dreheLinks() {
        let alt = zuschnitt
        drehung = drehung.naechsteLinks
        zuschnitt = CGRect(x: alt.minY, y: 1 - alt.maxX, width: alt.height, height: alt.width)
    }

    public func ebene(_ id: UUID) -> BildEbene? { ebenen.first { $0.id == id } }

    public mutating func ersetze(_ ebene: BildEbene) {
        guard let index = ebenen.firstIndex(where: { $0.id == ebene.id }) else { return }
        ebenen[index] = ebene
    }

    public mutating func entferne(_ id: UUID) { ebenen.removeAll { $0.id == id } }

    public mutating func nachVorn(_ id: UUID) {
        guard let index = ebenen.firstIndex(where: { $0.id == id }) else { return }
        ebenen.append(ebenen.remove(at: index))
    }

    public mutating func nachHinten(_ id: UUID) {
        guard let index = ebenen.firstIndex(where: { $0.id == id }) else { return }
        ebenen.insert(ebenen.remove(at: index), at: 0)
    }

    /// The largest centred frame of the given width-to-height ratio, normalised in a picture of `groesse`.
    public static func zuschnitt(seitenverhaeltnis: Double, in groesse: CGSize) -> CGRect {
        guard seitenverhaeltnis > 0, groesse.width > 0, groesse.height > 0 else { return einheit }
        let bild = groesse.width / groesse.height
        if seitenverhaeltnis >= bild {
            let hoehe = bild / seitenverhaeltnis
            return CGRect(x: 0, y: (1 - hoehe) / 2, width: 1, height: hoehe)
        }
        let breite = seitenverhaeltnis / bild
        return CGRect(x: (1 - breite) / 2, y: 0, width: breite, height: 1)
    }

    /// Keeps a frame inside the picture and above a minimum size.
    public static func begrenzt(_ rahmen: CGRect, minimum: Double = 0.05) -> CGRect {
        let breite = min(max(rahmen.width, minimum), 1)
        let hoehe = min(max(rahmen.height, minimum), 1)
        let x = min(max(rahmen.minX, 0), 1 - breite)
        let y = min(max(rahmen.minY, 0), 1 - hoehe)
        return CGRect(x: x, y: y, width: breite, height: hoehe)
    }

    /// What VoiceOver says about the canvas.
    public var beschreibung: String {
        var striche = 0, texte = 0, emojis = 0
        for ebene in ebenen {
            switch ebene {
            case .strich: striche += 1
            case .text: texte += 1
            case .emoji: emojis += 1
            }
        }
        var teile: [String] = []
        if striche > 0 { teile.append(striche == 1 ? "1 Zeichnung" : "\(striche) Zeichnungen") }
        if texte > 0 { teile.append(texte == 1 ? "1 Text" : "\(texte) Texten") }
        if emojis > 0 { teile.append("\(emojis) Emoji") }
        return teile.isEmpty ? "Bild, unverändert" : "Bild mit " + teile.joined(separator: ", ")
    }
}

/// Undo and redo over whole states. One finished move (a stroke, a dropped layer, an applied crop) is one step;
/// intermediate positions while dragging never enter the history.
public struct BildVerlauf: Equatable, Sendable {
    public static let grenze = 100

    public private(set) var stand: BildBearbeitung
    private var zurueck: [BildBearbeitung] = []
    private var vor: [BildBearbeitung] = []

    public init(_ stand: BildBearbeitung = BildBearbeitung()) {
        self.stand = stand
    }

    public var kannRueckgaengig: Bool { !zurueck.isEmpty }
    public var kannWiederholen: Bool { !vor.isEmpty }

    public mutating func ausfuehren(_ neu: BildBearbeitung) {
        guard neu != stand else { return }
        zurueck.append(stand)
        if zurueck.count > Self.grenze { zurueck.removeFirst(zurueck.count - Self.grenze) }
        vor.removeAll()
        stand = neu
    }

    public mutating func rueckgaengig() {
        guard let alt = zurueck.popLast() else { return }
        vor.append(stand)
        stand = alt
    }

    public mutating func wiederholen() {
        guard let neu = vor.popLast() else { return }
        zurueck.append(stand)
        stand = neu
    }
}

/// The three ways „Fertig“ ends: nothing changed since the editor opened, every edit taken back (the original file
/// is used again), or a new copy has to be written.
public enum BildAusgang: Equatable, Sendable {
    case unveraendert, original, export
}
