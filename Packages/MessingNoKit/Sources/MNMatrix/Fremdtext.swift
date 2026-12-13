import Foundation

/// Text that came from another account: a location description, a poll, a vCard field, a reaction's emoji or the
/// person who sent it. One rule for the whole app: control and bidi characters out, line breaks to spaces, a fixed
/// character budget, no empty padding. It is the same scalar rule `MedienName` uses for file names, without its path
/// handling. The notification extension compiles this file too, so the app and the extension cannot drift apart.
public enum Fremdtext {
    public static let standortGrenze = 200
    public static let umfrageGrenze = 300
    public static let kontaktGrenze = 80
    public static let nummerGrenze = 120
    /// A reaction hint's person, emoji and message excerpt. Short enough for a toast, long enough to recognise.
    public static let reaktionNameGrenze = 40
    public static let reaktionEmojiGrenze = 16
    public static let reaktionBezugGrenze = 42

    public static func saeubere(_ text: String, grenze: Int) -> String {
        let basis = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let ohne = String(basis.unicodeScalars.filter { !istSteuerung($0) })
        return String(ohne.prefix(grenze)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func istSteuerung(_ skalar: Unicode.Scalar) -> Bool {
        let wert = skalar.value
        let steuerung = wert < 0x20 || wert == 0x7F || (0x80...0x9F).contains(wert)
        let richtung = (0x200E...0x200F).contains(wert) || wert == 0x061C
            || (0x202A...0x202E).contains(wert) || (0x2066...0x2069).contains(wert)
        return steuerung || richtung
    }
}
