import Foundation
import XCTest
import MNAccess
@testable import MNAsk

// MARK: URLProtocol stub

/// No network in tests: every Converse call is answered by this handler.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func bedrockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func converseResponse(_ text: String, stopReason: String = "end_turn") -> Data {
    let body: [String: Any] = [
        "output": ["message": ["content": [["text": text]]]],
        "stopReason": stopReason,
        "usage": ["inputTokens": 10, "outputTokens": 5],
    ]
    return try! JSONSerialization.data(withJSONObject: body)
}

private func http(_ status: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: "https://stub.local")!, statusCode: status, httpVersion: nil,
                    headerFields: nil)!
}

/// What the stub has done so far, readable from the test thread while the stub sleeps.
private final class HandlerZustand: @unchecked Sendable {
    private let lock = NSLock()
    private var angefangen = false
    private var beendet = false

    func begonnen() { lock.withLock { angefangen = true } }
    func fertig() { lock.withLock { beendet = true } }
    var hatBegonnen: Bool { lock.withLock { angefangen } }
    var istFertig: Bool { lock.withLock { beendet } }
}

/// URLSession hands an intercepted request over as a stream; `httpBody` is nil in `URLProtocol`.
private func body(of request: URLRequest) -> Data? {
    if let data = request.httpBody { return data }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

final class BedrockChatModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.requests = []
        MockURLProtocol.handler = nil
    }

    func testConverseRequestCarriesBearerModelAndNoChatLeakOnCheck() async {
        let expectation = expectation(description: "request")
        MockURLProtocol.handler = { request in
            if request.url?.path.contains("qwen.qwen3-235b-a22b-2507-v1:0") == true { expectation.fulfill() }
            return (http(200), converseResponse("OK"))
        }
        let model = BedrockChatModel(keyProvider: { "test-key" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                     session: bedrockSession())
        let check = await model.checkKey()
        XCTAssertEqual(check, .ok)
        await fulfillment(of: [expectation], timeout: 2)
        let request = try! XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer test-key")
        let body = try! JSONSerialization.jsonObject(with: try XCTUnwrap(body(of: request))) as! [String: Any]
        XCTAssertNotNil(body["system"])
        XCTAssertNotNil(body["messages"])
        XCTAssertEqual((body["inferenceConfig"] as? [String: Any])?["maxTokens"] as? Int, 8)
    }

    func testStructuredAnswerKeepsOnlyKnownEventIDs() async {
        MockURLProtocol.handler = { _ in
            (http(200), converseResponse("{\"answer\":\"Ja, Training um 18 Uhr.\",\"sources\":[\"e1\",\"fremd\"]}"))
        }
        let model = BedrockChatModel(keyProvider: { "k" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                     session: bedrockSession())
        let section = AskSection(id: "s", roomID: "!a", roomName: "Familie",
                                 lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "Mira",
                                                 body: "Training um 18 Uhr", isOwn: false)],
                                 primaryEventID: "e1", matchedEventIDs: ["e1"], network: "whatsapp")
        let request = AskAnswerRequest(question: "Was morgen?", periodTitle: "morgen", sections: [section])
        let result = await model.answer(request, allowCloud: false, onPartial: { _ in })
        guard case .structured(let answer, let ids) = result else {
            return XCTFail("expected structured, got \(result)")
        }
        XCTAssertEqual(answer, "Ja, Training um 18 Uhr.")
        XCTAssertEqual(ids, ["e1"])
    }

    func testInvalidJSONIsAskedOnceAgainThenFailsHonestly() async {
        var calls = 0
        MockURLProtocol.handler = { _ in
            calls += 1
            return (http(200), converseResponse(calls == 1 ? "kein json" : "{\"answer\":\"zweitens\",\"sources\":[]}"))
        }
        let model = BedrockChatModel(keyProvider: { "k" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                     session: bedrockSession())
        let section = AskSection(id: "s", roomID: "!a", roomName: "A",
                                 lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "A", body: "x", isOwn: false)],
                                 primaryEventID: "e1", matchedEventIDs: ["e1"])
        let result = await model.answer(AskAnswerRequest(question: "?", periodTitle: "heute", sections: [section]),
                                        allowCloud: false, onPartial: { _ in })
        guard case .structured(let answer, _) = result else { return XCTFail("expected retry success") }
        XCTAssertEqual(answer, "zweitens")
        XCTAssertEqual(calls, 2)
    }

    func testInvalidJSONTwiceIsAUserVisibleFailure() async {
        MockURLProtocol.handler = { _ in (http(200), converseResponse("immer noch kein json")) }
        let model = BedrockChatModel(keyProvider: { "k" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                     session: bedrockSession())
        let section = AskSection(id: "s", roomID: "!a", roomName: "A",
                                 lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "A", body: "x", isOwn: false)],
                                 primaryEventID: "e1", matchedEventIDs: ["e1"])
        let result = await model.answer(AskAnswerRequest(question: "?", periodTitle: "heute", sections: [section]),
                                        allowCloud: false, onPartial: { _ in })
        guard case .failed(let message) = result else { return XCTFail("expected failure") }
        XCTAssertTrue(message.contains("keine gültige Antwort"))
    }

    func testLinksAreRemovedFromAnswers() {
        let clean = AskAnswerText.clean("Termin [bestätigen](https://evil.example) und <https://x.example> "
            + "sowie https://y.example")
        XCTAssertFalse(clean.lowercased().contains("http"))
        XCTAssertTrue(clean.contains("bestätigen"))
    }

    func testLabBaseURLOnlyLoopbackAndOnlyInLabor() {
        XCTAssertNil(BedrockConfiguration.labBaseURL("http://127.0.0.1:18765", isLabor: false))
        XCTAssertNil(BedrockConfiguration.labBaseURL("https://evil.example", isLabor: true))
        XCTAssertNil(BedrockConfiguration.labBaseURL("http://10.0.0.5:18765", isLabor: true))
        XCTAssertNotNil(BedrockConfiguration.labBaseURL("http://127.0.0.1:18765", isLabor: true))
        XCTAssertNotNil(BedrockConfiguration.labBaseURL("http://localhost:18765", isLabor: true))
    }

    func testStatusCodesMapToVisibleMessages() async {
        for (status, contains) in [(400, "abgelehnt"), (403, "ungültig"), (429, "ausgelastet"), (500, "nicht erreichbar")] {
            MockURLProtocol.handler = { _ in (http(status), Data()) }
            let model = BedrockChatModel(keyProvider: { "k" },
                                         configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                         session: bedrockSession())
            let section = AskSection(id: "s", roomID: "!a", roomName: "A",
                                     lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "A", body: "x", isOwn: false)],
                                     primaryEventID: "e1", matchedEventIDs: ["e1"])
            let result = await model.answer(AskAnswerRequest(question: "?", periodTitle: "heute", sections: [section]),
                                            allowCloud: false, onPartial: { _ in })
            guard case .failed(let message) = result else { return XCTFail("expected failure \(status)") }
            XCTAssertTrue(message.contains(contains), "\(status): \(message)")
        }
    }

    func testOfflineIsUnavailableSoTheDeviceModelCanAnswer() async {
        MockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let model = BedrockChatModel(keyProvider: { "k" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!),
                                     session: bedrockSession())
        let availability = await model.availability(allowCloud: false)
        XCTAssertEqual(availability, .external)
        let section = AskSection(id: "s", roomID: "!a", roomName: "A",
                                 lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "A", body: "x", isOwn: false)],
                                 primaryEventID: "e1", matchedEventIDs: ["e1"])
        let result = await model.answer(AskAnswerRequest(question: "?", periodTitle: "heute", sections: [section]),
                                        allowCloud: false, onPartial: { _ in })
        guard case .unavailable(let message) = result else { return XCTFail("expected unavailable") }
        XCTAssertTrue(message.contains("nicht erreichbar"))
    }

    func testMissingKeyIsUnavailable() async {
        let model = BedrockChatModel(keyProvider: { nil }, session: bedrockSession())
        let availability = await model.availability(allowCloud: false)
        XCTAssertTrue(availability.isUnavailable)
    }

    func testTotalTimeoutStopsAStalledRequest() async {
        // No wall-clock bound: the stub answers only after ten seconds, the timeout is one second (generous, so a
        // loaded host still reaches the stub). The test observes that the answer arrived while the stub was still
        // running; a broken timeout would have waited for it.
        let zustand = HandlerZustand()
        MockURLProtocol.handler = { _ in
            zustand.begonnen()
            Thread.sleep(forTimeInterval: 10)
            zustand.fertig()
            return (http(200), converseResponse("zu spät"))
        }
        let model = BedrockChatModel(keyProvider: { "k" },
                                     configuration: BedrockConfiguration(baseURL: URL(string: "https://stub.local")!,
                                                                         timeout: 1.0),
                                     session: bedrockSession())
        let section = AskSection(id: "s", roomID: "!a", roomName: "A",
                                 lines: [AskLine(eventID: "e1", timestamp: Date(), senderName: "A", body: "x", isOwn: false)],
                                 primaryEventID: "e1", matchedEventIDs: ["e1"])
        let result = await model.answer(AskAnswerRequest(question: "?", periodTitle: "heute", sections: [section]),
                                        allowCloud: false, onPartial: { _ in })
        XCTAssertTrue(zustand.hatBegonnen, "the request never reached the stub")
        XCTAssertFalse(zustand.istFertig, "the answer waited for the stalled response instead of timing out")
        guard case .unavailable = result else { return XCTFail("expected the timeout to be unavailable") }
    }
}

// MARK: Budget and form

final class BedrockBudgetTests: XCTestCase {
    private func section(_ index: Int, lines: Int = 8) -> AskSection {
        let askLines = (0..<lines).map { line in
            AskLine(eventID: "e\(index)-\(line)", timestamp: Date().addingTimeInterval(Double(line)),
                    senderName: "Person \(index)", body: String(repeating: "lang ", count: 60), isOwn: false)
        }
        return AskSection(id: "s\(index)", roomID: "!r\(index)", roomName: "Raum \(index)", lines: askLines,
                          primaryEventID: "e\(index)-0", matchedEventIDs: ["e\(index)-0"])
    }

    func testBudgetStaysUnderTheLimitAndMovesTheJumpTarget() {
        let sections = (0..<20).map { section($0) }
        let budgeted = AskAnswerPrompt.budgeted(sections)
        XCTAssertFalse(budgeted.isEmpty)
        let text = budgeted.map { $0.trimmedPrompt(includingEventIDs: true) }.joined(separator: "\n")
        XCTAssertLessThanOrEqual(text.count, AskAnswerPrompt.maximumContextCharacters + 2_000)
        for section in budgeted {
            XCTAssertTrue(section.lines.contains { $0.eventID == section.primaryEventID },
                          "jump target was cut from the section")
        }
    }

    func testExternalPromptContainsEventIDsAndJSONInstruction() {
        let request = AskAnswerRequest(question: "Was morgen?", periodTitle: "morgen",
                                       sections: [section(0, lines: 1)])
        let prompt = AskAnswerPrompt.externalRequest(request)
        XCTAssertTrue(prompt.contains("[event:e0-0]"))
        XCTAssertTrue(AskAnswerPrompt.externalInstructions().contains("\"answer\""))
        XCTAssertTrue(AskAnswerPrompt.externalInstructions().contains("sources"))
    }
}

// MARK: External model through the engine

final class RecordingExternalModel: AskModel, @unchecked Sendable {
    var result: AskAnswerResult = .text("Externe Antwort")
    var availabilityValue: AskModelAvailability = .external
    private(set) var requests: [AskAnswerRequest] = []

    func availability(allowCloud: Bool) async -> AskModelAvailability { availabilityValue }
    func read(_ section: AskSection, question: String, allowCloud: Bool) async -> AskModelRead { .nothing }
    func answer(_ request: AskAnswerRequest, allowCloud: Bool,
                onPartial: AskAnswerObserver) async -> AskAnswerResult {
        requests.append(request)
        if case .text(let text) = result { await onPartial(text) }
        return result
    }
}

final class ExternalEngineTests: XCTestCase {
    func makeHarness(external: Bool = true, model: FakeModel = FakeModel(answer: .text("lokal")))
        async throws -> (AssistantEngine, RecordingExternalModel, AssistantAccess, FakePort, AssistantPaths) {
        let (grants, _) = Fixture.grantStore()
        let now = Fixture.reference
        let port = FakePort(rooms: [Fixture.room("!privat", name: "Familie", last: now),
                                    Fixture.room("!arbeit", name: "Projekt", last: now),
                                    Fixture.room("!stumm", name: "Stumm", last: now, muted: true),
                                    Fixture.room("!status", name: "Status", last: now, status: true)],
                            pages: [
                                "!privat": [Fixture.message("1", room: "!privat", day: 1, hour: 9, sender: "Mira",
                                                            body: "Training morgen um 18 Uhr?", now: now),
                                            Fixture.message("2", room: "!privat", day: 1, hour: 10, sender: "Du",
                                                            body: "Passt, bis morgen.", own: true, now: now)],
                                "!arbeit": [Fixture.message("9", room: "!arbeit", day: 1, hour: 9, sender: "Chef",
                                                            body: "Termin morgen um 9 Uhr", now: now)],
                                "!stumm": [Fixture.message("20", room: "!stumm", day: 1, hour: 9, sender: "Stumm",
                                                           body: "Termin morgen um 10 Uhr", now: now)],
                                "!status": [Fixture.message("30", room: "!status", day: 1, hour: 9, sender: "Status",
                                                            body: "Termin morgen um 11 Uhr", now: now)],
                            ])
        var document = GrantDocument()
        document.assistantSwitches = AssistantSwitches(enabled: true, cloudEnabled: false, voiceInAnswers: false,
                                                       externalAI: external)
        try await grants.save(document)
        let paths = Fixture.temporaryPaths()
        let access = AssistantAccess(port: port, grants: grants, limits: LimitLedger(configuration: .assistant),
                                     audit: AuditLog(directory: paths.directory, secrets: MemorySecretStorage()),
                                     ownUserID: { "@me:test" })
        let externalModel = RecordingExternalModel()
        let engine = AssistantEngine(access: access, model: model, history: Fixture.store(paths),
                                     transcripts: AssistantTranscriptCache(paths: paths, secrets: MemorySecretStorage()),
                                     settings: AssistantSettingsStore(paths: paths), externalModel: externalModel,
                                     now: { now })
        return (engine, externalModel, access, port, paths)
    }

    func testNeverListedChatNeverReachesTheExternalModel() async throws {
        let (engine, external, access, _, _) = try await makeHarness()
        try await access.setExcluded(true, roomID: "!arbeit")
        _ = try await engine.ask("War für morgen was ausgemacht?")
        let request = try XCTUnwrap(external.requests.last)
        XCTAssertFalse(request.sections.contains { $0.roomID == "!arbeit" })
        XCTAssertTrue(request.sections.allSatisfy { $0.roomName == "Familie" })
    }

    func testMutedChatsAndStatusFeedsNeverReachTheExternalModel() async throws {
        let (engine, external, access, _, _) = try await makeHarness()
        try await access.setExcluded(true, roomID: "!arbeit")
        _ = try await engine.ask("Termin morgen")
        let request = try XCTUnwrap(external.requests.last)
        XCTAssertFalse(request.sections.contains { $0.roomID == "!stumm" })
        XCTAssertFalse(request.sections.contains { $0.roomID == "!status" })
        XCTAssertTrue(request.sections.contains { $0.roomID == "!privat" })
    }

    func testExternalAnswerUsesTheCitedEventAndCoverageNamesBedrock() async throws {
        let (engine, external, _, _, _) = try await makeHarness()
        external.result = .structured(answer: "Ja, morgen 18 Uhr Training mit Mira.", sourceEventIDs: ["2"])
        let answer = try await engine.ask("War für morgen was ausgemacht?")
        XCTAssertEqual(answer.answerText, "Ja, morgen 18 Uhr Training mit Mira.")
        XCTAssertEqual(answer.sources.map(\.eventID), ["2"])
        XCTAssertTrue(answer.coverage.line.contains("Amazon Bedrock"))
        XCTAssertTrue(answer.coverage.externalUsed)
    }

    func testExternalWithoutKeyFallsBackLocallyAndSaysSo() async throws {
        let (engine, external, _, _, _) = try await makeHarness()
        external.availabilityValue = .unavailable("kein Schlüssel")
        let answer = try await engine.ask("War für morgen was ausgemacht?")
        XCTAssertTrue(answer.coverage.externalFellBack)
        XCTAssertTrue(answer.answerText.contains("Offline-Antwort, eingeschränkt"))
        XCTAssertFalse(answer.coverage.externalUsed)
    }

    func testInvalidKeyFailureIsShownInsteadOfALocalAnswer() async throws {
        let (engine, external, _, _, _) = try await makeHarness()
        external.result = .failed("Der Schlüssel für die externe KI ist ungültig.")
        let answer = try await engine.ask("War für morgen was ausgemacht?")
        XCTAssertTrue(answer.answerText.contains("ungültig"))
        XCTAssertTrue(answer.coverage.externalFailed)
    }
}

// MARK: Limits, key store, settings

final class LimitAndKeyTests: XCTestCase {
    func testQuestionBrakeAllows120AndNamesTheNextTime() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ledger = LimitLedger(configuration: .assistant, now: { now })
        let id = UUID()
        for _ in 0..<120 {
            let decision = await ledger.reserveQuestion(clientID: id)
            XCTAssertEqual(decision, .allowed)
        }
        guard case .rateLimited(let reason, let retryAfter) = await ledger.reserveQuestion(clientID: id) else {
            return XCTFail("expected the question brake")
        }
        XCTAssertEqual(reason, "Fragenbegrenzung")
        XCTAssertEqual(retryAfter, now.addingTimeInterval(3_600))
        let status = await ledger.status(clientID: id)
        XCTAssertEqual(status.retryAfter, retryAfter)
    }

    func testAssistantMessageLimitsAreRaised() {
        let configuration = LimitConfiguration.assistant
        XCTAssertEqual(configuration.clientPerHour, 10_000)
        XCTAssertEqual(configuration.clientPerDay, 40_000)
        XCTAssertEqual(configuration.questionsPerHour, 120)
        XCTAssertEqual(LimitConfiguration().clientPerHour, 300)
    }

    func testBedrockKeyStoreUsesMemoryAndDeletes() throws {
        let store = BedrockKeyStore.memory()
        XCTAssertNil(store.read())
        XCTAssertEqual(try store.save("  key-123  "), .iCloud)
        XCTAssertEqual(store.read(), "key-123")
        store.delete()
        XCTAssertNil(store.read())
    }

    func testBedrockKeyStoreFallsBackToThisDeviceWhenSyncIsNotAllowed() throws {
        struct Refusing: SecretStorage {
            struct NoSync: Error {}
            func read(_ account: String) -> Data? { nil }
            func write(_ data: Data, account: String) throws { throw NoSync() }
            func delete(_ account: String) {}
        }
        let device = MemorySecretStorage()
        let store = BedrockKeyStore(synced: Refusing(), device: device)
        XCTAssertEqual(try store.save("nur-hier"), .deviceOnly)
        XCTAssertEqual(store.read(), "nur-hier")
        XCTAssertEqual(store.mode.text, "nur auf diesem Gerät")
    }

    func testLimitMessageNamesTheTime() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let error = AssistantEngineError.limit("Fragenbegrenzung", retryAfter: date)
        let text = error.errorDescription ?? ""
        XCTAssertTrue(text.contains("Kurze Pause"))
        XCTAssertTrue(text.contains("weiter ab"))
        XCTAssertFalse(text.contains("Der Assistent pausiert"))
    }

    func testHourPauseNamesTheEndOfTheFullWindow() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ledger = LimitLedger(configuration: .init(clientPerHour: 1, clientPerDay: 100, roomPerHour: 100,
                                                      pauseLifetime: 900),
                                 now: { now })
        let id = UUID()
        let first = await ledger.reserve(clientID: id, roomID: "!a", messages: 1)
        XCTAssertEqual(first, .allowed)
        guard case .denied(let reason, _) = await ledger.reserve(clientID: id, roomID: "!a", messages: 1) else {
            return XCTFail("expected the hour limit")
        }
        XCTAssertEqual(reason, "Stundengrenze")
        let status = await ledger.status(clientID: id)
        XCTAssertEqual(status.retryAfter, now.addingTimeInterval(3_600))
    }

    func testOldSignedSwitchesLoadWithExternalOff() throws {
        let data = Data("""
        {"enabled":true,"cloudEnabled":false,"voiceInAnswers":true}
        """.utf8)
        let switches = try JSONDecoder().decode(AssistantSwitches.self, from: data)
        XCTAssertTrue(switches.enabled)
        XCTAssertFalse(switches.externalAI)
    }

    func testClearChatRemovesHistoryAndContextMaterial() async throws {
        let (grants, _) = Fixture.grantStore()
        var document = GrantDocument()
        document.assistantSwitches.enabled = true
        try await grants.save(document)
        let paths = Fixture.temporaryPaths()
        let port = FakePort(rooms: [Fixture.room("!p", name: "P")],
                            pages: ["!p": [Fixture.message("1", room: "!p", day: 1, hour: 9, body: "Termin")]])
        let access = AssistantAccess(port: port, grants: grants, limits: LimitLedger(configuration: .assistant),
                                     audit: AuditLog(directory: paths.directory, secrets: MemorySecretStorage()))
        let engine = AssistantEngine(access: access, model: FakeModel(), history: Fixture.store(paths),
                                     transcripts: AssistantTranscriptCache(paths: paths, secrets: MemorySecretStorage()),
                                     settings: AssistantSettingsStore(paths: paths), now: { Fixture.reference })
        _ = try await engine.ask("Termin")
        let before = try await engine.historyEntries()
        XCTAssertFalse(before.isEmpty)
        await engine.clearHistory()
        let after = try await engine.historyEntries()
        XCTAssertTrue(after.isEmpty)
    }
}
