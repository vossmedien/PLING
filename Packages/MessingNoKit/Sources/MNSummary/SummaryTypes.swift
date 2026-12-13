import Foundation
import NaturalLanguage

/// Language of a chat; only used for the local UI labels, never for a model.
public struct SummaryLanguage: Sendable, Hashable, Codable {
    public let code: String
    public let displayName: String

    public init(code: String) {
        let normalised = code.lowercased().split(separator: "-").first.map(String.init) ?? code.lowercased()
        self.code = normalised
        self.displayName = Locale(identifier: "de_DE").localizedString(forLanguageCode: normalised)
            ?? Locale(identifier: "en_US").localizedString(forLanguageCode: normalised)
            ?? normalised
    }

    public static let german = SummaryLanguage(code: "de")
    public static let english = SummaryLanguage(code: "en")
    public var isGerman: Bool { code == "de" }
    public var isEnglish: Bool { code == "en" }

    public init(from decoder: Decoder) throws {
        self.init(code: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }

    public static func detect(in texts: [String], fallback: SummaryLanguage = .german) -> SummaryLanguage {
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let device = SummaryLanguage(code: Locale.current.language.languageCode?.identifier ?? "de")
        guard joined.count >= 12 else { return device }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(joined)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2).sorted { $0.value > $1.value }
        if let top = hypotheses.first {
            if top.value < 0.55 { return device }
            if hypotheses.count > 1, hypotheses[1].value > 0.35 {
                let (german, english) = markers(joined)
                if german > english { return .german }
                if english > german { return .english }
                return device
            }
            return SummaryLanguage(code: top.key.rawValue)
        }
        let (german, english) = markers(joined)
        if german == 0 && english == 0 { return device }
        return english > german ? .english : .german
    }

    static func markers(_ text: String) -> (german: Int, english: Int) {
        let lower = " " + text.lowercased() + " "
        let de = [" und ", " ich ", " du ", " nicht ", " ist ", " wir ", " das ", " mit ", " für ", " uhr ",
                  " termin ", " morgen ", " heute ", " bitte ", " danke ", " hast ", " habe ", " kommt "]
            .reduce(0) { $0 + lower.components(separatedBy: $1).count - 1 }
        let en = [" the ", " and ", " you ", " i ", " we ", " is ", " not ", " to ", " for ", " with ",
                  " tomorrow ", " today ", " please ", " thanks ", " meeting ", " will ", " can "]
            .reduce(0) { $0 + lower.components(separatedBy: $1).count - 1 }
        return (de, en)
    }
}

public enum SummaryMessageKind: Sendable, Equatable {
    case text, emote, image, video, audio(seconds: TimeInterval?), file(name: String?),
         location, sticker, system, undecryptable, redacted, other(String)

    public var isMedia: Bool {
        switch self {
        case .image, .video, .audio, .file, .location, .sticker: true
        default: false
        }
    }
}

public struct SummaryMessage: Identifiable, Sendable, Equatable {
    public let id: String
    public let timestamp: Date
    public let sender: String
    public let isOwn: Bool
    public let text: String
    public let kind: SummaryMessageKind
    public let replyTo: String?
    public let reactions: [String]
    /// The event carries a Matrix mention of the signed-in user.
    public let mentionsOwnUser: Bool
    /// The message replies to one of the user's own messages.
    public let replyToOwn: Bool

    public init(id: String, timestamp: Date, sender: String, isOwn: Bool, text: String = "",
                kind: SummaryMessageKind = .text, replyTo: String? = nil, reactions: [String] = [],
                mentionsOwnUser: Bool = false, replyToOwn: Bool = false) {
        self.id = id
        self.timestamp = timestamp
        self.sender = sender
        self.isOwn = isOwn
        self.text = text
        self.kind = kind
        self.replyTo = replyTo
        self.reactions = reactions
        self.mentionsOwnUser = mentionsOwnUser
        self.replyToOwn = replyToOwn
    }

    public var isUsable: Bool {
        switch kind {
        case .text, .emote: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .image, .video, .audio, .file, .location, .sticker: return true
        case .system, .undecryptable, .redacted, .other: return false
        }
    }
}

public struct SummaryChat: Sendable, Equatable {
    public let name: String
    public let isGroup: Bool
    public let participants: [String]
    public let messages: [SummaryMessage]
    public let now: Date
    public let timeZone: TimeZone
    public let unreadableCount: Int
    public let olderMessagesMissing: Bool
    /// Messages before this point are read; the overview counts and questions start here.
    public let sinceLastRead: Date?
    /// Names the user is addressed by in this chat (their display name, the Matrix local part).
    /// A group question counts as a question to the user when it contains one of them as a whole word.
    public let ownNames: [String]

    public init(name: String, isGroup: Bool, participants: [String], messages: [SummaryMessage],
                now: Date = Date(), timeZone: TimeZone = .current, unreadableCount: Int = 0,
                olderMessagesMissing: Bool = false, sinceLastRead: Date? = nil,
                ownNames: [String] = []) {
        self.name = name
        self.isGroup = isGroup
        self.participants = participants
        self.messages = messages
        self.now = now
        self.timeZone = timeZone
        self.unreadableCount = unreadableCount
        self.olderMessagesMissing = olderMessagesMissing
        self.sinceLastRead = sinceLastRead
        self.ownNames = ownNames
    }

    public var language: SummaryLanguage {
        SummaryLanguage.detect(in: messages.filter(\.isUsable).map(\.text), fallback: .german)
    }

    public var usableMessages: [SummaryMessage] { messages.filter(\.isUsable) }

    public var since: [SummaryMessage] {
        guard let sinceLastRead else { return usableMessages }
        return usableMessages.filter { $0.timestamp > sinceLastRead }
    }

    /// What the header may claim: the real read marker, otherwise the number of loaded messages.
    public var overviewBasis: OverviewBasis {
        if let sinceLastRead { return .sinceLastRead(sinceLastRead) }
        return .lastMessages(usableMessages.count)
    }

    public var numberedMessages: [(number: Int, message: SummaryMessage)] {
        usableMessages.sorted { $0.timestamp < $1.timestamp }.enumerated().map { ($0.offset + 1, $0.element) }
    }
}

/// One literal place in the chat. The overview never paraphrases it.
public struct OverviewQuote: Identifiable, Sendable, Equatable {
    public let id: String
    public let sender: String
    public let timestamp: Date
    public let text: String
    public let isOwn: Bool

    public init(message: SummaryMessage) {
        self.id = message.id
        self.sender = message.isOwn ? "" : message.sender
        self.timestamp = message.timestamp
        self.text = message.text
        self.isOwn = message.isOwn
    }
}

public struct OverviewCount: Identifiable, Sendable, Equatable {
    public let name: String
    public let count: Int
    public var id: String { name }
    public init(name: String, count: Int) { self.name = name; self.count = count }
}

/// What the header counts: everything since the real read marker, or all loaded messages when the
/// chat has none. The wording in the UI follows this, so it never claims a read state it lacks.
public enum OverviewBasis: Sendable, Equatable {
    case sinceLastRead(Date)
    case lastMessages(Int)

    public var messageCount: Int {
        if case .lastMessages(let count) = self { return count }
        return 0
    }
}

public struct ChatOverview: Sendable, Equatable {
    public let language: SummaryLanguage
    public let basis: OverviewBasis
    public let counts: [OverviewCount]
    public let mediaCount: Int
    public let unreadableCount: Int
    public let questions: [OverviewQuote]
    public let nothingSpecial: Bool
    public let periodStart: Date?
    public let periodEnd: Date?
    public let olderMessagesMissing: Bool

    public init(language: SummaryLanguage, basis: OverviewBasis, counts: [OverviewCount], mediaCount: Int,
                unreadableCount: Int, questions: [OverviewQuote],
                nothingSpecial: Bool, periodStart: Date?, periodEnd: Date?, olderMessagesMissing: Bool) {
        self.language = language
        self.basis = basis
        self.counts = counts
        self.mediaCount = mediaCount
        self.unreadableCount = unreadableCount
        self.questions = questions
        self.nothingSpecial = nothingSpecial
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.olderMessagesMissing = olderMessagesMissing
    }

    public static func nothing(_ chat: SummaryChat) -> ChatOverview {
        ChatOverview(language: chat.language, basis: chat.overviewBasis, counts: [], mediaCount: 0,
                     unreadableCount: chat.unreadableCount, questions: [], nothingSpecial: true,
                     periodStart: chat.since.map(\.timestamp).min(), periodEnd: chat.since.map(\.timestamp).max(),
                     olderMessagesMissing: chat.olderMessagesMissing)
    }
}
