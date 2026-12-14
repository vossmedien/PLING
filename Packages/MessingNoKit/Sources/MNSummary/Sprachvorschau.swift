import Foundation

/// The one-line preview of a voice message, made on this device from its transcript.
///
/// Pure code: the caller transcribes locally and hands the text over. The short version is extractive, never
/// generated, so the row cannot claim anything the speaker did not say (`docs/MCP-PLAN.md`, "Nie").
public enum Sprachvorschau {
    /// One inbox row holds about this many characters at the platform's preview size. Long enough for a sentence,
    /// short enough to be cut by the row's single line instead of pushing the unread badge aside.
    public static let grenze = 74

    /// The row's fallback for a voice message: the microphone and the length, never invented words.
    public static func rueckfall(_ sekunden: TimeInterval?) -> String {
        if let dauer = dauerText(sekunden) { return "🎤 Sprachnachricht · \(dauer)" }
        return "🎤 Sprachnachricht"
    }

    /// "0:42", "12:03", "1:02:03" like the player; nil when the length is unknown.
    public static func dauerText(_ sekunden: TimeInterval?) -> String? {
        guard let sekunden, sekunden.isFinite, sekunden >= 0 else { return nil }
        let ganz = Int(sekunden.rounded(.down))
        let stunden = ganz / 3600
        let minuten = (ganz % 3600) / 60
        let rest = ganz % 60
        if stunden > 0 { return String(format: "%d:%02d:%02d", stunden, minuten, rest) }
        return String(format: "%d:%02d", minuten, rest)
    }

    /// A transcript as one row line: line breaks and control characters collapse, so nothing can fake a second row.
    public static func normalisiert(_ text: String) -> String {
        var sauber = ""
        sauber.reserveCapacity(text.count)
        var letzteLeerstelle = false
        for skalar in text.unicodeScalars {
            switch skalar.value {
            case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                if !letzteLeerstelle { sauber.unicodeScalars.append(" ") }
                letzteLeerstelle = true
            case 0x00...0x08, 0x0E...0x1F, 0x7F, 0x80...0x9F:
                continue
            case 0x200B...0x200F, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                continue
            default:
                sauber.unicodeScalars.append(skalar)
                letzteLeerstelle = false
            }
        }
        return sauber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The row's short version. A transcript that already fits stands verbatim; only a cut one gets the "…".
    /// Empty input has no line of its own: the caller keeps the microphone fallback.
    public static func kurzfassung(_ text: String, grenze: Int = grenze) -> String? {
        let sauber = normalisiert(text)
        guard !sauber.isEmpty else { return nil }
        let decke = max(8, grenze)
        guard sauber.count > decke else { return sauber }
        let schnitt = schnittstelle(in: sauber, grenze: decke)
        var kurz = String(sauber.prefix(schnitt))
        kurz = kurz.trimmingCharacters(in: .whitespacesAndNewlines)
        // A cut inside a word never happens: `schnittstelle` prefers a space or a sentence end.
        while let letztes = kurz.unicodeScalars.last, ",;:-–—".unicodeScalars.contains(letztes) {
            kurz.unicodeScalars.removeLast()
        }
        kurz = kurz.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kurz.isEmpty else { return nil }
        if kurz.hasSuffix("…") { return kurz }
        return kurz + "…"
    }

    /// Where to end the kept part. A sentence end inside the window wins over a word boundary, and a long word is
    /// cut at the ceiling instead of being dropped.
    static func schnittstelle(in text: String, grenze: Int) -> Int {
        let zeichen = Array(text)
        guard zeichen.count > grenze else { return zeichen.count }
        let untergrenze = max(1, grenze / 2)
        var satz = -1
        for stelle in stride(from: grenze - 1, through: untergrenze, by: -1) {
            if ".!?…".contains(zeichen[stelle]) { satz = stelle + 1; break }
        }
        if satz > 0 { return satz }
        for stelle in stride(from: grenze, through: untergrenze, by: -1) {
            if zeichen[stelle - 1] == " " { return stelle - 1 }
        }
        return grenze
    }
}
