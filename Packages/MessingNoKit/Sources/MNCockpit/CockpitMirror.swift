import Foundation

/// The app's read-only view of the transport room. It never executes anything: it records the user's own
/// orders and shows what the service publishes. Like the service it trusts only the service account's
/// pinned device in the registered room, with `shieldStateStrict == .none` (§1.3 Nr. 5).
public actor CockpitMirror {
    private let store: CockpitStore
    private let userID: String
    private let serviceUserID: String
    private let roomID: String
    private let servicePin: CockpitDevicePin?

    public init(store: CockpitStore, userID: String, serviceUserID: String, roomID: String,
                servicePin: CockpitDevicePin?) {
        self.store = store
        self.userID = userID
        self.serviceUserID = serviceUserID
        self.roomID = roomID
        self.servicePin = servicePin
    }

    public func snapshot() async -> CockpitState { await store.load() }

    /// The coupling this mirror trusts, as recorded with every status it takes over.
    public nonisolated var origin: String? {
        servicePin.map { Self.origin(roomID: roomID, serviceUserID: serviceUserID, pin: $0) }
    }

    static func origin(roomID: String, serviceUserID: String, pin: CockpitDevicePin) -> String {
        [roomID, serviceUserID, pin.deviceID, pin.curve25519Key].joined(separator: " ") // gitleaks:allow (öffentlicher Geräteschlüssel)
    }

    /// Status and heartbeat of another coupling are dropped: after taking over a different service, the composer
    /// opens only with the first trusted status of that service (review 2b N2).
    public func dropForeignStatus() async {
        let origin = origin
        await store.mutate { state in
            guard state.statusOrigin != origin else { return }
            state.status = nil
            state.lastHeartbeat = nil
            state.statusOrigin = nil
        }
    }

    /// The one chat shows every conversation, so opening it reads them all (#60).
    public func markRead() async {
        await store.mutate { state in
            for key in state.conversations.keys { state.conversations[key]?.unread = false }
        }
    }

    func trusted(_ facts: CockpitEventFacts) -> Bool {
        guard let pin = servicePin else { return false }
        return facts.room.roomID == roomID && facts.room.isUsable && facts.encryptedOnWire && !facts.redacted
            && facts.shield == .none && facts.sender == serviceUserID
            && facts.senderDeviceID == pin.deviceID && facts.senderCurve25519Key == pin.curve25519Key // gitleaks:allow
    }

    public func ingest(_ facts: CockpitEventFacts) async {
        let decoder = CockpitCoding.decoder()
        let data = Data(facts.body.utf8)
        if facts.eventType == CockpitEventType.order, facts.sender == userID, facts.room.roomID == roomID {
            // F6: an own order counts only as the SDK proves it: encrypted, not redacted, strict shield none. A
            // clear-text event "from the user" that the server slipped in is not shown as sent.
            guard facts.encryptedOnWire, !facts.redacted, facts.shield == .none else { return }
            guard let order = try? decoder.decode(CockpitOrderEvent.self, from: data) else { return }
            await store.mutate { state in Self.recordSent(order, in: &state) }
            return
        }
        guard trusted(facts) else { return }
        switch facts.eventType {
        case CockpitEventType.stage:
            guard let event = try? decoder.decode(CockpitStageEvent.self, from: data) else { return }
            await store.mutate { state in Self.apply(event, to: &state) }
        case CockpitEventType.reply:
            guard let event = try? decoder.decode(CockpitReplyEvent.self, from: data) else { return }
            await store.mutate { state in Self.apply(event, roomEventID: facts.eventID, to: &state) }
        case CockpitEventType.confirmRequest:
            guard let event = try? decoder.decode(CockpitConfirmRequest.self, from: data) else { return }
            await store.mutate { state in
                state.pending.removeAll { $0.requestID == event.requestID && !$0.used }
                state.pending.append(CockpitPendingAction(id: event.actionID, requestID: event.requestID,
                                                          intent: event.intent, conversation: event.conversation,
                                                          summary: event.summary, paramsHash: event.paramsHash,
                                                          expiresAt: event.expiresAt))
                state.ensureConversation(event.conversation)
            }
        case CockpitEventType.meta:
            guard let event = try? decoder.decode(CockpitMetaEvent.self, from: data) else { return }
            await store.mutate { $0.ensureConversation(event.conversation, title: event.title, subtitle: event.subtitle) }
        case CockpitEventType.status:
            guard let event = try? decoder.decode(CockpitStatusEvent.self, from: data) else { return }
            let origin = origin
            await store.mutate { state in
                guard state.statusOrigin != origin || event.at >= (state.lastHeartbeat ?? .distantPast) else { return }
                state.status = event
                state.lastHeartbeat = event.at
                state.statusOrigin = origin
                Self.schliesseFehlende(event, in: &state)
            }
        default:
            return
        }
    }

    /// The status's full list closes what a lost or missed `questionClosed` left open (answered in the Cockpit while
    /// the phone slept, a close the service never sent). A question published after the status is not in it yet and
    /// stays; a status without a list closes nothing.
    public static func schliesseFehlende(_ event: CockpitStatusEvent, in state: inout CockpitState) {
        guard let offen = event.open.map(Set.init) else { return }
        for (id, frage) in state.questions where frage.open && !offen.contains(id)
            && (frage.publishedAt ?? .distantPast) <= event.at {
            state.questions[id]?.open = false
        }
    }

    /// The user's own order, recorded once whether it comes from the composer or back from the room.
    public static func recordSent(_ order: CockpitOrderEvent, in state: inout CockpitState) {
        guard state.requests[order.requestID] == nil else { return }
        var record = CockpitRequestRecord(requestID: order.requestID, conversation: order.conversation,
                                          intent: order.intent, text: order.text, target: order.target,
                                          stage: .accepted, sentAt: order.sentAt, now: order.sentAt)
        record.detail = "Gesendet"
        record.receiptSeen = false
        state.requests[order.requestID] = record
        let text = order.trimmedText.isEmpty ? intentLine(order.intent) : order.trimmedText
        state.append(CockpitMessage(date: order.sentAt, role: .user, text: text, requestID: order.requestID),
                     to: order.conversation)
        state.conversations[order.conversation.rawValue]?.unread = false
    }

    static func apply(_ event: CockpitStageEvent, to state: inout CockpitState) {
        state.ensureConversation(event.conversation)
        // `receiptSeen` marks on the app side that the service has seen the order at all.
        state.requests[event.requestID]?.receiptSeen = true
        state.requests[event.requestID]?.stage = event.stage
        state.requests[event.requestID]?.detail = event.detail
        state.requests[event.requestID]?.updatedAt = event.at
        state.requests[event.requestID]?.stageTimes[event.stage.rawValue] = event.at
        if event.stage == .failed || event.stage == .expired || event.stage == .unknown {
            state.append(CockpitMessage(date: event.at, role: .system, text: event.detail ?? event.stage.text,
                                        kind: .notice, requestID: event.requestID), to: event.conversation)
        }
    }

    static func apply(_ event: CockpitReplyEvent, roomEventID: String, to state: inout CockpitState) {
        let kind: CockpitMessage.Kind = switch event.kind {
        case .answer: .answer
        case .question: .question
        case .questionClosed: .questionClosed
        case .completion: .completion
        case .notice: .notice
        }
        if let question = event.question {
            switch event.kind {
            case .question:
                if let known = state.questions[question.eventID], known.info.eventRevision == question.eventRevision {
                    // The same revision again: no second card. The newest publication is the reply target (options
                    // delivered later, or a service that lost its store and published again); a replayed older
                    // event changes nothing (#58, N12).
                    let published = known.publishedAt ?? .distantPast
                    let lateOptions = !question.options.isEmpty && question.options != known.info.options
                    if known.open, roomEventID != known.roomEventID,
                       event.at > published || (event.at == published && lateOptions) {
                        if !question.options.isEmpty { state.questions[question.eventID]?.info = question }
                        state.questions[question.eventID]?.roomEventID = roomEventID
                        state.questions[question.eventID]?.publishedAt = event.at
                    }
                    return
                }
                // A delayed question must not revive a card absent from the newer full status.
                if let status = state.status, let open = status.open, event.at <= status.at,
                   !open.contains(question.eventID) { return }
                var fresh = CockpitQuestionState(info: question, sessionID: event.conversation.sessionID,
                                                 text: event.text, roomEventID: roomEventID)
                fresh.publishedAt = event.at
                state.questions[question.eventID] = fresh
            case .questionClosed:
                state.questions[question.eventID]?.open = false
            default:
                break
            }
        }
        // A closed question only leaves the open ones: nothing to read, no unread mark (#60).
        guard event.kind != .questionClosed else { return }
        state.append(CockpitMessage(date: event.at, role: .cockpit, text: event.text, kind: kind,
                                    requestID: event.requestID, question: event.question, roomEventID: roomEventID),
                     to: event.conversation)
    }

    static func intentLine(_ intent: CockpitIntent) -> String {
        switch intent {
        case .info: "Nachricht"
        case .task: "Auftrag"
        case .note: "Hinweis · keine Anweisung"
        case .answer: "Antwort"
        case .stop: "Session stoppen"
        case .goal: "Ziel setzen"
        case .watch: "Benachrichtige mich, wenn die Session fertig ist"
        }
    }
}
