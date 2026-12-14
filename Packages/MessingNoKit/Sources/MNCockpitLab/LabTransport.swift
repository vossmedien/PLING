import Foundation
import MNCockpit

/// Test double: inject events, read what the service published.
public actor InMemoryTransport: CockpitTransport {
    private var stream: AsyncStream<CockpitEventFacts>.Continuation?
    private var published: [CockpitOutbound] = []
    private var facts: CockpitRoomFacts?

    public init(room: CockpitRoomFacts? = nil) { self.facts = room }

    public nonisolated func events() -> AsyncStream<CockpitEventFacts> {
        AsyncStream { continuation in Task { await self.attach(continuation) } }
    }

    private func attach(_ continuation: AsyncStream<CockpitEventFacts>.Continuation) {
        stream = continuation
    }

    public func inject(_ event: CockpitEventFacts) { stream?.yield(event) }

    public func publish(_ outbound: CockpitOutbound) async throws -> String? {
        published.append(outbound)
        return "$lab-out-\(published.count)"
    }

    public func roomFacts() async -> CockpitRoomFacts? { facts }

    public func stop() async {
        stream?.finish()
        stream = nil
    }

    public func publishedValues() -> [CockpitOutbound] { published }
    public func setRoom(_ value: CockpitRoomFacts) { facts = value }
}

/// The lab's fake homeserver: a tiny HTTP server (Scripts/cockpit-lab/fake_homeserver.py) that hands out
/// events and records what the service writes. The real cryptography is the SDK's and is not pretended.
public actor LabHTTPTransport: CockpitTransport {
    private let baseURL: URL
    private let room: CockpitRoomFacts
    private let session: URLSession
    private var stream: AsyncStream<CockpitEventFacts>.Continuation?
    private var running = false

    public init(baseURL: URL, room: CockpitRoomFacts) {
        self.baseURL = baseURL
        self.room = room
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
    }

    public nonisolated func events() -> AsyncStream<CockpitEventFacts> {
        AsyncStream { continuation in Task { await self.attach(continuation) } }
    }

    private func attach(_ continuation: AsyncStream<CockpitEventFacts>.Continuation) {
        stream = continuation
        guard !running else { return }
        running = true
        Task { await self.poll() }
    }

    private func poll() async {
        while running {
            do {
                let (data, _) = try await session.data(from: baseURL.appending(path: "events"))
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                if let batch = try? decoder.decode([LabEvent].self, from: data) {
                    for event in batch { stream?.yield(event.facts(room: room)) }
                }
            } catch {
                try? await Task.sleep(for: .seconds(1))
            }
            if !running { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Sends the event exactly as it would go into the room (type + content) and returns its event ID.
    public func publish(_ outbound: CockpitOutbound) async throws -> String? {
        var request = URLRequest(url: baseURL.appending(path: "outbound"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(LabOutbound(type: outbound.eventType, body: outbound.body))
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CockpitPortError.rejected(code: "LAB_HOMESERVER", text: "Fake-Homeserver nahm das Ereignis nicht an")
        }
        return (try? JSONDecoder().decode(LabPublished.self, from: data))?.eventID
    }

    public func roomFacts() async -> CockpitRoomFacts? { room }

    public func stop() async {
        running = false
        stream?.finish()
        stream = nil
    }
}

/// One event as the fake homeserver hands it out. Its fields are the facts the SDK would report.
struct LabEvent: Codable {
    var type: String
    var sender: String
    var body: String
    var at: Double
    var encryptedOnWire: Bool
    var redacted: Bool
    var shield: String
    var deviceID: String?
    var deviceKey: String?
    var relatesTo: String?
    var eventID: String

    func facts(room: CockpitRoomFacts) -> CockpitEventFacts {
        CockpitEventFacts(eventID: eventID, eventType: type, sender: sender, room: room,
                          encryptedOnWire: encryptedOnWire, redacted: redacted,
                          senderDeviceID: deviceID, senderCurve25519Key: deviceKey,
                          shield: CockpitShield(rawValue: shield) ?? .authenticityNotGuaranteed,
                          relatesTo: relatesTo, body: body, originServerTS: Date(timeIntervalSince1970: at))
    }
}

struct LabOutbound: Codable {
    var type: String
    var body: String
}

struct LabPublished: Codable {
    var eventID: String
}
