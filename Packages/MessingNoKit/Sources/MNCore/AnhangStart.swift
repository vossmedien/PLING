import Foundation

/// One attachment batch on its way into the draft, together with the text that already stands in the composer.
///
/// This is the one rule for every way an attachment reaches a draft (drag & drop, paste, the file picker, the photo
/// picker, the camera, the GIF picker, Mac and iPhone): the typed text is taken over as the caption of the preview
/// sheet instead of being cleared or left behind. The text stays in the composer until the send really succeeded.
public struct AnhangStart {
    public let entwurf: AnhangEntwurf
    /// The composer text as typed; the sheet trims it and treats a blank field as no caption.
    public let unterschrift: String

    public init(entwurf: AnhangEntwurf, unterschrift: String) {
        self.entwurf = entwurf
        self.unterschrift = unterschrift
    }
}

extension AnhangEntwurf {
    /// Prepares the batch and takes the composer text along as its caption. Callers assign
    /// `start.unterschrift` to the sheet's field and keep their own field untouched until the send returns true.
    public static func vorbereiten(_ urls: [URL], text: String,
                                   aufraeumen: @escaping () -> Void = {}) -> AnhangStart {
        AnhangStart(entwurf: vorbereiten(urls, aufraeumen: aufraeumen), unterschrift: text)
    }
}

/// The send rules of an attachment batch: which file carries the caption, and when the composer may be emptied.
public enum AnhangSenden {
    /// A caption belongs to exactly one file of a multi-file selection: the last one. The album grid then carries
    /// the caption underneath, and the same text never goes out twice.
    public static func unterschrift(fuer index: Int, von anzahl: Int, _ text: String?) -> String? {
        guard let text else { return nil }
        let getrimmt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !getrimmt.isEmpty, index == max(0, anzahl - 1) else { return nil }
        return getrimmt
    }

    /// The typed text leaves the composer only when everything really went out **and** the text was part of the
    /// message: a cancel (no results), a failed upload and a signature the user deleted in the sheet keep it, so
    /// nothing the user typed is lost or silently dropped (H2).
    public static func eingabefeldLeeren(nach ergebnisse: [Bool], unterschrift: String?) -> Bool {
        guard !ergebnisse.isEmpty, ergebnisse.allSatisfy({ $0 }) else { return false }
        return !(unterschrift ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The composer may also have moved on while the upload ran: the text typed after the send started is newer and
    /// must stay (review P1). `gesendet` is the text captured when the send began, `aktuell` the live field.
    public static func eingabefeldLeeren(nach ergebnisse: [Bool], unterschrift: String?,
                                         gesendet: String, aktuell: String) -> Bool {
        gesendet == aktuell && eingabefeldLeeren(nach: ergebnisse, unterschrift: unterschrift)
    }
}
