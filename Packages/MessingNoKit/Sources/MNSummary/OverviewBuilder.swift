import Foundation

/// Pure code overview. It never calls a model and never paraphrases: every displayed line is the
/// original message text. The chat only shows a header and the unanswered questions, so there is
/// nothing to interpret.
///
/// Deliberately no injection filter: no model reads this path, and the overview only quotes
/// messages the user already sees word for word. A filter would protect nothing but throw away real
/// messages such as "Bickel", "Transfer" or "Modell".
public struct OverviewBuilder: Sendable {
    public init() {}

    public func build(_ chat: SummaryChat) -> ChatOverview {
        let all = chat.usableMessages.sorted { $0.timestamp < $1.timestamp }
        let window = chat.since.sorted { $0.timestamp < $1.timestamp }
        guard !window.isEmpty else { return .nothing(chat) }

        let questions = OverviewRules.questions(in: window, chat: chat)
        return ChatOverview(language: chat.language, basis: chat.overviewBasis,
                            counts: OverviewRules.counts(window, language: chat.language),
                            mediaCount: window.filter { $0.kind.isMedia }.count,
                            unreadableCount: chat.unreadableCount, questions: questions,
                            nothingSpecial: questions.isEmpty, periodStart: window.first?.timestamp,
                            periodEnd: window.last?.timestamp, olderMessagesMissing: chat.olderMessagesMissing)
    }
}

public enum OverviewRules {
    /// Sender counts, complete and unfiltered: a name is shown as it arrives.
    public static func counts(_ messages: [SummaryMessage], language: SummaryLanguage) -> [OverviewCount] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for message in messages {
            let name = message.isOwn ? (language.isGerman ? "Du" : "You") : message.sender
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return order.map { OverviewCount(name: $0, count: counts[$0] ?? 0) }
    }

    /// Incoming messages with a question mark that the user has not answered yet. In a group only a
    /// mention of the user or a reply to one of their messages counts; a plain "du" is not evidence.
    public static func questions(in messages: [SummaryMessage], chat: SummaryChat) -> [OverviewQuote] {
        let lastOwn = messages.last(where: { $0.isOwn })?.timestamp
        var result: [OverviewQuote] = []
        for message in messages where !message.isOwn {
            guard message.text.contains("?") else { continue }
            if let lastOwn, lastOwn > message.timestamp { continue }
            if chat.isGroup, !mentions(message, chat: chat), !message.replyToOwn { continue }
            result.append(OverviewQuote(message: message))
        }
        return result.sorted { $0.timestamp > $1.timestamp }
    }

    /// The user's display name as a whole word — a bridge mention ("@Marcel") splits into that word.
    static func mentions(_ message: SummaryMessage, chat: SummaryChat) -> Bool {
        guard !message.mentionsOwnUser else { return true }
        let words = Set(message.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        for name in chat.ownNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard trimmed.count >= 2 else { continue }
            if trimmed.contains(" ") {
                if message.text.lowercased().contains(trimmed) { return true }
            } else if words.contains(trimmed) {
                return true
            }
        }
        return false
    }
}
