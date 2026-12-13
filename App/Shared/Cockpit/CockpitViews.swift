import MNCockpit
import MNMatrix
import SwiftUI

/// The cockpit's one row at the top of the chat list, on both platforms; the chat itself is a normal chat
/// surface, not a second cockpit. Its line is the newest card with its project, the amber mark counts what waits
/// for the user (Entscheidung 8).
struct CockpitReihe: View {
    let model: CockpitModel
    let conversation: CockpitConversation
    let isSelected: Bool

    var body: some View {
        let zeile = model.listenZeile
        let offen = model.offenAnzahl
        HStack(spacing: 10) {
            CockpitProjektKachel(kopf: CockpitKartenkopf(project: nil, session: nil, isOrchestrator: true), groesse: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(conversation.title)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer(minLength: 6)
                    if let time = conversation.displayTime {
                        Text(time, format: .dateTime.hour().minute())
                            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(zeile.isEmpty ? "Noch keine Nachricht" : zeile)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if offen > 0 {
                        CockpitOffenMarke(anzahl: offen)
                    } else if conversation.unread {
                        Circle().fill(Theme.cyan).frame(width: 6, height: 6)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 50)
        .background(isSelected ? Theme.selection : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([conversation.title, zeile, offen > 0 ? "\(offen) offen" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The fixed cockpit block above "Status"/"Neu". One header, one row: the cockpit chat. It never scrolls
/// away as a section header and never becomes a room. Shown only once the service is set up. The connection state
/// stands in the chat's header; here only a problem shows (Entscheidung 3).
struct CockpitLeiste: View {
    @Bindable var model: CockpitModel
    let selected: CockpitConversationID?
    let onSelect: (CockpitConversationID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("Cockpit")
                    .font(.system(size: 11, weight: .semibold))
                    .kerning(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if model.statusLine != nil { CockpitStatusZeile(model: model) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 2)

            ForEach(model.conversations) { conversation in
                Button { onSelect(conversation.conversationID) } label: {
                    CockpitReihe(model: model, conversation: conversation,
                                 isSelected: selected == conversation.conversationID)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("cockpit.\(conversation.kind.rawValue)")
            }
            Rectangle().fill(Theme.line).frame(height: 1)
                .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 4)
        }
    }
}

/// The cockpit chat: messages with their visible steps, the sessions' question cards and answers, confirmation
/// cards, the composer.
struct CockpitChatAnsicht: View {
    @Bindable var model: CockpitModel
    let conversation: CockpitConversationID
    /// Strictly on-device transcription of a recorded voice command; nil keeps the mic disabled.
    var transcribe: (@Sendable (URL) async throws -> String)?

    @State private var recorder = VoiceRecorder()
    @State private var transcribing = false
    @State private var voiceError: String?
    /// The question an answer goes to; set by "Antworten" on its card (a Matrix reply, N12).
    @State private var answering: CockpitQuestionState?

    private var key: String { conversation.rawValue }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            kopf
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Theme.bgSurface)
            Rectangle().fill(Theme.line).frame(height: 1)
            #endif
            ScrollViewReader { proxy in
                ScrollView {
                    // Receipts and "Nicht angenommen" depend on the clock, not only on new events.
                    TimelineView(.periodic(from: .now, by: 15)) { _ in
                        // Once per drawing: each of these sorts the whole history.
                        let verlauf = verlauf
                        let fehler = model.fehlerJeAuftrag
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if verlauf.isEmpty && model.openQuestions(conversation).isEmpty {
                                Text("Schreib einen Auftrag. Der Dienst am Mac fragt vor dem Senden nach und meldet "
                                     + "jeden Schritt hier zurück.")
                                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                    .padding(.horizontal, 2).padding(.top, 18)
                            }
                            ForEach(zeilen(verlauf)) { eintrag in
                                zeile(eintrag, fehler: fehler).id(eintrag.id)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .verlaufUnten()
                    }
                }
                // A chat opens at its newest card, as every other chat does; a short one stands at the bottom by
                // layout (`verlaufUnten`), never through an alignment anchor.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .onChange(of: verlauf.last?.id) { _, last in
                    if let last {
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
            composer
        }
        .background(Theme.bgBase)
        #if os(iOS)
        // One header (Entscheidung 3): the navigation bar carries title, summary and the connection state.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { kopf.frame(maxWidth: .infinity) }
        }
        // A solid bar with its line, as the board draws it: the history does not show through the header.
        .toolbarBackground(Theme.bgSurface, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        #endif
        // On appear, and again when something new arrives while the chat is on screen: it is seen.
        .task(id: model.conversations.first?.unread) { await model.open() }
        .alert("Sprache", isPresented: Binding(get: { voiceError != nil },
                                               set: { if !$0 { voiceError = nil } })) {
            Button("OK") { voiceError = nil }
        } message: {
            Text(voiceError ?? "")
        }
        .confirmationDialog("Welche Rückfrage?", isPresented: Binding(get: { !model.choice.isEmpty },
                                                                      set: { if !$0 { model.clearChoice() } }),
                            titleVisibility: .visible) {
            ForEach(model.choice, id: \.info.eventID) { question in
                Button("\(model.kopf(.session(question.sessionID)).name): \(question.info.title)") {
                    let fromComposer = model.choiceComposer == conversation
                    Task {
                        if await model.answerChoice(question, in: conversation), fromComposer { answering = nil }
                    }
                }
            }
            Button("Abbrechen", role: .cancel) { model.clearChoice() }
        } message: {
            Text("Mehrere Rückfragen sind offen. Die Antwort geht nur an die, die du wählst.")
        }
    }

    /// The one header: title, what is open, one connection state (Entscheidung 3).
    private var kopf: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Cockpit").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(zusammenfassung)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    .accessibilityIdentifier("cockpit.zusammenfassung")
            }
            Spacer(minLength: 8)
            CockpitStatusZeile(model: model)
        }
    }

    private var zusammenfassung: String {
        #if os(iOS)
        model.zusammenfassung(kurz: true)
        #else
        model.zusammenfassung
        #endif
    }

    /// Messages and answer lines in the order they happened. A failure notice of an order hangs on that order's
    /// message instead of standing between the cards.
    private var verlauf: [CockpitVerlaufEintrag] {
        let shown = Set(model.chatMessages.compactMap { $0.message.role == .user ? $0.message.requestID : nil })
        let messages = model.chatMessages.filter { eintrag in
            !(eintrag.message.role == .system && eintrag.message.requestID.map(shown.contains) == true)
        }.map(CockpitVerlaufEintrag.nachricht)
        let receipts = model.antwortZeilen(from: conversation).map(CockpitVerlaufEintrag.quittung)
        return (messages + receipts).enumerated()
            .sorted { ($0.element.date ?? .distantPast, $0.offset) < ($1.element.date ?? .distantPast, $1.offset) }
            .map(\.element)
    }

    /// The whole chat in the order it is drawn: the history, below it the open questions and the confirmation
    /// cards. A day separator stands above every entry whose day differs from the one above it, so a card's time
    /// is never read against the wrong day.
    private func zeilen(_ verlauf: [CockpitVerlaufEintrag]) -> [CockpitVerlaufEintrag] {
        // By time, so the days below the history stay in order; a question without a time keeps its place last.
        let fragen = model.openQuestions(conversation).map { CockpitVerlaufEintrag.frage($0, model.questionDate($0)) }
            .enumerated().sorted {
                ($0.element.date ?? .distantFuture, $0.offset) < ($1.element.date ?? .distantFuture, $1.offset)
            }.map(\.element)
        let karten = model.pending(conversation).map { CockpitVerlaufEintrag.bestaetigung($0, model.pendingDate($0)) }
        let eintraege = verlauf + fragen + karten
        return zip(eintraege, CockpitModel.dayBreaks(eintraege.map(\.date))).flatMap { eintrag, tag in
            (tag.map { [CockpitVerlaufEintrag.tag($0, vor: eintrag.id)] } ?? []) + [eintrag]
        }
    }

    @ViewBuilder
    private func zeile(_ eintrag: CockpitVerlaufEintrag, fehler: [String: CockpitMessage]) -> some View {
        switch eintrag {
        case .tag(let tag, _):
            CockpitTagestrenner(tag: tag)
        case .nachricht(let eintrag):
            nachricht(eintrag, fehler: fehler)
        case .quittung(let record):
            CockpitAntwortZeile(kopf: model.kopf(record.conversation), frage: model.beantworteteFrage(record),
                                record: record, status: model.answerStatus(record),
                                onRetry: retry(record))
        case .frage(let question, let zeit):
            CockpitFrageKarte(question: question, kopf: model.kopf(.session(question.sessionID)), zeit: zeit,
                              gesperrt: model.answerInFlight(question),
                              onOption: { option in Task { await model.answer(option, to: question, in: conversation) } },
                              onEigene: { answering = question })
                .disabled(!model.canCompose)
        case .bestaetigung(let action, let zeit):
            CockpitBestaetigungsKarte(action: action, kopf: model.kopf(action.conversation), zeit: zeit,
                                      onConfirm: { Task { await model.confirm(action) } },
                                      onDismiss: { Task { await model.verwerfen(action) } })
                .disabled(!model.canCompose)
        }
    }

    @ViewBuilder
    private func nachricht(_ eintrag: CockpitChatMessage, fehler: [String: CockpitMessage]) -> some View {
        let message = eintrag.message
        let record = model.request(message.requestID)
        switch message.role {
        case .user:
            CockpitEigeneNachricht(message: message, record: record,
                                   unaccepted: record.map(model.isUnaccepted) ?? false,
                                   fehler: message.requestID.flatMap { fehler[$0] },
                                   onRetry: record.flatMap(retry))
        case .system:
            CockpitFehlerBlock(text: message.text, zeit: message.date, kopf: model.kopf(eintrag.source),
                               onRetry: record.flatMap(retry))
        case .cockpit:
            CockpitEingangsKarte(message: message, kopf: model.kopf(eintrag.source), zeit: message.date)
        }
    }

    /// "Erneut senden" where the order offers it and the service takes orders, else nothing to tap. Only the button is
    /// locked: the steps and the failure stay readable while the service is away.
    private func retry(_ record: CockpitRequestRecord) -> (() -> Void)? {
        guard model.canCompose, model.kannErneutSenden(record) else { return nil }
        return { Task { await model.erneutSenden(record) } }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            if !model.canCompose {
                CockpitSperre(grund: model.transportProblem ?? model.statusLine ?? "Dienst meldet sich noch nicht")
            }
            if let answering {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10, weight: .semibold))
                    Text("\(model.kopf(.session(answering.sessionID)).name): \(answering.text)").font(.system(size: 10.5)).lineLimit(2)
                    Spacer()
                    Button { self.answering = nil } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                        .buttonStyle(.plain).accessibilityLabel("Antwort abbrechen")
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 14).padding(.top, 7)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { Task { await toggleVoice() } } label: {
                    Image(systemName: recorder.isRecording ? "stop.circle.fill" : "mic")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(recorder.isRecording ? Theme.magenta : Theme.textSecondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(transcribing || (!model.canCompose && !recorder.isRecording))
                .accessibilityLabel(recorder.isRecording ? "Aufnahme beenden" : "Sprachnachricht")
                .accessibilityIdentifier("cockpit.mic")

                TextField(placeholder, text: draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...5)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Theme.bgBase)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .disabled(recorder.isRecording || !model.canCompose)
                    .accessibilityIdentifier("cockpit.composer")

                Menu {
                    if answering != nil {
                        Button("Als Antwort senden") { Task { await send(.answer) } }
                    } else {
                        Button("Als Auftrag senden (mit Bestätigung)") { Task { await send(.task) } }
                        Button("Als Information senden") { Task { await send(.info) } }
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(canSend ? Theme.cyan : Theme.textSecondary.opacity(0.5))
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
                .disabled(!canSend)
                .accessibilityLabel("Senden")
                .accessibilityIdentifier("cockpit.send")
            }
            .padding(.horizontal, 12).padding(.vertical, 9)

            if recorder.isRecording || transcribing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(transcribing ? "Sprache wird auf diesem Gerät erkannt …"
                         : "Aufnahme läuft, nochmal tippen zum Beenden")
                        .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.bottom, 6)
            }
            if let text = model.error {
                Text(text).font(.system(size: 10)).foregroundStyle(Theme.magenta)
                    .padding(.horizontal, 14).padding(.bottom, 6)
            }
        }
        .background(Theme.bgSurface)
    }

    private var placeholder: String {
        if !model.canCompose { return "Gesperrt, bis der Dienst bereit ist" }
        if answering != nil { return "Antwort" }
        return "Auftrag an den Orchestrator"
    }

    private var draft: Binding<String> {
        Binding(get: { model.drafts[key] ?? "" }, set: { model.drafts[key] = $0 })
    }

    private var canSend: Bool {
        model.canCompose && !(model.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recorder.isRecording
    }

    private func send(_ intent: CockpitIntent) async {
        let text = model.drafts[key] ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch intent {
        case .task: await model.sendAsTask(text)
        case .answer:
            if await model.answer(text, to: answering, in: conversation, fromComposer: true) { answering = nil }
        default: await model.send(text, in: conversation)
        }
    }

    private func toggleVoice() async {
        if recorder.isRecording {
            guard let result = recorder.stop() else { return }
            guard let transcribe else {
                voiceError = "Sprache ist in diesem Bau nicht verfügbar; schreib den Auftrag bitte."
                return
            }
            transcribing = true
            defer { transcribing = false }
            do {
                let text = try await transcribe(result.url)
                try? FileManager.default.removeItem(at: result.url)
                let existing = model.drafts[key] ?? ""
                model.drafts[key] = existing.isEmpty ? text : existing + " " + text
            } catch {
                voiceError = error.localizedDescription
            }
        } else {
            guard transcribe != nil else {
                voiceError = "Sprache ist in diesem Bau nicht verfügbar; schreib den Auftrag bitte."
                return
            }
            if await recorder.start() == false {
                voiceError = "Kein Zugriff auf das Mikrofon."
            }
        }
    }
}

/// One row of the chat: the timeline (answer lines sort in by the time they were sent), the open questions and the
/// confirmation cards below it, and the day separators between them.
private enum CockpitVerlaufEintrag: Identifiable {
    case tag(Date, vor: String)
    case nachricht(CockpitChatMessage)
    case quittung(CockpitRequestRecord)
    case frage(CockpitQuestionState, Date?)
    case bestaetigung(CockpitPendingAction, Date)

    var id: String {
        switch self {
        // A day can stand twice (an open question of yesterday below today's history): the entry below names it.
        case .tag(_, let vor): "tag-\(vor)"
        case .nachricht(let eintrag): eintrag.id.uuidString
        case .quittung(let record): "quittung-\(record.requestID)"
        case .frage(let question, _): "frage-\(question.info.eventID)"
        case .bestaetigung(let action, _): "bestaetigung-\(action.id)"
        }
    }

    /// When the entry's event happened.
    var date: Date? {
        switch self {
        case .tag(let tag, _): tag
        case .nachricht(let eintrag): eintrag.message.date
        case .quittung(let record): record.sentAt
        case .frage(_, let zeit): zeit
        case .bestaetigung(_, let zeit): zeit
        }
    }
}
