import MNSummary
import SwiftUI

/// Fixed UI words of the overview. They follow the same language as the section titles: the chat's
/// language. A chat in English gets an English title, loading line, help and done button.
enum AppText {
    static func overview(_ language: SummaryLanguage) -> String {
        language.isGerman ? "Überblick" : "Overview"
    }

    static func loading(_ language: SummaryLanguage) -> String {
        language.isGerman ? "Wird zusammengestellt …" : "Putting it together …"
    }

    static func done(_ language: SummaryLanguage) -> String {
        language.isGerman ? "Fertig" : "Done"
    }

    static func help(_ language: SummaryLanguage) -> String {
        language.isGerman ? "Was habe ich verpasst?" : "What did I miss?"
    }
}

/// One overview view for Mac and iPhone. Every displayed line is a literal message; there is no
/// prose and no model text.
struct ChatOverviewContent: View {
    let overview: ChatOverview
    private var language: SummaryLanguage { overview.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            counts
            if !overview.questions.isEmpty {
                section(OverviewText.questions(language: language)) {
                    ForEach(overview.questions) { quote in quoteRow(quote) }
                }
            }
            if overview.nothingSpecial {
                Text(OverviewText.empty(overview.basis, language: language))
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let start = overview.periodStart, let end = overview.periodEnd {
                Text(periodLabel(start: start, end: end))
                    .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if overview.unreadableCount > 0 {
                Text(OverviewText.unreadable(overview.unreadableCount, language: language))
                    .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var counts: some View {
        let parts = overview.counts.map { "\($0.name) \($0.count)" }
        let media = overview.mediaCount > 0
            ? " · " + OverviewText.media(overview.mediaCount, language: language)
            : ""
        let header = OverviewText.header(overview.basis, language: language)
        let line = parts.isEmpty ? header : header + ": " + parts.joined(separator: ", ") + media
        return Text(line)
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.cyan)
            content()
        }
    }

    private func quoteRow(_ quote: OverviewQuote) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(stamp(quote)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            Text(quote.text).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Sender and the full date, not just a clock time: a quote of days ago must not look like today.
    private func stamp(_ quote: OverviewQuote) -> String {
        let name = quote.isOwn ? (language.isGerman ? "Du" : "You") : quote.sender
        return "\(name) · \(fullDate(quote.timestamp))"
    }

    private func fullDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language.isGerman ? "de_DE" : "en_US")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func periodLabel(start: Date, end: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language.isGerman ? "de_DE" : "en_US")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        let suffix = overview.olderMessagesMissing
            ? (language.isGerman ? " · ältere Nachrichten nicht geladen" : " · older messages not loaded")
            : ""
        return (language.isGerman ? "Zeitraum: " : "Period: ")
            + formatter.string(from: start) + " – " + formatter.string(from: end) + suffix
    }
}
