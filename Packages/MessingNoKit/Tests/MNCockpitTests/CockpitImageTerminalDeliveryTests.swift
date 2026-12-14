import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MNCockpit
import MNCockpitLab

private actor ImageTerminalProbe: CockpitTerminalPort {
    var rows: [TerminalSnapshot] = []
    private(set) var deliveries: [TerminalSend] = []
    private(set) var stagesDuringSend: [CockpitStage] = []
    func note(_ stages: [CockpitStage]) { stagesDuringSend += stages }
    private var duringSend: (@Sendable () async -> Void)?
    func whileSending(_ action: @escaping @Sendable () async -> Void) { duringSend = action }

    func show(_ rows: [TerminalSnapshot]) { self.rows = rows }
    func snapshot() -> [TerminalSnapshot] { rows }
    func receipt(_ request: String) -> String { "accepted" }
    func send(_ message: TerminalSend) async -> String {
        deliveries.append(message)
        await duringSend?()
        return "accepted"
    }
}

@Suite("Cockpit-Bild · Terminalübergabe")
struct CockpitImageTerminalDeliveryTests {
    @Test("Nur eine frische V2-Note schaltet ein geprüftes JPEG genau einmal für den aktuellen Codex-Lauf frei")
    func deliversFreshBoundImageOnlyOnce() async throws {
        let terminal = ImageTerminalProbe()
        let lab = await EngineHarness { $0.terminals = terminal }
        defer { try? FileManager.default.removeItem(at: lab.directory) }
        let id = "49928f3b-21a6-4385-b532-4d3e60be440b"
        await terminal.show([.init(id: id, project: "Bildlabor", provider: "Codex", status: "busy", run: "lauf",
                                   started: lab.clock.now.timeIntervalSince1970 - 20, ended: nil, questions: [])])
        _ = await lab.engine.tick()

        let jpeg = try makeJPEG()
        let requestID = UUID().uuidString.lowercased()
        let part = CockpitImagePart(requestID: requestID, index: 0, count: 1, bytes: jpeg, sentAt: lab.clock.now)
        let beforeOrder = await lab.engine.ingest(lab.facts(CockpitEventType.imagePart, CockpitCoding.string(part)))
        #expect(beforeOrder.isEmpty)

        let digest = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
        let order = CockpitOrderEvent(v: 2, requestID: requestID, conversation: .session(id), intent: .note,
                                      text: "Bild", target: .init(binding: "lauf", imageSHA256: digest), sentAt: lab.clock.now)
        _ = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(order)))
        let delivered = await lab.engine.ingest(lab.facts(CockpitEventType.imagePart, CockpitCoding.string(part)))
        #expect(delivered.stages.last == .answered)
        #expect(await terminal.deliveries.count == 1)
        #expect(await terminal.deliveries.first?.provider == "Codex")
        #expect(await terminal.deliveries.first?.imageJPEG == jpeg)

        _ = await lab.engine.ingest(lab.facts(CockpitEventType.imagePart, CockpitCoding.string(part)))
        #expect(await terminal.deliveries.count == 1)
    }

    @Test("Der Takt während der Übergabe meldet ein zugestelltes Bild nicht als unterbrochen")
    func tickDuringHandoffKeepsTheDelivery() async throws {
        let terminal = ImageTerminalProbe()
        let lab = await EngineHarness { $0.terminals = terminal }
        defer { try? FileManager.default.removeItem(at: lab.directory) }
        let (order, part) = try await open(lab, terminal)
        let engine = lab.engine
        await terminal.whileSending { [terminal] in await terminal.note(await engine.tick().stages) }
        _ = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(order)))
        _ = await lab.engine.ingest(lab.facts(CockpitEventType.imagePart, CockpitCoding.string(part)))
        let record = await lab.store.load().requests[order.requestID]
        #expect(await terminal.deliveries.count == 1)
        #expect(record?.stage == .answered)
        #expect(await terminal.stagesDuringSend.isEmpty, "Der Takt meldete ans Telefon, bevor die Übergabe endete")
    }

    @Test("Ein unvollständiges Bild endet nach fünf Minuten, auch wenn das Cockpit geschlossen ist")
    func incompletePictureEndsWithoutCockpit() async throws {
        let terminal = ImageTerminalProbe()
        let lab = await EngineHarness { $0.terminals = terminal }
        defer { try? FileManager.default.removeItem(at: lab.directory) }
        let (order, _) = try await open(lab, terminal)
        _ = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(order)))
        await lab.fake.setFailure(.notRunning, for: .tasks)
        _ = await lab.engine.tick()
        #expect(await lab.store.load().requests[order.requestID]?.stage == .accepted)
        lab.clock.advance(CockpitImagePart.maximumAge + 1)
        _ = await lab.engine.tick()
        #expect(await lab.store.load().requests[order.requestID]?.stage == .failed)
        #expect(await terminal.deliveries.isEmpty)
    }

    private func open(_ lab: EngineHarness, _ terminal: ImageTerminalProbe) async throws -> (CockpitOrderEvent, CockpitImagePart) {
        let id = "49928f3b-21a6-4385-b532-4d3e60be440b", request = UUID().uuidString.lowercased()
        await terminal.show([.init(id: id, project: "Bildlabor", provider: "Codex", status: "busy", run: "lauf",
                                   started: lab.clock.now.timeIntervalSince1970 - 20, ended: nil, questions: [])])
        _ = await lab.engine.tick()
        let jpeg = try makeJPEG()
        let digest = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
        return (CockpitOrderEvent(v: 2, requestID: request, conversation: .session(id), intent: .note, text: "Bild",
                                  target: .init(binding: "lauf", imageSHA256: digest), sentAt: lab.clock.now),
                CockpitImagePart(requestID: request, index: 0, count: 1, bytes: jpeg, sentAt: lab.clock.now))
    }

    private func makeJPEG() throws -> Data {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.coderInvalidValue) }
        return data as Data
    }
}
