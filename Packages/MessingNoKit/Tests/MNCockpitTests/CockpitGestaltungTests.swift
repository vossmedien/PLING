#if os(macOS)
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #65 B: what the redesigned cockpit chat shows, decided without a view. Card head, the header's summary, the list
/// row, the steps of an own message, the answered question as one line, the failure on its message. Invented data.
@MainActor
@Suite("Cockpit #65 B: Gestaltung")
struct CockpitGestaltungTests {
    /// 12.11.2026, 11:40 in Berlin, as the lab picture of #65 A.
    private let now = Date(timeIntervalSince1970: 1_794_480_000)
    private let unknown = CockpitSessionAnzeige.unknownProject

    private func model(_ conversations: [CockpitConversation]) async -> CockpitModel {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-gestaltung-\(UUID().uuidString)")), secrets: MemorySecretStorage(),
            now: { [now] in now })
        await store.mutate { state in
            for conversation in conversations { state.conversations[conversation.id] = conversation }
        }
        let model = CockpitModel(store: store, isConfigured: true, now: { [now] in now })
        await model.refresh()
        return model
    }

    @Test("Kartenkopf: Projekt und Kurztitel getrennt, nie „Projekt unbekannt“")
    func cardHead() async {
        let named = CockpitConversationID.session("00000065-0000-4000-8000-0000000000b1")
        let unnamed = CockpitConversationID.session("00000065-0000-4000-8000-0000000000b2")
        let fallback = CockpitConversationID.session("00000065-0000-4000-8000-0000000000b3")
        let legacy = CockpitConversationID.session("00000065-0000-4000-8000-0000000000b4")
        let model = await model([
            CockpitConversation(id: named, title: "Sternenkarte", subtitle: "Sternenkarte · Rechnungen: Export als CSV"),
            CockpitConversation(id: unnamed, title: unknown, subtitle: "Trenner wählen"),
            CockpitConversation(id: fallback, title: unknown, subtitle: "\(unknown) · 14:05"),
            // Before #58: no subtitle, the goal as title.
            CockpitConversation(id: legacy, title: "Session"),
        ])
        #expect(model.kopf(named) == CockpitKartenkopf(project: "Sternenkarte", session: "Rechnungen: Export als CSV"))
        #expect(model.kopf(named).name == "Sternenkarte")
        #expect(model.kopf(named).detail == "Rechnungen: Export als CSV")
        // Without a project the session's title is the name, and the tile has no project color.
        #expect(model.kopf(unnamed).name == "Trenner wählen")
        #expect(model.kopf(unnamed).detail == nil)
        #expect(model.kopf(unnamed).colorIndex == nil)
        #expect(model.kopf(fallback).name == "Session 14:05")
        #expect(model.kopf(.orchestrator).name == "Orchestrator")
        for id in [named, unnamed, fallback, legacy, .orchestrator] {
            let head = model.kopf(id)
            #expect(![head.name, head.detail ?? ""].contains { $0.contains(unknown) }, "\(head)")
        }
    }

    @Test("Projektfarbe: fest aus dem Namen abgeleitet, eine der vier")
    func projectColor() {
        let index = CockpitKartenkopf.colorIndex("Wolkenatelier")
        #expect((0..<4).contains(index))
        // Not Swift's randomized hash: the same name gives the same color in every launch.
        #expect(CockpitKartenkopf.colorIndex("Wolkenatelier") == index)
        #expect(CockpitKartenkopf(project: "Wolkenatelier", session: nil).colorIndex == index)
        let indices = Set(["Wolkenatelier", "Sternenkarte", "Pling", "Messing", "Labor", "Atlas"]
            .map(CockpitKartenkopf.colorIndex))
        #expect(indices.count > 1)
        // The lab's two projects are told apart by their tiles, not only by their names.
        #expect(CockpitKartenkopf.colorIndex("Wolkenatelier") != CockpitKartenkopf.colorIndex("Sternenkarte"))
    }

    @Test("Laborbild: Kopfzeile, Listenzeile und Marke „offen“")
    func headerAndRow() async {
        let model = await CockpitDemo.model(now: now)
        #expect(model.zusammenfassung == "2 Projekte aktiv · 1 Rückfrage offen · 1 Bestätigung offen")
        #expect(model.zusammenfassung(kurz: true) == "2 Projekte aktiv · 2 offen")
        #expect(model.offenAnzahl == 2)
        #expect(model.listenZeile == "Sternenkarte: Soll der Export Semikolon oder Komma als Trenner nutzen?")
        // The row's own line (and the test of #60) stays the plain text.
        #expect(model.conversations.first?.lastLine == "Soll der Export Semikolon oder Komma als Trenner nutzen?")
        let empty = await self.model([])
        #expect(empty.zusammenfassung == "Nichts offen")
        #expect(empty.listenZeile.isEmpty)
    }

    @Test("Eigene Nachricht: eine Stufe, aufgeklappt alle mit Zeit")
    func steps() async throws {
        let model = await CockpitDemo.model(now: now)
        let task = try #require(model.state.requests.values.first { $0.intent == .task })
        #expect(task.schritte.map(\.label) == ["gesendet", "angenommen", "bestätigt", "im Cockpit", "erledigt"])
        #expect(task.schritte.allSatisfy { $0.reached })
        #expect(task.aktuellerSchritt.label == "erledigt")
        #expect(task.aktuellerSchritt.time == task.stageTimes[CockpitStage.answered.rawValue])
        let stop = try #require(model.state.requests.values.first { $0.intent == .stop })
        #expect(stop.aktuellerSchritt.label == "angenommen")
        #expect(stop.schritte.last?.reached == false)
    }

    @Test("Beantwortete Rückfrage bleibt eine Zeile, auch wenn die Quittung sonst ginge")
    func answeredLine() async throws {
        let model = await CockpitDemo.model(now: now)
        let line = try #require(model.antwortZeilen(from: .orchestrator).first)
        #expect(line.text == "Ja")
        #expect(model.beantworteteFrage(line) == "Kopfzeile in der Datei?")
        #expect(model.kopf(line.conversation).name == "Sternenkarte")
        // `answerRequests` lets a delivered receipt go after a while; the line stays.
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-gestaltung-\(UUID().uuidString)")), secrets: MemorySecretStorage(),
            now: { [now] in now })
        await CockpitDemo.seed(into: store, now: now, sichtprobe: true)
        let next = CockpitModel(store: store, isConfigured: true,
                                now: { [now] in now.addingTimeInterval(CockpitAntwortStatus.finishedLinger + 3_600) })
        await next.refresh()
        #expect(!next.answerRequests(from: .orchestrator).contains { $0.requestID == line.requestID })
        #expect(next.antwortZeilen(from: .orchestrator).map(\.requestID) == [line.requestID])
    }

    @Test("Fehler hängt an seiner Nachricht, „Erneut senden“ schickt denselben Text als neuen Auftrag")
    func failureOnItsMessage() async throws {
        let model = await CockpitDemo.model(now: now)
        let failed = try #require(model.state.requests.values.first { $0.stage == .failed })
        let notice = try #require(model.fehlerJeAuftrag[failed.requestID])
        #expect(notice.text == CockpitRejection.messagePathMissing.text)
        #expect(model.chatMessages.contains { $0.message.role == .user && $0.message.requestID == failed.requestID })
        #expect(model.kannErneutSenden(failed))
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        await model.erneutSenden(failed)
        let body = try #require(sender.sent.first?.body)
        let order = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(body.utf8))
        #expect(order.requestID != failed.requestID)
        #expect(order.text == failed.text)
        #expect(order.intent == .info)
        #expect(order.conversation == .orchestrator)
        // Once: the old order is marked, a second tap (or a restart) sends nothing more.
        let marked = try #require(model.request(failed.requestID))
        #expect(marked.detail == CockpitModel.neuGesendet)
        #expect(!model.kannErneutSenden(marked))
        await model.erneutSenden(marked)
        await model.erneutSenden(failed)
        #expect(sender.sent.count == 1)
        // A delivered order offers nothing to resend.
        let task = try #require(model.state.requests.values.first { $0.intent == .task })
        #expect(!model.kannErneutSenden(task))
    }

    @Test("Ein zweites Gerät sieht die neu gesendete Fassung im gemeinsamen Verlauf und bietet nichts mehr an")
    func resentOnAnotherDeviceIsSeenInTheSharedHistory() async throws {
        let model = await CockpitDemo.model(now: now)
        let failed = try #require(model.state.requests.values.first { $0.stage == .failed })
        var andererVerlauf = model.state.requests
        // The other device mirrored the refused order but not its local mark ...
        andererVerlauf[failed.requestID]?.detail = nil
        #expect(!CockpitModel.istNeuGesendet(failed, in: andererVerlauf))
        // ... and then the retry the first device sent: same conversation, intent and text, a later time.
        var neu = failed
        neu.requestID = "neu-\(failed.requestID)"
        neu.sentAt = failed.sentAt.addingTimeInterval(60)
        andererVerlauf[neu.requestID] = neu
        #expect(CockpitModel.istNeuGesendet(failed, in: andererVerlauf))
        // An earlier order with the same text does not count, nor does a different text.
        var frueher = neu
        frueher.sentAt = failed.sentAt.addingTimeInterval(-60)
        var anderer = neu
        anderer.text = "Etwas anderes"
        #expect(!CockpitModel.istNeuGesendet(failed, in: [failed.requestID: failed, "a": frueher, "b": anderer]))
    }

    @Test("„Übergabe unklar“ wird nie erneut gesendet, auch nicht als neuer Auftrag")
    func unknownIsNeverSentAgain() async throws {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-gestaltung-\(UUID().uuidString)")), secrets: MemorySecretStorage(),
            now: { [now] in now })
        await CockpitDemo.seed(into: store, now: now, sichtprobe: true)
        let failedID = "4c5d6e7f-8a9b-4c0d-9e1f-2a3b4c5d6e7f"
        await store.mutate { state in
            state.requests[failedID]?.stage = .unknown
            state.requests[failedID]?.detail = "Übergabe unklar"
        }
        let model = CockpitModel(store: store, isConfigured: true, now: { [now] in now.addingTimeInterval(3_600) })
        await model.refresh()
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let unclear = try #require(model.request(failedID))
        #expect(!model.kannErneutSenden(unclear))
        await model.erneutSenden(unclear)
        #expect(sender.sent.isEmpty)
    }

    @Test("„Weiterlaufen lassen“ nimmt die Bestätigung vom Gerät und sendet nichts")
    func dismissConfirmation() async throws {
        let model = await CockpitDemo.model(now: now)
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let action = try #require(model.pending(.orchestrator).first)
        await model.verwerfen(action)
        #expect(model.pending(.orchestrator).isEmpty)
        #expect(sender.sent.isEmpty)
        // Its order says so instead of standing at "angenommen" for good.
        #expect(model.request(action.requestID)?.detail == CockpitModel.nichtBestaetigt)
        #expect(model.zusammenfassung == "2 Projekte aktiv · 1 Rückfrage offen")
    }
}
#endif
