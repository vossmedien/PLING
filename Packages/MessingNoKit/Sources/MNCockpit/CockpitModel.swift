import Foundation
import Observation

/// Sends one cockpit event into the transport room. The app implements it with its own Matrix client; the
/// lab records. `relatesTo` makes the event a Matrix reply to that room event (N12).
@MainActor public protocol CockpitSender: Sendable {
    func send(eventType: String, body: String, relatesTo: String?) async throws
}

/// One message of the cockpit chat; `context` names project and session when a session said it.
public struct CockpitChatMessage: Identifiable, Equatable, Sendable {
    public let message: CockpitMessage
    public let context: String?
    /// The conversation it was said in: the orchestrator's or a session's.
    public let source: CockpitConversationID

    public var id: UUID { message.id }
}

/// The chat's view state. Reads the local mirror, writes orders through `CockpitSender`; whether an event
/// becomes an order is the service's decision, never the app's.
@Observable
@MainActor
public final class CockpitModel {
    /// No `accepted` within this time shows "Nicht angenommen" with "Erneut senden" (§1.1).
    public static let acceptanceTimeout = CockpitAntwortStatus.acceptanceTimeout
    /// A heartbeat older than this shows "Dienst nicht erreichbar" before sending (§1.7).
    public static let heartbeatStale: TimeInterval = 12 * 60

    public private(set) var state = CockpitState()
    public private(set) var error: String?
    public var drafts: [String: String] = [:]
    /// Device-local choice for the composer. It never enters the Cockpit mirror or store.
    public private(set) var selectedRecipient: CockpitRecipient?
    /// Open questions to choose from when an answer is not unambiguous (N12).
    public private(set) var choice: [CockpitQuestionState] = []
    /// Exactly the text the choice sends: the typed answer or the refused request's text, never a later draft.
    public private(set) var choiceText = ""
    /// The choice was opened from that composer; only then does sending clear its draft.
    public private(set) var choiceComposer: CockpitConversationID?
    /// The chat the refused or ambiguous answer came from; the choice answers from there, whatever chat is shown.
    private var choiceConversation: CockpitConversationID?
    /// Answers between the tap and their record in the store; a second tap meanwhile sends nothing.
    private var answersSending: Set<String> = []
    /// Refused or expired orders whose new attempt is going out or went out (#65 B): a second tap sends nothing.
    private(set) var wiederholt: Set<String> = []
    /// False until the service is set up; the product hides the area until then.
    public private(set) var isConfigured: Bool
    /// Why the registered room does not carry orders (the inbox's check, §1.4), or nil.
    public private(set) var transportProblem: String?

    private let store: CockpitStore?
    private var mirror: CockpitMirror?
    /// Local account and trusted service identity; a recipient never survives either switch.
    private var recipientCoupling: String?
    private var refreshSent: Date?
    public private(set) var refreshFailure = false
    public var waitingForStatus: Bool {
        guard let sent = refreshSent, now().timeIntervalSince(sent) < 20 else { return false }
        return (state.lastHeartbeat ?? .distantPast) < sent && !refreshFailure
    }

    /// The read-only request may be sent before the first heartbeat, only via the already checked mirror.
    public func requestStatus(force: Bool = false) async {
        guard isConfigured, transportProblem == nil, let sender, let mirror else { return }
        let stamp = now()
        if waitingForStatus { return }
        if !force, hasCurrentStatus, let beat = state.lastHeartbeat, stamp.timeIntervalSince(beat) < 45 { return }
        refreshSent = stamp
        refreshFailure = false
        do {
            try await sender.send(eventType: CockpitEventType.refresh, body: CockpitCoding.string(CockpitRefresh(at: stamp)),
                                  relatesTo: nil)
        } catch {
            if self.mirror === mirror, (state.lastHeartbeat ?? .distantPast) < stamp { refreshFailure = true }
        }
    }

    public var hasCurrentStatus: Bool {
        guard canCompose, state.status?.service == .running, let beat = state.lastHeartbeat else { return false }
        return (-60...Self.heartbeatStale).contains(now().timeIntervalSince(beat))
    }
    private var sender: (any CockpitSender)?
    let now: @Sendable () -> Date

    public init(store: CockpitStore? = nil, mirror: CockpitMirror? = nil, sender: (any CockpitSender)? = nil,
                isConfigured: Bool = false, now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.mirror = mirror
        self.sender = sender
        self.isConfigured = isConfigured
        self.now = now
    }

    public func attachSender(_ sender: (any CockpitSender)?) { self.sender = sender }

    func imageTransport() -> (any CockpitSender, Date)? {
        guard canCompose, let sender else { error = transportProblem ?? "Der Cockpit-Dienst ist nicht eingerichtet."; return nil }
        return (sender, now())
    }
    func imageError(_ value: String?) { error = value }
    /// The coupling's registration arrived (or ended): the mirror follows exactly that room and trusts exactly that
    /// service device. Without a registration the area is hidden again and nothing can be sent.
    /// Synchronous, so the room's first events after the registration already meet the mirror.
    public func attachMirror(userID: String?, registration: CockpitRegistration?) {
        if let store, let userID, let registration {
            let coupling = Self.recipientCoupling(userID: userID, registration: registration)
            if recipientCoupling != coupling { selectedRecipient = nil }
            recipientCoupling = coupling
            let mirror = CockpitMirror(store: store, userID: userID, serviceUserID: registration.serviceUserID,
                                       roomID: registration.roomID, servicePin: registration.servicePin)
            if self.mirror?.origin != mirror.origin { refreshSent = nil; refreshFailure = false }
            self.mirror = mirror
            isConfigured = true
            // N2: a status of another coupling no longer counts, also not until the store caught up.
            if state.statusOrigin != mirror.origin {
                state.status = nil
                state.lastHeartbeat = nil
            }
            Task {
                await mirror.dropForeignStatus()
                await refresh()
            }
        } else {
            // The choice stays: a failed room check is often brief, and another coupling clears it above (#104).
            mirror = nil
            isConfigured = false
            Task { await refresh() }
        }
    }

    /// Keeps the user's explicit device-local choice while a session is temporarily absent.
    /// The caller still has to require `selectedRecipientIsCurrent` before enabling send.
    public func selectRecipient(_ recipient: CockpitRecipient?) {
        selectedRecipient = recipient
    }

    public var selectedRecipientIsCurrent: Bool {
        guard let selectedRecipient else { return false }
        return recipients.contains { $0.id == selectedRecipient.id && $0.run == selectedRecipient.run }
    }

    private static func recipientCoupling(userID: String, registration: CockpitRegistration) -> String {
        [userID, registration.roomID, registration.serviceUserID, registration.servicePin.deviceID,
         registration.servicePin.curve25519Key].joined(separator: "\u{0}")
    }

    public func noteTransportProblem(_ problem: String?) { transportProblem = problem }

    /// The composer is open only for a checked room and after a trusted service event (a status from exactly the
    /// pinned service device); until then nothing can be typed or sent (§4 Zustandstabelle, review 2b B1). The status
    /// must come from the coupling trusted now, not from a service taken over before (review 2b N2).
    public var canCompose: Bool {
        isConfigured && transportProblem == nil && state.status != nil && state.statusOrigin == mirror?.origin
    }

    /// The user closed "Welche Rückfrage?" without choosing.
    public func clearChoice() {
        choice = []
        choiceText = ""
        choiceComposer = nil
        choiceConversation = nil
    }

    private func offerChoice(_ questions: [CockpitQuestionState], text: String, from conversation: CockpitConversationID,
                             composer: CockpitConversationID?) {
        choice = questions
        choiceText = text
        choiceComposer = composer
        choiceConversation = conversation
    }

    /// Exactly one chat, the cockpit (#60): what sessions ask and answer shows in it, they have no rows of their
    /// own. Its line is the newest thing the chat shows; it is unread while any conversation of the mirror is, also
    /// one left unread by an older build.
    public var conversations: [CockpitConversation] {
        var cockpit = state.conversations[CockpitConversationID.orchestrator.rawValue]
            ?? CockpitConversation(id: .orchestrator, title: "Cockpit")
        let newest = neuesteKarte
        cockpit.lastLine = newest?.text ?? ""
        if let newest { cockpit.lastAt = newest.date }
        cockpit.unread = state.conversations.values.contains(where: \.unread)
        return [cockpit]
    }

    public func messages(_ conversation: CockpitConversationID) -> [CockpitMessage] {
        state.messages[conversation.rawValue] ?? []
    }

    /// The cockpit chat's messages in the order they happened: the orchestrator's history and what sessions told
    /// the user (answers, completions, failures), each session message with its project and session. Questions show
    /// as cards while they are open, the user's answers as receipts (`answerRequests`).
    public var chatMessages: [CockpitChatMessage] {
        // Sorted keys: a dictionary's own order changes between runs, and equal times must not swap on redraw.
        state.messages.sorted { $0.key < $1.key }.flatMap { key, list -> [CockpitChatMessage] in
            let id = CockpitConversationID(rawValue: key)
            guard id.kind == .session else {
                return list.map { CockpitChatMessage(message: $0, context: nil, source: id) }
            }
            let context = conversationContext(id)
            return list.filter { message in
                switch message.role {
                case .user: request(message.requestID)?.target?.binding != nil
                case .cockpit: message.kind != .question
                case .system: message.kind == .notice && request(message.requestID)?.intent != .answer
                }
            }
            .map { CockpitChatMessage(message: $0, context: context, source: id) }
        }
        // For equal times the conversation order above and the stored order within a conversation hold.
        .enumerated().sorted { ($0.element.message.date, $0.offset) < ($1.element.message.date, $1.offset) }
        .map(\.element)
    }

    /// The cockpit chat shows every pending confirmation, whatever conversation it is for.
    public func pending(_ conversation: CockpitConversationID) -> [CockpitPendingAction] {
        guard hasCurrentStatus else { return [] }
        return state.pending.filter {
            (conversation.kind == .orchestrator || $0.conversation == conversation) && !$0.used && $0.expiresAt > now()
        }
    }

    public func request(_ id: String?) -> CockpitRequestRecord? { id.flatMap { state.requests[$0] } }

    /// The stored history remains available for timestamps and migration even with an expired heartbeat.
    public func currentQuestions(_ conversation: CockpitConversationID) -> [CockpitQuestionState] {
        guard hasCurrentStatus else { return [] }
        return openQuestions(conversation).filter { question in
            if question.info.eventID.hasPrefix("terminal:") {
                return recipients.contains { $0.id == question.sessionID }
            }
            return state.status?.cockpit == .connected
        }
    }

    public func openQuestions(_ conversation: CockpitConversationID) -> [CockpitQuestionState] {
        state.openQuestions.filter { conversation.kind == .orchestrator || $0.sessionID == conversation.sessionID }
    }

    /// Display metadata only; routing continues to use the question's session and room event (N11/N12).
    public func questionContext(_ question: CockpitQuestionState) -> String {
        conversationContext(.session(question.sessionID))
    }

    public func conversationContext(_ id: CockpitConversationID) -> String {
        let conversation = state.conversations[id.rawValue]
        let project = conversation?.displayTitle ?? CockpitSessionAnzeige.unknownProject
        let subtitle = conversation?.displaySubtitle ?? ""
        if subtitle.isEmpty { return project }
        return subtitle.hasPrefix("\(project) · ") ? subtitle : "\(project) · \(subtitle)"
    }

    // MARK: - Times (#65)
    //
    // Every card shows when its event happened, never when it was drawn. A message carries the `at` of its room
    // event (reply, stage), which the service sets when it publishes: its time of reception from the Cockpit.

    /// When the question arrived: the room event that first carried this revision. Options delivered later publish
    /// the question again; that is not a new question and keeps the time.
    public func questionDate(_ question: CockpitQuestionState) -> Date? {
        messages(.session(question.sessionID)).first {
            $0.kind == .question && $0.question?.eventID == question.info.eventID
                && $0.question?.eventRevision == question.info.eventRevision
        }?.date ?? question.publishedAt
    }

    /// When the service asked for the confirmation. `confirm_request` carries only its end, and a card is valid for
    /// `confirmationValidity` (§1.6); the stage event sent with it has the time itself. The earlier of the two: the
    /// service repeats the stage with a new time for a repeated order or a wrong confirmation, and the card must
    /// not jump then. A device that never saw the order has only the card's end.
    public func pendingDate(_ action: CockpitPendingAction) -> Date {
        let fromEnd = action.expiresAt.addingTimeInterval(-Self.confirmationValidity)
        guard let staged = request(action.requestID)?.stageTimes[CockpitStage.awaitingConfirmation.rawValue] else {
            return fromEnd
        }
        return min(staged, fromEnd)
    }

    /// §1.6 "Bestätigung": five minutes, the service's `confirmationSeconds`.
    public static let confirmationValidity: TimeInterval = 300

    /// The day to announce above each entry of the chat, in the order it is drawn: above the first one and above
    /// every entry whose day differs from the entry before it. An entry without a time announces nothing.
    public static func dayBreaks(_ dates: [Date?], calendar: Calendar = .current) -> [Date?] {
        var above: Date?
        return dates.map { date in
            guard let date else { return nil }
            defer { above = date }
            if let above, calendar.isDate(above, inSameDayAs: date) { return nil }
            return calendar.startOfDay(for: date)
        }
    }

    /// Answer receipts of this chat that are still worth showing; finished ones leave after a short while.
    public func answerRequests(from origin: CockpitConversationID) -> [CockpitRequestRecord] {
        let now = now()
        return state.requests.values.filter { record in
            record.intent == .answer && record.originConversation == origin
                && CockpitAntwortStatus.isVisible(record, now: now)
        }
        .sorted { $0.sentAt < $1.sentAt }
    }

    public func answerStatus(_ record: CockpitRequestRecord) -> CockpitAntwortStatus {
        CockpitAntwortStatus(record, now: now())
    }

    /// An answer to exactly this question and revision is on its way: its buttons stay locked until it finishes.
    public func answerInFlight(_ question: CockpitQuestionState) -> Bool {
        if answersSending.contains(Self.answerKey(question)) { return true }
        let now = now()
        return state.requests.values.contains { record in
            guard record.intent == .answer, record.target?.eventID == question.info.eventID,
                  record.target?.eventRevision == question.info.eventRevision else { return false }
            return CockpitAntwortStatus(record, now: now).isPending && CockpitAntwortStatus.isVisible(record, now: now)
        }
    }

    private static func answerKey(_ question: CockpitQuestionState) -> String {
        "\(question.info.eventID)#\(question.info.eventRevision)"
    }

    /// The service has not taken this order within a minute.
    public func isUnaccepted(_ record: CockpitRequestRecord) -> Bool {
        !record.receiptSeen && now().timeIntervalSince(record.sentAt) > Self.acceptanceTimeout
    }

    /// One line for the area's header, or nil when everything is fine.
    public var statusLine: String? {
        if let transportProblem { return transportProblem }
        guard let status = state.status, state.statusOrigin == mirror?.origin else {
            return isConfigured ? "Dienst meldet sich noch nicht" : nil
        }
        if let beat = state.lastHeartbeat, now().timeIntervalSince(beat) > Self.heartbeatStale {
            return "Dienst nicht erreichbar"
        }
        switch status.service {
        case .storeFailed: return CockpitRejection.storeFailed.text
        case .roomLocked: return "Raum gesperrt – keine Zustellung"
        case .recouple: return CockpitRejection.identityChanged.text
        case .running: break
        }
        if status.gap == true { return "Aufträge während der Pause eventuell verloren" }
        return status.cockpit == .connected ? nil : status.cockpit.text
    }

    public func refresh() async {
        if let mirror { state = await mirror.snapshot() } else if let store { state = await store.load() }
        if let last = refreshSent, let beat = state.lastHeartbeat, beat >= last, hasCurrentStatus {
            refreshFailure = false
        }
    }

    /// The chat came on screen: everything in it counts as seen.
    public func open() async {
        await mirror?.markRead()
        await refresh()
    }

    public func ingest(_ facts: CockpitEventFacts) async {
        await mirror?.ingest(facts)
        await refresh()
        guard let mirror, await mirror.trusted(facts) else { return }
        offerChoiceAfterRefusal(facts)
    }

    /// The question cannot be bound to a room event while other questions are open; nothing was sent.
    public static let unboundQuestion =
        "Diese Rückfrage lässt sich nicht eindeutig zuordnen, weil im Cockpit noch andere Rückfragen offen sind. "
        + "Bitte beantworte sie am Mac im Cockpit oder warte, bis die anderen erledigt sind."

    /// The service refused an answer as ambiguous (e.g. a second question arrived meanwhile): offer the open
    /// questions of that conversation to choose from, as `answer` does before sending (N12). Only for an event the
    /// mirror trusts (the service's pinned device).
    private func offerChoiceAfterRefusal(_ facts: CockpitEventFacts) {
        guard facts.eventType == CockpitEventType.stage,
              let event = try? CockpitCoding.decoder().decode(CockpitStageEvent.self, from: Data(facts.body.utf8)),
              event.code == CockpitRejection.ambiguousTarget.rawValue,
              let refused = state.requests[event.requestID], refused.intent == .answer else { return }
        let open = currentQuestions(event.conversation).filter { $0.roomEventID != nil }
        guard !open.isEmpty, let text = refused.text, !text.isEmpty else {
            error = Self.unboundQuestion
            return
        }
        // The refused answer's own text goes to the chosen question; no composer draft is read or cleared.
        offerChoice(open, text: text, from: refused.originConversation ?? refused.conversation, composer: nil)
    }

    /// "Welche Rückfrage?" was answered: send exactly the text the choice was opened with.
    @discardableResult
    public func answerChoice(_ question: CockpitQuestionState, in conversation: CockpitConversationID) async -> Bool {
        let text = choiceText
        let composer = choiceComposer
        let origin = choiceConversation ?? conversation
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearChoice()
            error = "Diese Antwort hat keinen Text mehr; bitte neu eingeben."
            return false
        }
        return await answer(text, to: question, in: origin, fromComposer: composer == origin)
    }

    // MARK: - Sending

    /// Text from the composer: information to the orchestrator, a hint to a session.
    public func send(_ text: String, in conversation: CockpitConversationID) async {
        await order(conversation: conversation, intent: conversation.kind == .orchestrator ? .info : .note, text: text,
                    clearingDraftIn: conversation)
    }

    public var comparisonCode: String? {
        guard canCompose, let origin = mirror?.origin else { return nil }
        return CockpitRegistration.code(for: origin)
    }

    public var recipients: [CockpitRecipient] {
        guard hasCurrentStatus else { return [] }
        return state.status?.recipients ?? []
    }

    public func direct(_ text: String, to recipient: CockpitRecipient) async {
        guard recipients.contains(where: { $0.id == recipient.id && $0.run == recipient.run }) else {
            error = "Die Session hat sich geändert. Bitte erneut auswählen."
            return
        }
        let destination = CockpitConversationID.session(recipient.id)
        var target = CockpitTarget()
        target.binding = recipient.run
        await order(conversation: destination, intent: .note, text: text, target: target,
                    clearingDraftIn: destination)
    }

    /// The confirmation card turns exactly this text into a task (§1.1).
    public func sendAsTask(_ text: String) async {
        await order(conversation: .orchestrator, intent: .task, text: text, clearingDraftIn: .orchestrator)
    }

    /// An answer is sent only when it is unambiguous: to the question it replies to, or to the one open
    /// question of this session. Otherwise the user chooses first; nothing is guessed (N12).
    @discardableResult
    public func answer(_ text: String, to question: CockpitQuestionState? = nil,
                       in conversation: CockpitConversationID, fromComposer: Bool = false) async -> Bool {
        let chosen: CockpitQuestionState
        guard hasCurrentStatus else {
            error = "Bitte warte auf einen aktuellen Stand vom Mac. Deine Antwort bleibt erhalten."
            return false
        }
        if let question {
            guard conversation.kind == .orchestrator || question.sessionID == conversation.sessionID,
                  let current = currentQuestions(conversation).first(where: { $0.info.eventID == question.info.eventID }),
                  current.sessionID == question.sessionID,
                  current.info.eventRevision == question.info.eventRevision else {
                error = "Diese Rückfrage wurde geändert oder erledigt. Wähle die aktuelle Rückfrage erneut; dein Text bleibt erhalten."
                return false
            }
            chosen = current
        } else {
            let open = currentQuestions(conversation)
            guard open.count == 1 else {
                offerChoice(open, text: text, from: conversation, composer: fromComposer ? conversation : nil)
                if open.isEmpty { error = "Diese Rückfrage ist nicht mehr offen; dein Text bleibt erhalten." }
                return false
            }
            chosen = open[0]
        }
        // Without the question's room event there is no reply to send; the service then accepts the answer only
        // while exactly one question is open in the whole room, whatever the session. Say so instead of sending an
        // answer that is bound to be refused.
        if chosen.roomEventID == nil, state.openQuestions.count != 1 {
            clearChoice()
            error = Self.unboundQuestion
            return false
        }
        clearChoice()
        // One answer per question and revision at a time: a double tap must not become a second order.
        guard !answerInFlight(chosen) else {
            error = "Eine Antwort auf diese Rückfrage ist schon unterwegs."
            return false
        }
        let key = Self.answerKey(chosen)
        answersSending.insert(key)
        defer { answersSending.remove(key) }
        let target = CockpitTarget(eventID: chosen.info.eventID, eventRevision: chosen.info.eventRevision)
        // Always a reply to the question's own room event when it is known: "exactly one open" holds for the
        // whole room at the service, and another session may have a question open too.
        return await order(conversation: .session(chosen.sessionID), intent: .answer, text: text, target: target,
                           relatesTo: chosen.roomEventID, clearingDraftIn: fromComposer ? conversation : nil,
                           origin: conversation)
    }

    public func confirm(_ action: CockpitPendingAction) async {
        guard canCompose, let sender else { return }
        let event = CockpitConfirmEvent(requestID: UUID().uuidString.lowercased(), conversation: action.conversation,
                                        actionID: action.id, paramsHash: action.paramsHash, sentAt: now())
        // The card is used before the confirmation goes out, so a "Weiterlaufen lassen" tapped meanwhile cannot label
        // an order "Nicht bestätigt" that the service carries out (review #65 B). A failed send gives the card back.
        await markiere(action, benutzt: true)
        do {
            try await sender.send(eventType: CockpitEventType.confirm, body: CockpitCoding.string(event), relatesTo: nil)
        } catch {
            await markiere(action, benutzt: false)
            self.error = "Bestätigung fehlgeschlagen: \(error.localizedDescription)"
        }
        await refresh()
    }

    private func markiere(_ action: CockpitPendingAction, benutzt: Bool) async {
        guard let store else { return }
        await store.mutate { state in
            if let index = state.pending.firstIndex(where: { $0.id == action.id }) { state.pending[index].used = benutzt }
        }
        await refresh()
    }

    /// "Weiterlaufen lassen" / "Nicht senden": the card leaves this device and its order shows "Nicht bestätigt".
    /// Nothing is sent: without a confirmation the service never carries the order out (§1.6), it only keeps it open.
    public func verwerfen(_ action: CockpitPendingAction) async {
        if let store {
            await store.mutate { state in
                if let index = state.pending.firstIndex(where: { $0.id == action.id }) { state.pending[index].used = true }
                state.requests[action.requestID]?.detail = Self.nichtBestaetigt
            }
        }
        await refresh()
    }

    /// "Erneut senden": the same order, the same request ID; the service deduplicates. An answer goes again as a
    /// reply to its question's room event, as the first time (N12).
    public func resend(_ record: CockpitRequestRecord) async {
        guard canCompose, let sender else { return }
        let event = CockpitOrderEvent(requestID: record.requestID, conversation: record.conversation,
                                      intent: record.intent, text: record.text, target: record.target,
                                      sentAt: record.sentAt)
        let relatesTo = record.intent == .answer
            ? record.target?.eventID.flatMap { state.questions[$0]?.roomEventID } : nil
        do {
            try await sender.send(eventType: CockpitEventType.order, body: CockpitCoding.string(event), relatesTo: relatesTo)
        } catch {
            self.error = "Senden fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    /// Marks a refused or expired order whose content went out again as a new order (#65 B).
    public nonisolated static let neuGesendet = "Neu gesendet"
    /// Marks an order whose confirmation the user set aside on this device (#65 B).
    public nonisolated static let nichtBestaetigt = "Nicht bestätigt"

    /// A refused or expired order once more, as a new request with the same content, at most once (#65 B). The old
    /// record keeps its stage and is marked, so the button does not come back after a restart.
    func neuerVersuch(_ record: CockpitRequestRecord) async {
        guard !wiederholt.contains(record.requestID), !Self.istNeuGesendet(record, in: state.requests) else { return }
        wiederholt.insert(record.requestID)
        let sent = await order(conversation: record.conversation, intent: record.intent, text: record.text,
                               target: record.target)
        guard sent else {
            wiederholt.remove(record.requestID)
            return
        }
        if let store {
            await store.mutate { $0.requests[record.requestID]?.detail = Self.neuGesendet }
            await refresh()
        }
    }

    @discardableResult
    private func order(conversation: CockpitConversationID, intent: CockpitIntent, text: String?,
                       target: CockpitTarget? = nil, relatesTo: String? = nil,
                       clearingDraftIn: CockpitConversationID? = nil, origin: CockpitConversationID? = nil) async -> Bool {
        guard canCompose, let sender else {
            error = transportProblem ?? "Der Cockpit-Dienst ist nicht eingerichtet."
            return false
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let event = CockpitOrderEvent(conversation: conversation, intent: intent,
                                      text: (trimmed?.isEmpty ?? true) ? nil : trimmed, target: target, sentAt: now())
        if let rejection = event.validated(now: now()) {
            error = rejection.text
            return false
        }
        do {
            try await sender.send(eventType: CockpitEventType.order, body: CockpitCoding.string(event), relatesTo: relatesTo)
            if let clearingDraftIn, drafts[clearingDraftIn.rawValue] == text {
                drafts[clearingDraftIn.rawValue] = ""
            }
            error = nil
            if let store {
                await store.mutate { state in
                    CockpitMirror.recordSent(event, in: &state)
                    state.requests[event.requestID]?.originConversation = origin
                }
            }
            await refresh()
            return true
        } catch {
            self.error = "Senden fehlgeschlagen: \(error.localizedDescription)"
            return false
        }
    }
}
