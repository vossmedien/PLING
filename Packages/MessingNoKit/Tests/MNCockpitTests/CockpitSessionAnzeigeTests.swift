import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

@Suite("Cockpit #58: Anzeigenamen ohne Adressdaten")
struct CockpitSessionAnzeigeTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private let sessionID = "00000058-0000-4000-8000-000000000058"

    private func task(objective: String = "", prompt: String? = nil, names: [String]? = ["Sternenkarte"]) -> CockpitTaskRow {
        CockpitTaskRow(taskID: "labor-task", sessionID: sessionID, accountID: "labor-konto-id",
                       threadID: "labor-thread-id", objective: objective, phase: "working",
                       projectNames: names, firstPrompt: prompt, sessionCreatedAt: start)
    }

    @Test("Labordaten und statische Sichtprobe tragen dieselben erfundenen Projektnamen")
    func demoProjectNames() async throws {
        let lab = await EngineHarness()
        let now = lab.clock.now
        let tasks = await CockpitDemo.cockpit(now: now).taskRows
        #expect(tasks.map(\.projectNames) == [["Wolkenatelier"], ["Sternenkarte"]])
        #expect(tasks.first?.firstPrompt == "Baue eine Kartenansicht mit Regenradar.")
        #expect(tasks.first?.sessionCreatedAt == now.addingTimeInterval(-7_200))
        await CockpitDemo.seed(into: lab.store, now: now)
        let state = await lab.store.load()
        for task in tasks {
            let sessionID = try #require(task.sessionID)
            let conversation = try #require(state.conversations[CockpitConversationID.session(sessionID).rawValue])
            #expect(conversation.displayTitle == task.projectNames?.first)
            #expect(conversation.displaySubtitle == task.objective)
        }
        #expect(state.pending.first?.summary
            == "Session stoppen: Wolkenatelier · Wetter-App: Kartenansicht mit Regenradar")
    }

    @Test("Ziel vor Auftrag, erste nichtleere Zeile, begrenzte Länge")
    func objectiveBeforePrompt() {
        let display = CockpitSessionAnzeige(task: task(objective: " \n  CSV-Export \nvertrauliche zweite Zeile",
                                                        prompt: "Erster Auftrag"), firstSeen: .now)
        #expect(display.project == "Sternenkarte")
        #expect(display.session == "CSV-Export")
        let long = CockpitSessionAnzeige(task: task(objective: String(repeating: "ü", count: 100)), firstSeen: start)
        #expect(long.session.count == CockpitSessionAnzeige.maxLength)
        #expect(long.session.hasSuffix("…"))
    }

    @Test("N11: Zeilen mit Pfad, UUID oder Delegations-ID werden nie Session-Bezeichnung")
    func addressesStayLocal() {
        let time = start.formatted(.dateTime.hour().minute())
        for line in ["/Volumes/Labor/Projekt-Sternenkarte/README lesen",
                     "Arbeite in ~/Labor/sternenkarte weiter",
                     "Lies `/tmp/labor/auftrag.md` zuerst",
                     "Auftrag 0f3e9a1c-58aa-4b2d-9c1e-000000000058 fortsetzen",
                     "Delegation b2fa84a5: Rückgabe prüfen",
                     "Weiter mit task_8f3a2b1c",
                     "Öffne file:///Labor/plan.md",
                     "Arbeite im Ordner „/Volumes/Labor“ weiter",
                     "cwd=/Volumes/Labor/sternenkarte",
                     "Repo:/Users/labor/sternenkarte",
                     "Pfad=~/Labor/sternenkarte",
                     "$HOME/Projekte/sternenkarte lesen",
                     "../Sternenkarte-labor/README lesen",
                     "Weiter in Apps/Labor/Sternenkarte",
                     "Lies File:///Labor/plan.md",
                     #"Öffne C:\Labor\plan.md"#,
                     "Delegation 12345678 prüfen"] {
            let display = CockpitSessionAnzeige(task: task(prompt: line), firstSeen: start)
            #expect(display.session == "Sternenkarte · \(time)", "\(line)")
            #expect(CockpitSessionAnzeige(task: task(objective: line, prompt: "Vorschau bauen"), firstSeen: start)
                .session == "Vorschau bauen")
        }
        for line in ["CSV-Export mit Ja/Nein-Spalte", "MessingNo #58: Namen lesbar", "Cafe-Bestellung 2026 planen",
                     "Profile: Farben anpassen", "A / B vergleichen", "Kosten unter 5 $ halten"] {
            #expect(CockpitSessionAnzeige(task: task(prompt: line), firstSeen: start).session == line)
        }
    }

    @Test("Ohne Ziel erster Auftrag, sonst Projekt und stabile Uhrzeit; keine IDs")
    func fallbacks() {
        #expect(CockpitSessionAnzeige(task: task(objective: " \n", prompt: "  Vorschau bauen  "), firstSeen: start)
            .session == "Vorschau bauen")
        let fallback = CockpitSessionAnzeige(task: task(), firstSeen: .distantFuture)
        #expect(fallback.session == "Sternenkarte · \(start.formatted(.dateTime.hour().minute()))")
        let old = CockpitSessionAnzeige(task: task(names: nil), firstSeen: start)
        #expect(old.project == "Projekt unbekannt")
        #expect(!old.session.contains(sessionID))
        #expect(!old.session.contains("labor-konto-id"))
    }

    @Test("Alte Ziel- und Fragetitel bleiben Session-Bezeichnungen, keine erfundenen Projektnamen")
    func oldTitlesMigrate() throws {
        let old = CockpitConversation(id: .session(sessionID), title: "CSV-Ausgabe vorbereiten", lastAt: start)
        // Simulate the old persisted wire shape: no subtitle field, no new display marker.
        let restored = try CockpitCoding.decoder().decode(CockpitConversation.self,
                                                          from: CockpitCoding.encoder().encode(old))
        #expect(restored.displayTitle == "Projekt unbekannt")
        #expect(restored.displaySubtitle == "CSV-Ausgabe vorbereiten")
        let current = CockpitConversation(id: .session(sessionID), title: "Sternenkarte", subtitle: "CSV-Ausgabe vorbereiten")
        #expect(current.displayTitle == "Sternenkarte")
        #expect(current.displaySubtitle == "CSV-Ausgabe vorbereiten")
    }

    @Test("Meta erreicht den Spiegel, Namensänderungen gehen auch ohne Zieländerung hinaus")
    func metadataRoundTrip() async throws {
        let lab = await EngineHarness()
        await lab.fake.setTasks([task(objective: "Vorschau bauen")])
        let out = await lab.engine.tick()
        let meta = try #require(out.compactMap { if case .meta(let meta) = $0 { meta } else { nil } }.first)
        #expect(meta.title == "Sternenkarte")
        #expect(meta.subtitle == "Vorschau bauen")
        let body = CockpitCoding.string(meta)
        #expect(!body.contains("labor-konto-id"))
        #expect(!body.contains("labor-thread-id"))

        let appStore = CockpitStore(paths: CockpitPaths(directory: lab.directory.appendingPathComponent("app")),
                                    secrets: MemorySecretStorage())
        let mirror = CockpitMirror(store: appStore, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        await mirror.ingest(lab.facts(CockpitEventType.meta, body, device: LabRoom.servicePin,
                                     sender: LabRoom.serviceUserID))
        #expect(await mirror.snapshot().conversations[meta.conversation.rawValue]?.subtitle == "Vorschau bauen")

        await lab.fake.setTasks([task(objective: "Vorschau bauen", names: ["Wolkenatelier"])])
        let changed = await lab.engine.tick()
        #expect(changed.contains { if case .meta(let value) = $0 { value.title == "Wolkenatelier" } else { false } })
    }

    @Test("Erste Sichtung bleibt über spätere Abfragen und Neustart stabil")
    func firstSeenIsStable() async throws {
        let lab = await EngineHarness()
        var row = task()
        row.sessionCreatedAt = nil
        await lab.fake.setTasks([row])
        _ = await lab.engine.tick()
        let key = CockpitConversationID.session(sessionID).rawValue
        let first = await lab.store.load().conversations[key]
        lab.clock.advance(300)
        let restarted = CockpitEngine(store: lab.store, port: lab.fake, now: { lab.clock.now })
        let next = await restarted.tick()
        #expect(!next.contains { if case .meta = $0 { true } else { false } })
        #expect(await lab.store.load().conversations[key]?.subtitle == first?.subtitle)
    }
}
