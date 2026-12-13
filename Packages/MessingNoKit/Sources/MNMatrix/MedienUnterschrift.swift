import Foundation

/// MSC2530 captions for `m.image`, `m.video` and `m.file`.
///
/// Bridges put the caption into `body` and keep the file name in `filename`. Only when a non-empty `filename` exists and
/// differs from `body` is `body` a caption. Without a filename, `body` is the file name of older clients and must never
/// appear as a caption. The formatted body is kept only for a real caption, so a client can render links/formatting.
public enum MedienUnterschrift {
    public struct Ergebnis: Equatable, Sendable {
        public let text: String
        /// `formatted_body` (HTML) when the event carries one for this caption.
        public let formatiert: String?
        /// Set when the caption is nothing but the link to the post the media comes from (a shared reel): the view
        /// then shows no caption but an "open original" line.
        public let originalLink: LinkText.OriginalLink?

        public init(text: String, formatiert: String? = nil, originalLink: LinkText.OriginalLink? = nil) {
            self.text = text
            self.formatiert = formatiert
            self.originalLink = originalLink
        }
    }

    public static func erkenne(filename: String, body: String, formatiert: String? = nil,
                               istHTML: Bool = false) -> Ergebnis? {
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !text.isEmpty, text != name else { return nil }
        // `formatted_body` carries the real link target and text; the Markdown in `body` is only its plain copy.
        // Above the scan limit `klartext` would cut the caption: the full `body` is the better text then.
        let html = istHTML ? formatiert.flatMap { $0.utf8.count <= LinkText.grenze ? LinkText.markdown(html: $0) : nil } : nil
        let sauber = LinkText.vereinfacht(html?.isEmpty == false ? html! : body)
        return Ergebnis(text: sauber, formatiert: istHTML ? formatiert : nil,
                        originalLink: LinkText.originalLink(in: sauber))
    }

    /// The file name a row shows. Bridges normally set `filename`; older clients put the name into `body` instead.
    /// Only when both are empty does the neutral placeholder remain. The original spelling (umlauts, spaces) stays.
    public static func dateiname(filename: String, body: String, platzhalter: String) -> String {
        if !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return filename }
        if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return body }
        return platzhalter
    }
}
