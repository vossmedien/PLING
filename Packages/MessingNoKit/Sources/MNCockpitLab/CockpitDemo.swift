import Foundation
import MNAccess
import MNCockpit

/// Invented conversations for the lab and the design proof. No real name, no real message, no real session.
public enum CockpitDemo {
    public static let mapSession = "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31"
    public static let exportSession = "3b1f0c22-5d4e-4a77-8b2c-6e9f1a3d5c70"
    /// A session no task lists, as the worker of an external order: only `cockpit_sessions` knows its project (#65).
    public static let abnahmeSession = "6d2e4f81-9a3b-4c5d-8e7f-0a1b2c3d4e5f"
    public static let mapThread = "labor-thread-karte"
    public static let exportThread = "labor-thread-export"
    public static let questionEvent = "labor-frage-1"

    /// The invented Cockpit: two projects, two sessions with a task and one without, one open question, one
    /// completion.
    public static func cockpit(now: Date = Date()) -> FakeCockpit {
        let goal = Int64(now.addingTimeInterval(-7_200).timeIntervalSince1970)
        return FakeCockpit(
            tasks: [
                CockpitTaskRow(taskID: "labor-aufgabe-1", sessionID: mapSession, accountID: "0a1b2c3d-0000-4000-8000-00000000a001",
                               threadID: mapThread, objective: "Wetter-App: Kartenansicht mit Regenradar",
                               phase: "working", presence: "present", nativeGoalCreatedAt: goal,
                               projectNames: ["Wolkenatelier"],
                               firstPrompt: "Baue eine Kartenansicht mit Regenradar.",
                               sessionCreatedAt: now.addingTimeInterval(-7_200)),
                CockpitTaskRow(taskID: "labor-aufgabe-2", sessionID: exportSession, accountID: "0a1b2c3d-0000-4000-8000-00000000a002",
                               threadID: exportThread, objective: "Rechnungen: Export als CSV",
                               phase: "working", presence: "present", nativeGoalCreatedAt: goal,
                               projectNames: ["Sternenkarte"])
            ],
            sessions: [
                CockpitSessionRow(sessionID: mapSession, name: "Labor Karte", role: "worker",
                                  accountID: "0a1b2c3d-0000-4000-8000-00000000a001", threadID: mapThread,
                                  projectID: "0c0d0e0f-0000-4000-8000-0000000000b1", project: "Wolkenatelier",
                                  goal: "Wetter-App: Kartenansicht mit Regenradar"),
                CockpitSessionRow(sessionID: exportSession, name: "Labor Export", role: "worker",
                                  accountID: "0a1b2c3d-0000-4000-8000-00000000a002", threadID: exportThread,
                                  projectID: "0c0d0e0f-0000-4000-8000-0000000000b2", project: "Sternenkarte",
                                  goal: "Rechnungen: Export als CSV"),
                CockpitSessionRow(sessionID: abnahmeSession, name: "Labor Abnahme", role: "other",
                                  accountID: "0a1b2c3d-0000-4000-8000-00000000a003", threadID: "labor-thread-abnahme",
                                  projectID: "0c0d0e0f-0000-4000-8000-0000000000b2", project: "Sternenkarte",
                                  goal: "Rechnungen: Abnahme der Vorschau")
            ],
            questions: [
                CockpitQuestionRow(eventID: questionEvent, eventRevision: 1, sessionID: exportSession,
                                   title: "Rechnungen: Export als CSV",
                                   text: "Soll der Export Semikolon oder Komma als Trenner nutzen?",
                                   options: ["Semikolon", "Komma"])
            ],
            completions: [
                CockpitCompletionRow(delegationID: "labor-abschluss-1", sessionID: exportSession, result: "erfolg",
                                     summary: "Vorschau der Rechnungsliste steht.", title: "Rechnungsliste",
                                     endedAt: now.addingTimeInterval(-86_400))
            ],
            answerText: "Die Kartenansicht ist gebaut, die Tests laufen.")
    }

    /// A finished-looking history: every card the chat knows, all invented. `sichtprobe` is the picture's variant:
    /// the order and its answer are from the day before (a day separator), and the question comes from the
    /// session without a task, named by `cockpit_sessions` alone.
    public static func seed(into store: CockpitStore, now: Date = Date(), sichtprobe: Bool = false) async {
        let tasks = await cockpit(now: now).taskRows
        let unlisted = await cockpit(now: now).sessionRows.first { $0.sessionID == abnahmeSession }
        let asking = sichtprobe ? abnahmeSession : exportSession
        let earlier = now.addingTimeInterval(sichtprobe ? -86_400 : 0)
        await store.mutate { state in
            state.status = CockpitStatusEvent(service: .running, cockpit: .connected,
                                              since: now.addingTimeInterval(-3_600), at: now.addingTimeInterval(-60))
            if sichtprobe {
                state.status?.recipients = [
                    .init(id: exportSession, project: "Rechnungen", provider: "Codex", status: "busy", run: "labor"),
                    .init(id: abnahmeSession, project: "Sternenkarte", provider: "Claude", status: "waiting", run: "labor")
                ]
            }
            state.lastHeartbeat = now.addingTimeInterval(-60)
            for task in tasks {
                guard let sessionID = task.sessionID else { continue }
                let display = CockpitSessionAnzeige(task: task, firstSeen: now)
                state.ensureConversation(.session(sessionID), title: display.project, subtitle: display.session)
            }
            if sichtprobe {
                let display = CockpitSessionAnzeige(unlisted: unlisted, at: now)
                state.ensureConversation(.session(abnahmeSession), title: display.project, subtitle: display.session)
            }

            let ask = "1d8e6f0a-2b4c-4d6e-8f0a-1b2c3d4e5f60"
            var task = CockpitRequestRecord(requestID: ask, conversation: .orchestrator, intent: .task,
                                            text: "Baue in der Wetter-App eine Kartenansicht mit Regenradar.",
                                            stage: .answered, sentAt: earlier.addingTimeInterval(-2_700),
                                            now: earlier.addingTimeInterval(-2_400))
            task.receiptSeen = true
            task.confirmed = true
            for (stage, offset) in [(CockpitStage.accepted, -2_690.0), (.awaitingConfirmation, -2_688),
                                    (.relaying, -2_640), (.relayed, -2_630), (.answered, -2_400)] {
                task.stageTimes[stage.rawValue] = earlier.addingTimeInterval(offset)
            }
            state.requests[ask] = task
            state.ensureConversation(.orchestrator)
            state.append(CockpitMessage(date: earlier.addingTimeInterval(-2_700), role: .user,
                                        text: task.text ?? "", requestID: ask), to: .orchestrator)
            state.append(CockpitMessage(date: earlier.addingTimeInterval(-2_400), role: .cockpit,
                                        text: "Erledigt: Die Kartenansicht ist gebaut, die Tests laufen.",
                                        kind: .answer, requestID: ask), to: .orchestrator)
            if sichtprobe {
                seedFailure(into: &state, now: now)
                seedAnsweredQuestion(into: &state, now: now)
            } else {
                state.append(CockpitMessage(date: now.addingTimeInterval(-1_200), role: .system,
                                            text: CockpitRejection.messagePathMissing.text, kind: .notice),
                             to: .orchestrator)
            }

            let map = CockpitConversationID.session(mapSession)
            state.ensureConversation(map)
            let watch = "2b3c4d5e-6f7a-4b8c-9d0e-1f2a3b4c5d6e"
            var watched = CockpitRequestRecord(requestID: watch, conversation: map, intent: .watch, text: nil,
                                               target: CockpitTarget(watchDays: 7), stage: .answered,
                                               sentAt: now.addingTimeInterval(-900), now: now.addingTimeInterval(-300))
            watched.receiptSeen = true
            watched.stageTimes = [CockpitStage.accepted.rawValue: now.addingTimeInterval(-899),
                                  CockpitStage.relayed.rawValue: now.addingTimeInterval(-898),
                                  CockpitStage.answered.rawValue: now.addingTimeInterval(-300)]
            state.requests[watch] = watched
            state.append(CockpitMessage(date: now.addingTimeInterval(-900), role: .user,
                                        text: "Benachrichtige mich, wenn die Session fertig ist", requestID: watch),
                         to: map)
            state.append(CockpitMessage(date: now.addingTimeInterval(-300), role: .cockpit,
                                        text: "Fertig: Kartenansicht. Ergebnis: erfolg. Radar-Kacheln laden, "
                                            + "Tests grün.", kind: .completion), to: map)
            let stop = "7a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
            state.requests[stop] = CockpitRequestRecord(requestID: stop, conversation: map, intent: .stop, text: nil,
                                                        stage: .awaitingConfirmation,
                                                        sentAt: now.addingTimeInterval(-30), now: now)
            state.requests[stop]?.receiptSeen = true
            state.requests[stop]?.stageTimes = [CockpitStage.accepted.rawValue: now.addingTimeInterval(-29),
                                                CockpitStage.awaitingConfirmation.rawValue: now.addingTimeInterval(-29)]
            state.append(CockpitMessage(date: now.addingTimeInterval(-30), role: .user, text: "Session stoppen",
                                        requestID: stop), to: map)
            state.pending.append(CockpitPendingAction(id: "5e6f7a8b-9c0d-4e1f-8a2b-3c4d5e6f7a8b", requestID: stop,
                                                      intent: .stop, conversation: map,
                                                      summary: "Session stoppen: \(state.conversations[map.rawValue]?.displayTitle ?? "") · "
                                                          + "\(state.conversations[map.rawValue]?.displaySubtitle ?? "")",
                                                      paramsHash: String(repeating: "a", count: 64),
                                                      expiresAt: now.addingTimeInterval(270)))

            let export = CockpitConversationID.session(asking)
            state.ensureConversation(export)
            let info = CockpitQuestionInfo(eventID: questionEvent, eventRevision: 1, title: "Rechnungen: Export als CSV",
                                           options: ["Semikolon", "Komma"])
            state.questions[questionEvent] = CockpitQuestionState(info: info, sessionID: asking,
                                                                  text: "Soll der Export Semikolon oder Komma als "
                                                                      + "Trenner nutzen?",
                                                                  roomEventID: "$labor-frage")
            state.append(CockpitMessage(date: now.addingTimeInterval(-120), role: .cockpit,
                                        text: "Soll der Export Semikolon oder Komma als Trenner nutzen?",
                                        kind: .question, question: info, roomEventID: "$labor-frage"), to: export)
        }
    }

    /// The picture's failure (#65 B): an own message the service refused, its notice hanging on it.
    private static func seedFailure(into state: inout CockpitState, now: Date) {
        let failed = "4c5d6e7f-8a9b-4c0d-9e1f-2a3b4c5d6e7f"
        var record = CockpitRequestRecord(requestID: failed, conversation: .orchestrator, intent: .info,
                                          text: "Nimm die Rechnungsliste bitte mit in die Abnahme.", stage: .failed,
                                          sentAt: now.addingTimeInterval(-1_260), now: now.addingTimeInterval(-1_200))
        record.receiptSeen = true
        record.detail = CockpitRejection.messagePathMissing.text
        record.stageTimes = [CockpitStage.accepted.rawValue: now.addingTimeInterval(-1_259),
                             CockpitStage.failed.rawValue: now.addingTimeInterval(-1_200)]
        state.requests[failed] = record
        state.append(CockpitMessage(date: now.addingTimeInterval(-1_260), role: .user, text: record.text ?? "",
                                    requestID: failed), to: .orchestrator)
        state.append(CockpitMessage(date: now.addingTimeInterval(-1_200), role: .system,
                                    text: CockpitRejection.messagePathMissing.text, kind: .notice, requestID: failed),
                     to: .orchestrator)
    }

    /// The picture's answered question (#65 B): asked by the export session, answered "Ja" from the cockpit chat.
    private static func seedAnsweredQuestion(into state: inout CockpitState, now: Date) {
        let export = CockpitConversationID.session(exportSession)
        let info = CockpitQuestionInfo(eventID: "labor-frage-0", eventRevision: 1, title: "Kopfzeile in der Datei?",
                                       options: ["Ja", "Nein"])
        state.questions[info.eventID] = CockpitQuestionState(info: info, sessionID: exportSession,
                                                             text: "Kopfzeile in der Datei?",
                                                             roomEventID: "$labor-frage-0", open: false)
        state.append(CockpitMessage(date: now.addingTimeInterval(-780), role: .cockpit, text: "Kopfzeile in der Datei?",
                                    kind: .question, question: info, roomEventID: "$labor-frage-0"), to: export)
        let answer = "8d9e0f1a-2b3c-4d4e-8f5a-6b7c8d9e0f1a"
        var record = CockpitRequestRecord(requestID: answer, conversation: export, intent: .answer, text: "Ja",
                                          target: CockpitTarget(eventID: info.eventID, eventRevision: 1),
                                          stage: .answered, sentAt: now.addingTimeInterval(-720),
                                          now: now.addingTimeInterval(-700))
        record.receiptSeen = true
        record.originConversation = .orchestrator
        state.requests[answer] = record
    }

    /// A static model with the seeded history, for screenshots.
    @MainActor
    public static func model(now: Date = Date(), waiting: Bool = false) async -> CockpitModel {
        let store = CockpitStore(paths: CockpitPaths(directory: scratch("seed")), secrets: MemorySecretStorage(),
                                 now: { now })
        await seed(into: store, now: now, sichtprobe: true)
        if waiting {
            await store.mutate { state in
                state.status = nil
                state.lastHeartbeat = nil
            }
        }
        let model = CockpitModel(store: store, sender: CockpitRecordingSender(), isConfigured: true, now: { now })
        await model.refresh()
        return model
    }

    /// A live loop: the model sends into a lab room, the real engine answers through the invented Cockpit,
    /// the mirror shows what the service publishes. Nothing leaves the process.
    public struct Live: Sendable {
        public let model: CockpitModel
        public let service: CockpitService
        public let cockpit: FakeCockpit
        public let room: LabRoom
    }

    @MainActor
    public static func live(tick: Duration = .seconds(1)) async -> Live {
        let serviceStore = CockpitStore(paths: CockpitPaths(directory: scratch("dienst")),
                                        secrets: MemorySecretStorage())
        let appStore = CockpitStore(paths: CockpitPaths(directory: scratch("app")), secrets: MemorySecretStorage())
        let cockpit = cockpit()
        var configuration = CockpitEngine.Configuration()
        configuration.idleQueryInterval = 2
        let engine = CockpitEngine(store: serviceStore, port: cockpit, configuration: configuration)
        await engine.setPins([LabRoom.userPin])
        let room = LabRoom()
        let mirror = CockpitMirror(store: appStore, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        let model = CockpitModel(store: appStore, mirror: mirror, sender: LabRoomSender(room: room), isConfigured: true)
        await room.connect(mirror: mirror) { @MainActor in await model.refresh() }
        let service = CockpitService(engine: engine, transport: room, tickInterval: tick)
        await service.start()
        await service.tick()
        await model.refresh()
        return Live(model: model, service: service, cockpit: cockpit, room: room)
    }

    /// A fresh folder per store: two labs in one process never share a state file.
    static func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pling-cockpit-labor", isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }
}
