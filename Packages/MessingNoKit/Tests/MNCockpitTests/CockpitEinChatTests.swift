import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #60: the cockpit is one chat. Sessions have no rows; what they ask and answer shows in the cockpit chat.
@MainActor
@Suite("Cockpit: ein Chat")
struct CockpitEinChatTests {
    private nonisolated static let start = Date(timeIntervalSince1970: 1_794_391_200)
    private nonisolated static let export = CockpitConversationID.session(CockpitDemo.exportSession)

    /// A model over its own store with a mirror, so opening the chat marks it read as in the app.
    private func labor(seeded: Bool = true) async -> (CockpitModel, CockpitStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-ein-chat-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(),
                                 now: { Self.start })
        if seeded { await CockpitDemo.seed(into: store, now: Self.start) }
        let mirror = CockpitMirror(store: store, userID: "@labor:pling.invalid", serviceUserID: "@dienst:pling.invalid",
                                   roomID: "!labor:pling.invalid", servicePin: nil)
        let model = CockpitModel(store: store, mirror: mirror, sender: CockpitRecordingSender(), isConfigured: true,
                                 now: { Self.start })
        await model.refresh()
        return (model, store)
    }

    private func reply(_ kind: CockpitReplyKind, _ text: String, question: CockpitQuestionInfo? = nil,
                       after seconds: TimeInterval, event: String, in store: CockpitStore) async {
        let event = (CockpitReplyEvent(conversation: Self.export, kind: kind, text: text, question: question,
                                       at: Self.start.addingTimeInterval(seconds)), event)
        await store.mutate { CockpitMirror.apply(event.0, roomEventID: event.1, to: &$0) }
    }

    private nonisolated static func status(_ ids: [String]?) -> CockpitStatusEvent {
        CockpitStatusEvent(service: .running, cockpit: .connected, since: start, at: start.addingTimeInterval(60), open: ids)
    }

    @Test("Der Status mit der Liste offener Fragen schließt eine beantwortete Frage ohne questionClosed")
    func statusSchliesstBeantwortete() async throws {
        let (_, store) = await labor()
        let offen = await store.load().openQuestions
        let bleibt = try #require(offen.first)
        let nurErste = Self.status([bleibt.info.eventID])
        #expect(offen.count >= 1)
        // Without a list nothing closes (an older service).
        await store.mutate { CockpitMirror.schliesseFehlende(Self.status(nil), in: &$0) }
        #expect(await store.load().openQuestions.count == offen.count)
        // Only the first question is still open in the Cockpit: every other one closes.
        await store.mutate { CockpitMirror.schliesseFehlende(nurErste, in: &$0) }
        let danach = await store.load().openQuestions
        #expect(danach.map(\.info.eventID) == [bleibt.info.eventID])
    }

    @Test("Die Liste hat genau eine Zeile, auch mit fragenden und ungelesenen Sessions")
    func eineZeile() async throws {
        let (model, _) = await labor()
        #expect(model.state.conversations.count == 3)
        #expect(!model.state.openQuestions.isEmpty)
        let row = try #require(model.conversations.first)
        #expect(model.conversations.count == 1)
        #expect(row.conversationID == .orchestrator)
        #expect(row.title == "Cockpit")
    }

    @Test("Fragen, Antworten und Bestätigungen der Sessions stehen gekennzeichnet im Cockpit-Chat")
    func sessionsImChat() async throws {
        let (model, store) = await labor()
        await store.mutate { $0.ensureConversation(Self.export, title: "Sternenkarte", subtitle: "CSV-Ausgabe") }
        await reply(.answer, "Der Export liegt bereit.", after: 10, event: "$labor-antwort", in: store)
        await model.refresh()
        let answer = try #require(model.chatMessages.last)
        #expect(answer.message.text == "Der Export liegt bereit.")
        #expect(answer.context == "Sternenkarte · CSV-Ausgabe")
        #expect(model.chatMessages.map(\.message.date) == model.chatMessages.map(\.message.date).sorted())
        // The session's completion is there too; its question is a card, not a second line of the history.
        #expect(model.chatMessages.contains { $0.message.kind == .completion && $0.context != nil })
        #expect(!model.chatMessages.contains { $0.message.kind == .question })
        #expect(!model.chatMessages.contains { $0.context != nil && $0.message.role == .user })
        let question = try #require(model.openQuestions(.orchestrator).first)
        #expect(model.questionContext(question) == "Sternenkarte · CSV-Ausgabe")
        #expect(model.pending(.orchestrator).contains { $0.conversation.kind == .session })
        #expect(model.conversations.first?.lastLine == "Der Export liegt bereit.")
    }

    @Test("Ungelesen: Neues einer Session setzt den Punkt, Öffnen löscht ihn; Altzustand bleibt nicht hängen")
    func ungelesen() async throws {
        let (model, store) = await labor()
        // Old state: the orchestrator and a session conversation are unread; one opening reads them all.
        #expect(model.state.conversations.values.filter(\.unread).count > 1)
        #expect(model.conversations.first?.unread == true)
        await model.open()
        #expect(model.conversations.first?.unread == false)
        #expect(model.state.conversations.values.filter(\.unread).isEmpty)

        let info = CockpitQuestionInfo(eventID: "labor-frage-2", eventRevision: 1, title: "Vorschau")
        await reply(.question, "Soll die Vorschau starten?", question: info, after: 20, event: "$labor-frage-2", in: store)
        await model.refresh()
        #expect(model.conversations.first?.unread == true)
        #expect(model.conversations.first?.lastLine == "Soll die Vorschau starten?")
        await model.open()
        #expect(model.conversations.first?.unread == false)

        await reply(.answer, "Die Vorschau läuft.", after: 30, event: "$labor-antwort", in: store)
        await model.refresh()
        #expect(model.conversations.first?.unread == true)
        await model.open()
        #expect(model.conversations.first?.unread == false)
    }

    @Test("Erledigte Rückfrage: kein Punkt, keine Karte, nicht mehr offen")
    func erledigteRueckfrage() async throws {
        let (model, store) = await labor()
        await model.open()
        let question = try #require(model.openQuestions(.orchestrator).first)
        let before = model.messages(Self.export).count
        let line = model.conversations.first?.lastLine
        await reply(.questionClosed, "Rückfrage ist nicht mehr offen.", question: question.info, after: 40,
                    event: "$labor-erledigt", in: store)
        await model.refresh()
        #expect(model.openQuestions(.orchestrator).isEmpty)
        #expect(model.conversations.first?.unread == false)
        #expect(model.messages(Self.export).count == before)
        #expect(!model.chatMessages.contains { $0.message.text == "Rückfrage ist nicht mehr offen." })
        #expect(model.conversations.first?.lastLine != "Rückfrage ist nicht mehr offen.")
        #expect(model.conversations.first?.lastLine != line)
    }

    @Test("Altzustand: eine gespeicherte „nicht mehr offen“-Meldung zeigt der Chat nicht")
    func alteErledigtMeldung() async {
        let (model, store) = await labor()
        await store.mutate { state in
            state.append(CockpitMessage(date: Self.start, role: .system, text: "Rückfrage ist nicht mehr offen.",
                                        kind: .questionClosed), to: Self.export)
        }
        await model.refresh()
        #expect(!model.chatMessages.contains { $0.message.kind == .questionClosed })
        #expect(model.conversations.first?.unread == true)
        await model.open()
        #expect(model.conversations.first?.unread == false)
    }

    @Test("Gleichzeitige Meldungen mehrerer Sessions behalten ihre Reihenfolge")
    func stabileReihenfolge() async throws {
        let (model, store) = await labor(seeded: false)
        let names = ["f", "c", "a", "e", "b", "d", "h", "g"]
        await store.mutate { state in
            for name in names {
                state.append(CockpitMessage(date: Self.start, role: .cockpit, text: "Meldung \(name)", kind: .answer),
                             to: .session("labor-\(name)"))
            }
        }
        await model.refresh()
        // A dictionary holds the conversations: without a fixed order equal times would swap between redraws.
        #expect(model.chatMessages.map(\.message.text) == names.sorted().map { "Meldung \($0)" })
    }

    @Test("Leerer Cockpit-Chat zeigt keine Uhrzeit")
    func leereUhrzeit() async throws {
        let empty = try #require(CockpitModel().conversations.first)
        #expect(empty.lastLine.isEmpty)
        #expect(empty.displayTime == nil)
        #expect(!empty.unread)
        // Also when the conversation exists but nothing was said in it yet.
        let (model, store) = await labor(seeded: false)
        await store.mutate { $0.ensureConversation(.orchestrator) }
        await model.refresh()
        #expect(model.conversations.first?.displayTime == nil)
        let (filled, _) = await labor()
        #expect(filled.conversations.first?.displayTime != nil)
    }
}
