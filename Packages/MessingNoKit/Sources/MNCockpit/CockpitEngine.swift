import Foundation

/// Turns trusted orders into information, confirmed actions, hints, answers and watches, and Cockpit state
/// into room events. The one place where state changes; the transport only carries what it returns.

public actor CockpitEngine {
    public struct Configuration: Sendable {
        public var perHourPerConversation = 20
        public var perHourTotal = 60
        public var staleAfter: TimeInterval = 24 * 3_600
        public var confirmationSeconds: TimeInterval = 300
        public var watchDays = 7
        public var openLimit = 50
        public var sourceUnavailableTries = 3
        public var sourceUnavailableWindow: TimeInterval = 600
        public var heartbeat: TimeInterval = 300
        /// Cockpit queries while nothing is open (§1.5 "Abfrage").
        public var idleQueryInterval: TimeInterval = 120
        /// `cockpit_orchestrator_message` fails today without a helper account (N1). The path stays shut
        /// until the Cockpit fix §4.N1 is shipped and proven against the real binary.
        public var orchestratorMessageEnabled = false

        public init() {}
    }

    private let store: CockpitStore
    private let port: any CockpitPort
    private let now: @Sendable () -> Date
    public let configuration: Configuration
    private var inFlight: Set<String> = []
    private var reachability: CockpitReachability = .unknown
    private var reachabilitySince: Date
    private var serviceState: CockpitServiceState = .running
    private var lastStatusSent: CockpitStatusEvent?
    /// The open questions of the last successful read, sorted; carried by every status (`CockpitStatusEvent.open`).
    private var offeneFragen: [String]?
    private var lastQueryAt: Date?
    /// The open sessions as `cockpit_sessions` last listed them, by session ID. Only names are read from it, and only

    private var sessionRows: [String: CockpitSessionRow] = [:]

    public init(store: CockpitStore, port: any CockpitPort, configuration: Configuration = Configuration(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.port = port
        self.configuration = configuration
        self.now = now
        reachabilitySince = now()
    }

    public func snapshot() async -> CockpitState { await store.load() }

    /// The service's unsent events, stored with the state (`CockpitState.ausstehend`).
    public func ausstehend() async -> [CockpitOutbound] { await store.load().ausstehend ?? [] }

    /// A status is never stored (the next tick sends a fresh one), so the heartbeat alone writes nothing.
    public func speichereAusstehend(_ backlog: [CockpitOutbound]) async {
        let bleibend = backlog.filter { if case .status = $0 { false } else { true } }
        guard await store.load().ausstehend ?? [] != bleibend else { return }
        await store.mutate { $0.ausstehend = bleibend.isEmpty ? nil : bleibend }
    }

    /// Every known conversation as a meta event. A meta event is otherwise sent only when a title changes, so a
    /// device added later (it cannot decrypt the room's older events) would never learn the list; the service
    /// announces it once per start.

    public func conversationAnnouncements() async -> [CockpitOutbound] {
        await store.load().conversations.values.sorted { $0.id < $1.id }.map {
            .meta(CockpitMetaEvent(conversation: CockpitConversationID(rawValue: $0.id), title: $0.displayTitle,
                                   subtitle: CockpitSessionAnzeige.roomSubtitle($0)))
        }
    }

    public func setPins(_ pins: [CockpitDevicePin]) async {
        await store.mutate { $0.pins = pins }
    }

    public func noteRoomLocked() { serviceState = .roomLocked }

    /// The room is usable again after a lock; a store failure stays.
    public func noteRoomUsable() {
        if serviceState == .roomLocked { serviceState = .running }
    }

    /// A question republished with later options gets a new room event; replies to the earlier one still count (N12).
    public func recordQuestionEvent(_ eventID: String, roomEventID: String) async {
        await store.mutate { state in
            guard var question = state.questions[eventID] else { return }
            if let earlier = question.roomEventID, earlier != roomEventID {
                question.earlierRoomEventIDs = (question.earlierRoomEventIDs ?? []) + [earlier]
            }
            question.roomEventID = roomEventID
            state.questions[eventID] = question
        }
    }

    // MARK: - Ingest

    public func ingest(_ facts: CockpitEventFacts) async -> [CockpitOutbound] {
        guard await store.health() == .ok else {
            serviceState = .storeFailed
            var out = [statusEvent(force: true)].compactMap { $0 }
            if let probe = Self.probe(facts) {
                out.append(stage(probe.0, probe.1, .failed, CockpitRejection.storeFailed.text))
            }
            return out
        }
        let state = await store.load()
        switch CockpitPolicy(pins: state.pins, now: now).decide(facts) {
        case .ignore:
            return []
        case .reject(let reason, let request, let conversation):
            if reason == .identityChanged { serviceState = .recouple }
            var out: [CockpitOutbound] = []
            if reason == .identityChanged, let status = statusEvent(force: true) { out.append(status) }
            if let request, let conversation { out.append(stage(request, conversation, .failed, reason.text)) }
            return out
        case .order(let order, let relatesTo):
            return await handleOrder(order, eventID: facts.eventID, relatesTo: relatesTo)
        case .confirm(let confirm):
            return await handleConfirm(confirm, eventID: facts.eventID)
        }
    }

    private static func probe(_ facts: CockpitEventFacts) -> (String, CockpitConversationID)? {
        guard CockpitEventType.fromUser.contains(facts.eventType),
              let object = try? JSONSerialization.jsonObject(with: Data(facts.body.utf8)) as? [String: Any],
              let request = object["request_id"] as? String, UUID(uuidString: request) != nil,
              let conversation = (object["conversation"] as? String).flatMap(CockpitConversationID.init(validating:))
        else { return nil }
        return (request.lowercased(), conversation)
    }

    private func handleOrder(_ order: CockpitOrderEvent, eventID: String, relatesTo: String?) async -> [CockpitOutbound] {
        let state = await store.load()
        // A second event with the same event ID or request ID only repeats the last stage.
        if let record = state.requests[order.requestID] {
            await store.mutate { $0.markSeen(eventID) }
            return [stage(record.requestID, record.conversation, record.stage, record.detail)]
        }
        if state.seenEventIDs.contains(eventID) { return [] }

        var record = CockpitRequestRecord(requestID: order.requestID, conversation: order.conversation,
                                          intent: order.intent, text: order.trimmedText.isEmpty ? nil : order.trimmedText,
                                          target: order.target, sentAt: order.sentAt, now: now(), eventID: eventID)
        var code: String?
        if now().timeIntervalSince(order.sentAt) > configuration.staleAfter {
            record.stage = .expired
            record.detail = "Auftrag vom \(Self.day(order.sentAt)) ist verfallen; bitte neu senden."
        } else if rateExceeded(state, conversation: order.conversation) {
            record.stage = .failed
            record.detail = CockpitRejection.rateLimited.text
        } else if order.intent == .info, !configuration.orchestratorMessageEnabled {
            record.stage = .failed
            record.detail = CockpitRejection.messagePathMissing.text
        } else if order.intent == .answer, let rejection = await resolveAnswer(order, relatesTo: relatesTo) {
            // N12 is decided before the record exists: a tick running at this await must never find an
            // unchecked answer it could deliver. A question closed here was answered already (P5), not failed.
            record.stage = rejection == .questionGone ? .answered : .failed
            record.detail = rejection.text
            code = rejection.rawValue
        } else {
            record.retryable = true
        }
        let stored = record
        // Event and request ID are recorded before anything acts (B7).
        await store.mutate { state in
            state.markSeen(eventID)
            state.requests[stored.requestID] = stored
            if let text = stored.text { state.append(CockpitMessage(role: .user, text: text, requestID: stored.requestID),
                                                     to: stored.conversation) }
        }
        var out = [stage(stored.requestID, stored.conversation, stored.stage, stored.detail, code: code)]
        guard stored.stage == .accepted else { return out }
        out += await advance(order.requestID)
        return out
    }

    private func rateExceeded(_ state: CockpitState, conversation: CockpitConversationID) -> Bool {
        let hourAgo = now().addingTimeInterval(-3_600)
        let recent = state.requests.values.filter { $0.updatedAt >= hourAgo || $0.sentAt >= hourAgo }
        return recent.filter { $0.conversation == conversation }.count >= configuration.perHourPerConversation
            || recent.count >= configuration.perHourTotal
    }

    // MARK: - Answer (N12)

    /// A reply answers only when it is unambiguous: a Matrix reply to the service's own question event whose
    /// encrypted target names the same entry, or no reply while exactly one question is open.
    private func resolveAnswer(_ order: CockpitOrderEvent, relatesTo: String?) async -> CockpitRejection? {
        let state = await store.load()
        guard let eventID = order.target?.eventID, let revision = order.target?.eventRevision else { return .malformed }
        let open = state.openQuestions
        let named = state.questions[eventID]
        if let relatesTo, let replied = state.questions.values.first(where: { $0.carries(relatesTo) }) {
            guard replied.info.eventID == eventID, replied.info.eventRevision == revision else { return .ambiguousTarget }
        } else if relatesTo != nil, named?.roomEventID != nil {
            // A reply to a room event the service never sent as this question: the relation was bent (N12).
            return .ambiguousTarget
        } else if let named, !named.open, named.info.eventRevision == revision {
            // Answered at the Mac already: nothing is delivered, so nothing has to be unambiguous (P5).
        } else {
            // No reply, or a reply to a question whose room event the service never recorded (its publish failed
            // or was cut off): then only "exactly one open question in the room" makes it unambiguous.
            guard open.count == 1, open[0].info.eventID == eventID, open[0].info.eventRevision == revision else {
                return .ambiguousTarget
            }
        }
        guard let named, named.sessionID == order.conversation.sessionID else { return .ambiguousTarget }
        return named.open ? nil : .questionGone
    }

    // MARK: - Confirmation

    private func handleConfirm(_ confirm: CockpitConfirmEvent, eventID: String) async -> [CockpitOutbound] {
        let fresh = await store.mutate { $0.markSeen(eventID) }
        guard fresh else { return [] }
        let state = await store.load()
        guard let action = state.pending.first(where: { $0.id == confirm.actionID }),
              let record = state.requests[action.requestID] else {
            return [stage(confirm.requestID, confirm.conversation, .failed, CockpitRejection.wrongConfirmation.text)]
        }
        guard !action.used, record.stage == .awaitingConfirmation else {
            return [stage(record.requestID, record.conversation, record.stage, record.detail)]
        }
        guard action.paramsHash == confirm.paramsHash, action.conversation == confirm.conversation else {
            return [stage(record.requestID, record.conversation, .awaitingConfirmation, CockpitRejection.wrongConfirmation.text)]
        }
        guard action.expiresAt >= now() else {
            await store.mutate { state in
                if let index = state.pending.firstIndex(where: { $0.id == action.id }) { state.pending[index].used = true }
            }
            return [await finish(record.requestID, .expired, CockpitRejection.confirmationExpired.text)]
        }
        await store.mutate { state in
            if let index = state.pending.firstIndex(where: { $0.id == action.id }) { state.pending[index].used = true }
            state.requests[action.requestID]?.stage = .accepted
            state.requests[action.requestID]?.retryable = true
            state.requests[action.requestID]?.confirmed = true
            state.requests[action.requestID]?.detail = "Bestätigt"
        }
        return await advance(action.requestID)
    }

    private func askConfirmation(_ record: CockpitRequestRecord, session: CockpitSessionInfo?) async -> [CockpitOutbound] {
        let text = record.text ?? ""
        let display = await store.load().conversations[record.conversation.rawValue]
        // The summary goes into the room: the stored label is filtered like an announcement (N11).
        let title = [display?.displayTitle, display.flatMap(CockpitSessionAnzeige.roomSubtitle)]
            .compactMap { $0 }.joined(separator: " · ")
        let summary = switch record.intent {
        case .stop: "Session stoppen: \(title)"
        case .goal: "Ziel setzen für \(title):\n\(text)"
        default: text
        }
        let target = record.intent == .task ? "" : record.conversation.sessionID
        let hash = CockpitHash.params(intent: record.intent, conversation: record.conversation, target: target, text: text)
        let action = CockpitPendingAction(requestID: record.requestID, intent: record.intent,
                                          conversation: record.conversation, summary: summary, paramsHash: hash,
                                          expiresAt: now().addingTimeInterval(configuration.confirmationSeconds),
                                          text: text, accountID: session?.accountID, threadID: session?.threadID)
        await store.mutate { state in
            state.pending.removeAll { $0.requestID == record.requestID && !$0.used }
            state.pending.append(action)
            state.requests[record.requestID]?.stage = .awaitingConfirmation
            state.requests[record.requestID]?.retryable = false
            state.requests[record.requestID]?.detail = "Gilt fünf Minuten und genau einmal."
            state.requests[record.requestID]?.updatedAt = self.now()
        }
        return [
            stage(record.requestID, record.conversation, .awaitingConfirmation, "Gilt fünf Minuten und genau einmal."),
            .confirmRequest(CockpitConfirmRequest(requestID: record.requestID, actionID: action.id,
                                                  conversation: record.conversation, intent: record.intent,
                                                  summary: summary, paramsHash: hash, expiresAt: action.expiresAt)),
        ]
    }

    // MARK: - Advance one accepted order

    /// Moves an accepted order on. Every intent first checks reachability through `cockpit_tasks` (N2):
    /// while the Cockpit is closed the order stays `accepted` and the tick tries again.
    private func advance(_ requestID: String) async -> [CockpitOutbound] {
        guard !inFlight.contains(requestID) else { return [] }
        inFlight.insert(requestID)
        defer { inFlight.remove(requestID) }
        guard let record = await store.load().requests[requestID], record.stage == .accepted else { return [] }
        let confirmed = record.confirmed
        if record.intent == .task, !confirmed { return await askConfirmation(record, session: nil) }

        var out: [CockpitOutbound] = []
        do {
            out += try await refreshTasks()
        } catch {
            return out + (await keepWaiting(requestID, error: error))
        }
        let state = await store.load()
        let session = state.sessions[record.conversation.sessionID]
        switch record.intent {
        case .info, .task, .answer:
            return out + (await deliver(requestID))
        case .note, .stop, .goal, .watch:
            guard let session else { return out + [await finish(requestID, .failed, CockpitRejection.unknownSession.text)] }
            guard session.addressable || record.intent == .watch else {
                return out + [await finish(requestID, .failed, CockpitRejection.notAddressable.text)]
            }
            if record.intent == .watch { return out + (await startWatch(record, session: session)) }
            if record.intent != .note, !confirmed { return out + (await askConfirmation(record, session: session)) }
            if record.intent == .note { await store.mutate { $0.requests[requestID]?.sessionThreadID = session.threadID } }
            return out + (await deliver(requestID))
        }
    }

    private func keepWaiting(_ requestID: String, error: Error) async -> [CockpitOutbound] {
        let detail = (error as? CockpitPortError)?.errorDescription ?? error.localizedDescription
        let changed = await store.mutate { state -> Bool in
            let before = state.requests[requestID]?.detail
            state.requests[requestID]?.detail = detail
            state.requests[requestID]?.retryable = true
            return before != detail
        }
        guard changed, let record = await store.load().requests[requestID] else { return [] }
        return [stage(requestID, record.conversation, .accepted, detail)]
    }

    // MARK: - Delivery (§1.6 "Zustellung")

    private func deliver(_ requestID: String) async -> [CockpitOutbound] {
        guard let record = await store.load().requests[requestID] else { return [] }
        let pending = await store.load().pending.last { $0.requestID == requestID && $0.used }
        await store.mutate { state in
            state.requests[requestID]?.stage = .relaying
            state.requests[requestID]?.attempts += 1
            state.requests[requestID]?.updatedAt = self.now()
        }

        var out = record.attempts == 0 ? [stage(requestID, record.conversation, .relaying, nil)] : []
        do {
            let receipt = try await write(record, pending: pending)
            out += await apply(receipt, to: requestID)
        } catch {
            out += await deliveryFailed(requestID, error: error)
        }
        return out
    }

    private func write(_ record: CockpitRequestRecord, pending: CockpitPendingAction?) async throws -> CockpitReceipt {
        let id = record.requestID
        let session = record.conversation.sessionID
        switch record.intent {
        case .info: return try await port.message(requestID: id, text: record.text ?? "")
        case .task: return try await port.task(requestID: id, text: pending?.text ?? record.text ?? "")
        case .note:
            return try await port.note(requestID: id, sessionID: session, threadID: record.sessionThreadID ?? "none",
                                       text: record.text ?? "")
        case .answer:
            return try await port.answer(requestID: id, eventID: record.target?.eventID ?? "",
                                         eventRevision: record.target?.eventRevision ?? 0, text: record.text ?? "")
        case .stop:
            guard let account = pending?.accountID else { throw CockpitPortError.rejected(code: "", text: "Stopp ohne Konto") }
            return try await port.stop(requestID: id, sessionID: session, accountID: account,
                                       threadID: pending?.threadID ?? "none")
        case .goal: return try await port.goal(requestID: id, sessionID: session, text: pending?.text ?? record.text ?? "")
        case .watch: throw CockpitPortError.rejected(code: "", text: "Eine Wache ruft kein Werkzeug auf")
        }
    }

    private func apply(_ receipt: CockpitReceipt, to requestID: String) async -> [CockpitOutbound] {
        guard let record = await store.load().requests[requestID] else { return [] }
        let stage: CockpitStage = switch receipt.phase {
        case .queued, .sending: .relayed
        case .delivered: record.intent == .note ? .answered : .relayed
        case .answered, .done: .answered
        case .failed: .failed
        case .unknown: .unknown
        }
        let firstAnswer = receipt.answer != nil && record.answer == nil
        let detail = stage == .failed ? receipt.reason : Self.receiptText(receipt.phase, intent: record.intent)
        let changed = record.stage != stage || record.detail != detail
        await store.mutate { state in
            state.requests[requestID]?.stage = stage
            state.requests[requestID]?.receiptSeen = true
            state.requests[requestID]?.retryable = false
            state.requests[requestID]?.detail = detail
            state.requests[requestID]?.updatedAt = self.now()
            if let answer = receipt.answer, firstAnswer {
                state.requests[requestID]?.answer = answer
                state.append(CockpitMessage(role: .cockpit, text: answer, kind: .answer, requestID: requestID),
                             to: record.conversation)
            }
        }
        var out: [CockpitOutbound] = changed ? [self.stage(requestID, record.conversation, stage, detail)] : []
        if let answer = receipt.answer, firstAnswer {
            out.append(.reply(CockpitReplyEvent(requestID: requestID, conversation: record.conversation,
                                                kind: .answer, text: answer, at: now())))
        }
        if record.intent == .answer, stage == .answered || stage == .relayed, let eventID = record.target?.eventID {
            out += await closeQuestion(eventID, text: "Antwort übergeben.")
        }
        return out
    }

    private func deliveryFailed(_ requestID: String, error: Error) async -> [CockpitOutbound] {
        guard let record = await store.load().requests[requestID] else { return [] }
        let portError = error as? CockpitPortError ?? .helperDown(error.localizedDescription)
        switch portError {
        case .notRunning, .helperDown, .threadNotLoaded:
            setReachability(portError == .threadNotLoaded ? reachability : .notRunning)
            await store.mutate { $0.requests[requestID]?.stage = .accepted }
            return await keepWaiting(requestID, error: portError)
        case .helperAccountMissing where reachability == .notRunning:
            // `cockpit_tasks` says closed as well: the old helper without snapshot, wait like for a closed Cockpit.
            await store.mutate { $0.requests[requestID]?.stage = .accepted }
            return await keepWaiting(requestID, error: CockpitPortError.notRunning)
        case .sourceUnavailable, .helperAccountMissing:
            // The Cockpit runs but the path is missing: a bounded retry, then a visible end; the reachability
            // stays as `cockpit_tasks` said, so the status line does not flicker.
            let first = record.sourceUnavailableSince ?? now()
            let tries = record.attempts
            if tries >= configuration.sourceUnavailableTries || now().timeIntervalSince(first) > configuration.sourceUnavailableWindow {
                return [await finish(requestID, .failed, portError == .sourceUnavailable
                    ? "SOURCE_UNAVAILABLE: \(CockpitRejection.messagePathMissing.text) (§4.N1)"
                    : "HELPER_ACCOUNT_MISSING: Orchestrator nicht erreichbar; nichts wurde zugestellt.")]
            }
            await store.mutate { state in
                state.requests[requestID]?.stage = .accepted
                state.requests[requestID]?.sourceUnavailableSince = first
            }
            return await keepWaiting(requestID, error: portError)
        case .unknown(let detail):
            return [await finish(requestID, .unknown, "Übergabe unklar: \(detail)")]
        case .threadMismatch:
            return await threadChanged(record)
        case .questionGone:
            var out = [await finish(requestID, .answered, CockpitRejection.questionGone.text)]
            if let eventID = record.target?.eventID {
                out += await closeQuestion(eventID, text: CockpitRejection.questionGone.text)
            }
            return out
        case .controlOff(let code):
            setReachability(.controlOff)
            return [await finish(requestID, .failed, "\(CockpitRejection.controlOff.text) \(code)")]
        case .requestNotFound, .rejected:
            return [await finish(requestID, .failed, portError.errorDescription)]
        }
    }

    /// A note or stop was refused for an old thread (N13): read the tasks once. A note goes once more
    /// with the new thread; a stop needs a new card. Never a silent redirect.
    private func threadChanged(_ record: CockpitRequestRecord) async -> [CockpitOutbound] {
        let previousThread = record.intent == .note
            ? record.sessionThreadID
            : await store.load().pending.last(where: { $0.requestID == record.requestID })?.threadID
        let out = (try? await refreshTasks()) ?? []
        guard let session = await store.load().sessions[record.conversation.sessionID],
              session.threadID != previousThread, record.attempts < 2 else {
            return out + [await finish(record.requestID, .failed, CockpitPortError.threadMismatch.errorDescription)]
        }
        if record.intent == .stop || record.intent == .goal {
            await store.mutate { state in
                state.requests[record.requestID]?.stage = .accepted
                state.requests[record.requestID]?.confirmed = false
                state.requests[record.requestID]?.detail = "Thread geändert – bitte neu bestätigen."
            }
            return out + (await askConfirmation(record, session: session))
        }
        await store.mutate { state in
            state.requests[record.requestID]?.stage = .accepted
            state.requests[record.requestID]?.sessionThreadID = session.threadID
        }
        return out + (await deliver(record.requestID))
    }

    private func finish(_ requestID: String, _ stage: CockpitStage, _ detail: String?) async -> CockpitOutbound {
        let conversation = await store.mutate { state -> CockpitConversationID in
            state.requests[requestID]?.stage = stage
            state.requests[requestID]?.detail = detail
            state.requests[requestID]?.retryable = false
            state.requests[requestID]?.updatedAt = self.now()
            return state.requests[requestID]?.conversation ?? .orchestrator
        }
        return self.stage(requestID, conversation, stage, detail)
    }

    // MARK: - Watches (N3, N4, P5)

    private func startWatch(_ record: CockpitRequestRecord, session: CockpitSessionInfo) async -> [CockpitOutbound] {
        let since = session.goalStart ?? now().addingTimeInterval(-Double(configuration.watchDays) * 86_400)
        let rows: [CockpitCompletionRow]
        do {
            rows = try await allCompletions(since: since).filter { $0.sessionID == session.sessionID }
        } catch {
            return await keepWaiting(record.requestID, error: error)
        }
        // "Already done" only after the current start; an older record (before a reopen) is baseline only.
        if let start = session.goalStart,
           let done = rows.filter({ $0.endedAt >= start || ($0.startedAt ?? .distantPast) >= start })
           .max(by: { $0.endedAt < $1.endedAt }) {
            return await fazit(done, requestID: record.requestID, conversation: record.conversation, prefix: "Ist schon fertig")
        }
        let days = min(record.target?.watchDays ?? configuration.watchDays, configuration.watchDays)
        let watch = CockpitWatch(requestID: record.requestID, sessionID: session.sessionID, since: since,
                                 baseline: rows.map(\.delegationID), createdAt: now(),
                                 expiresAt: now().addingTimeInterval(Double(max(days, 1)) * 86_400))
        await store.mutate { state in
            state.watches.removeAll { $0.requestID == record.requestID }
            state.watches.append(watch)
        }
        let finished = await finish(record.requestID, .relayed, "Ich melde mich, sobald das Cockpit die Session abschließt.")
        return [finished]
    }

    private func allCompletions(since: Date) async throws -> [CockpitCompletionRow] {
        var rows: [CockpitCompletionRow] = []
        var cursor: String?
        for _ in 0..<40 {
            let page = try await port.completions(since: since, cursor: cursor)
            rows += page.rows
            guard let next = page.nextCursor, next != cursor, !page.rows.isEmpty else { break }
            cursor = next
        }
        return rows
    }

    private func fireWatches() async -> [CockpitOutbound] {
        let watches = await store.load().watches
        guard !watches.isEmpty else { return [] }
        var out: [CockpitOutbound] = []
        for watch in watches {
            let conversation = CockpitConversationID.session(watch.sessionID)
            if watch.expiresAt <= now() {
                await store.mutate { $0.watches.removeAll { $0.id == watch.id } }
                out.append(await finish(watch.requestID, .expired, "Wache abgelaufen, ohne dass die Session abschloss."))
                continue
            }
            guard let rows = try? await allCompletions(since: watch.since) else { continue }
            guard let hit = rows.filter({ $0.sessionID == watch.sessionID && !watch.baseline.contains($0.delegationID) })
                .max(by: { $0.endedAt < $1.endedAt }) else { continue }
            await store.mutate { $0.watches.removeAll { $0.id == watch.id } }
            // The card shows when the session finished, also when the service read it hours later (it was off, or the
            // Cockpit was unreachable). Never later than now. "Ist schon fertig" keeps now: it must not sort before
            // its own order.
            out += await fazit(hit, requestID: watch.requestID, conversation: conversation, prefix: "Fertig",
                               at: min(hit.endedAt, now()))
        }
        return out
    }

    /// Result plus summary of the completion, without a model, exactly once.
    private func fazit(_ row: CockpitCompletionRow, requestID: String, conversation: CockpitConversationID,
                       prefix: String, at: Date? = nil) async -> [CockpitOutbound] {
        let at = at ?? now()
        let summary = row.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = "\(prefix) (\(row.result)). Fazit: \(summary.isEmpty ? "ohne Zusammenfassung" : summary)"
        await store.mutate { state in
            state.requests[requestID]?.stage = .answered
            state.requests[requestID]?.detail = "Wache erfüllt"
            state.requests[requestID]?.updatedAt = self.now()
            state.append(CockpitMessage(date: at, role: .cockpit, text: text, kind: .completion, requestID: requestID),
                         to: conversation)
        }
        return [.reply(CockpitReplyEvent(requestID: requestID, conversation: conversation, kind: .completion,
                                         text: text, at: at)),
                stage(requestID, conversation, .answered, "Wache erfüllt")]
    }

    // MARK: - Tick

    /// `ingest` only stops new events; an order accepted before the reset, an open question or a watch would still
    /// move here. So the tick starts nothing either: no call to the Cockpit, no new event for the room besides the
    /// status, which reports `recouple`. What is open waits; the new coupling restarts the service's runtime, and
    /// its first tick goes on. The tick asks every time, so one wrong reading does not leave `recouple` standing.
    /// Ceiling: events already in the service's backlog still go out; they are encrypted for trusted devices only
    /// (§1.3 Nr. 4).
    public func tick(identityChanged: Bool = false) async -> [CockpitOutbound] {
        guard await store.health() == .ok else {
            serviceState = .storeFailed
            return [statusEvent(force: false)].compactMap { $0 }
        }
        if serviceState == .storeFailed { serviceState = .running }
        if identityChanged {
            serviceState = .recouple
            return [statusEvent(force: false)].compactMap { $0 }
        }
        if serviceState == .recouple { serviceState = .running }
        var out: [CockpitOutbound] = []
        let state = await store.load()
        let busy = !state.watches.isEmpty || !state.openQuestions.isEmpty
            || state.requests.values.contains { $0.stage.isOpen && $0.stage != .awaitingConfirmation }
        let due = busy || lastQueryAt.map { now().timeIntervalSince($0) >= configuration.idleQueryInterval } ?? true
        if due {
            lastQueryAt = now()
            if let tasksOut = try? await refreshTasks(readingSessions: true) { out += tasksOut }
            if reachability != .notRunning { out += await refreshQuestions() }
            out += await moveRecords()
            if reachability == .connected || reachability == .controlOff { out += await fireWatches() }
        }
        if let status = statusEvent(force: false) { out.append(status) }
        return out
    }

    private func moveRecords() async -> [CockpitOutbound] {
        var out: [CockpitOutbound] = []
        let records = await store.load().requests.values.sorted { $0.sentAt < $1.sentAt }
        let open = records.filter { $0.stage.isOpen }.count
        for record in records where !inFlight.contains(record.requestID) {
            switch record.stage {
            case .accepted where now().timeIntervalSince(record.sentAt) > configuration.staleAfter:
                out.append(await finish(record.requestID, .expired,
                                        "Auftrag vom \(Self.day(record.sentAt)) ist verfallen; bitte neu senden."))
            case .accepted where record.retryable && open <= configuration.openLimit && reachability != .notRunning:
                out += await advance(record.requestID)
            case .relayed where record.intent != .watch
                && now().timeIntervalSince(record.sentAt) > configuration.staleAfter:
                // F8: a status that never answers must not keep the query alive forever. A watch has its own end.
                out.append(await finish(record.requestID, .unknown,
                                        "Übergabe unklar: keine Rückmeldung des Cockpits seit \(Self.day(record.sentAt))."))
            case .relaying where !record.receiptSeen, .relayed:
                out += await readStatus(record)
            default:
                continue
            }
        }
        return out
    }

    /// `relaying` after a crash reads the status first; `REQUEST_NOT_FOUND` there means it never arrived and
    /// is sent once more. From `relayed` it means `unknown` (N7). The tick never touches
    /// `awaitingConfirmation` or `expired` (B1).
    private func readStatus(_ record: CockpitRequestRecord) async -> [CockpitOutbound] {
        guard record.intent != .watch else { return [] }
        do {
            let receipt = try await port.status(requestID: record.requestID, intent: record.intent)
            return await apply(receipt, to: record.requestID)
        } catch CockpitPortError.requestNotFound {
            if record.stage == .relaying, !record.resentAfterNotFound {
                await store.mutate { state in
                    state.requests[record.requestID]?.resentAfterNotFound = true
                    state.requests[record.requestID]?.stage = .accepted
                    state.requests[record.requestID]?.retryable = true
                }
                return await advance(record.requestID)
            }
            return [await finish(record.requestID, .unknown, "Übergabe unklar (REQUEST_NOT_FOUND).")]
        } catch {
            return []
        }
    }

    // MARK: - Cockpit state into the room

    /// `cockpit_tasks` is both the reachability check and the session source (N2, §1.1). The tick also reads

    @discardableResult
    private func refreshTasks(readingSessions: Bool = false) async throws -> [CockpitOutbound] {
        // Sessions first: the task rows below go into the store without another await, so a slower (paged) sessions
        // read cannot write an older account/thread over one a concurrent order already stored.
        // A helper from before §4.1 or a stale snapshot gives no rows: the names stay as they are.
        if readingSessions, let listed = try? await port.sessions() {
            sessionRows = Dictionary(listed.map { ($0.sessionID, $0) }, uniquingKeysWith: { $1 })
        }
        let rows: [CockpitTaskRow]
        do {
            rows = try await port.tasks()
        } catch let error as CockpitPortError {
            if case .controlOff = error {} else { setReachability(.notRunning) }
            throw error
        }
        if reachability != .controlOff { setReachability(.connected) }
        let named = sessionRows
        let now = now()
        return await store.mutate { state in
            var meta: [CockpitOutbound] = []
            var tasked: Set<String> = []
            for row in rows where row.isVisible {
                guard let id = row.sessionID else { continue }
                tasked.insert(id)
                let firstSeen = state.sessions[id]?.firstSeen ?? now
                state.sessions[id] = CockpitSessionInfo(sessionID: id, accountID: row.accountID, threadID: row.threadID,
                                                        objective: row.objective, goalStart: row.goalStart,
                                                        addressable: row.isAddressable, firstSeen: firstSeen)
                let conversation = CockpitConversationID.session(id)
                let display = CockpitSessionAnzeige(task: row, session: named[id],
                                                    known: state.conversations[conversation.rawValue], firstSeen: firstSeen)
                meta += Self.rename(conversation, to: display, in: &state)
            }
            // Conversations of sessions without a task: the fallback of an earlier question, also a stored one from

            for known in state.conversations.values.sorted(by: { $0.id < $1.id }) where known.kind == .session {
                let conversation = known.conversationID
                guard !tasked.contains(conversation.sessionID), let row = named[conversation.sessionID] else { continue }
                meta += Self.rename(conversation, to: CockpitSessionAnzeige(unlisted: row, known: known, at: now),
                                    in: &state)
            }
            return meta
        }
    }

    /// The meta event goes out only when project or label changed.
    private static func rename(_ conversation: CockpitConversationID, to display: CockpitSessionAnzeige,
                               in state: inout CockpitState) -> [CockpitOutbound] {
        let known = state.conversations[conversation.rawValue]
        guard known?.title != display.project || known?.subtitle != display.session else { return [] }
        state.ensureConversation(conversation, title: display.project, subtitle: display.session)
        return [.meta(CockpitMetaEvent(conversation: conversation, title: display.project, subtitle: display.session))]
    }

    private func refreshQuestions() async -> [CockpitOutbound] {
        let rows: [CockpitQuestionRow]
        do {
            rows = try await port.questions()
        } catch CockpitPortError.controlOff {
            setReachability(.controlOff)
            return []
        } catch {
            return []
        }
        if reachability == .controlOff { setReachability(.connected) }
        var out: [CockpitOutbound] = []
        let current = Dictionary(rows.map { ($0.eventID, $0) }, uniquingKeysWith: { $1 })
        offeneFragen = current.keys.sorted()
        let known = await store.load().questions
        for row in rows {
            let previous = known[row.eventID]
            let info = CockpitQuestionInfo(eventID: row.eventID, eventRevision: row.eventRevision, title: row.title,
                                           options: row.options)
            if let previous, previous.info.eventRevision == row.eventRevision {

                if previous.open, !row.options.isEmpty, previous.info.options != row.options {
                    out += await publishOptions(info, of: previous)
                }
                // A question we closed (answered) stays closed until the Cockpit publishes a new revision.
                continue
            }
            let conversation = CockpitConversationID.session(row.sessionID)
            let text = previous == nil ? row.text : "Frage hat sich geändert: \(row.text)"
            // A session nobody listed before: its project from `cockpit_sessions`, else the fallback until a later
            // tick knows it. An existing conversation keeps its name; `refreshTasks` is the one place that renames.
            let display = CockpitSessionAnzeige(unlisted: sessionRows[row.sessionID], questionTitle: row.title, at: now())
            let created = await store.mutate { state -> Bool in
                state.questions[row.eventID] = CockpitQuestionState(info: info, sessionID: row.sessionID, text: row.text)
                let created = state.conversations[conversation.rawValue] == nil
                if created { state.ensureConversation(conversation, title: display.project, subtitle: display.session) }
                state.append(CockpitMessage(role: .cockpit, text: text, kind: .question, question: info), to: conversation)
                return created
            }
            if created {
                out.append(.meta(CockpitMetaEvent(conversation: conversation, title: display.project,
                                                   subtitle: display.session)))
            }
            out.append(.reply(CockpitReplyEvent(conversation: conversation, kind: .question, text: text,
                                                question: info, at: now())))
        }
        for question in known.values where question.open && current[question.info.eventID] == nil {
            out += await closeQuestion(question.info.eventID, text: "Rückfrage ist nicht mehr offen.")
        }
        return out
    }

    /// The question is republished with its options; the app updates the open question instead of adding a second
    /// one, and the transport records the new room event as the one an answer replies to (N12).
    private func publishOptions(_ info: CockpitQuestionInfo, of question: CockpitQuestionState) async -> [CockpitOutbound] {
        await store.mutate { $0.questions[info.eventID]?.info = info }
        return [.reply(CockpitReplyEvent(conversation: .session(question.sessionID), kind: .question,
                                         text: question.text, question: info, at: now()))]
    }

    private func closeQuestion(_ eventID: String, text: String) async -> [CockpitOutbound] {
        guard let question = await store.load().questions[eventID], question.open else { return [] }
        let conversation = CockpitConversationID.session(question.sessionID)
        await store.mutate { state in
            state.questions[eventID]?.open = false
            state.append(CockpitMessage(role: .system, text: text, kind: .questionClosed, question: question.info),
                         to: conversation)
        }
        return [.reply(CockpitReplyEvent(conversation: conversation, kind: .questionClosed, text: text,
                                         question: question.info, at: now()))]
    }

    // MARK: - Status and heartbeat (§1.3 Nr. 7, §1.7)

    private func setReachability(_ value: CockpitReachability) {
        guard value != reachability else { return }
        reachability = value
        reachabilitySince = now()
    }

    private func statusEvent(force: Bool) -> CockpitOutbound? {
        let event = CockpitStatusEvent(service: serviceState, cockpit: reachability, since: reachabilitySince, at: now(),
                                       open: offeneFragen)
        let changed = lastStatusSent.map {
            $0.service != event.service || $0.cockpit != event.cockpit || $0.open != event.open
        } ?? true
        let beat = lastStatusSent.map { now().timeIntervalSince($0.at) >= configuration.heartbeat } ?? true
        guard force || changed || beat else { return nil }
        lastStatusSent = event
        return .status(event)
    }

    public func currentStatus() -> CockpitStatusEvent {
        CockpitStatusEvent(service: serviceState, cockpit: reachability, since: reachabilitySince, at: now(),
                           open: offeneFragen)
    }

    // MARK: - Helpers

    private func stage(_ requestID: String, _ conversation: CockpitConversationID, _ stage: CockpitStage,
                       _ detail: String?, code: String? = nil) -> CockpitOutbound {
        .stage(CockpitStageEvent(requestID: requestID, conversation: conversation, stage: stage, detail: detail,
                                 code: code, at: now()))
    }

    private static func receiptText(_ phase: CockpitPhase, intent: CockpitIntent) -> String {
        switch phase {
        case .queued: "Ans Cockpit gegeben"
        case .sending: intent == .info || intent == .task ? "Orchestrator prüft" : "Cockpit führt aus"
        case .delivered: intent == .note ? "Hinweis zugestellt" : "Orchestrator prüft"
        case .answered: "Antwort da"
        case .done: "Erledigt"
        case .failed: "Fehler"
        case .unknown: "Übergabe unklar"
        }
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().hour().minute())
    }
}
