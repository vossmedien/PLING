import Foundation

/// A reaction or a reply to a story (Instagram story, WhatsApp status) arrives as an ordinary message. The bridges
/// write what it refers to into the first paragraph of `body`, the way mautrix-meta does for Instagram and the
/// MessingNo patch of mautrix-whatsapp does for a status (`bridges/mautrix-whatsapp-status`, docs/STORY-REAKTIONEN.md):
///
///     Reacted 😍 to your story
///
///     😍
///
/// That line is the one marker that reaches the room list, the open chat and the phone's push alike, without reading
/// the raw event. This file turns it into German words; the same file runs in the app and in the notification
/// extension, so list, chat and push say the same (#67).
public enum StoryBezug {
    public enum Art: Equatable, Sendable {
        /// An emoji on the story; `emoji` is what the person picked.
        case reaktion(emoji: String)
        /// A written answer to the story; `text` is the answer without the marker line.
        case antwort(text: String)
    }

    public struct Erkannt: Equatable, Sendable {
        public let art: Art
        /// The story belongs to the signed-in user („deine Story“), not to somebody else.
        public let eigeneStory: Bool
        /// Everything after the marker line, unchanged; the bubble shows it, so no text is lost.
        public let rest: String
    }

    /// The emoji is foreign text: at most this many scalars and visible characters, or it is no reaction at all.
    static let emojiGrenze = 16
    static let emojiZeichen = 2

    /// Recognises the marker paragraph. Nil for every other text, also for a sentence that merely mentions a story.
    public static func erkenne(_ body: String) -> Erkannt? {
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        let (kopf, rest): (Substring, String) = if let trenner = text.range(of: "\n\n") {
            (text[..<trenner.lowerBound], String(text[trenner.upperBound...]))
        } else {
            (Substring(text), "")
        }
        var zeile = kopf.trimmingCharacters(in: .whitespaces)
        if zeile.hasPrefix("You ") { zeile = String(zeile.dropFirst(4)).capitalizedFirst }
        let inhalt = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        for (endung, eigene) in [(" to your story", true), (" to your status", true),
                                 (" to their story", false), (" to their status", false),
                                 (" to a story", false), (" to a status", false)] {
            guard zeile.hasSuffix(endung) else { continue }
            let vorne = String(zeile.dropLast(endung.count))
            if vorne == "Replied" {
                return Erkannt(art: .antwort(text: inhalt), eigeneStory: eigene, rest: inhalt)
            }
            guard vorne == "Reacted" || vorne.hasPrefix("Reacted ") else { return nil }
            let genannt = vorne.dropFirst("Reacted".count).trimmingCharacters(in: .whitespaces)
            let kandidat = genannt.isEmpty ? inhalt : genannt
            // An emoji is short and has no space; anything else is no reaction, nothing is cut to fit.
            guard !kandidat.isEmpty, kandidat.count <= emojiZeichen, kandidat.unicodeScalars.count <= emojiGrenze,
                  !kandidat.contains(where: \.isWhitespace) else { return nil }
            let emoji = Fremdtext.saeubere(kandidat, grenze: emojiGrenze)
            guard !emoji.isEmpty else { return nil }
            return Erkannt(art: .reaktion(emoji: emoji), eigeneStory: eigene, rest: inhalt)
        }
        return nil
    }

    /// The line for a room list and a notification: „Hat mit 😍 auf deine Story reagiert“. A reaction on somebody
    /// else's story is mostly the user's own (sent from the phone) and stands after „Du:“ in the list, so it names no
    /// actor: „Reaktion mit 😍 auf eine Story“.
    public static func vorschau(_ body: String) -> String? {
        erkenne(body).map(vorschau)
    }

    public static func vorschau(_ erkannt: Erkannt) -> String {
        let wessen = erkannt.eigeneStory ? "deine" : "eine"
        switch erkannt.art {
        case .reaktion(let emoji) where erkannt.eigeneStory:
            return "Hat mit \(emoji) auf deine Story reagiert"
        case .reaktion(let emoji):
            return "Reaktion mit \(emoji) auf eine Story"
        case .antwort(let text):
            return text.isEmpty ? "Antwort auf \(wessen) Story" : "Antwort auf \(wessen) Story: \(text)"
        }
    }

    /// The quote line above the bubble in the open chat; the bubble itself shows the emoji or the answer.
    public static func zitat(_ erkannt: Erkannt) -> String {
        let story = erkannt.eigeneStory ? "deine Story" : "eine Story"
        switch erkannt.art {
        case .reaktion: return "Reaktion auf \(story)"
        case .antwort: return "Antwort auf \(story)"
        }
    }

    /// The bubble's text: what follows the marker line (the emoji, or the answer), the emoji when nothing follows.
    public static func text(_ erkannt: Erkannt) -> String {
        guard erkannt.rest.isEmpty else { return erkannt.rest }
        return switch erkannt.art {
        case .reaktion(let emoji): emoji
        case .antwort(let text): text
        }
    }

    /// The story's small picture, when the bridge uploaded one (`org.example.pling.story.thumbnail`, an
    /// `mxc://` URI). Only for a text that is a story reaction or answer (`roh`, the event's own words) and only from
    /// the sender's own server: no other message may put a picture into a notification (review #67).
    public static func vorschaubild(content: [String: Any]?, sender: String?, roh: String?) -> String? {
        let story = content?["org.example.pling.story"] as? [String: Any]
        guard let uri = story?["thumbnail"] as? String, let roh, erkenne(roh) != nil,
              let server = sender?.split(separator: ":", maxSplits: 1).dropFirst().first,
              uri.hasPrefix("mxc://\(server)/") else { return nil }
        return uri
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
