import Foundation
import Testing
import MNTestSupport
@testable import MNCockpit
import MNCockpitLab

/// Rules added with package 2b: review F6 and F8 and the answer whose question has no known room event.
@Suite("Cockpit-Chat 2b: Regeln")
struct CockpitRegeln2bTests {
    private let export = CockpitConversationID.session(CockpitDemo.exportSession)

    // MARK: Answer without a known room event

    @Test("Reply auf ein unbekanntes Raumereignis: bei genau einer offenen Frage gilt die Antwort")
    func replyWithoutRecordedQuestionEvent() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        // The question's publish never returned a room event ID; the app replied to the event it saw.
        let target = CockpitTarget(eventID: CockpitDemo.questionEvent, eventRevision: 1)
        let (id, _) = await lab.order(export, .answer, "Komma", target: target, relatesTo: "$vom-spiegel")
        #expect(await lab.fake.writes().map(\.eventID) == [CockpitDemo.questionEvent])
        #expect(await lab.record(id)?.stage != .failed)
    }

    @Test("Reply auf ein fremdes Ereignis, obwohl das Frage-Ereignis bekannt ist: abgelehnt")
    func replyToForeignEventWhileQuestionEventKnown() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.engine.recordQuestionEvent(CockpitDemo.questionEvent, roomEventID: "$frage")
        let target = CockpitTarget(eventID: CockpitDemo.questionEvent, eventRevision: 1)
        let (_, out) = await lab.order(export, .answer, "Komma", target: target, relatesTo: "$fremd")
        #expect(out.details.contains(CockpitRejection.ambiguousTarget.text))
        #expect(await lab.fake.writes().isEmpty)
    }

    @Test("Mehrdeutige Antwort trägt den Code ambiguous_target für die Auswahl in der App")
    func ambiguousCarriesCode() async {
        let lab = await EngineHarness()
        await lab.fake.setQuestions([
            CockpitQuestionRow(eventID: "q1", eventRevision: 1, sessionID: CockpitDemo.exportSession, title: "A", text: "A?"),
            CockpitQuestionRow(eventID: "q2", eventRevision: 1, sessionID: CockpitDemo.mapSession, title: "B", text: "B?"),
        ])
        _ = await lab.engine.tick()
        let (_, out) = await lab.order(export, .answer, "Ja", target: CockpitTarget(eventID: "q1", eventRevision: 1))
        let codes = out.compactMap { if case .stage(let value) = $0 { value.code } else { nil } }
        #expect(codes == [CockpitRejection.ambiguousTarget.rawValue])
    }

    // MARK: F8

    @Test("F8: relayed ohne lesbaren Status endet nach 24 h als „Übergabe unklar“ und fragt nicht weiter")
    func relayedHasMaximumAge() async {
        let lab = await EngineHarness()
        let id = UUID().uuidString.lowercased()
        await lab.store.mutate { state in
            var record = CockpitRequestRecord(requestID: id, conversation: .orchestrator, intent: .task, text: "Bauen",
                                              stage: .relayed, sentAt: lab.clock.now, now: lab.clock.now)
            record.receiptSeen = true
            state.requests[id] = record
        }
        await lab.fake.setFailure(.helperDown("Status nicht lesbar"), for: .status)
        _ = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .relayed)
        lab.clock.advance(25 * 3_600)
        let out = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .unknown)
        #expect(out.stages.contains(.unknown))
        let reads = await lab.fake.callsSnapshot().filter { $0.tool == .status }.count
        lab.clock.advance(60)
        _ = await lab.engine.tick()
        #expect(await lab.fake.callsSnapshot().filter { $0.tool == .status }.count == reads)
    }

    @Test("F8: eine Wache bleibt relayed, das Höchstalter gilt für sie nicht")
    func watchKeepsItsOwnEnd() async {
        let lab = await EngineHarness()
        let id = UUID().uuidString.lowercased()
        await lab.store.mutate { state in
            state.requests[id] = CockpitRequestRecord(requestID: id, conversation: self.export, intent: .watch, text: nil,
                                                      stage: .relayed, sentAt: lab.clock.now, now: lab.clock.now)
        }
        lab.clock.advance(25 * 3_600)
        _ = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .relayed)
    }

    @Test("F8: Ereignisse bei gesperrtem Raum werden nachgeholt, nicht verworfen")
    func lockedRoomHoldsEvents() async {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
                                     .appendingPathComponent("cockpit-2b-\(UUID().uuidString)")),
                                 secrets: MemorySecretStorage())
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        var locked = LabRoom.usableRoom
        locked.joinedMembers = 3
        let room = LabRoom(room: locked)
        let service = CockpitService(engine: engine, transport: room, tickInterval: .seconds(3_600))
        await service.tick()
        #expect(await room.timeline.isEmpty)
        let held = await service.backlog
        #expect(held.contains { if case .meta = $0 { true } else { false } })

        await room.setRoom(LabRoom.usableRoom)
        await service.tick()
        let published = await room.timeline.map { $0.type }
        #expect(published.contains(CockpitEventType.meta))
        #expect(await service.backlog.isEmpty)
        // Only the newest status survives the wait.
        #expect(published.filter { $0 == CockpitEventType.status }.count == 1)
    }

    @Test("F8: tritt beim Nachholen ein drittes Mitglied bei, geht nach dem ersten Ereignis nichts mehr hinaus")
    func lockDuringDrainStopsPublishing() async {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
                                     .appendingPathComponent("cockpit-2b-\(UUID().uuidString)")),
                                 secrets: MemorySecretStorage())
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        let room = LockingRoom()
        let service = CockpitService(engine: engine, transport: room, tickInterval: .seconds(3_600))
        await service.tick()
        #expect(await room.published.count == 1)
        #expect(await !service.backlog.isEmpty)
    }

    @Test("F8: gleichzeitige Ereignisse und Ticks senden jedes Ereignis genau einmal und in Reihenfolge")
    func concurrentPublishesStayOrdered() async {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
                                     .appendingPathComponent("cockpit-2b-\(UUID().uuidString)")),
                                 secrets: MemorySecretStorage())
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        let room = SlowRoom()
        let service = CockpitService(engine: engine, transport: room, tickInterval: .seconds(3_600))
        async let first: Void = service.tick()
        async let second: Void = service.tick()
        async let third: Void = service.tick()
        _ = await (first, second, third)
        #expect(await service.backlog.isEmpty)
        let published = await room.published
        #expect(Set(published).count == published.count)
        #expect(!published.isEmpty)
        #expect(await !room.overlapped)
    }

    // MARK: F6

    @Test("F6: ein eigener Auftrag im Klartext oder mit Warnschild erscheint nicht als gesendet")
    func mirrorChecksOwnOrders() async {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
                                     .appendingPathComponent("cockpit-2b-\(UUID().uuidString)")),
                                 secrets: MemorySecretStorage())
        let mirror = CockpitMirror(store: store, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        func facts(_ order: CockpitOrderEvent, encrypted: Bool, shield: CockpitShield,
                   redacted: Bool = false) -> CockpitEventFacts {
            CockpitEventFacts(eventID: "$\(order.requestID)", eventType: CockpitEventType.order, sender: LabRoom.userID,
                              room: LabRoom.usableRoom, encryptedOnWire: encrypted, redacted: redacted,
                              senderDeviceID: LabRoom.userPin.deviceID, senderCurve25519Key: LabRoom.userPin.curve25519Key,
                              shield: shield, body: CockpitCoding.string(order), originServerTS: Date())
        }
        let clear = CockpitOrderEvent(conversation: export, intent: .note, text: "Klartext")
        let shielded = CockpitOrderEvent(conversation: export, intent: .note, text: "Fremdes Gerät")
        let redacted = CockpitOrderEvent(conversation: export, intent: .note, text: "Zurückgezogen")
        let good = CockpitOrderEvent(conversation: export, intent: .note, text: "Echt")
        await mirror.ingest(facts(clear, encrypted: false, shield: .sentInClear))
        await mirror.ingest(facts(clear, encrypted: false, shield: .none))
        await mirror.ingest(facts(shielded, encrypted: true, shield: .unknownDevice))
        await mirror.ingest(facts(redacted, encrypted: true, shield: .none, redacted: true))
        await mirror.ingest(facts(good, encrypted: true, shield: .none))
        let state = await mirror.snapshot()
        #expect(Set(state.requests.keys) == [good.requestID])
        #expect(state.messages[export.rawValue]?.map(\.text) == ["Echt"])
    }
}

@MainActor
@Suite("Cockpit-Chat 2b: Antwort in der App")
struct CockpitAntwort2bTests {
    private let export = CockpitConversationID.session(CockpitDemo.exportSession)

    private func seeded() async -> (CockpitModel, CockpitStore, CockpitRecordingSender, CockpitMirror) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-2b-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage())
        await CockpitDemo.seed(into: store)
        let mirror = CockpitMirror(store: store, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        let sender = CockpitRecordingSender()
        // The seeded status counts as one from this mirror's service (N2: only the trusted coupling's status counts).
        await store.mutate { $0.statusOrigin = mirror.origin }
        let model = CockpitModel(store: store, mirror: mirror, sender: sender, isConfigured: true)
        await model.refresh()
        return (model, store, sender, mirror)
    }

    @Test("Frage ohne Raumereignis und offene Frage einer anderen Session: nichts gesendet, klare Meldung")
    func unboundQuestionIsNotSent() async throws {
        let (model, store, sender, _) = await seeded()
        await store.mutate { state in
            for key in state.questions.keys { state.questions[key]?.roomEventID = nil }
            let info = CockpitQuestionInfo(eventID: "labor-frage-karte", eventRevision: 1, title: "Karte")
            state.questions["labor-frage-karte"] = CockpitQuestionState(info: info, sessionID: CockpitDemo.mapSession,
                                                                        text: "Karte?", roomEventID: "$karte")
        }
        await model.refresh()
        await model.answer("Komma", in: export)
        #expect(sender.sent.isEmpty)
        #expect(model.error == CockpitModel.unboundQuestion)
    }

    @Test("Frage ohne Raumereignis, aber einzige offene im Raum: Antwort geht ohne Reply")
    func unboundSingleQuestionIsSent() async throws {
        let (model, store, sender, _) = await seeded()
        await store.mutate { state in
            for key in state.questions.keys { state.questions[key]?.roomEventID = nil }
        }
        await model.refresh()
        #expect(model.state.openQuestions.count == 1)
        await model.answer("Komma", in: export)
        #expect(sender.sent.count == 1)
        #expect(sender.sent.first?.relatesTo == nil)
    }

    @Test("Lehnt der Dienst mehrdeutig ab, bietet die App die offenen Fragen zur Auswahl an")
    func refusalOffersChoice() async throws {
        let (model, store, sender, _) = await seeded()
        await store.mutate { state in
            let info = CockpitQuestionInfo(eventID: "labor-frage-2", eventRevision: 1, title: "Zweite")
            state.questions["labor-frage-2"] = CockpitQuestionState(info: info, sessionID: CockpitDemo.exportSession,
                                                                    text: "Zweite?", roomEventID: "$labor-frage-2")
        }
        await model.refresh()
        let chosen = try #require(model.state.questions["labor-frage-2"])
        await model.answer("Ja", to: chosen, in: export)
        let order = try CockpitCoding.decoder().decode(CockpitOrderEvent.self,
                                                       from: Data(try #require(sender.sent.first).body.utf8))
        #expect(model.choice.isEmpty)

        let refusal = CockpitStageEvent(requestID: order.requestID, conversation: export, stage: .failed,
                                        detail: CockpitRejection.ambiguousTarget.text,
                                        code: CockpitRejection.ambiguousTarget.rawValue, at: Date())
        func facts(pin: CockpitDevicePin) -> CockpitEventFacts {
            CockpitEventFacts(eventID: "$ablehnung-\(pin.deviceID)", eventType: CockpitEventType.stage,
                              sender: LabRoom.serviceUserID, room: LabRoom.usableRoom, encryptedOnWire: true,
                              senderDeviceID: pin.deviceID, senderCurve25519Key: pin.curve25519Key, shield: .none,
                              body: CockpitCoding.string(refusal), originServerTS: Date())
        }
        // A refusal from an unpinned service device is not trusted and changes nothing.
        await model.ingest(facts(pin: CockpitDevicePin(deviceID: "FREMD", curve25519Key: "fremd")))
        #expect(model.choice.isEmpty)
        await model.ingest(facts(pin: LabRoom.servicePin))
        #expect(model.choice.count == 2)
    }
}

@MainActor
@Suite("Cockpit-Chat 2b: Registrierung und Spiegel")
struct CockpitRegistrierung2bTests {
    private let registration = CockpitRegistration(roomID: LabRoom.roomID, serviceUserID: LabRoom.serviceUserID,
                                                   servicePin: LabRoom.servicePin)

    @Test("Nur eine vollständige Registrierung mit Matrix-IDs gilt")
    func registrationNeedsMatrixIDs() throws {
        let json = CockpitCoding.string(registration)
        #expect(CockpitRegistration.decode(json) == registration)
        var noRoom = registration
        noRoom.roomID = "cockpit"
        #expect(CockpitRegistration.decode(CockpitCoding.string(noRoom)) == nil)
        var noKey = registration
        noKey.servicePin.curve25519Key = ""
        #expect(CockpitRegistration.decode(CockpitCoding.string(noKey)) == nil)
        #expect(CockpitRegistration.decode("{}") == nil)
        // A stored registration is still the same coupling after the round trip through JSON.
        var fractional = registration
        fractional.servicePin.confirmedAt = Date(timeIntervalSinceReferenceDate: 815_000_000.1) // not exact in JSON
        #expect(CockpitRegistration.decode(CockpitCoding.string(fractional)) == fractional)
    }

    @Test("Die Registrierung schaltet den Bereich frei und der Spiegel vertraut genau dem Dienstgerät")
    func registrationAttachesMirror() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-2b-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage())
        let model = CockpitModel(store: store, sender: CockpitRecordingSender())
        #expect(!model.isConfigured)
        model.attachMirror(userID: LabRoom.userID, registration: registration)
        #expect(model.isConfigured)
        let meta = CockpitMetaEvent(conversation: .orchestrator, title: "Orchestrator")
        func facts(_ pin: CockpitDevicePin) -> CockpitEventFacts {
            CockpitEventFacts(eventID: "$meta-\(pin.deviceID)", eventType: CockpitEventType.meta,
                              sender: LabRoom.serviceUserID, room: LabRoom.usableRoom, encryptedOnWire: true,
                              senderDeviceID: pin.deviceID, senderCurve25519Key: pin.curve25519Key, shield: .none,
                              body: CockpitCoding.string(meta), originServerTS: Date())
        }
        await model.ingest(facts(CockpitDevicePin(deviceID: "FREMD", curve25519Key: "fremd")))
        #expect(model.state.conversations.isEmpty)
        await model.ingest(facts(LabRoom.servicePin))
        #expect(model.state.conversations[CockpitConversationID.orchestrator.rawValue] != nil)
        model.attachMirror(userID: LabRoom.userID, registration: nil)
        #expect(!model.isConfigured)
    }
}

@MainActor
@Suite("Cockpit-Chat 2b: Composer erst nach Prüfung")
struct CockpitComposer2bTests {
    private let registration = CockpitRegistration(roomID: LabRoom.roomID, serviceUserID: LabRoom.serviceUserID,
                                                   servicePin: LabRoom.servicePin)

    private func model() -> (CockpitModel, CockpitStore, CockpitRecordingSender) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-2b-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage())
        let sender = CockpitRecordingSender()
        return (CockpitModel(store: store, sender: sender), store, sender)
    }

    @Test("B1: ohne vertrautes Dienstereignis bleibt der Composer zu und nichts wird gesendet")
    func noTrustedServiceEventNoSend() async {
        let (model, _, sender) = model()
        model.attachMirror(userID: LabRoom.userID, registration: registration)
        await model.refresh()
        #expect(model.isConfigured)
        #expect(!model.canCompose)
        await model.send("Hallo", in: .orchestrator)
        #expect(sender.sent.isEmpty)

        let status = CockpitStatusEvent(service: .running, cockpit: .connected, since: Date(), at: Date())
        await model.ingest(CockpitEventFacts(eventID: "$status", eventType: CockpitEventType.status,
                                             sender: LabRoom.serviceUserID, room: LabRoom.usableRoom,
                                             encryptedOnWire: true, senderDeviceID: LabRoom.servicePin.deviceID,
                                             senderCurve25519Key: LabRoom.servicePin.curve25519Key, shield: .none,
                                             body: CockpitCoding.string(status), originServerTS: Date()))
        #expect(model.canCompose)
        await model.send("Hallo", in: .orchestrator)
        #expect(sender.sent.count == 1)
    }

    private func status(from pin: CockpitDevicePin, room: String = LabRoom.roomID, at date: Date = Date())
        -> CockpitEventFacts {
        var facts = LabRoom.usableRoom
        facts.roomID = room
        let status = CockpitStatusEvent(service: .running, cockpit: .connected, since: date, at: date)
        return CockpitEventFacts(eventID: "$status-\(UUID().uuidString)", eventType: CockpitEventType.status,
                                 sender: LabRoom.serviceUserID, room: facts, encryptedOnWire: true,
                                 senderDeviceID: pin.deviceID, senderCurve25519Key: pin.curve25519Key, shield: .none,
                                 body: CockpitCoding.string(status), originServerTS: date)
    }

    @Test("B1: meldet die Inbox ein Problem mit dem Raum, bleibt der Composer zu und die Zeile nennt es")
    func transportProblemLocksComposer() async {
        let (model, store, sender) = model()
        await CockpitDemo.seed(into: store)
        model.attachMirror(userID: LabRoom.userID, registration: registration)
        await model.ingest(status(from: LabRoom.servicePin))
        #expect(model.canCompose)
        model.noteTransportProblem(CockpitTransportCheck.roomRefused)
        #expect(!model.canCompose)
        #expect(model.statusLine == CockpitTransportCheck.roomRefused)
        await model.send("Hallo", in: .orchestrator)
        #expect(sender.sent.isEmpty)
        #expect(model.error == CockpitTransportCheck.roomRefused)
    }

    @Test("N2: Nach der Übernahme eines anderen Dienstes bleibt der Composer zu bis zu dessen erstem Status")
    func otherServiceNeedsItsOwnStatus() async {
        let (model, store, sender) = model()
        model.attachMirror(userID: LabRoom.userID, registration: registration)
        await model.ingest(status(from: LabRoom.servicePin))
        #expect(model.canCompose)

        // Service B: another device in another room, verified and taken over by the user.
        let pinB = CockpitDevicePin(deviceID: "DIENSTB", curve25519Key: "schluessel-b")
        let roomB = "!raum-b:labor.invalid"
        let other = CockpitRegistration(roomID: roomB, serviceUserID: LabRoom.serviceUserID, servicePin: pinB)
        model.attachMirror(userID: LabRoom.userID, registration: other)
        #expect(!model.canCompose)
        // The store drops the old status in the attach's own task; wait for it.
        #expect(await Warten.bis { await store.load().status == nil })
        await model.refresh()
        #expect(!model.canCompose)
        #expect(model.statusLine == "Dienst meldet sich noch nicht")
        #expect(await store.load().status == nil)
        #expect(await store.load().lastHeartbeat == nil)
        await model.send("Hallo", in: .orchestrator)
        #expect(sender.sent.isEmpty)

        // A status of the old service still arriving changes nothing; the first one of B opens the composer.
        await model.ingest(status(from: LabRoom.servicePin))
        #expect(!model.canCompose)
        await model.ingest(status(from: pinB, room: roomB))
        #expect(model.canCompose)
        await model.send("Hallo", in: .orchestrator)
        #expect(sender.sent.count == 1)
    }
}

/// A room that locks after its first publish: a third member joined while the backlog drained.
private actor LockingRoom: CockpitTransport {
    private(set) var published: [String] = []

    func publish(_ outbound: CockpitOutbound) async throws -> String? {
        published.append(outbound.eventType)
        return "$sperre-\(published.count)"
    }

    nonisolated func events() -> AsyncStream<CockpitEventFacts> { AsyncStream { $0.finish() } }
    func roomFacts() async -> CockpitRoomFacts? {
        var facts = LabRoom.usableRoom
        if !published.isEmpty { facts.joinedMembers = 3 }
        return facts
    }
    func stop() async {}
}

/// A room whose publish suspends, so concurrent flushes would interleave without the service's guard.
private actor SlowRoom: CockpitTransport {
    private(set) var published: [String] = []
    /// True when a publish started while another one was still in flight: two flushes ran at once.
    private(set) var overlapped = false
    private var counter = 0
    private var inFlight = 0

    func publish(_ outbound: CockpitOutbound) async throws -> String? {
        counter += 1
        inFlight += 1
        if inFlight > 1 { overlapped = true }
        let id = "$langsam-\(counter)"
        try? await Task.sleep(for: .milliseconds(5))
        inFlight -= 1
        published.append(id)
        return id
    }

    nonisolated func events() -> AsyncStream<CockpitEventFacts> { AsyncStream { $0.finish() } }
    func roomFacts() async -> CockpitRoomFacts? { LabRoom.usableRoom }
    func stop() async {}
}
