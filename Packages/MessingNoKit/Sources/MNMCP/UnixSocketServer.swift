import Foundation
import Darwin
import Security
import MNAccess

/// Checks who is on the other end of the socket. The peer is always the bundled helper, never the MCP client behind it.
public protocol PeerVerifier: Sendable {
    func verify(fd: Int32) -> Bool
}

/// Same user and a helper signed by this team. `LOCAL_PEERTOKEN` is read from the kernel, so the helper cannot claim
/// another identity. Without a valid signature the connection is closed before any request is read.
public struct SystemPeerVerifier: PeerVerifier {
    public let teamIdentifier: String
    public let helperIdentifier: String

    public init(teamIdentifier: String = "UNASSIGNED", helperIdentifier: String = "org.example.pling.source.mcp") {
        self.teamIdentifier = teamIdentifier
        self.helperIdentifier = helperIdentifier
    }

    public func verify(fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let options: Int32 = 0x006 // LOCAL_PEERTOKEN, sys/un.h
        guard getsockopt(fd, 0, options, &token, &length) == 0 else { return false }
        let attributes = [kSecGuestAttributeAudit as String: Data(bytes: &token, count: Int(length))] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        let requirementText = "identifier \"\(helperIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

/// What the helper reports about its own parent at the first contact. A hint, never a proof: the client starts the
/// helper, so the value comes from the same side that could lie about it. The app shows it and asks the user.
public struct PeerContact: Sendable, Equatable {
    public var grantID: UUID
    public var clientName: String
    public var helperPID: Int?
    public var parentPID: Int?
    public var parentPath: String?
    public var date: Date
    /// The grant was confirmed for another parent path. The app asks again before answering a tool call.
    public var changed: Bool = false
}

public struct UnixSocketServerError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// A line-framed MCP endpoint on a Unix socket. The file lives under `MessingNo/mcp/`, mode 0600, and exists only
/// while the switch is on. Every connection starts with one token line; nothing else is accepted before it.
public final class UnixSocketServer: @unchecked Sendable {
    private let path: String
    private let server: MCPServer
    private let grants: GrantStore
    private let verifier: any PeerVerifier
    private let queue = DispatchQueue(label: "org.example.pling.source.mcp.socket")
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private var clients: Set<Int32> = []
    private var running = false
    /// Called with the number of connected helpers. The menu bar uses it to show that MCP is in use.
    public var onClientsChanged: (@Sendable (Int) -> Void)?
    /// Called once per unconfirmed helper contact. The host asks the user and stores the confirmation in the grant.
    public var onFirstContact: (@Sendable (PeerContact) -> Void)?

    public init(socketURL: URL, server: MCPServer, grants: GrantStore, verifier: any PeerVerifier = SystemPeerVerifier()) {
        self.path = socketURL.path
        self.server = server
        self.grants = grants
        self.verifier = verifier
    }

    public func start() throws {
        let already = lock.withLock { running }
        guard !already else { return }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(atPath: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw UnixSocketServerError(message: "Socket konnte nicht angelegt werden.") }
        // The listener must not block inside the dispatch source: stop/start and "Alle trennen" need the queue back.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw UnixSocketServerError(message: "Socketpfad ist zu lang.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: bytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            close(fd)
            throw UnixSocketServerError(message: "Socket konnte nicht gebunden werden.")
        }
        guard chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
            close(fd)
            try? FileManager.default.removeItem(atPath: path)
            throw UnixSocketServerError(message: "Socket konnte nicht geöffnet werden.")
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        lock.withLock {
            listener = fd
            self.source = source
            running = true
        }
        source.resume()
    }

    public func stop() {
        let (source, clients) = lock.withLock { () -> (DispatchSourceRead?, Set<Int32>) in
            running = false
            let source = self.source
            self.source = nil
            listener = -1
            let clients = self.clients
            self.clients.removeAll()
            return (source, clients)
        }
        source?.cancel()
        for client in clients { shutdown(client, SHUT_RDWR) }
        try? FileManager.default.removeItem(atPath: path)
        onClientsChanged?(0)
    }

    /// Drops every open helper without changing the switch. The plan's "Alle trennen" uses this.
    public func disconnectClients() {
        let clients = lock.withLock { () -> Set<Int32> in
            let clients = self.clients
            self.clients.removeAll()
            return clients
        }
        // The handler owns the close. Shutting down wakes its blocking read, and the descriptor number cannot be
        // reused for a new connection before that close.
        for client in clients { shutdown(client, SHUT_RDWR) }
        onClientsChanged?(0)
    }

    /// True while the listener is up. Tests use it to prove that switching off leaves no socket.
    public var isRunning: Bool { lock.withLock { running } }

    private func acceptPending() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else {
                return
            }
            _ = fcntl(fd, F_SETFL, 0)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            lock.withLock { _ = clients.insert(fd) }
            onClientsChanged?(lock.withLock { clients.count })
            // One dedicated thread per connection: recv is blocking and must not occupy a cooperative-pool thread.
            Thread.detachNewThread { [weak self] in
                guard let self else { close(fd); return }
                self.handleClient(fd)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer {
            let remaining = lock.withLock { () -> Int in
                clients.remove(fd)
                return clients.count
            }
            close(fd)
            onClientsChanged?(remaining)
        }
        guard verifier.verify(fd: fd) else { return }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let reader = SocketLineReader(fd: fd, limit: 1_048_576)
        guard let preamble = reader.line(), let data = preamble.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let token = value["token"]?.string else { return }
        let authenticated = AsyncBox<Grant>()
        let authWait = DispatchSemaphore(value: 0)
        Task.detached { authenticated.value = try? await self.grants.authenticate(token: token); authWait.signal() }
        authWait.wait()
        guard let grant = authenticated.value else { return }
        let parentPath = value["parentPath"]?.string
        // A grant confirmed before this field existed has no path yet: ask once and store the first one.
        let changed = grant.confirmedAt != nil && grant.confirmedParentPath != parentPath
        if grant.confirmedAt == nil || changed {
            onFirstContact?(PeerContact(grantID: grant.id, clientName: grant.name,
                                        helperPID: value["pid"]?.int, parentPID: value["parentPid"]?.int,
                                        parentPath: parentPath, date: Date(), changed: changed))
        }
        var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))
        let grantID = grant.id
        while true {
            guard let line = reader.line() else { return }
            guard let request = try? RPCRequest.decode(Data(line.utf8)) else {
                write(fd: fd, data: Data(encode(JSONRPCResponse.error(id: .null, error: .parse))))
                continue
            }
            // Discovery and ping carry no message content and stay available; only tool calls wait for the new
            // confirmation. That lets a client negotiate while the app asks the user.
            let gatesContent = !["server/discover", "initialize", "ping"].contains(request.method)
            if changed, gatesContent {
                let stillChanged = AsyncBox<Bool>()
                let changedWait = DispatchSemaphore(value: 0)
                Task.detached {
                    stillChanged.value = await self.parentStillChanged(grantID: grantID, parentPath: parentPath)
                    changedWait.signal()
                }
                changedWait.wait()
                if stillChanged.value == true {
                    let refusal = JSONRPCResponse.error(id: request.id, error: RPCError(code: -32001, message: "Bestätigung in der App nötig"))
                    if !write(fd: fd, data: Data(encode(refusal))) { return }
                    continue
                }
            }
            let response = AsyncBox<JSONValue>()
            let responseWait = DispatchSemaphore(value: 0)
            Task.detached { response.value = await self.server.handle(request, grantID: grantID); responseWait.signal() }
            responseWait.wait()
            if let value = response.value, !write(fd: fd, data: Data(encode(value))) { return }
        }
    }

    /// True while the confirmed parent path differs from the one on this connection. The check runs on a task so the
    /// connection thread never blocks the grant actor.
    private func parentStillChanged(grantID: UUID, parentPath: String?) async -> Bool {
        guard let document = try? await grants.document(),
              let grant = document.grants.first(where: { $0.id == grantID }) else { return true }
        return grant.confirmedParentPath != parentPath
    }

    private func encode(_ value: JSONValue) -> [UInt8] {
        var data = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        data.append(0x0A)
        return Array(data)
    }

    @discardableResult
    private func write(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if sent < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += sent
            }
            return true
        }
    }
}

final class AsyncBox<T>: @unchecked Sendable {
    var value: T?
}

/// Reads newline-framed UTF-8 without reading past the line. A line above the limit closes the connection.
final class SocketLineReader {
    private let fd: Int32
    private let limit: Int
    private var buffer = Data()

    init(fd: Int32, limit: Int) {
        self.fd = fd
        self.limit = limit
    }

    func line() -> String? {
        while true {
            if let index = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<index]
                buffer.removeSubrange(buffer.startIndex...index)
                guard line.count <= limit else { return nil }
                return String(decoding: line, as: UTF8.self)
            }
            guard buffer.count <= limit else { return nil }
            var chunk = [UInt8](repeating: 0, count: 8_192)
            let read = recv(fd, &chunk, chunk.count, 0)
            if read == 0 { return nil }
            if read < 0 {
                if errno == EINTR { continue }
                return nil
            }
            buffer.append(contentsOf: chunk.prefix(read))
        }
    }
}
