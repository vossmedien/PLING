import Foundation

/// One message as the assistant sees it after the silent read path and the rules. `body` is still untrusted.
public struct AskMessage: Equatable, Sendable, Identifiable {
    public var id: String { eventID }
    public var eventID: String
    public var roomID: String
    public var roomName: String
    /// Service key (`whatsapp`, `slack`, …) right from the read path; only metadata, never content.
    public var network: String
    public var senderName: String
    public var timestamp: Date
    public var body: String
    public var isOwn: Bool
    /// A voice message whose text came from on-device transcription (F3).
    public var isTranscript: Bool

    public init(eventID: String, roomID: String, roomName: String, senderName: String, timestamp: Date,
                body: String, isOwn: Bool, isTranscript: Bool = false, network: String = "") {
        self.eventID = eventID
        self.roomID = roomID
        self.roomName = roomName
        self.network = network
        self.senderName = senderName
        self.timestamp = timestamp
        self.body = body
        self.isOwn = isOwn
        self.isTranscript = isTranscript
    }
}

public struct AskLine: Equatable, Sendable, Identifiable {
    public var id: String { eventID }
    public var eventID: String
    public var timestamp: Date
    public var senderName: String
    public var body: String
    public var isOwn: Bool
    public var isTranscript: Bool

    public init(eventID: String, timestamp: Date, senderName: String, body: String, isOwn: Bool, isTranscript: Bool = false) {
        self.eventID = eventID
        self.timestamp = timestamp
        self.senderName = senderName
        self.body = body
        self.isOwn = isOwn
        self.isTranscript = isTranscript
    }
}

/// Ten lines at most, never across rooms. The excerpt is the evidence; the model's text is only an aid.
public struct AskSection: Equatable, Sendable, Identifiable {
    public var id: String
    public var roomID: String
    public var roomName: String
    /// The service key of the silent read path, for the source chip's glyph and the prompt's metadata.
    public var network: String
    public var lines: [AskLine]
    /// The newest matching line: the jump target. Lines the prefilter only added as neighbours are not in here.
    public var primaryEventID: String
    public var matchedEventIDs: [String]
    /// Random mark for this section. Fixed separators could be closed by a crafted message; this one cannot.
    public var fence: String
    public var newest: Date { lines.map(\.timestamp).max() ?? .distantPast }

    public init(id: String, roomID: String, roomName: String, lines: [AskLine], primaryEventID: String,
                matchedEventIDs: [String], fence: String = AskSection.randomFence(), network: String = "") {
        self.id = id
        self.roomID = roomID
        self.roomName = roomName
        self.network = network
        self.lines = lines
        self.primaryEventID = primaryEventID
        self.matchedEventIDs = matchedEventIDs
        self.fence = fence
    }

    public static func randomFence() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }

    public var networkLabel: String { network.isEmpty ? "Chat" : network }

    /// The shortened excerpt for the one answer call: the newest lines, each clipped, with chat, person and time.
    /// Everything the model needs to write a covered sentence, and nothing else.
    public func trimmedPrompt(includingEventIDs: Bool = false) -> String {
        let chosen = lines.suffix(AskAnswerPrompt.maximumLinesPerSection)
        return chosen.map { line in
            let stamp = line.timestamp.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                .hour().minute().locale(Locale(identifier: "de_DE")))
            let text = line.body.replacingOccurrences(of: "\n", with: " ⏎ ")
            let clipped = text.count <= AskAnswerPrompt.maximumCharactersPerLine
                ? text : String(text.prefix(AskAnswerPrompt.maximumCharactersPerLine)) + " …"
            let event = includingEventIDs ? " [event:\(line.eventID)]" : ""
            return "[\(stamp)] \(line.senderName)\(event): \(clipped)"
        }.joined(separator: "\n")
    }

    /// The prompt text for one section. Every line carries sender and time; the model must not invent line numbers.
    /// Line breaks inside a message become „ ⏎ “ so foreign text cannot start a line that looks like model output.
    public var prompt: String {
        let body = lines.map { line in
            let stamp = line.timestamp.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "de_DE")))
            let text = line.body.replacingOccurrences(of: "\n", with: " ⏎ ")
            return "\(stamp) \(line.senderName): \(text)"
        }.joined(separator: "\n")
        return "<<<\(fence)\n\(body)\n\(fence)>>>"
    }
}

/// The prefilter from `docs/MCP-PLAN.md` §10.3, steps 4 and 5. All of it is code; the model only reads.
public enum AskPrefilter {
    /// Words that say nothing about the topic. They would match nearly every message.
    public static let stopwords: Set<String> = [
        "aber", "alle", "allem", "allen", "aller", "alles", "als", "also", "am", "an", "andere", "auch", "auf",
        "aus", "bei", "beim", "bin", "bis", "bist", "da", "damit", "dann", "das", "dass", "dein", "dem", "den",
        "denn", "der", "des", "die", "dies", "diese", "diesem", "diesen", "dieser", "doch", "dort", "du", "durch",
        "ein", "eine", "einem", "einen", "einer", "eines", "er", "es", "etwas", "für", "hat", "hatte", "habe",
        "haben", "hast", "heute", "hier", "hin", "ich", "ihm", "ihn", "ihr", "im", "in", "ist", "ja", "kann",
        "kein", "können", "mal", "man", "mein", "mich", "mir", "mit", "muss", "nach", "nicht", "noch", "nun",
        "nur", "ob", "oder", "ohne", "schon", "seit", "sein", "sich", "sie", "sind", "so", "soll", "über", "um",
        "und", "uns", "unser", "vom", "von", "vor", "war", "was", "wenn", "wer", "wie", "wieder", "wir", "wo",
        "wurde", "zu", "zum", "zur", "zwischen", "bitte", "zeig", "zeige", "sage", "sag", "gibt", "gerade",
        // Question words. Without them „Mit wem?“ would become a keyword search for „wem“.
        "wem", "wen", "wessen", "wann", "warum", "wohin", "woher", "welche", "welcher", "welches", "welchen",
        "welchem", "nochmal", "genau", "dazu", "damit", "dort", "sonst",
    ]

    /// The words a question really asks about. Two characters are too short to mean something.
    public static func terms(in question: String) -> [String] {
        let cleaned = question.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "äöüß")).inverted)
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        return cleaned.filter { word in
            guard word.count >= 3, !stopwords.contains(word), !seen.contains(word) else { return false }
            seen.insert(word)
            return true
        }
    }

    /// „Was habe ich verpasst?“ means: what arrived, not what is unread (the SDK counter is not that).
    public static func asksForMissed(_ question: String) -> Bool {
        let text = question.lowercased()
        return text.contains("verpasst") || text.contains("verpasste") || text.contains("neu seit")
            || text.contains("eingegangen")
    }

    public static func mentionsAppointment(_ question: String) -> Bool {
        let text = question.lowercased()
        return ["termin", "ausgemacht", "abgemacht", "vereinbart", "treffen", "morgen", "übermorgen", "heute",
                "gestern", "woche", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag",
                "sonntag", "uhr", "wann"].contains { text.contains($0) }
    }

    // MARK: Dates in a message

    private static let weekdayNames = ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]
    private static let monthNames = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august",
                                     "september", "oktober", "november", "dezember"]

    /// German time words in a message, read from the message's own day (a message saying „morgen“ on Monday means
    /// Tuesday, not tomorrow). Number-only dates count as the next such day from the message.
    public static func dateMentions(in body: String, reference: Date, calendar: Calendar = AskPeriodParser.germanCalendar) -> [Date] {
        let text = body.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
        let dayStart = calendar.startOfDay(for: reference)
        var dates: [Date] = []
        let relative: [(String, Int)] = [("übermorgen", 2), ("vorgestern", -2), ("morgen", 1), ("gestern", -1), ("heute", 0)]
        for (word, offset) in relative where text.contains(word) {
            if let date = calendar.date(byAdding: .day, value: offset, to: dayStart), !dates.contains(date) {
                dates.append(date)
            }
        }
        for (index, name) in weekdayNames.enumerated() where text.contains(name) {
            let target = index + 2
            let current = calendar.component(.weekday, from: reference)
            var offset = target - current
            if offset < 0 { offset += 7 }
            if let date = calendar.date(byAdding: .day, value: offset, to: dayStart), !dates.contains(date) {
                dates.append(date)
            }
        }
        for (index, name) in monthNames.enumerated() where text.contains(name) {
            // „3. November“ and „3 November“.
            let pattern = "\\b(\\d{1,2})\\.?\\s*" + name
            if let day = firstMatch(pattern, in: text, group: 1).flatMap(Int.init) {
                var components = calendar.dateComponents([.year], from: reference)
                components.month = index + 1
                components.day = day
                if let date = calendar.date(from: components) {
                    let adjusted = date < dayStart ? calendar.date(byAdding: .year, value: 1, to: date) ?? date : date
                    dates.append(adjusted)
                }
            }
        }
        if let match = firstMatch("\\b(\\d{1,2})\\.(\\d{1,2})\\.(\\d{2,4})?\\b", in: text, group: 2),
           let month = Int(match), (1...12).contains(month),
           let dayText = firstMatch("\\b(\\d{1,2})\\.(\\d{1,2})\\.(\\d{2,4})?\\b", in: text, group: 1),
           let day = Int(dayText), (1...31).contains(day) {
            var components = calendar.dateComponents([.year], from: reference)
            components.month = month
            components.day = day
            if let date = calendar.date(from: components) {
                dates.append(date < dayStart ? calendar.date(byAdding: .year, value: 1, to: date) ?? date : date)
            }
        }
        return Array(Set(dates)).sorted()
    }

    private static func firstMatch(_ pattern: String, in text: String, group: Int) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = expression.firstMatch(in: text, options: [], range: range),
              group < match.numberOfRanges,
              let found = Range(match.range(at: group), in: text) else { return nil }
        return String(text[found])
    }

    // MARK: Selection and sections

    /// Keeps messages the question is about and adds one neighbour line each side, then cuts sections of ten lines.
    /// The order inside a room stays chronological; sections are returned newest first.
    ///
    /// `focusEventIDs` is the follow-up path: „Mit wem?“ cites the last answer's messages, so the section is built
    /// around them with more neighbours (a name or a place often stands one or two lines away).
    public static func sections(_ messages: [AskMessage], question: String, period: AskPeriod,
                                maxLinesPerSection: Int = 10, neighbourLines: Int = 1,
                                focusEventIDs: Set<String> = [],
                                calendar: Calendar = AskPeriodParser.germanCalendar) -> [AskSection] {
        let terms = terms(in: question)
        let missed = asksForMissed(question)
        let appointment = mentionsAppointment(question)
        let byRoom = Dictionary(grouping: messages.filter { period.contains($0.timestamp) }, by: \.roomID)
        let spread = focusEventIDs.isEmpty ? neighbourLines : max(neighbourLines, 4)

        var sections: [AskSection] = []
        for (roomID, roomMessages) in byRoom {
            let ordered = roomMessages.sorted { $0.timestamp < $1.timestamp }
            var matched = Set<Int>()
            if !focusEventIDs.isEmpty {
                matched = Set(ordered.indices.filter { focusEventIDs.contains(ordered[$0].eventID) })
            }
            if matched.isEmpty {
                for (index, message) in ordered.enumerated() {
                    if missed {
                        if !message.isOwn { matched.insert(index) }
                        continue
                    }
                    let lower = message.body.lowercased()
                    let keywordHit = terms.contains { lower.contains($0) }
                    let dateHit = appointment && dateMentions(in: message.body, reference: message.timestamp, calendar: calendar)
                        .contains { period.contains($0) }
                    if keywordHit || dateHit { matched.insert(index) }
                }
            }
            // A generic question with no usable term still reads the window; the model then sorts it out.
            if matched.isEmpty, !missed, terms.isEmpty, focusEventIDs.isEmpty {
                matched = Set(ordered.indices.filter { !ordered[$0].isOwn })
            }
            guard !matched.isEmpty else { continue }

            var wanted = Set<Int>()
            for index in matched {
                for offset in -spread...spread {
                    let neighbour = index + offset
                    if ordered.indices.contains(neighbour) { wanted.insert(neighbour) }
                }
            }

            let sorted = wanted.sorted()
            var chunk: [Int] = []
            func flush() {
                guard !chunk.isEmpty else { return }
                let lines = chunk.map { index in
                    let message = ordered[index]
                    return AskLine(eventID: message.eventID, timestamp: message.timestamp,
                                   senderName: message.senderName, body: message.body, isOwn: message.isOwn,
                                   isTranscript: message.isTranscript)
                }
                let matchedInChunk = chunk.filter { matched.contains($0) }.map { ordered[$0].eventID }
                guard let primary = matchedInChunk.last else { chunk = []; return }
                let roomName = ordered[chunk[0]].roomName
                sections.append(AskSection(id: "\(roomID)#\(primary)", roomID: roomID, roomName: roomName,
                                           lines: lines, primaryEventID: primary, matchedEventIDs: matchedInChunk,
                                           network: ordered[chunk[0]].network))
                chunk = []
            }
            for index in sorted {
                if let last = chunk.last, index != last + 1 { flush() }
                chunk.append(index)
                if chunk.count == maxLinesPerSection { flush() }
            }
            flush()
        }
        return sections.sorted { $0.newest > $1.newest }
    }
}
