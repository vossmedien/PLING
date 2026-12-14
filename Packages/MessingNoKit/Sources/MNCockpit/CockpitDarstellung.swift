import Foundation

/// The head of one card (#65 B, Entscheidung 1): project tile, project name, the session's short title. Display only;
/// routing keeps using the session and the room event (N11/N12).
public struct CockpitKartenkopf: Equatable, Sendable {
    /// The project's name; nil while no list named it. "Projekt unbekannt" is never a name here.
    public let project: String?
    /// The session's short title, without the project in front; nil when there is none.
    public let session: String?
    /// The orchestrator itself, not a session.
    public let isOrchestrator: Bool

    public init(project: String?, session: String?, isOrchestrator: Bool = false) {
        self.project = project
        self.session = session
        self.isOrchestrator = isOrchestrator
    }

    /// What the head names first: the project, else the session's title, else "Session".
    public var name: String { isOrchestrator ? "Orchestrator" : project ?? session ?? "Session" }

    /// The short title beside the name; empty when the name already is the title.
    public var detail: String? { project == nil ? nil : session }

    /// The tile's letter.
    public var initial: String { name.first.map { String($0).uppercased() } ?? "?" }

    /// One of the four project colors (blue, violet, green, rose), fixed by the name; nil without a project, so an
    /// unnamed session never looks like a project.
    public var colorIndex: Int? { project.map(Self.colorIndex) }

    /// A stable index: Swift's `hashValue` changes between launches, the tile's color must not. FNV-1a over the
    /// name's scalars, its two top bits (the low bits of a multiplicative hash barely differ for similar names).
    static func colorIndex(_ name: String) -> Int {
        Int(name.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 } >> 30)
    }
}

/// One step of an own order: sent, accepted, confirmed, in the Cockpit, done (#65 B, Entscheidung 6).
public struct CockpitSchritt: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let time: Date?
    public let reached: Bool
}

public extension CockpitRequestRecord {
    /// Every step of this order in order. The confirmation step shows no time: the card's time is when it appeared.
    var schritte: [CockpitSchritt] {
        var keys: [CockpitStage] = [.accepted]
        if intent.needsConfirmation { keys.append(.awaitingConfirmation) }
        keys += [.relayed, .answered]
        let sent = CockpitSchritt(id: "sent", label: "gesendet", time: sentAt, reached: true)
        return [sent] + keys.map { stage in
            let time = stage == .awaitingConfirmation ? nil : stageTimes[stage.rawValue]
            let label = switch stage {
            case .accepted: "angenommen"
            case .awaitingConfirmation: "bestätigt"
            case .relayed: "im Cockpit"
            case .answered where target?.binding != nil: detail == "Eingereiht" ? "eingereiht" : "übergeben"
            default: intent == .watch ? "gemeldet" : "erledigt"
            }
            let reached = stage == .awaitingConfirmation
                ? stageTimes[CockpitStage.relayed.rawValue] != nil : time != nil
            return CockpitSchritt(id: stage.rawValue, label: label, time: time, reached: reached)
        }
    }

    /// The one step the message shows while folded: the furthest it reached.
    var aktuellerSchritt: CockpitSchritt { schritte.last(where: \.reached) ?? schritte[0] }

    /// Refused, expired or unclear: the service will not carry this order any further.
    var isFailed: Bool { stage == .failed || stage == .expired || stage == .unknown }

    /// Refused or expired: certainly not carried out, so the same content may go out once more as a new order.
    /// `unknown` ("Übergabe unklar") may have arrived; it is only read, never sent again (ARCHITEKTUR.md §1.7).
    var darfNeuGesendetWerden: Bool { stage == .failed || stage == .expired }
}

public extension CockpitModel {
    /// The head of every card from this conversation. Display only.
    func kopf(_ id: CockpitConversationID) -> CockpitKartenkopf {
        guard id.kind == .session else { return CockpitKartenkopf(project: nil, session: nil, isOrchestrator: true) }
        let conversation = state.conversations[id.rawValue]
        let title = conversation?.displayTitle ?? CockpitSessionAnzeige.unknownProject
        let project = title == CockpitSessionAnzeige.unknownProject ? nil : title
        var session = conversation?.displaySubtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for prefix in [project, CockpitSessionAnzeige.unknownProject].compactMap({ $0 }).map({ "\($0) · " })
        where session.hasPrefix(prefix) {
            session = String(session.dropFirst(prefix.count))
        }
        // The fallback "project · time" leaves a bare time: name it as the session it is.
        if session.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { session = "Session \(session)" }
        return CockpitKartenkopf(project: project, session: session.isEmpty ? nil : session)
    }

    /// What waits for the user: open questions and confirmations still to give. Nothing while the service's store
    /// fails: its questions are frozen there and may long be answered (#69).
    var offenAnzahl: Int {
        dienstSpeicherFehlerhaft ? 0 : currentQuestions(.orchestrator).count + pending(.orchestrator).count
    }

    /// The service reports a failing store (#69): it neither closes old questions nor publishes new ones, so the
    /// mirror's open questions are not the Cockpit's. The row then shows no card.
    var dienstSpeicherFehlerhaft: Bool {
        state.status?.service == .storeFailed && statusLine == CockpitRejection.storeFailed.text
    }

    static let speicherFehlerZeile = "Keine aktuellen Rückfragen – Dienst-Speicher fehlerhaft"

    /// The header's one line under the title (Entscheidung 3): active projects and what is open.
    var zusammenfassung: String { zusammenfassung(kurz: false) }

    /// `kurz`, for the iPhone's navigation bar: questions and confirmations as one count, "2 offen".
    func zusammenfassung(kurz: Bool) -> String {
        let calendar = Calendar.current
        let today = now()
        var projects = Set<String>()
        for conversation in state.conversations.values where conversation.kind == .session {
            let id = conversation.conversationID
            let active = calendar.isDate(conversation.lastAt, inSameDayAs: today)
                || currentQuestions(.orchestrator).contains { $0.sessionID == id.sessionID }
                || pending(.orchestrator).contains { $0.conversation == id }
            if active, let project = kopf(id).project { projects.insert(project) }
        }
        let questions = dienstSpeicherFehlerhaft ? 0 : currentQuestions(.orchestrator).count
        let confirmations = dienstSpeicherFehlerhaft ? 0 : pending(.orchestrator).count
        let open = kurz && questions > 0 && confirmations > 0
        let parts = [
            projects.isEmpty ? nil : "\(projects.count) \(projects.count == 1 ? "Projekt" : "Projekte") aktiv",
            open ? "\(questions + confirmations) offen" : nil,
            open || questions == 0 ? nil : "\(questions) \(questions == 1 ? "Rückfrage" : "Rückfragen") offen",
            open || confirmations == 0 ? nil
                : "\(confirmations) \(confirmations == 1 ? "Bestätigung" : "Bestätigungen") offen",
        ].compactMap { $0 }
        return parts.isEmpty ? "Nichts offen" : parts.joined(separator: " · ")
    }

    /// The list row's line (Entscheidung 8): the newest card, with the project it came from.
    var listenZeile: String {
        if dienstSpeicherFehlerhaft { return Self.speicherFehlerZeile }
        guard let newest = neuesteKarte else { return "" }
        guard let session = newest.session else { return newest.text }
        return "\(kopf(session).name): \(newest.text)"
    }

    /// The newest thing the chat shows, the same choice `conversations` makes for its line.
    /// None while the service's store fails: neither its line nor its time is current then (#69).
    internal var neuesteKarte: (text: String, date: Date, session: CockpitConversationID?)? {
        guard !dienstSpeicherFehlerhaft else { return nil }
        var newest = chatMessages.last.map {
            (text: $0.message.text, date: $0.message.date, session: $0.source.kind == .session ? $0.source : nil)
        }
        for question in currentQuestions(.orchestrator) {
            let session = state.messages[CockpitConversationID.session(question.sessionID).rawValue] ?? []
            // The same time the card shows: options delivered later publish it again without a new time.
            guard let date = questionDate(question)
                    ?? session.last(where: { $0.question?.eventID == question.info.eventID })?.date,
                  date >= newest?.date ?? .distantPast else { continue }
            newest = (question.text, date, .session(question.sessionID))
        }
        return newest
    }

    /// Answer receipts of this chat: the pending and failed ones while `answerRequests` shows them, the delivered ones
    /// for as long as the history keeps them. A delivered answer stays as one line (Entscheidung 5).
    func antwortZeilen(from origin: CockpitConversationID) -> [CockpitRequestRecord] {
        let shown = Set(answerRequests(from: origin).map(\.requestID))
        return state.requests.values.filter { record in
            guard record.intent == .answer, record.originConversation == origin else { return false }
            if shown.contains(record.requestID) { return true }
            let art = answerStatus(record).art
            return art == .erledigt || art == .schonBeantwortet
        }
        .sorted { $0.sentAt < $1.sentAt }
    }

    /// The question an answer went to, as its card asked it; nil once the history no longer knows it.
    func beantworteteFrage(_ record: CockpitRequestRecord) -> String? {
        guard let id = record.target?.eventID, let question = state.questions[id] else { return nil }
        let title = question.info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return question.text.isEmpty ? (title.isEmpty ? nil : title) : question.text
    }

    /// Notices of failed orders, by the order they belong to: they hang on their message, not between the cards.
    var fehlerJeAuftrag: [String: CockpitMessage] {
        var notices: [String: CockpitMessage] = [:]
        for message in chatMessages.map(\.message) where message.role == .system {
            if let id = message.requestID { notices[id] = message }
        }
        return notices
    }

    /// "Erneut senden" under a failed or unaccepted order. Unaccepted or stalled: the same order again, the service
    /// deduplicates. Refused or expired: the service already gave its last word on that request, so the same content
    /// goes out once as a new order; a task asks for its confirmation again. Unclear: nothing. Answers keep their own
    /// receipt.
    func erneutSenden(_ record: CockpitRequestRecord) async {
        guard kannErneutSenden(record) else { return }
        guard record.intent != .answer, record.darfNeuGesendetWerden else { return await resend(record) }
        await neuerVersuch(record)
    }

    /// Whether a message or receipt offers "Erneut senden". A refused or expired order offers it once: after the new
    /// order went out (or while it is going out) the old one is done.
    func kannErneutSenden(_ record: CockpitRequestRecord) -> Bool {
        // A picture is never stored, so its order alone would wait for parts that cannot come (#105).
        if record.isImageNote { return false }
        if record.intent == .answer { return answerStatus(record).canResend }
        if record.darfNeuGesendetWerden {
            return record.detail != Self.neuGesendet && !wiederholt.contains(record.requestID)
                && !Self.istNeuGesendet(record, in: state.requests)
        }
        return record.stage != .unknown && isUnaccepted(record)
    }

    /// Whether the same content already went out again as a later order in the same conversation. Read from the shared
    /// history every device mirrors, so a second device does not offer "Erneut senden" again and a replayed stage
    /// event that overwrites the local mark does not bring the button back (review #65 B).
    nonisolated static func istNeuGesendet(_ record: CockpitRequestRecord,
                                           in requests: [String: CockpitRequestRecord]) -> Bool {
        requests.values.contains {
            $0.requestID != record.requestID && $0.conversation == record.conversation && $0.intent == record.intent
                && $0.text == record.text && $0.sentAt > record.sentAt
        }
    }
}
