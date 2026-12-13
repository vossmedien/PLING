import Foundation
import Security

/// Removes what a client could turn into a control channel or a fetch: control and format characters, Unicode tag
/// characters, zero-width characters, HTML tags and image markdown. It does not try to detect prompt injection;
/// the fence and the missing write path are what limit the damage.
public enum Sanitizer {
    public static func clean(_ text: String) -> String {
        cleanZaehlend(text).text
    }

    /// Same output as `clean`, plus the number of characters the image pass looked at. The tests check that
    /// count instead of a stopwatch: a single pass grows with the input, a rescan per opener grows quadratically,
    /// on a quiet and on a fully loaded host alike. The count costs one addition per examined character.
    static func cleanZaehlend(_ text: String) -> (text: String, geprueft: Int) {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0x09 || scalar.value == 0x0A {
                scalars.append(scalar)
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format:
                continue
            default:
                break
            }
            // Variation selectors and the tag block are format-like but not always classified as Cf.
            switch scalar.value {
            case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0xE0001, 0xE0020...0xE007F:
                continue
            default:
                scalars.append(scalar)
            }
        }
        let entfernt = stripImageMarkdown(String(scalars))
        var cleaned = entfernt.text
        // A < only starts an element when a tag name, a closing slash, a comment or a processing instruction
        // follows. Escaping just that keeps ordinary text like "a < b" readable, while <script>, </b>, <!-- and
        // <img\nsrc= all lose their opener. A bare > cannot start an element without <.
        cleaned = cleaned.replacingOccurrences(of: #"(?i)<(?=[a-z/!?])"#, with: "&lt;", options: .regularExpression)
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), entfernt.geprueft)
    }

    /// Removes `![alt](url)` and `![alt][ref]` in one linear pass and masks every remaining `![` opener. A regex with
    /// backtracking took about a second on 16 kB and blocked the actor for every client; this stays linear.
    private static func stripImageMarkdown(_ text: String) -> (text: String, geprueft: Int) {
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        var geprueft = 0
        while i < chars.count {
            geprueft += 1
            guard chars[i] == "!", i + 1 < chars.count, chars[i + 1] == "[" else {
                out.append(chars[i])
                i += 1
                continue
            }
            geprueft += 1
            var close = i + 2
            while close < chars.count, chars[close] != "]" { close += 1; geprueft += 1 }
            guard close < chars.count else {
                // No closing bracket anywhere: mask every opener in the rest and finish.
                geprueft += chars.count - i
                out += maskedTail(chars, from: i)
                return (out, geprueft)
            }
            geprueft += 1
            var end = close + 1
            if end < chars.count, chars[end] == "(" {
                while end < chars.count, chars[end] != ")" { end += 1; geprueft += 1 }
                if end < chars.count { geprueft += 1; out += "[Bild entfernt]"; i = end + 1; continue }
                // No ) anywhere after this (: no later inline image can close either. Mask the rest once.
                out.append("[")
                out.append(contentsOf: chars[(i + 2)...close])
                geprueft += chars.count - (close + 1)
                out += maskedTail(chars, from: close + 1)
                return (out, geprueft)
            } else if end < chars.count, chars[end] == "[" {
                var reference = end + 1
                while reference < chars.count, chars[reference] != "]" { reference += 1; geprueft += 1 }
                if reference < chars.count { geprueft += 1; out += "[Bild entfernt]"; i = reference + 1; continue }
                // No ] anywhere after this [: mask the rest once instead of rescanning it per opener.
                out.append("[")
                out.append(contentsOf: chars[(i + 2)...close])
                geprueft += chars.count - (close + 1)
                out += maskedTail(chars, from: close + 1)
                return (out, geprueft)
            }
            // Incomplete image syntax: drop the ! and keep the readable text.
            out.append("[")
            out.append(contentsOf: chars[(i + 2)...close])
            i = close + 1
        }
        return (out, geprueft)
    }

    /// Masks every remaining image opener in one pass. Used when a closing delimiter is absent: the rest cannot
    /// contain a complete image either, so rescanning it per opener would only be quadratic.
    private static func maskedTail(_ chars: [Character], from index: Int) -> String {
        String(chars[index...]).replacingOccurrences(of: "![", with: "[")
    }

    /// Keeps the first complete characters that fit. A cut in the middle of a grapheme would corrupt the text.
    public static func truncated(_ text: String, toUTF8Bytes limit: Int) -> (text: String, truncated: Bool) {
        guard text.utf8.count > limit else { return (text, false) }
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > limit { break }
            result.append(character)
            used += size
        }
        return (result, true)
    }
}

/// Marks foreign text as data. A random marker per answer prevents a message from closing the fence and speaking as
/// the server. The marker appears in the text block only; structured fields carry `trust: "untrusted"` instead.
public enum Fence {
    public static let token = "MESSINGNO-DATEN"

    public static func randomID() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess { return UUID().uuidString.prefix(8).lowercased() }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func envelope(_ text: String, id: String = randomID()) -> String {
        "⟦\(token) \(id)⟧\n\(neutralize(text, id: id))\n⟦/\(token) \(id)⟧"
    }

    /// Removes every way the content could write a marker of this answer.
    public static func neutralize(_ text: String, id: String) -> String {
        var cleaned = text.replacingOccurrences(of: "⟦", with: "[")
        cleaned = cleaned.replacingOccurrences(of: "⟧", with: "]")
        cleaned = cleaned.replacingOccurrences(of: token, with: "MESSINGNO·DATEN", options: .caseInsensitive)
        cleaned = cleaned.replacingOccurrences(of: id, with: "[id]", options: .caseInsensitive)
        return cleaned
    }
}
