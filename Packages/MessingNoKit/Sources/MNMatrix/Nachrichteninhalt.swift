import Foundation
import MNCore
import MatrixRustSDK

/// The one rule for outgoing text in every send path (composer, forward, answer in another room): the messenger
/// markers the user typed become `body` plus `formatted_body` (`org.matrix.custom.html`); a text without markers
/// keeps the ordinary markdown path. The bridges turn `formatted_body` back into the service's own format.
enum Nachrichteninhalt {
    static func fuer(_ text: String) -> RoomMessageEventContentWithoutRelation {
        guard let formatiert = ComposerMarkdown.formatiere(text) else {
            return messageEventContentFromMarkdown(md: text)
        }
        return messageEventContentFromHtml(body: formatiert.body, htmlBody: formatiert.html)
    }
}
