#if os(macOS)
import Darwin
import Foundation
import MNCockpit
import MNMCP

public struct CockpitSocketError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The signature checks of both ends (N9). The service accepts only the signed Pling-Mac app; Pling-Mac sends its
/// first byte only to the signed service binary.
public enum CockpitPeers {
    public static let appIdentifier = "org.example.pling.source"
    public static let serviceIdentifier = "org.example.pling.source.cockpit"
    public static var app: any PeerVerifier { SystemPeerVerifier(helperIdentifier: appIdentifier) }
    public static var service: any PeerVerifier { SystemPeerVerifier(helperIdentifier: serviceIdentifier) }
}

/// Reads newline-framed lines from a blocking socket, with an upper bound per line.
final class CockpitLineReader {
    private let fd: Int32
    private let limit: Int
    private var buffer = Data()

    init(fd: Int32, limit: Int = 262_144) {
        self.fd = fd
        self.limit = limit
    }

    func line() -> String? {
        while true {
            if let index = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<index]
                buffer.removeSubrange(buffer.startIndex...index)
                return String(data: line, encoding: .utf8)
            }
            guard buffer.count < limit else { return nil }
            var chunk = [UInt8](repeating: 0, count: 4_096)
            let count = recv(fd, &chunk, chunk.count, 0)
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

enum CockpitSocketIO {
    static func write(_ fd: Int32, _ value: some Encodable) -> Bool {
        guard var data = try? JSONEncoder().encode(value) else { return false }
        data.append(0x0A)
        return data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let sent = send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw CockpitSocketError("Socketpfad ist zu lang.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
}

/// The service's end. Folder 0700, socket 0600, the peer's signature checked before the first line is read.
public final class CockpitSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (CockpitSocketRequest) async -> CockpitSocketResponse

    private let path: String
    private let verifier: any PeerVerifier
    private let handler: Handler
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var running = false

    public init(socketURL: URL, verifier: any PeerVerifier = CockpitPeers.app, handler: @escaping Handler) {
        path = socketURL.path
        self.verifier = verifier
        self.handler = handler
    }

    public func start() throws {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(atPath: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CockpitSocketError("Socket konnte nicht angelegt werden.") }
        var address = try CockpitSocketIO.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
            close(fd)
            try? FileManager.default.removeItem(atPath: path)
            throw CockpitSocketError("Socket konnte nicht geöffnet werden.")
        }
        lock.withLock {
            listener = fd
            running = true
        }
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            running = false
            let fd = listener
            listener = -1
            return fd
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        try? FileManager.default.removeItem(atPath: path)
    }

    private func acceptLoop(_ listener: Int32) {
        while lock.withLock({ running }) {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else {
                if errno == EINTR { continue }
                return
            }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [weak self] in
                guard let self else { close(fd); return }
                self.serve(fd)
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        guard verifier.verify(fd: fd) else { return }
        let reader = CockpitLineReader(fd: fd)
        while let line = reader.line() {
            let response: CockpitSocketResponse
            if let request = try? JSONDecoder().decode(CockpitSocketRequest.self, from: Data(line.utf8)) {
                let box = ResponseBox()
                let done = DispatchSemaphore(value: 0)
                let handler = handler
                Task.detached {
                    box.value = await handler(request)
                    done.signal()
                }
                done.wait()
                response = box.value ?? .failure("Keine Antwort.")
            } else {
                response = .failure("Unlesbare Anfrage.")
            }
            guard CockpitSocketIO.write(fd, response) else { return }
        }
    }
}

private final class ResponseBox: @unchecked Sendable {
    var value: CockpitSocketResponse?
}

/// Pling-Mac's end. It checks the service binary's signature before sending anything (N9).
public struct CockpitSocketClient: Sendable {
    public let socketURL: URL
    public let verifier: any PeerVerifier
    public let timeout: TimeInterval

    public init(socketURL: URL, verifier: any PeerVerifier = CockpitPeers.service,
                timeout: TimeInterval = 90) {
        self.socketURL = socketURL
        self.verifier = verifier
        self.timeout = timeout
    }

    /// One request, one answer, on its own connection. Blocking; call it off the main thread.
    public func send(_ request: CockpitSocketRequest) throws -> CockpitSocketResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CockpitSocketError("Socket konnte nicht angelegt werden.") }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: Int(CockpitKopplungsFrist.socket(request.op, standard: timeout)), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = try CockpitSocketIO.address(socketURL.path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw CockpitSocketError("Der Cockpit-Dienst läuft nicht.") }
        guard verifier.verify(fd: fd) else { throw CockpitSocketError("Der Cockpit-Dienst ist nicht signiert.") }
        guard CockpitSocketIO.write(fd, request) else { throw CockpitSocketError("Senden an den Dienst fehlgeschlagen.") }
        guard let line = CockpitLineReader(fd: fd).line(),
              let response = try? JSONDecoder().decode(CockpitSocketResponse.self, from: Data(line.utf8)) else {
            throw CockpitSocketError("Keine Antwort vom Dienst.")
        }
        return response
    }
}

#endif
