import CoreGraphics
import Foundation

/// One of the editor's fixed colours. The name is what VoiceOver reads, so colour is never the only cue.
public struct EditorFarbe: Hashable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let name: String

    public init(r: Double, g: Double, b: Double, name: String) {
        self.r = r
        self.g = g
        self.b = b
        self.name = name
    }

    public var cgFarbe: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    /// Black on light colours, white on dark ones: the text colour on a filled label.
    public var kontrast: EditorFarbe {
        let helligkeit = 0.299 * r + 0.587 * g + 0.114 * b
        return helligkeit > 0.6 ? .schwarz : .weiss
    }

    public static let weiss = EditorFarbe(r: 1, g: 1, b: 1, name: "Weiß")
    public static let schwarz = EditorFarbe(r: 0, g: 0, b: 0, name: "Schwarz")
    public static let rot = EditorFarbe(r: 1, g: 0.23, b: 0.19, name: "Rot")
    public static let orange = EditorFarbe(r: 1, g: 0.58, b: 0, name: "Orange")
    public static let gelb = EditorFarbe(r: 1, g: 0.84, b: 0.04, name: "Gelb")
    public static let gruen = EditorFarbe(r: 0.2, g: 0.78, b: 0.35, name: "Grün")
    public static let cyan = EditorFarbe(r: 0.24, g: 0.84, b: 0.78, name: "Cyan")
    public static let blau = EditorFarbe(r: 0.04, g: 0.52, b: 1, name: "Blau")

    /// Order of the colour row and of the Mac shortcuts 1–8.
    public static let palette: [EditorFarbe] = [.weiss, .schwarz, .rot, .orange, .gelb, .gruen, .cyan, .blau]
}

/// Stroke widths as a share of the picture's shorter edge, so a stroke looks the same at every zoom and in the export.
public enum StrichStaerke: Double, CaseIterable, Sendable {
    case fein = 0.006
    case mittel = 0.012
    case dick = 0.024

    public var name: String {
        switch self {
        case .fein: "fein"
        case .mittel: "mittel"
        case .dick: "dick"
        }
    }
}
