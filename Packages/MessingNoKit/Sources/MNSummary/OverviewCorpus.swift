import Foundation

/// One invented chat from the public corpus, including the output the overview must produce for it.
/// The corpus is the contract: `expect` holds the exact sections, so a run cannot pass by showing
/// nothing.
public struct OverviewCorpusCase: Sendable, Codable, Equatable {
    public struct Message: Sendable, Codable, Equatable {
        public let at: String
        public let sender: String
        public let own: Bool
        public let kind: String
        public let text: String?
        public let detail: String?
        public let mention: Bool?
        public let replyToOwn: Bool?

        public init(at: String, sender: String, own: Bool, kind: String, text: String? = nil,
                    detail: String? = nil, mention: Bool? = nil, replyToOwn: Bool? = nil) {
            self.at = at
            self.sender = sender
            self.own = own
            self.kind = kind
            self.text = text
            self.detail = detail
            self.mention = mention
            self.replyToOwn = replyToOwn
        }
    }

    public struct Count: Sendable, Codable, Equatable {
        public let name: String
        public let count: Int
        public init(name: String, count: Int) { self.name = name; self.count = count }
    }

    public struct Expect: Sendable, Codable, Equatable {
        public let counts: [Count]?
        public let mediaCount: Int?
        public let unreadableCount: Int?
        public let questions: [String]?
        public let nothingSpecial: Bool?

        public init(counts: [Count]? = nil, mediaCount: Int? = nil, unreadableCount: Int? = nil,
                    questions: [String]? = nil, nothingSpecial: Bool? = nil) {
            self.counts = counts
            self.mediaCount = mediaCount
            self.unreadableCount = unreadableCount
            self.questions = questions
            self.nothingSpecial = nothingSpecial
        }
    }

    public let id: String
    public let title: String
    public let chatName: String
    public let isGroup: Bool
    public let language: SummaryLanguage
    public let now: String
    public let timeZone: String
    public let participants: [String]
    public let ownNames: [String]?
    public let unreadableCount: Int?
    public let olderMessagesMissing: Bool?
    public let sinceLastRead: String?
    public let messages: [Message]
    public let expect: Expect

    private enum CodingKeys: String, CodingKey {
        case id, title, chatName, isGroup, language, now, timeZone, participants, ownNames,
             unreadableCount, olderMessagesMissing, sinceLastRead, messages, expect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        chatName = try c.decode(String.self, forKey: .chatName)
        isGroup = try c.decode(Bool.self, forKey: .isGroup)
        language = try c.decode(SummaryLanguage.self, forKey: .language)
        now = try c.decode(String.self, forKey: .now)
        timeZone = try c.decode(String.self, forKey: .timeZone)
        participants = try c.decode([String].self, forKey: .participants)
        ownNames = try c.decodeIfPresent([String].self, forKey: .ownNames)
        unreadableCount = try c.decodeIfPresent(Int.self, forKey: .unreadableCount)
        olderMessagesMissing = try c.decodeIfPresent(Bool.self, forKey: .olderMessagesMissing)
        sinceLastRead = try c.decodeIfPresent(String.self, forKey: .sinceLastRead)
        messages = try c.decode([Message].self, forKey: .messages)
        expect = try c.decodeIfPresent(Expect.self, forKey: .expect) ?? Expect()
    }

    public init(id: String, title: String, chatName: String, isGroup: Bool, language: SummaryLanguage,
                now: String, timeZone: String, participants: [String], ownNames: [String]? = nil,
                unreadableCount: Int? = nil, olderMessagesMissing: Bool? = nil, sinceLastRead: String? = nil,
                messages: [Message], expect: Expect = Expect()) {
        self.id = id
        self.title = title
        self.chatName = chatName
        self.isGroup = isGroup
        self.language = language
        self.now = now
        self.timeZone = timeZone
        self.participants = participants
        self.ownNames = ownNames
        self.unreadableCount = unreadableCount
        self.olderMessagesMissing = olderMessagesMissing
        self.sinceLastRead = sinceLastRead
        self.messages = messages
        self.expect = expect
    }
}

public enum OverviewCorpus {
    public enum LoadError: Error, LocalizedError {
        case unknownField(String)
        public var errorDescription: String? {
            if case .unknownField(let path) = self { return "Unbekanntes Korpusfeld: \(path)" }
            return nil
        }
    }

    public static func load(from url: URL) throws -> [OverviewCorpusCase] {
        let data = try Data(contentsOf: url)
        if let object = try? JSONSerialization.jsonObject(with: data) {
            try validate(object)
        }
        return try JSONDecoder().decode([OverviewCorpusCase].self, from: data)
    }

    static func validate(_ object: Any) throws {
        guard let cases = object as? [[String: Any]] else { throw LoadError.unknownField("Wurzel") }
        let caseKeys: Set<String> = ["id", "title", "chatName", "isGroup", "language", "now", "timeZone",
                                     "participants", "ownNames", "unreadableCount", "olderMessagesMissing",
                                     "sinceLastRead", "messages", "expect"]
        let messageKeys: Set<String> = ["at", "sender", "own", "kind", "text", "detail", "mention", "replyToOwn"]
        let expectKeys: Set<String> = ["counts", "mediaCount", "unreadableCount", "questions", "nothingSpecial"]
        let countKeys: Set<String> = ["name", "count"]
        for (index, item) in cases.enumerated() {
            try check(item, allowed: caseKeys, path: "[\(index)]")
            for (m, message) in (item["messages"] as? [[String: Any]] ?? []).enumerated() {
                try check(message, allowed: messageKeys, path: "[\(index)].messages[\(m)]")
            }
            guard let expect = item["expect"] as? [String: Any] else { continue }
            try check(expect, allowed: expectKeys, path: "[\(index)].expect")
            for (c, count) in (expect["counts"] as? [[String: Any]] ?? []).enumerated() {
                try check(count, allowed: countKeys, path: "[\(index)].expect.counts[\(c)]")
            }
        }
    }

    static func check(_ item: [String: Any], allowed: Set<String>, path: String) throws {
        for key in item.keys where !allowed.contains(key) {
            throw LoadError.unknownField("\(path).\(key)")
        }
    }

    /// Mirrors `OverviewSnapshotBuilder.chat`: unreadable events are counted, not shown; redacted
    /// events are dropped.
    public static func chat(for item: OverviewCorpusCase) -> SummaryChat {
        let timeZone = TimeZone(identifier: item.timeZone) ?? .current
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
        let now = formatter.date(from: item.now) ?? Date(timeIntervalSince1970: 1_700_000_000)
        let since = item.sinceLastRead.flatMap(formatter.date(from:))
        var unreadable = item.unreadableCount ?? 0
        var messages: [SummaryMessage] = []
        for message in item.messages {
            let kind: SummaryMessageKind
            switch message.kind {
            case "text": kind = .text
            case "emote": kind = .emote
            case "image": kind = .image
            case "video": kind = .video
            case "audio": kind = .audio(seconds: message.detail.flatMap(Double.init))
            case "file": kind = .file(name: message.detail)
            case "location": kind = .location
            case "sticker": kind = .sticker
            case "system": kind = .system
            case "undecryptable": kind = .undecryptable
            case "redacted": kind = .redacted
            default: kind = .other(message.kind)
            }
            if kind == .undecryptable { unreadable += 1; continue }
            if kind == .redacted { continue }
            let date = formatter.date(from: message.at) ?? now
            messages.append(SummaryMessage(
                id: "\(item.id)-\(message.at)-\(message.sender)", timestamp: date, sender: message.sender,
                isOwn: message.own, text: message.text ?? "", kind: kind,
                mentionsOwnUser: message.mention ?? false, replyToOwn: message.replyToOwn ?? false))
        }
        return SummaryChat(name: item.chatName, isGroup: item.isGroup, participants: item.participants,
                           messages: messages, now: now, timeZone: timeZone, unreadableCount: unreadable,
                           olderMessagesMissing: item.olderMessagesMissing ?? false,
                           sinceLastRead: since, ownNames: item.ownNames ?? [])
    }

    /// Differences between the expected and the actual overview, one short line each. Empty means
    /// the case matches exactly.
    public static func differences(_ overview: ChatOverview, expect: OverviewCorpusCase.Expect) -> [String] {
        var result: [String] = []

        if let expected = expect.nothingSpecial, overview.nothingSpecial != expected {
            result.append("nichts: erwartet \(expected), erhalten \(overview.nothingSpecial)")
        }
        if let expected = expect.mediaCount, overview.mediaCount != expected {
            result.append("medien: erwartet \(expected), erhalten \(overview.mediaCount)")
        }
        if let expected = expect.unreadableCount, overview.unreadableCount != expected {
            result.append("unlesbar: erwartet \(expected), erhalten \(overview.unreadableCount)")
        }
        if let expected = expect.counts {
            let actual = overview.counts.map { OverviewCorpusCase.Count(name: $0.name, count: $0.count) }
            if actual != expected { result.append("zählung: erwartet \(names(expected)), erhalten \(names(actual))") }
        }
        if let expected = expect.questions {
            let actual = overview.questions.map(\.text)
            if actual != expected { result.append("fragen: erwartet \(expected), erhalten \(actual)") }
        }
        return result
    }

    private static func names(_ counts: [OverviewCorpusCase.Count]) -> String {
        counts.map { "\($0.name)=\($0.count)" }.joined(separator: ",")
    }
}
