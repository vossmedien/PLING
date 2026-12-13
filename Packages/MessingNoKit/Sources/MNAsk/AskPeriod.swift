import Foundation

/// The time window a question reads. It is always shown above the answer, because an answer without its window
/// would pretend to cover everything.
public struct AskPeriod: Equatable, Sendable, Codable {
    public enum Kind: String, Equatable, Sendable, Codable {
        case lastSevenDays
        case today
        case yesterday
        case sinceYesterday
        case tomorrow
        case dayAfterTomorrow
        case currentWeek
        case nextWeek
        case weekend
        case lastWeek
        case sinceWeekday
        case nextWeekday
        case lastMonth
    }

    public var start: Date
    public var end: Date
    /// German label for the answer header, e.g. „seit gestern 00:00“.
    public var title: String
    public var kind: Kind
    /// A question about a future day reads back, because appointments are agreed earlier.
    public var readsBackDays: Int
    /// The moment the window was computed for: the clock that read „morgen“ also decides `isFuture`. The wall clock
    /// plays no part, so a window keeps its meaning after midnight and a test can run on a fixed day.
    public var askedAt: Date

    public init(start: Date, end: Date, title: String, kind: Kind, readsBackDays: Int = 0,
                askedAt: Date = Date()) {
        self.start = start
        self.end = end
        self.title = title
        self.kind = kind
        self.readsBackDays = readsBackDays
        self.askedAt = askedAt
    }

    public var isFuture: Bool {
        end > askedAt && (kind == .tomorrow || kind == .dayAfterTomorrow || kind == .nextWeekday)
    }

    public func contains(_ date: Date) -> Bool { date >= start && date <= end }

    public var dayCount: Int {
        let days = Calendar(identifier: .gregorian).dateComponents([.day], from: start, to: end).day ?? 0
        return max(1, days)
    }
}

/// German time words to a window. Code only: no model decides what „gestern“ means, and the window is shown.
public enum AskPeriodParser {
    /// Monday first, German locale, current time zone.
    public static var germanCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "de_DE")
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }

    private static let weekdays = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]
    private static let months = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august",
                                 "september", "oktober", "november", "dezember"]

    public static func parse(_ question: String, now: Date = Date(), calendar: Calendar = germanCalendar) -> AskPeriod {
        let text = question.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
        let dayStart = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: dayStart) ?? dayStart
        }
        func endOfDay(_ date: Date) -> Date {
            (calendar.date(byAdding: .day, value: 1, to: date) ?? date).addingTimeInterval(-1)
        }
        func weekStart(_ date: Date) -> Date {
            let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
            let sinceMonday = (weekday + 5) % 7
            return calendar.date(byAdding: .day, value: -sinceMonday, to: calendar.startOfDay(for: date)) ?? date
        }
        /// Every window remembers the clock that read it, so `isFuture` never consults the wall clock.
        func window(_ start: Date, _ end: Date, _ title: String, _ kind: AskPeriod.Kind,
                    readsBackDays: Int = 0) -> AskPeriod {
            AskPeriod(start: start, end: end, title: title, kind: kind, readsBackDays: readsBackDays, askedAt: now)
        }

        if text.contains("übermorgen") {
            let target = day(2)
            return window(day(-14), endOfDay(target), "Übermorgen, liest 14 Tage zurück",
                          .dayAfterTomorrow, readsBackDays: 14)
        }
        if text.contains("morgen"), !text.contains("vormittag") {
            let target = day(1)
            return window(day(-14), endOfDay(target), "Morgen, liest 14 Tage zurück", .tomorrow, readsBackDays: 14)
        }
        if text.contains("vorgestern") {
            let target = day(-2)
            return window(target, endOfDay(target), "vorgestern", .yesterday)
        }
        if text.contains("gestern") {
            if text.contains("seit") {
                return window(day(-1), now, "seit gestern 00:00", .sinceYesterday)
            }
            let target = day(-1)
            return window(target, endOfDay(target), "gestern", .yesterday)
        }
        if text.contains("heute") {
            return window(dayStart, now, "heute", .today)
        }
        if text.contains("letzte woche") || text.contains("vergangene woche") {
            let thisMonday = weekStart(now)
            let lastMonday = calendar.date(byAdding: .day, value: -7, to: thisMonday) ?? thisMonday
            return window(lastMonday, thisMonday.addingTimeInterval(-1), "letzte Woche", .lastWeek)
        }
        if text.contains("nächste woche") || text.contains("naechste woche") || text.contains("nachste woche") {
            let thisMonday = weekStart(now)
            let nextMonday = calendar.date(byAdding: .day, value: 7, to: thisMonday) ?? thisMonday
            let nextSunday = calendar.date(byAdding: .day, value: 6, to: nextMonday) ?? nextMonday
            return window(nextMonday, endOfDay(nextSunday), "nächste Woche", .nextWeek)
        }
        if text.contains("diese woche") || text.contains("aktuelle woche") {
            return window(weekStart(now), now, "diese Woche", .currentWeek)
        }
        // „Am Wochenende“ is the Saturday and Sunday of this week; from Monday to Friday it lies ahead, so the
        // question reads back like „morgen“ (appointments are agreed earlier).
        if text.contains("wochenende") {
            let monday = weekStart(now)
            let saturday = calendar.date(byAdding: .day, value: 5, to: monday) ?? monday
            let sunday = calendar.date(byAdding: .day, value: 6, to: monday) ?? saturday
            let today = calendar.startOfDay(for: now)
            // `today` can never lie after this week's Sunday, so the branch is the weekend of this week.
            let back = today < saturday ? 14 : 0
            let title = back > 0 ? "am Wochenende, liest 14 Tage zurück" : "am Wochenende"
            return window(calendar.date(byAdding: .day, value: -back, to: saturday) ?? saturday,
                          endOfDay(sunday), title, .weekend, readsBackDays: back)
        }
        if text.contains("letzten 7 tage") || text.contains("letzte 7 tage") || text.contains("letzte sieben tage")
            || text.contains("letzten sieben tage") || text.contains("eine woche") {
            return window(now.addingTimeInterval(-7 * 86_400), now, "letzte 7 Tage", .lastSevenDays)
        }
        if text.contains("letzten monat") || text.contains("letzter monat") {
            let startOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? dayStart
            let previous = calendar.date(byAdding: .month, value: -1, to: startOfMonth) ?? startOfMonth
            return window(previous, startOfMonth.addingTimeInterval(-1), "letzten Monat", .lastMonth)
        }

        // „seit montag“ reads from that day; „am montag“ about the next one and reads back, like „morgen“.
        for (index, name) in weekdays.enumerated() where text.contains(name) {
            let targetWeekday = index + 2 // Monday = 2 in `Calendar`'s numbering
            let current = calendar.component(.weekday, from: now)
            var offset = targetWeekday - current
            if text.contains("seit") || text.contains("ab ") {
                if offset > 0 { offset -= 7 }
                let start = calendar.date(byAdding: .day, value: offset, to: dayStart) ?? dayStart
                return window(start, now, "seit \(capitalized(name))", .sinceWeekday)
            }
            if offset < 0 { offset += 7 }
            let target = calendar.date(byAdding: .day, value: offset, to: dayStart) ?? dayStart
            if offset == 0 {
                return window(target, now, "heute", .today)
            }
            return window(day(-14), endOfDay(target), "\(capitalized(name)), liest 14 Tage zurück",
                          .nextWeekday, readsBackDays: 14)
        }

        return window(now.addingTimeInterval(-7 * 86_400), now, "letzte 7 Tage", .lastSevenDays)
    }

    private static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst()
    }
}
