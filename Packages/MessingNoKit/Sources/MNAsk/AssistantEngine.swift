import Foundation
import MNAccess

public struct AssistantProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case period
        case rooms
        case reading
        case model
        case done
    }

    public var phase: Phase
    public var roomsDone: Int
    public var roomsTotal: Int
    public var detail: String?

    public init(phase: Phase, roomsDone: Int = 0, roomsTotal: Int = 0, detail: String? = nil) {
        self.phase = phase
        self.roomsDone = roomsDone
        self.roomsTotal = roomsTotal
        self.detail = detail
    }

    public var line: String {
        switch phase {
        case .period: "Zeitraum bestimmen …"
        case .rooms: "Räume prüfen …"
        case .reading: "Nachrichten lesen … \(roomsDone)/\(roomsTotal)"
        case .model: detail ?? "Abschnitte lesen …"
        case .done: "Fertig."
        }
    }
}

public struct AssistantPoint: Equatable, Sendable, Identifiable {
    public var id: String { sectionID }
    public var sectionID: String
    public var roomID: String
    public var roomName: String
    /// Service key from the read path, for the source chip.
    public var network: String
    /// The jump target: a message the prefilter selected, never a line the model named.
    public var eventID: String
    public var timestamp: Date
    /// The evidence, verbatim from the silent read path. Never rewritten by the model.
    public var excerpt: [String]
    /// What the model said about this section, labelled as AI text in the view.
    public var aiText: [String]
    public var isTranscript: Bool
    /// Every event in the excerpt. A later deletion removes this answer from the history.
    public var sourceEventIDs: [String]

    public init(sectionID: String, roomID: String, roomName: String, eventID: String, timestamp: Date,
                excerpt: [String], aiText: [String], isTranscript: Bool, sourceEventIDs: [String] = [],
                network: String = "") {
        self.sectionID = sectionID
        self.roomID = roomID
        self.roomName = roomName
        self.network = network
        self.eventID = eventID
        self.timestamp = timestamp
        self.excerpt = excerpt
        self.aiText = aiText
        self.isTranscript = isTranscript
        self.sourceEventIDs = sourceEventIDs
    }

    public var chip: AssistantSourceChip {
        AssistantSourceChip(roomID: roomID, roomName: roomName, network: network, eventID: eventID,
                            timestamp: timestamp, isTranscript: isTranscript)
    }
}

public struct AssistantCoverage: Equatable, Sendable {
    public var periodTitle: String = ""
    public var roomsSearched: Int = 0
    public var roomsFailed: Int = 0
    public var roomsExcluded: Int = 0
    public var messagesSeen: Int = 0
    public var unreadable: Int = 0
    public var sections: Int = 0
    public var modelRead: Int = 0
    public var modelRefused: Int = 0
    public var modelUnavailable: Bool = false
    public var transcribed: Int = 0
    public var modelCloud: Bool = false
    public var cloudFellBack: Bool = false
    /// N17: the external provider answered. `externalFellBack` means it failed with no key/network and the device
    /// model took over; `externalFailed` is an error the user has to see (invalid key, busy, invalid JSON).
    public var externalUsed: Bool = false
    public var externalFellBack: Bool = false
    public var externalFailed: Bool = false
    public var transcriptsFailed: Int = 0
    public var truncated: Bool = false
    public var oldestRead: Date?
    public var note: String?

    public init() {}

    /// „Durchsucht: 12 Räume, 240 Nachrichten seit gestern 00:00. Nicht lesbar: 3. Vom Modell nicht gelesen: 2
    /// Abschnitte.“ N16: no „Nicht freigegeben“ counter; the assistant reads every chat the user left in.
    public var line: String {
        let readable = max(0, roomsSearched - roomsFailed)
        var parts = ["Durchsucht: \(Self.plural(readable, "Raum", "Räume")), \(messagesSeen) Nachrichten \(periodTitle)"]
        if let oldestRead, truncated {
            parts.append("Gelesen bis \(oldestRead.formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: "de_DE")))), ältere nicht")
        }
        if unreadable > 0 { parts.append("Nicht lesbar: \(unreadable)") }
        if roomsFailed > 0 { parts.append("Nicht durchsucht: \(Self.plural(roomsFailed, "Raum", "Räume"))") }
        if modelUnavailable {
            parts.append("Ohne KI: nur Fundstellen")
        } else if externalFailed {
            parts.append("Externe KI: Fehler")
        } else if externalFellBack {
            parts.append("Offline-Antwort, eingeschränkt")
        } else if externalUsed {
            parts.append("Modell: Amazon Bedrock (EU)")
        } else if cloudFellBack {
            parts.append("Private Cloud Compute nicht verfügbar, lokal gelesen")
        } else {
            parts.append(modelCloud ? "Modell: Private Cloud Compute" : "Modell: auf diesem Gerät")
        }
        if !modelUnavailable, modelRefused > 0 {
            parts.append("Vom Modell nicht gelesen: \(modelRefused) Abschnitte")
        }
        if transcribed > 0 { parts.append("\(Self.plural(transcribed, "Sprachnachricht", "Sprachnachrichten")) auf dem Gerät erkannt") }
        if transcriptsFailed > 0 { parts.append("\(Self.plural(transcriptsFailed, "Sprachnachricht", "Sprachnachrichten")) nicht erkannt") }
        if roomsExcluded > 0 { parts.append("\(Self.plural(roomsExcluded, "Chat", "Chats")) ausgenommen") }
        return parts.joined(separator: ". ") + "."
    }

    static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }
}

public struct AssistantAnswer: Equatable, Sendable {
    public var id: UUID
    public var askedAt: Date
    public var question: String
    public var period: AskPeriod
    public var points: [AssistantPoint]
    /// The few sources under the answer (code-selected, at most five).
    public var sources: [AssistantPoint]
    public var coverage: AssistantCoverage
    /// The chat answer the user sees: a direct, short text in whole sentences. Never a hit list.
    public var answerText: String
    /// What the history stores and the chat shows. Kept for older call sites; it is `answerText`.
    public var renderedText: String
    public var isVoiceQuestion: Bool

    public init(id: UUID = UUID(), askedAt: Date = Date(), question: String, period: AskPeriod,
                points: [AssistantPoint], sources: [AssistantPoint]? = nil, coverage: AssistantCoverage,
                renderedText: String, answerText: String? = nil, isVoiceQuestion: Bool) {
        self.id = id
        self.askedAt = askedAt
        self.question = question
        self.period = period
        self.points = points
        self.sources = sources ?? AskSources.select(from: points)
        self.coverage = coverage
        self.answerText = answerText ?? renderedText
        self.renderedText = renderedText
        self.isVoiceQuestion = isVoiceQuestion
    }

    public var isEmpty: Bool { points.isEmpty }
    public var chips: [AssistantSourceChip] { sources.map(\.chip) }
}

public struct AssistantTranscriptResult: Equatable, Sendable {
    public var text: String
    public var seconds: Double

    public init(text: String, seconds: Double) {
        self.text = text
        self.seconds = seconds
    }
}

/// F3: transcribes a voice message from another chat, on this device, only when the question asks for the window.
public protocol AssistantTranscriber: Sendable {
    func transcript(for audio: AssistantAudioRef) async -> AssistantTranscriptResult?
}

public enum AssistantEngineError: Error, Equatable, LocalizedError {
    case disabled
    case noRooms
    case emptyQuestion
    case screenLocked
    case limit(String, retryAfter: Date?)

    public var errorDescription: String? {
        switch self {
        case .disabled: return "Fragen an die KI sind ausgeschaltet."
        case .noRooms: return "Noch kein privater Raum freigegeben."
        case .emptyQuestion: return "Die Frage ist leer."
        case .screenLocked: return "Das Gerät ist gesperrt. Der Assistent liest nur im Vordergrund."
        case .limit(let reason, let retryAfter):
            if let retryAfter {
                let time = retryAfter.formatted(.dateTime.hour().minute().locale(Locale(identifier: "de_DE")))
                return "Kurze Pause (\(reason)), weiter ab \(time)."
            }
            return "Grenze erreicht: \(reason)."
        }
    }
}

/// Orquestrates one question: window, rooms, silent read, prefilter, sections, on-device model, answer, history.
/// Every step but the model call is code, and the model can neither choose a room nor a source.
public actor AssistantEngine {
    public static let maxSections = 40
    public static let maxAudioSeconds = 180
    public static let maxAudioMessages = 6

    private let access: AssistantAccess
    private let model: any AskModel
    /// N17: the external provider. Nil in tests that do not care; the app injects the Bedrock adapter.
    private let externalModel: (any AskModel)?
    private let transcriber: (any AssistantTranscriber)?
    private let history: AssistantStore
    private let transcripts: AssistantTranscriptCache
    private let settings: AssistantSettingsStore
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    /// Event checks are remembered for a while; a stored transcript does not need the network on every question.
    private var checkedEvents: [String: (checkedAt: Date, alive: Bool)] = [:]
    private var maintenanceTask: Task<Void, Never>?
    static let maintenanceParallelism = 6
    static let maintenanceMemoLifetime: TimeInterval = 15 * 60

    public init(access: AssistantAccess, model: any AskModel, history: AssistantStore,
                transcripts: AssistantTranscriptCache, settings: AssistantSettingsStore,
                transcriber: (any AssistantTranscriber)? = nil, externalModel: (any AskModel)? = nil,
                now: @escaping @Sendable () -> Date = Date.init,
                calendar: Calendar = AskPeriodParser.germanCalendar) {
        self.access = access
        self.model = model
        self.externalModel = externalModel
        self.history = history
        self.transcripts = transcripts
        self.settings = settings
        self.transcriber = transcriber
        self.now = now
        self.calendar = calendar
    }

    public func ask(_ question: String, isVoice: Bool = false, context: [AskTurn] = [],
                    progress: @escaping @Sendable (AssistantProgress) -> Void = { _ in },
                    onAnswer: AskAnswerObserver = { _ in }) async throws -> AssistantAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AssistantEngineError.emptyQuestion }
        // A locked grants file is an error, not "the switch is off".
        let current: AssistantSwitches
        do { current = try await access.switches() } catch { throw error }
        guard current.enabled else { throw AssistantEngineError.disabled }
        if await access.isScreenLocked() { throw AssistantEngineError.screenLocked }
        // N17: one question is counted before reading, so the cost brake works even when the read itself fails.
        do {
            try await access.reserveQuestion()
        } catch let error as AssistantAccessError {
            if case .limit(let reason, _) = error {
                throw AssistantEngineError.limit(reason, retryAfter: await access.limitStatus()?.retryAfter)
            }
            throw error
        }

        let askedAt = now()
        // „Mit wem?“ keeps the window and the chats of the answer it refers to. Everything else reads its own window.
        let followUp = AskFollowUp.isFollowUp(trimmed) ? context.last : nil
        let period = followUp?.period ?? AskPeriodParser.parse(trimmed, now: askedAt, calendar: calendar)
        progress(AssistantProgress(phase: .period, detail: period.title))

        // N17: decide the path before reading. The external path never even reads muted chats or status feeds.
        var wantsExternal = false
        if current.externalAI, let externalModel {
            wantsExternal = !(await externalModel.availability(allowCloud: false)).isUnavailable
        }
        let allRooms = (try? await access.allRooms()) ?? []
        var rooms = try await access.visibleRooms(external: wantsExternal)
        guard !rooms.isEmpty else { throw AssistantEngineError.noRooms }
        // A follow-up stays in the chats of the previous answer; „Mit wem?“ must not read the whole inbox again.
        if let followUp, !followUp.sources.isEmpty {
            let focusRooms = Set(followUp.sources.map(\.roomID))
            let focused = rooms.filter { focusRooms.contains($0.id) }
            if !focused.isEmpty { rooms = focused }
        }
        let selected = Array(rooms.prefix(AssistantAccess.maxRooms))
        progress(AssistantProgress(phase: .rooms, roomsTotal: selected.count))
        let networks = Dictionary(allRooms.map { ($0.id, $0.network) }, uniquingKeysWith: { first, _ in first })

        var coverage = AssistantCoverage()
        coverage.periodTitle = period.title
        coverage.roomsSearched = selected.count
        coverage.roomsExcluded = allRooms.filter(\.isExcluded).count
        if allRooms.count > AssistantAccess.maxRooms, followUp == nil {
            coverage.note = "Nur die \(selected.count) aktivsten Chats; \(allRooms.count - selected.count) weitere nicht gelesen."
        }

        var messages: [AskMessage] = []
        var audio: [AssistantAudioRef] = []
        var bytes = 0
        var index = 0
        for room in selected {
            try Task.checkCancellation()
            if await access.isScreenLocked() { throw AssistantEngineError.screenLocked }
            index += 1
            do {
                var cursor: String?
                var perRoom = 0
                var reachedOlder = false
                repeat {
                    let page = try await access.messages(roomID: room.id, limit: AssistantAccess.pageLimit,
                                                         before: cursor, question: trimmed)
                    let inWindow = page.messages.filter { period.contains($0.timestamp) }
                    for eventID in page.redactedEventIDs {
                await transcripts.remove(eventID: eventID)
                try? await history.delete(citing: eventID)
            }
                    messages += inWindow
                    audio += page.audio.filter { period.contains($0.timestamp) }
                    coverage.unreadable += page.unreadable
                    coverage.truncated = coverage.truncated || page.truncated
                    bytes += page.messages.reduce(0) { $0 + $1.body.utf8.count + 256 }
                    coverage.oldestRead = inWindow.map(\.timestamp).min() ?? coverage.oldestRead
                    perRoom += page.messages.count
                    cursor = page.nextCursor
                    if let oldest = page.messages.map(\.timestamp).min(), oldest < period.start {
                        reachedOlder = true
                    }
                    if page.messages.isEmpty { break }
                } while cursor != nil && perRoom < 150 && messages.count < AssistantAccess.maxMessages && !reachedOlder
                if cursor != nil, perRoom >= 150, !reachedOlder {
                    coverage.truncated = true
                    coverage.note = (coverage.note.map { $0 + " " } ?? "") +
                        "Je Raum höchstens 150 Nachrichten gelesen."
                }
            } catch let error as AssistantAccessError {
                if case .limit(let reason, _) = error {
                    throw AssistantEngineError.limit(reason, retryAfter: await access.limitStatus()?.retryAfter)
                }
                // The protocol is part of the rules: if it cannot be written, the run stops instead of answering
                // without a trace. A locked store also stops; the user has to repair it first.
                if case .auditFailed = error { throw error }
                if case .locked = error { throw error }
                // A room that fails is counted as not searched, not as searched. The coverage says so.
                coverage.roomsFailed += 1
            }
            if messages.count >= AssistantAccess.maxMessages { coverage.truncated = true; break }
            progress(AssistantProgress(phase: .reading, roomsDone: index, roomsTotal: selected.count))
        }
        messages = Array(messages.prefix(AssistantAccess.maxMessages))
        coverage.messagesSeen = messages.count

        // F3: voice messages from other chats, on request and on this device only.
        if current.voiceInAnswers, let transcriber, !audio.isEmpty {
            let clipped = Self.audioBudget(audio)
            for item in clipped {
                try Task.checkCancellation()
                if let cached = await transcripts.text(for: item.eventID) {
                    messages.append(AskMessage(eventID: item.eventID, roomID: item.roomID, roomName: item.roomName,
                                               senderName: item.senderName, timestamp: item.timestamp,
                                               body: Sanitizer.clean(cached), isOwn: false, isTranscript: true,
                                               network: networks[item.roomID] ?? ""))
                    coverage.transcribed += 1
                    continue
                }
                let result = await transcriber.transcript(for: item)
                try Task.checkCancellation()
                guard let result, !result.text.isEmpty else {
                    coverage.transcriptsFailed += 1
                    continue
                }
                await transcripts.store(CachedTranscript(eventID: item.eventID, text: result.text,
                                                         seconds: result.seconds, roomID: item.roomID,
                                                         date: askedAt))
                messages.append(AskMessage(eventID: item.eventID, roomID: item.roomID, roomName: item.roomName,
                                           senderName: Sanitizer.clean(item.senderName), timestamp: item.timestamp,
                                           body: Sanitizer.clean(result.text), isOwn: false, isTranscript: true,
                                           network: networks[item.roomID] ?? ""))
                coverage.transcribed += 1
            }
        }

        let focusEvents = Set(followUp?.sources.map(\.eventID) ?? [])
        let sections = Array(AskPrefilter.sections(messages, question: trimmed, period: period,
                                                   focusEventIDs: focusEvents, calendar: calendar)
            .prefix(Self.maxSections))
        coverage.sections = sections.count

        // Code builds the sources; the model never names one. The points stay the evidence behind every chip.
        var points: [AssistantPoint] = sections.map { section in
            AssistantPoint(sectionID: section.id, roomID: section.roomID, roomName: section.roomName,
                           eventID: section.primaryEventID, timestamp: section.newest,
                           excerpt: section.lines.map(Self.excerptLine), aiText: [],
                           isTranscript: section.lines.contains { $0.isTranscript },
                           sourceEventIDs: section.lines.map(\.eventID),
                           network: section.network.isEmpty ? (networks[section.roomID] ?? "") : section.network)
        }
        points.sort { $0.timestamp > $1.timestamp }
        let prioritised = points.filter { focusEvents.contains($0.eventID) } + points.filter { !focusEvents.contains($0.eventID) }
        let sources = AskSources.select(from: prioritised)

        // One answer call for the whole question: the chat gets one direct answer, not a list of section notes.
        // N17: the external model gets the same budgeted excerpts; without a key or network the device model reads.
        let contextSections = AskAnswerPrompt.budgeted(sections)
        var answerText: String
        var chosenSources = sources
        if contextSections.isEmpty {
            answerText = Self.nothingFound(period: period, coverage: coverage)
        } else {
            let allowCloudAtStart = current.cloudEnabled
            let localAvailability = await model.availability(allowCloud: allowCloudAtStart)
            var allowCloud = allowCloudAtStart
            var activeModel: any AskModel = model
            var usingExternal = false
            if current.externalAI, let externalModel {
                if wantsExternal {
                    activeModel = externalModel
                    usingExternal = true
                    coverage.externalUsed = true
                } else {
                    // The switch is on but the key is gone: the device model takes over, visibly limited.
                    coverage.externalFellBack = true
                }
            }
            if !usingExternal, localAvailability.isUnavailable {
                coverage.modelUnavailable = true
                answerText = Self.withoutModel()
            } else {
                progress(AssistantProgress(phase: .model, roomsTotal: contextSections.count,
                                           detail: usingExternal ? "Antwort von Amazon Bedrock …" : "Antwort schreiben …"))
                let request = AskAnswerRequest(question: trimmed, periodTitle: period.title,
                                               sections: contextSections, previous: usingExternal ? [] : Array(context.suffix(2)))
                var read = await activeModel.answer(request, allowCloud: allowCloud, onPartial: onAnswer)
                try Task.checkCancellation()
                if await access.isScreenLocked() { throw AssistantEngineError.screenLocked }
                // N13/N17 are never silent external paths: a missing key or network falls back to the device model.
                if usingExternal, case .unavailable = read {
                    coverage.externalFellBack = true
                    coverage.externalUsed = false
                    usingExternal = false
                    if localAvailability.isUnavailable {
                        read = .unavailable("kein lokales Modell")
                    } else {
                        read = await model.answer(request, allowCloud: allowCloud, onPartial: onAnswer)
                        try Task.checkCancellation()
                    }
                }
                // PCC fallback only on the local path.
                if !usingExternal, case .unavailable = read, allowCloud {
                    coverage.cloudFellBack = true
                    allowCloud = false
                    read = await model.answer(request, allowCloud: false, onPartial: onAnswer)
                    try Task.checkCancellation()
                }
                switch read {
                case .structured(let raw, let cited):
                    let cleaned = AskAnswerText.clean(raw, question: trimmed)
                    coverage.modelRead = contextSections.count
                    coverage.externalUsed = true
                    answerText = cleaned.isEmpty
                        ? Self.nothingFound(period: period, coverage: coverage)
                        : cleaned
                    chosenSources = Self.sources(citing: cited, sections: sections, networks: networks,
                                                 fallback: sources)
                case .text(let raw):
                    let cleaned = AskAnswerText.clean(raw, question: trimmed)
                    coverage.modelRead = contextSections.count
                    coverage.modelCloud = allowCloud
                    answerText = cleaned.isEmpty
                        ? Self.nothingFound(period: period, coverage: coverage)
                        : cleaned
                    if coverage.externalFellBack {
                        answerText += "\n\nOffline-Antwort, eingeschränkt."
                    }
                case .empty:
                    coverage.modelRead = contextSections.count
                    coverage.modelCloud = allowCloud
                    answerText = Self.nothingFound(period: period, coverage: coverage)
                    if coverage.externalFellBack { answerText += " Offline-Antwort, eingeschränkt." }
                case .refused:
                    coverage.modelRefused = contextSections.count
                    answerText = Self.refused()
                case .unavailable:
                    coverage.modelUnavailable = true
                    answerText = Self.withoutModel()
                case .failed(let message):
                    // An invalid key, a busy service or invalid JSON is reported as such; a local answer would hide it.
                    coverage.externalFailed = true
                    answerText = message
                }
            }
        }
        answerText = AskAnswerText.clean(answerText, question: trimmed)
        if answerText.isEmpty { answerText = Self.nothingFound(period: period, coverage: coverage) }

        // A sign-out or lock in the last section must not leave an old answer in the next account's history.
        try Task.checkCancellation()
        let answer = AssistantAnswer(askedAt: askedAt, question: trimmed, period: period, points: points,
                                     sources: chosenSources, coverage: coverage, renderedText: answerText,
                                     isVoiceQuestion: isVoice)
        try Task.checkCancellation()
        try? await history.append(AssistantEntry(date: askedAt, role: .user, text: trimmed, isVoice: isVoice))
        try Task.checkCancellation()
        try? await history.append(AssistantEntry(
            date: askedAt, role: .assistant, text: answerText, coverage: coverage.line,
            sourceEventIDs: points.flatMap(\.sourceEventIDs),
            sourceRoomIDs: points.flatMap { point in
                Array(repeating: point.roomID, count: point.sourceEventIDs.count)
            },
            period: period, sourceChips: chosenSources.map(\.chip)))
        try Task.checkCancellation()
        await access.recordQuestion(rooms: selected.count, messages: coverage.messagesSeen, bytes: bytes,
                                    questionLength: trimmed.count, outcome: .allowed)
        progress(AssistantProgress(phase: .done))
        startMaintenance()
        return answer
    }

    public func historyEntries() async -> [AssistantEntry] { (try? await history.entries()) ?? [] }

    /// Checks every stored transcript and answer against the server. An event that is gone removes its transcript
    /// and every answer that cites it. An answer without provenance is not kept, and neither is a transcript whose
    /// room is unknown: without proof it must not survive 30 days.
    /// Checks every stored transcript and answer against the server in the background. Event IDs are deduplicated,
    /// checked with a fixed parallelism, and remembered for a while. A network error leaves the entry for the next run.
    public func pruneDeleted() async {
        if Task.isCancelled { return }
        let now = now()
        checkedEvents = checkedEvents.filter { now.timeIntervalSince($0.value.checkedAt) < Self.maintenanceMemoLifetime }

        var refs: [String: (room: String, event: String)] = [:]
        for transcript in await transcripts.all() {
            if Task.isCancelled { return }
            guard let roomID = transcript.roomID else {
                await transcripts.remove(eventID: transcript.eventID)
                continue
            }
            refs[Self.key(roomID, transcript.eventID)] = (roomID, transcript.eventID)
        }

        let entries = (try? await history.entries()) ?? []
        for entry in entries where entry.role == .assistant {
            if Task.isCancelled { return }
            // A „nothing found“ answer has no sources by definition; its stored answer says so and stays. An answer
            // without a source list at all (an old or foreign entry) has no proof and is dropped.
            if entry.sourceChips != nil, entry.sourceEventIDs?.isEmpty ?? true {
                continue
            }
            guard let ids = entry.sourceEventIDs, !ids.isEmpty,
                  let rooms = entry.sourceRoomIDs, rooms.count == ids.count else {
                try? await history.delete(entry.id)
                continue
            }
            for (room, id) in zip(rooms, ids) {
                refs[Self.key(room, id)] = (room, id)
            }
        }

        let pending = refs.filter { checkedEvents[$0.key] == nil }
        guard !pending.isEmpty else { return }
        let checked = await Self.checkConcurrent(Array(pending.values), limit: Self.maintenanceParallelism,
                                                 access: access)
        if Task.isCancelled { return }
        for (key, alive) in checked {
            if let alive { checkedEvents[key] = (now, alive) }
        }
        let dead = checked.compactMap { key, alive in alive == false ? key : nil }
        for key in dead {
            guard let ref = refs[key] else { continue }
            await transcripts.remove(eventID: ref.event)
            try? await history.delete(citing: ref.event)
        }
    }

    /// Starts the check after a load, without waiting for it. Repeated calls while one runs do nothing.
    public func startMaintenance() {
        guard maintenanceTask == nil, !Task.isCancelled else { return }
        maintenanceTask = Task { [weak self] in
            await self?.pruneDeleted()
            await self?.finishMaintenance()
        }
    }

    public func cancelMaintenance() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
    }

    private func finishMaintenance() {
        maintenanceTask = nil
    }

    static func key(_ roomID: String, _ eventID: String) -> String { "\(roomID)|\(eventID)" }

    /// Handles at most `limit` requests at once. The port awaits the network, so the actor is reentrant and the
    /// requests overlap; the limit keeps the homeserver and this device bounded.
    static func checkConcurrent(_ refs: [(room: String, event: String)], limit: Int,
                                access: AssistantAccess) async -> [String: Bool?] {
        guard !refs.isEmpty, limit > 0 else { return [:] }
        return await withTaskGroup(of: (String, Bool?).self) { group in
            var index = 0
            var results: [String: Bool?] = [:]
            func addNext() {
                guard index < refs.count else { return }
                let ref = refs[index]
                index += 1
                group.addTask {
                    (key(ref.room, ref.event), await access.eventAvailable(roomID: ref.room, eventID: ref.event))
                }
            }
            for _ in 0..<min(limit, refs.count) { addNext() }
            while let result = await group.next() {
                results[result.0] = result.1
                if Task.isCancelled { group.cancelAll(); return results }
                addNext()
            }
            return results
        }
    }

    public func clearHistory() async {
        await history.deleteAll()
        await transcripts.deleteAll()
    }

    /// Sign-out: run stopped, history, transcripts and the temporary audio folder gone.
    public func reset() async {
        cancelMaintenance()
        checkedEvents = [:]
        await history.reset()
        await transcripts.reset()
    }

    public func delete(entryID: UUID) async { try? await history.delete(entryID) }

    // MARK: Helpers

    static func audioBudget(_ audio: [AssistantAudioRef]) -> [AssistantAudioRef] {
        var chosen: [AssistantAudioRef] = []
        var seconds: Double = 0
        for item in audio.sorted(by: { $0.timestamp > $1.timestamp }) {
            guard chosen.count < maxAudioMessages else { break }
            let length = item.seconds ?? 60
            if seconds + length > Double(maxAudioSeconds) { continue }
            seconds += length
            chosen.append(item)
        }
        return chosen
    }

    static func excerptLine(_ line: AskLine) -> String {
        let stamp = line.timestamp.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "de_DE")))
        let marker = line.isTranscript ? " (automatisch transkribiert, kann falsch sein)" : ""
        // A newline could start a line that looks like model text in the stored answer.
        let body = line.body.replacingOccurrences(of: "\n", with: " ⏎ ")
        return "\(line.senderName), \(stamp)\(marker): \(body)"
    }

    /// N17: the external model returned event IDs. Code keeps only IDs that really stand in the excerpt and builds the
    /// chip for that exact message, so a chip jumps where the model pointed and never somewhere the model invented.
    static func sources(citing ids: [String], sections: [AskSection], networks: [String: String],
                        fallback: [AssistantPoint]) -> [AssistantPoint] {
        var result: [AssistantPoint] = []
        var seenSections = Set<String>()
        for id in ids {
            guard result.count < AskSources.maximumChips else { break }
            for section in sections {
                guard let line = section.lines.first(where: { $0.eventID == id }),
                      !seenSections.contains(section.id) else { continue }
                seenSections.insert(section.id)
                result.append(AssistantPoint(
                    sectionID: section.id, roomID: section.roomID, roomName: section.roomName,
                    eventID: id, timestamp: line.timestamp,
                    excerpt: section.lines.map(Self.excerptLine), aiText: [],
                    isTranscript: line.isTranscript,
                    sourceEventIDs: section.lines.map(\.eventID),
                    network: section.network.isEmpty ? (networks[section.roomID] ?? "") : section.network))
                break
            }
        }
        return result.isEmpty ? fallback : result
    }

    /// A clear „nothing found“ that names the window it read. No dump, no empty bubble. Only chats that were really
    /// searched are counted, so a failed room is not presented as read.
    static func nothingFound(period: AskPeriod, coverage: AssistantCoverage) -> String {
        let searched = max(0, coverage.roomsSearched - coverage.roomsFailed)
        let chats = searched == 1 ? "einem Chat" : "\(searched) Chats"
        let messages = coverage.messagesSeen == 1 ? "einer Nachricht" : "\(coverage.messagesSeen) Nachrichten"
        return "Dazu habe ich nichts gefunden. Durchsucht habe ich \(period.title) in \(chats) und \(messages)."
    }

    /// N14: the answer stays honest without a model. The sources are still there; nothing is invented.
    static func withoutModel() -> String {
        "Die KI ist auf diesem Gerät nicht verfügbar. Die Fundstellen stehen darunter."
    }

    static func refused() -> String {
        "Die KI konnte diese Nachrichten nicht lesen. Die Fundstellen stehen darunter."
    }
}
