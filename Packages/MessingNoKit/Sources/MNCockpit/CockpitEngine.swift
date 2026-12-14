import Foundation

/// Turns trusted orders into information, confirmed actions, hints, answers and watches, and Cockpit state
/// into room events. The one place where state changes; the transport only carries what it returns.
/// Contract: `docs/design/cockpit-chat/ARCHITEKTUR.md` §1.5–§1.7.
public actor CockpitEngine {
    public struct Configuration: Sendable {
        public var terminals: (any CockpitTerminalPort)?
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

    let store: CockpitStore
    let port: any CockpitPort
    let now: @Sendable () -> Date
    public let configuration: Configuration
    var inFlight: Set<String> = []
    var reachability: CockpitReachability = .unknown
    var reachabilitySince: Date
    var serviceState: CockpitServiceState = .running
    var lastStatusSent: CockpitStatusEvent?
    /// The open questions of the last successful read, sorted; carried by every status (`CockpitStatusEvent.open`).
    var offeneFragen: [String]?
    var lastQueryAt: Date?
    var refreshRequested = false
    var lastRefreshRequest: Date?
    /// Live destinations. Account and thread bindings stay local to the service.
    var terminals: [String: CockpitRecipient] = [:]
    var missingQuestions: [String: Date] = [:]
    var writingTerminals: Set<String> = []
    var sessionRows: [String: CockpitSessionRow] = [:]
    /// Ephemeral authorization for image fragments. A restart intentionally loses it, so stored request metadata
    /// can never be used to resume or replay a picture.
    var imageOrders: Set<String> = []
    var imageBuffer = CockpitImageBuffer()
    /// Pictures being handed to their session right now: the tick must not judge them as interrupted.
    var imageHandoffs: Set<String> = []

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
    /// Stored labels from before the N11 filter (or a pre-#58 raw goal title) are filtered again on the way out.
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
        case .refresh:
            // No command, receipt or second poll loop. Coalesce requests at the next normal service tick.
            if serviceState == .running, lastRefreshRequest.map({ now().timeIntervalSince($0) >= 10 }) ?? true {
                lastRefreshRequest = now()
                refreshRequested = true
            }
            return []
        case .order(let order, let relatesTo):
            return await handleOrder(order, eventID: facts.eventID, relatesTo: relatesTo)
        case .confirm(let confirm):
            return await handleConfirm(confirm, eventID: facts.eventID)
        case .imagePart(let part, let senderDeviceID):
            return await handleImagePart(part, senderDeviceID: senderDeviceID)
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
        if stored.isImageNote { imageOrders.insert(stored.requestID) }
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
    func advance(_ requestID: String) async -> [CockpitOutbound] {
        guard !inFlight.contains(requestID) else { return [] }
        inFlight.insert(requestID)
        defer { inFlight.remove(requestID) }
        guard let record = await store.load().requests[requestID], record.stage == .accepted else { return [] }
        let confirmed = record.confirmed
        if record.isImageNote {
            guard !imageHandoffs.contains(requestID) else { return [] }
            guard imageOrders.contains(requestID), now().timeIntervalSince(record.sentAt) < CockpitImagePart.maximumAge else {
                imageOrders.remove(requestID)
                return [await finish(requestID, .failed, "Bildübertragung wurde unterbrochen. Bitte neu senden.")]
            }
            // Fragments alone do not reach a provider; only `handleImagePart` can perform the one-shot handoff.
            return []
        }
        if record.intent == .answer, record.target?.eventID?.hasPrefix("terminal:") == true {
            return await terminalDelivery(record)
        }
        if record.intent == .note, let binding = record.target?.binding {
            guard serviceState == .running, now().timeIntervalSince(record.sentAt) < 300 else {
                return [await finish(requestID, .failed, "Session nicht mehr aktuell.")]
            }
            let id = record.conversation.sessionID
            if terminals[id] != nil { return await terminalDelivery(record) }
            guard let listed = try? await port.sessions(),
                  let row = listed.first(where: { $0.sessionID == id }), row.recipient?.run == binding else {
                return [await finish(requestID, .failed, "Session nicht mehr erreichbar. Bitte erneut auswählen.")]
            }
            await store.mutate { $0.requests[requestID]?.sessionThreadID = row.threadID }
            return await deliver(requestID)
        }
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

    func keepWaiting(_ requestID: String, error: Error) async -> [CockpitOutbound] {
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

    func deliver(_ requestID: String) async -> [CockpitOutbound] {
        guard let record = await store.load().requests[requestID] else { return [] }
        let pending = await store.load().pending.last { $0.requestID == requestID && $0.used }
        await store.mutate { state in
            state.requests[requestID]?.stage = .relaying
            state.requests[requestID]?.attempts += 1
            state.requests[requestID]?.updatedAt = self.now()
        }
        // A retry after a failed hand-over says nothing new: `relaying` goes into the room once per order (#59).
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

    func apply(_ receipt: CockpitReceipt, to requestID: String) async -> [CockpitOutbound] {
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

    func deliveryFailed(_ requestID: String, error: Error) async -> [CockpitOutbound] {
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

    func finish(_ requestID: String, _ stage: CockpitStage, _ detail: String?) async -> CockpitOutbound {
        let conversation = await store.mutate { state -> CockpitConversationID in
            state.requests[requestID]?.stage = stage
            state.requests[requestID]?.detail = detail
            state.requests[requestID]?.retryable = false
            state.requests[requestID]?.updatedAt = self.now()
            return state.requests[requestID]?.conversation ?? .orchestrator
        }
        return self.stage(requestID, conversation, stage, detail)
    }

    // MARK: - Helpers

    func stage(_ requestID: String, _ conversation: CockpitConversationID, _ stage: CockpitStage,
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

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().hour().minute())
    }
}
