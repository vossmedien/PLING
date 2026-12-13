import Foundation

/// The fixed wording of the overview. Section titles and the header follow the chat's language, and
/// every count carries the right singular; the header never claims a read state the chat lacks.
public enum OverviewText {
    public static func header(_ basis: OverviewBasis, language: SummaryLanguage) -> String {
        switch (basis, language.isGerman) {
        case (.sinceLastRead, true): return "Seit dem letzten Lesen"
        case (.sinceLastRead, false): return "Since your last read"
        case (.lastMessages(0), true): return "Noch keine Nachrichten"
        case (.lastMessages(0), false): return "No messages yet"
        case (.lastMessages(1), true): return "In der letzten Nachricht"
        case (.lastMessages(1), false): return "In the last message"
        case (.lastMessages(let count), true): return "In den letzten \(count) Nachrichten"
        case (.lastMessages(let count), false): return "In the last \(count) messages"
        }
    }

    public static func empty(_ basis: OverviewBasis, language: SummaryLanguage) -> String {
        switch (basis, language.isGerman) {
        case (.sinceLastRead, true): return "Nichts Besonderes seit dem letzten Lesen"
        case (.sinceLastRead, false): return "Nothing special since your last read"
        case (.lastMessages(0), true): return "Noch keine Nachrichten"
        case (.lastMessages(0), false): return "No messages yet"
        case (.lastMessages(1), true): return "Nichts Besonderes in der letzten Nachricht"
        case (.lastMessages(1), false): return "Nothing special in the last message"
        case (.lastMessages(let count), true): return "Nichts Besonderes in den letzten \(count) Nachrichten"
        case (.lastMessages(let count), false): return "Nothing special in the last \(count) messages"
        }
    }

    public static func questions(language: SummaryLanguage) -> String {
        language.isGerman ? "Fragen" : "Questions"
    }

    public static func media(_ count: Int, language: SummaryLanguage) -> String {
        if language.isGerman { return count == 1 ? "1 Medium" : "\(count) Medien" }
        return count == 1 ? "1 media item" : "\(count) media"
    }

    public static func unreadable(_ count: Int, language: SummaryLanguage) -> String {
        if language.isGerman { return count == 1 ? "1 Nachricht nicht lesbar" : "\(count) Nachrichten nicht lesbar" }
        return count == 1 ? "1 message unreadable" : "\(count) messages unreadable"
    }
}
