import Foundation
import Testing
@testable import MNAccess

private final class FakePort: MessageReadPort, @unchecked Sendable {
    private let lock = NSLock()
    private var _status = PortStatus(appVersion: "9.9", startedAt: Date(timeIntervalSince1970: 0),
                                     stores: [.crypto: 1, .eventCache: 2], roomsByNetwork: ["whatsapp": 99],
                                     roomsTotal: 99, unreadableRooms: 4)
    private var _rooms: [ReadRoom] = []
    private var _page = PortPage(messages: [])
    private var _search = PortPage(messages: [])
    private var _paged: [ReadMessage] = []
    var onMessages: (@Sendable () async -> Void)?
    var onSearch: (@Sendable () async -> Void)?
    var pagedMessages: [ReadMessage] {
        get { lock.withLock { _paged } }
        set { lock.withLock { _paged = newValue } }
    }

    var statusValue: PortStatus {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    var roomsValue: [ReadRoom] {
        get { lock.withLock { _rooms } }
        set { lock.withLock { _rooms = newValue } }
    }
    var page: PortPage {
        get { lock.withLock { _page } }
        set { lock.withLock { _page = newValue } }
    }
    var searchPage: PortPage {
        get { lock.withLock { _search } }
        set { lock.withLock { _search = newValue } }
    }

    func status() async throws -> PortStatus { statusValue }
    func rooms() async throws -> [ReadRoom] { roomsValue }
    func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage {
        await onMessages?()
        if !pagedMessages.isEmpty {
            return PortPage(messages: Array(pagedMessages.prefix(limit)), nextCursor: "at-\(limit)")
        }
        return page
    }
    func event(roomID: String, eventID: String) async throws -> ReadMessage? { page.messages.first }
    func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage {
        await onSearch?()
        let page = searchPage
        let hits = page.messages.filter { allowedRoomIDs.contains($0.roomID) }
        return PortPage(messages: Array(hits.prefix(limit)), unreadable: page.unreadable,
                        truncated: page.truncated || hits.count > limit, nextCursor: page.nextCursor)
    }
}

private final class LockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _locked: Bool
    init(_ locked: Bool) { _locked = locked }
    var locked: Bool { get { lock.withLock { _locked } } set { lock.withLock { _locked = newValue } } }
}

private final class Harness: @unchecked Sendable {
    let dir: URL
    let secrets = MemorySecretStorage()
    let store: GrantStore
    let audit: AuditLog
    let ledger: LimitLedger
    let service: ReadService
    let port: FakePort
    let grant: Grant
    let token: String
    let now: Date
    let lock: LockBox
    var categories: [String: RoomCategory] = [:]

    private init(dir: URL, store: GrantStore, audit: AuditLog, ledger: LimitLedger, service: ReadService,
                 port: FakePort, grant: Grant, token: String, now: Date, lock: LockBox) {
        self.dir = dir
        self.store = store
        self.audit = audit
        self.ledger = ledger
        self.service = service
        self.port = port
        self.grant = grant
        self.token = token
        self.now = now
        self.lock = lock
    }

    static func make(capabilities: Set<Capability> = [.status, .roomsMeta, .roomsNames, .stats, .contentRead],
                     rooms: Set<String> = ["!a:hs"], categories: [String: RoomCategory] = ["!a:hs": .private],
                     screenLocked: Bool = false, now: Date = Date(),
                     configuration: LimitConfiguration = LimitConfiguration()) async throws -> Harness {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let secrets = MemorySecretStorage()
        let store = GrantStore(directory: dir, secrets: secrets, now: { now })
        try await store.setEnabled(true)
        var document = try await store.document()
        document.roomCategories = categories
        try await store.save(document)
        let created = try await store.createGrant(name: "LM Studio", capabilities: capabilities, roomIDs: rooms,
                                                  maxAgeDays: 30)
        let audit = AuditLog(directory: dir, secrets: secrets)
        let ledger = LimitLedger(configuration: configuration, now: { now })
        let port = FakePort()
        port.roomsValue = rooms.sorted().map { id in
            ReadRoom(id: id, network: "whatsapp", isDirect: true, isGroup: false, isEncrypted: true,
                     unread: 1, mentions: 0, lastActivity: now, memberCount: 2, name: "Name")
        }
        let lock = LockBox(screenLocked)
        let service = ReadService(port: port, grants: store, limits: ledger, audit: audit,
                                  appVersion: "1.0", screenLocked: { lock.locked }, now: { now },
                                  startedAt: now.addingTimeInterval(-60))
        let harness = Harness(dir: dir, store: store, audit: audit, ledger: ledger, service: service,
                              port: port, grant: created.grant, token: created.token, now: now, lock: lock)
        harness.categories = categories
        return harness
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

private func room(_ id: String, network: String = "whatsapp", direct: Bool = true, name: String = "Name") -> ReadRoom {
    ReadRoom(id: id, network: network, isDirect: direct, isGroup: !direct, isEncrypted: true,
             unread: 1, mentions: 0, lastActivity: Date(timeIntervalSince1970: 1_000_000), memberCount: 2, name: name)
}

private func message(_ id: String, room: String, body: String = "Hallo", at date: Date = Date()) -> ReadMessage {
    ReadMessage(eventID: id, roomID: room, senderID: "@x:hs", senderName: "Kontakt", timestamp: date, body: body,
                kind: .text, isEdited: false, isEncrypted: true)
}

@Suite struct ReadServiceTests {
    @Test func statusCountsOnlyGrantedRooms() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs"), room("!b:hs")]
        let view = try await h.service.status(grantID: h.grant.id)
        #expect(view.roomsTotal == 1)
        #expect(view.roomsByNetwork["whatsapp"] == 1)
        #expect(view.stores[.crypto] == 1)
    }

    @Test func lockedRoomsAreAbsentFromListStatsAndSearch() async throws {
        let h = try await Harness.make(rooms: ["!a:hs", "!b:hs"], categories: ["!a:hs": .private, "!b:hs": .business])
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs"), room("!b:hs"), room("!c:hs")]
        h.port.searchPage = PortPage(messages: [message("$1", room: "!a:hs", body: "Treffer"),
                                                 message("$2", room: "!b:hs", body: "Geheim")])
        let list = try await h.service.rooms(grantID: h.grant.id, includeNames: true)
        #expect(list.rooms.count == 1)
        #expect(list.rooms.first?.name == "Name")
        let stats = try await h.service.stats(grantID: h.grant.id)
        #expect(stats.total == 1)
        let search = try await h.service.search(grantID: h.grant.id, term: "Treffer", limit: 20)
        #expect(search.messages.count == 1)
        #expect(!search.messages.contains { $0.body == "Geheim" })
        #expect(search.coverage.messagesSeen == 1)
        #expect(search.coverage.olderThanDropped == 0)
        let handle = Policy(document: GrantDocument(enabled: true, grants: [h.grant],
                                                   roomCategories: ["!a:hs": .private, "!b:hs": .business]),
                            now: h.now).handle(for: "!b:hs", grant: h.grant)
        await #expect(throws: ReadServiceError.denied(.roomNotGranted)) {
            _ = try await h.service.messages(grantID: h.grant.id, roomHandle: handle, limit: 5, before: nil)
        }
    }

    @Test func namesNeedTheNameCapability() async throws {
        let h = try await Harness.make(capabilities: [.roomsMeta], rooms: ["!a:hs"])
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs")]
        let list = try await h.service.rooms(grantID: h.grant.id, includeNames: false)
        #expect(list.rooms.first?.name == nil)
        await #expect(throws: ReadServiceError.denied(.capabilityNotGranted)) {
            _ = try await h.service.rooms(grantID: h.grant.id, includeNames: true)
        }
    }

    @Test func messagesDropOldContentAndExplainCoverage() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.page = PortPage(messages: [message("$1", room: "!a:hs", at: h.now.addingTimeInterval(-2 * 86_400)),
                                          message("$2", room: "!a:hs", at: h.now.addingTimeInterval(-40 * 86_400))])
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        let view = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 10, before: nil)
        #expect(view.messages.count == 1)
        #expect(view.coverage.olderThanDropped == 1)
        #expect(view.messages.first?.trust == "untrusted")
        let json = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        #expect(!json.contains("!a:hs"))
    }

    @Test func oneHugeMessageIsTruncatedToTheByteLimit() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.page = PortPage(messages: [message("$1", room: "!a:hs", body: String(repeating: "ä", count: 20_000))])
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        let view = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 1, before: nil)
        #expect(view.coverage.truncated)
        #expect((view.messages.first?.body.utf8.count ?? 0) <= ReadService.maxBytesPerCall)
    }

    @Test func revocationDuringTheReadDropsTheResult() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs")]
        h.port.page = PortPage(messages: [message("$1", room: "!a:hs")])
        h.port.onMessages = { try? await h.store.revoke(h.grant.id) }
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        await #expect(throws: ReadServiceError.denied(.revoked)) {
            _ = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 5, before: nil)
        }
    }

    @Test func auditKeepsNoText() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.searchPage = PortPage(messages: [message("$1", room: "!a:hs", body: "Geheimer Text")])
        _ = try await h.service.search(grantID: h.grant.id, term: "Geheim", limit: 5)
        let entries = try await h.audit.entries()
        #expect(entries.last?.searchTermLength == 6)
        let bytes = try Data(contentsOf: h.dir.appendingPathComponent(AuditLog.fileName))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("Geheim"))
    }

    @Test func screenLockDeniesEverything() async throws {
        let h = try await Harness.make(screenLocked: true)
        defer { h.cleanUp() }
        await #expect(throws: ReadServiceError.denied(.screenLocked)) {
            _ = try await h.service.status(grantID: h.grant.id)
        }
    }

    @Test func emptyAnswerStillCarriesCoverage() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        let view = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 5, before: nil)
        #expect(view.messages.isEmpty)
        #expect(view.coverage.grantedRooms == 1)
        #expect(view.coverage.note != nil)
    }

    @Test func aCategoryChangeDuringTheScanDropsThatRoomsHits() async throws {
        let h = try await Harness.make(rooms: ["!a:hs", "!b:hs"],
                                       categories: ["!a:hs": .private, "!b:hs": .private])
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs"), room("!b:hs")]
        h.port.searchPage = PortPage(messages: [message("$1", room: "!a:hs", body: "Treffer A"),
                                                message("$2", room: "!b:hs", body: "Treffer B")])
        h.port.onSearch = { try? await h.store.setCategory(.business, for: "!a:hs") }
        let view = try await h.service.search(grantID: h.grant.id, term: "Treffer", limit: 5)
        #expect(view.messages.map(\.eventID) == ["$2"])
    }

    @Test func screenLockDuringTheScanDropsEverything() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.searchPage = PortPage(messages: [message("$1", room: "!a:hs", body: "Treffer")])
        h.port.onSearch = { h.lock.locked = true }
        await #expect(throws: ReadServiceError.denied(.screenLocked)) {
            _ = try await h.service.search(grantID: h.grant.id, term: "Treffer", limit: 5)
        }
    }

    @Test func aByteCutSearchIsNotCountedAsOlder() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.searchPage = PortPage(messages: (0..<5).map {
            message("$\($0)", room: "!a:hs", body: String(repeating: "x", count: 5_000))
        })
        let view = try await h.service.search(grantID: h.grant.id, term: "xxx", limit: 5)
        #expect(view.coverage.truncated)
        #expect(view.coverage.olderThanDropped == 0)
        #expect(view.messages.count < 5)
    }

    @Test func aTruncatedPageCursorStartsAtTheFirstUndelivered() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs")]
        h.port.pagedMessages = (0..<50).map {
            message("$\($0)", room: "!a:hs", body: String(repeating: "x", count: 1_000))
        }
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        let view = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 50, before: nil)
        #expect(view.messages.count < 50)
        #expect(view.nextCursor == "at-\(view.messages.count)")
        #expect(view.coverage.truncated)
    }

    @Test func theSenderIDIsSanitizedLikeTheName() async throws {
        let h = try await Harness.make()
        defer { h.cleanUp() }
        h.port.roomsValue = [room("!a:hs")]
        h.port.page = PortPage(messages: [ReadMessage(eventID: "$1", roomID: "!a:hs",
                                                      senderID: "@x\u{202E}<script>:hs", senderName: "Kontakt",
                                                      timestamp: h.now, body: "Hallo", kind: .text,
                                                      isEdited: false, isEncrypted: false)])
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        let view = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 5, before: nil)
        let senderID = try #require(view.messages.first?.senderID)
        #expect(!senderID.contains("\u{202E}"))
        #expect(!senderID.contains("<script"))
    }

    @Test func perCallLimitPausesTheClient() async throws {
        let h = try await Harness.make(configuration: LimitConfiguration(perCallMessages: 1))
        defer { h.cleanUp() }
        let door = try await h.service.rooms(grantID: h.grant.id, includeNames: false).rooms.first!.handle
        await #expect(throws: ReadServiceError.self) {
            _ = try await h.service.messages(grantID: h.grant.id, roomHandle: door, limit: 5, before: nil)
        }
        let status = await h.ledger.status(clientID: h.grant.id)
        #expect(status.pausedReason != nil)
    }
}
