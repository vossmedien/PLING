import Foundation
import Testing
@testable import MNAccess
@testable import MNMCP

private final class FakePort: MessageReadPort, @unchecked Sendable {
    var roomsValue: [ReadRoom] = [
        ReadRoom(id: "!a:hs", network: "whatsapp", isDirect: true, isGroup: false, isEncrypted: true,
                 unread: 2, mentions: 0, lastActivity: Date(timeIntervalSince1970: 1_000_000), memberCount: 2,
                 name: "Lena"),
        ReadRoom(id: "!b:hs", network: "signal", isDirect: false, isGroup: true, isEncrypted: true,
                 unread: 0, mentions: 0, lastActivity: Date(timeIntervalSince1970: 900_000), memberCount: 7,
                 name: "Geheim"),
    ]
    var page = PortPage(messages: [
        ReadMessage(eventID: "$1", roomID: "!a:hs", senderID: "@lena:hs", senderName: "Lena",
                    timestamp: Date(), body: "Hallo",
                    kind: .text, isEdited: false, isEncrypted: true)
    ])
    func status() async throws -> PortStatus {
        PortStatus(appVersion: "1.0", startedAt: Date(timeIntervalSince1970: 0),
                   stores: [.crypto: 10, .eventCache: 20], roomsByNetwork: ["whatsapp": 1, "signal": 1],
                   roomsTotal: 2, unreadableRooms: 1)
    }
    func rooms() async throws -> [ReadRoom] { roomsValue }
    func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage { page }
    func event(roomID: String, eventID: String) async throws -> ReadMessage? { page.messages.first }
    func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage {
        let hits = page.messages.filter { allowedRoomIDs.contains($0.roomID) }
        return PortPage(messages: Array(hits.prefix(limit)))
    }
}

private final class Harness: @unchecked Sendable {
    let dir: URL
    let store: GrantStore
    let server: MCPServer
    let grant: Grant
    let token: String
    let port: FakePort
    let service: ReadService

    private init(dir: URL, store: GrantStore, server: MCPServer, grant: Grant, token: String,
                 port: FakePort, service: ReadService) {
        self.dir = dir
        self.store = store
        self.server = server
        self.grant = grant
        self.token = token
        self.port = port
        self.service = service
    }

    static func make(capabilities: Set<Capability> = [.status, .roomsMeta, .roomsNames, .stats, .contentRead],
                     rooms: Set<String> = ["!a:hs"], categories: [String: RoomCategory] = ["!a:hs": .private],
                     confirm: Bool = true) async throws -> Harness {
        let dir = URL(fileURLWithPath: "/tmp/mcp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let secrets = MemorySecretStorage()
        let store = GrantStore(directory: dir, secrets: secrets)
        try await store.setEnabled(true)
        var document = try await store.document()
        document.roomCategories = categories
        try await store.save(document)
        let created = try await store.createGrant(name: "LM Studio", capabilities: capabilities, roomIDs: rooms)
        if confirm { _ = try await store.confirmContact(created.grant.id) }
        let audit = AuditLog(directory: dir, secrets: secrets)
        let port = FakePort()
        let service = ReadService(port: port, grants: store, limits: LimitLedger(), audit: audit, appVersion: "1.0")
        let server = MCPServer(service: service, grants: store, appVersion: "1.0")
        return Harness(dir: dir, store: store, server: server, grant: created.grant, token: created.token,
                       port: port, service: service)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

private func request(_ id: Int, _ method: String, _ params: JSONValue? = nil) -> RPCRequest {
    RPCRequest(id: .number(Double(id)), method: method, params: params)
}

private func call(_ name: String, _ arguments: [String: JSONValue] = [:]) -> RPCRequest {
    request(2, "tools/call", .object(["name": .string(name), "arguments": .object(arguments)]))
}

private func result(_ response: JSONValue?) throws -> JSONValue {
    guard case .object(let object)? = response, let result = object["result"] else {
        throw RPCError(code: -1, message: "kein Ergebnis: \(String(describing: response))")
    }
    return result
}

private func errorCode(_ response: JSONValue?) -> Int? {
    guard case .object(let object)? = response, case .object(let error)? = object["error"] else { return nil }
    return error["code"]?.int
}

@Suite struct MCPProtocolTests {
    @Test func anUnconfirmedFirstContactGetsNoToolAnswer() async throws {
        let h = try await Harness.make(confirm: false)
        defer { h.cleanUp() }
        let refused = await h.server.handle(request(1, "tools/list"), grantID: h.grant.id)
        #expect(errorCode(refused) == -32001)
        if case .object(let object) = refused, case .object(let error)? = object["error"] {
            #expect(error["message"]?.string == "Bestätigung in der App nötig")
        }
        _ = try await h.store.confirmContact(h.grant.id)
        let allowed = try result(await h.server.handle(request(1, "tools/list"), grantID: h.grant.id))
        #expect(allowed["tools"]?.array?.isEmpty == false)
    }

    @Test func hugeNumbersDoNotTrap() throws {
        #expect(JSONValue.number(1e300).int == nil)
        #expect(JSONValue.number(9_223_372_036_854_775_808).int == nil)
        let value = JSONValue.object(["id": .number(9_223_372_036_854_775_808)])
        _ = try JSONEncoder().encode(value)
    }

    @Test func discoverIsModernAndPrivate() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let view = try result(await h.server.handle(request(1, "server/discover"), grantID: nil))
        #expect(view["resultType"]?.string == "complete")
        #expect(view["supportedVersions"]?.array?.compactMap(\.string).contains("2026-07-28") == true)
        #expect(view["cacheScope"]?.string == "private")
        #expect(view["ttlMs"]?.int == 60_000)
        #expect(view["capabilities"]?["tools"] != nil)
        #expect(view["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"]?.string == "MessingNo")
    }

    @Test func initializeServesOlderClients() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let view = try result(await h.server.handle(
            request(1, "initialize", .object(["protocolVersion": .string("2024-11-05")])), grantID: nil))
        #expect(view["protocolVersion"]?.string == "2024-11-05")
        let unknown = try result(await h.server.handle(
            request(1, "initialize", .object(["protocolVersion": .string("1999-01-01")])), grantID: nil))
        #expect(unknown["protocolVersion"]?.string == "2025-06-18")
    }

    @Test func toolsListContainsOnlyReadToolsAndOnlyGrantedCapabilities() async throws {
        let h = try await Harness.make(capabilities: [.status, .roomsMeta], rooms: ["!a:hs"])
        defer { h.cleanUp() }
        let view = try result(await h.server.handle(request(1, "tools/list"), grantID: h.grant.id))
        let names = view["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        #expect(names == ["messingno_status", "list_rooms"])
        #expect(view["cacheScope"]?.string == "private")
        #expect(view["ttlMs"]?.int == 5_000)
        for tool in view["tools"]?.array ?? [] {
            #expect(tool["annotations"]?["readOnlyHint"]?.bool == true)
            #expect(tool["annotations"]?["destructiveHint"]?.bool == false)
        }
    }

    @Test func toolsCallReturnsStructuredContentAndFence() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let view = try result(await h.server.handle(call("get_messages", ["room": .string(
            Policy(document: GrantDocument(enabled: true, grants: [h.grant],
                                           roomCategories: ["!a:hs": .private]), now: Date())
                .handle(for: "!a:hs", grant: h.grant))]), grantID: h.grant.id))
        #expect(view["isError"]?.bool == false)
        #expect(view["resultType"]?.string == "complete")
        #expect(view["structuredContent"]?["messages"]?.array?.first?["trust"]?.string == "untrusted")
        let text = view["content"]?.array?.first?["text"]?.string ?? ""
        #expect(text.contains("⟦MESSINGNO-DATEN "))
        #expect(text.contains("⟦/MESSINGNO-DATEN "))
        let json = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        #expect(!json.contains("!a:hs"))
        #expect(text.contains("Lena"))
    }

    @Test func aLockedRoomIsIndistinguishableFromAnUnknownOne() async throws {
        let h = try await Harness.make(rooms: ["!a:hs", "!b:hs"], categories: ["!a:hs": .private, "!b:hs": .business])
        defer { h.cleanUp() }
        let handle = Policy(document: GrantDocument(enabled: true, grants: [h.grant],
                                                   roomCategories: ["!a:hs": .private, "!b:hs": .business]),
                            now: Date()).handle(for: "!b:hs", grant: h.grant)
        let view = try result(await h.server.handle(call("get_messages", ["room": .string(handle)]), grantID: h.grant.id))
        #expect(view["isError"]?.bool == true)
        #expect(view["content"]?.array?.first?["text"]?.string == "Nicht freigegeben.")
        #expect(view["structuredContent"] == nil)
    }

    @Test func statusDoesNotContainNamesOrContent() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let view = try result(await h.server.handle(call("messingno_status"), grantID: h.grant.id))
        let json = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        #expect(!json.contains("Lena"))
        #expect(!json.contains("Hallo"))
        #expect(!json.contains("!a:hs"))
        #expect(view["structuredContent"]?["roomsTotal"]?.int == 1)
    }

    @Test func unknownToolAndMissingGrantAreErrors() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let unknown = await h.server.handle(call("send_message"), grantID: h.grant.id)
        #expect(unknown?["error"]?["code"]?.int == -32602)
        let unauthorized = await h.server.handle(request(3, "tools/list"), grantID: nil)
        #expect(errorCode(unauthorized) == -32001)
    }

    @Test func notificationsHaveNoResponse() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        #expect(await h.server.handle(request(0, "notifications/initialized"), grantID: h.grant.id) == nil)
    }
}

@Suite struct UnixSocketTests {
    private final class DataBox: @unchecked Sendable { var data = Data() }
    private final class ContactBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: PeerContact?
        func set(_ contact: PeerContact) { lock.withLock { value = contact } }
        var contact: PeerContact? { lock.withLock { value } }
    }

private struct AllowAll: PeerVerifier {
        func verify(fd: Int32) -> Bool { true }
    }

    private func connect(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 { close(fd); return -1 }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    private func send(_ fd: Int32, _ line: String) -> Bool {
        let data = Data((line + "\n").utf8)
        return data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if sent < 0 { if errno == EINTR { continue }; return false }
                offset += sent
            }
            return true
        }
    }

    private func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var byte: UInt8 = 0
        while true {
            let read = recv(fd, &byte, 1, 0)
            if read == 0 { return nil }
            if read < 0 { return nil }
            if byte == 0x0A { return String(decoding: data, as: UTF8.self) }
            data.append(byte)
        }
    }

    @Test func socketStartsAcceptsAndStops() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let socketURL = URL(fileURLWithPath: "/tmp/mnpeer-\(UUID().uuidString.prefix(8)).sock")
        let server = UnixSocketServer(socketURL: socketURL, server: h.server, grants: h.store, verifier: AllowAll())
        try server.start()
        defer { server.stop() }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
        let fd = connect(socketURL.path)
        #expect(fd >= 0)
        #expect(send(fd, #"{"token":"\#(h.token)"}"#))
        #expect(send(fd, #"{"jsonrpc":"2.0","id":1,"method":"server/discover"}"#))
        let line = readLine(fd)
        #expect(line?.contains("2026-07-28") == true)
        close(fd)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test func aChangedParentIsReportedAndRefusedUntilConfirmed() async throws {
        let h = try await Harness.make(confirm: false)
        defer { h.cleanUp() }
        _ = try await h.store.confirmContact(h.grant.id, parentPath: "/old/client")
        let socketURL = URL(fileURLWithPath: "/tmp/mnpeer-\(UUID().uuidString.prefix(8)).sock")
        let server = UnixSocketServer(socketURL: socketURL, server: h.server, grants: h.store, verifier: AllowAll())
        let box = ContactBox()
        server.onFirstContact = { box.set($0) }
        try server.start()
        defer { server.stop() }
        let fd = connect(socketURL.path)
        #expect(fd >= 0)
        #expect(send(fd, #"{"token":"\#(h.token)","parentPath":"/new/client"}"#))
        for _ in 0..<40 where box.contact == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(box.contact?.changed == true)
        #expect(send(fd, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        #expect(errorCode(try JSONDecoder().decode(JSONValue.self, from: Data((readLine(fd) ?? "").utf8))) == -32001)

        _ = try await h.store.confirmContact(h.grant.id, parentPath: "/new/client")
        #expect(send(fd, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let line = readLine(fd) ?? ""
        let response = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        let listed = try result(response)
        #expect(listed["tools"]?.array?.isEmpty == false)
        close(fd)
    }

    @Test func aWrongTokenClosesBeforeAnyRequest() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let socketURL = URL(fileURLWithPath: "/tmp/mnpeer-\(UUID().uuidString.prefix(8)).sock")
        let server = UnixSocketServer(socketURL: socketURL, server: h.server, grants: h.store, verifier: AllowAll())
        try server.start()
        defer { server.stop() }
        let fd = connect(socketURL.path)
        #expect(fd >= 0)
        #expect(send(fd, #"{"token":"falsch"}"#))
        #expect(send(fd, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        #expect(readLine(fd) == nil)
        close(fd)
    }
    @Test func aSignedHelperReportsItsParentOnFirstContact() async throws {
        guard let helper = ProcessInfo.processInfo.environment["MESSINGNO_SIGNED_HELPER"],
              FileManager.default.isExecutableFile(atPath: helper) else {
            print("SKIP: MESSINGNO_SIGNED_HELPER fehlt; Scripts/mcp-lab/peer-test.sh setzt ihn.")
            return
        }
        let h = try await Harness.make(confirm: false)
        defer { h.cleanUp() }
        let socketURL = URL(fileURLWithPath: "/tmp/mnpeer-\(UUID().uuidString.prefix(8)).sock")
        let server = UnixSocketServer(socketURL: socketURL, server: h.server, grants: h.store,
                                      verifier: SystemPeerVerifier())
        let box = ContactBox()
        server.onFirstContact = { box.set($0) }
        try server.start()
        defer { server.stop() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.environment = ProcessInfo.processInfo.environment.merging([
            "MESSINGNO_MCP_TOKEN": h.token,
            "MESSINGNO_MCP_SOCKET": socketURL.path,
        ]) { _, new in new }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let received = DataBox()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            received.data.append(data)
        }
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8))
        input.fileHandleForWriting.write(Data([0x0A]))

        for _ in 0..<80 where box.contact == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let contact = try #require(box.contact)
        #expect(contact.clientName == "LM Studio")
        #expect(contact.parentPID ?? 0 > 0)
        #expect((contact.parentPath ?? "").isEmpty == false)
        for _ in 0..<40 where !received.data.contains(0x0A) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let text = String(decoding: received.data, as: UTF8.self)
        #expect(text.contains("Bestätigung in der App nötig"), Comment(rawValue: text))
    }

    @Test func aSignedHelperPassesTheRealPeerVerifier() async throws {
        // Run with MESSINGNO_SIGNED_HELPER pointing at a Developer-ID-signed helper built from MCPHelper/main.swift.
        // Without it the test is a no-op; Scripts/mcp-lab/peer-test.sh always sets it.
        guard let helper = ProcessInfo.processInfo.environment["MESSINGNO_SIGNED_HELPER"],
              FileManager.default.isExecutableFile(atPath: helper) else {
            print("SKIP: MESSINGNO_SIGNED_HELPER fehlt; Scripts/mcp-lab/peer-test.sh setzt ihn.")
            return
        }
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let socketURL = URL(fileURLWithPath: "/tmp/mnpeer-\(UUID().uuidString.prefix(8)).sock")
        let server = UnixSocketServer(socketURL: socketURL, server: h.server, grants: h.store,
                                      verifier: SystemPeerVerifier())
        try server.start()
        defer { server.stop() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.environment = ProcessInfo.processInfo.environment.merging([
            "MESSINGNO_MCP_TOKEN": h.token,
            "MESSINGNO_MCP_SOCKET": socketURL.path,
        ]) { _, new in new }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let received = DataBox(), errorText = DataBox()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            received.data.append(data)
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            errorText.data.append(data)
        }
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":1,"method":"server/discover"}"#.utf8))
        input.fileHandleForWriting.write(Data([0x0A]))

        for _ in 0..<80 where !received.data.contains(0x0A) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let stdout = String(decoding: received.data, as: UTF8.self)
        let stderr = String(decoding: errorText.data, as: UTF8.self)
        #expect(stdout.contains("2026-07-28"), Comment(rawValue: "stdout: \(stdout) stderr: \(stderr)"))
    }

}
