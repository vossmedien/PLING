import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

private final class StubHandle: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

/// Answers like the SDK timeline of a chat that holds nothing more; only receipts are of interest.
private final class StubTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [ReceiptType] = []
    var receipts: [ReceiptType] { lock.withLock { sent } }
    var whileLoading: @Sendable () async -> Void = {}

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { StubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool {
        await whileLoading()
        return true
    }
    override func markAsRead(receiptType: ReceiptType) async throws { lock.withLock { sent.append(receiptType) } }
}

private final class StubRoom: Room, @unchecked Sendable {
    let timeline = StubTimeline()
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { StubHandle() }
}

@MainActor
@Suite struct OpeningReceiptTests {
    private func model(_ room: StubRoom, visible: @escaping () -> Bool) -> ConversationModel {
        let model = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil)
        model.isVisibleToUser = visible
        return model
    }

    @Test func aChatOpenedInFrontOfTheUserSendsItsReceipt() async {
        let room = StubRoom()
        let chat = model(room) { true }
        // The first visibility measurement says the end is on screen; before it, `open()` sends nothing.
        chat.amEndeSichtbar = true
        await chat.open()
        #expect(room.timeline.receipts == [.readPrivate])
    }

    @Test func aChatOpenedWhileTheAppIsInactiveSendsNothing() async {
        let room = StubRoom()
        await model(room) { false }.open()
        #expect(room.timeline.receipts.isEmpty)
    }

    @Test func aHostThatGaveNoAnswerCountsAsNotLooking() async {
        let room = StubRoom()
        await ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil).open()
        #expect(room.timeline.receipts.isEmpty)
    }

    @Test func leavingTheAppDuringTheLoadStopsTheReceipt() async {
        let room = StubRoom()
        let active = Flag(true)
        room.timeline.whileLoading = { active.set(false) }
        let chat = model(room) { active.value }
        chat.amEndeSichtbar = true
        await chat.open()
        #expect(room.timeline.receipts.isEmpty)
    }

    /// Review f5a06591: while the history loads no message row is drawn, and the end of an empty list always counts
    /// as visible. The SDK would mark its own newest event, one nobody saw drawn: nothing may leave then. Only once the
    /// whole history turned out to hold no message is the empty chat read, and only once.
    @Test func noReceiptLeavesBeforeTheFirstRowIsDrawn() async {
        let room = StubRoom()
        let chat = model(room) { true }
        chat.amEndeSichtbar = true
        let beimLaden = Flag(false)
        room.timeline.whileLoading = { [chat] in
            await chat.markRead() // the view measures on every layout, also while the list is still empty
            beimLaden.set(!room.timeline.receipts.isEmpty)
        }
        await chat.open()
        #expect(!beimLaden.value, "Lesebestätigung, bevor eine Zeile gezeichnet war")
        #expect(room.timeline.receipts == [.readPrivate]) // the history reached its start without a message

        await chat.markRead()
        #expect(room.timeline.receipts == [.readPrivate])
    }

    /// No SDK session, no rights lookup: a stub room has no handle to ask and must still open normally.
    @Test func aChatWithoutASDKClientSkipsTheRightsLookup() async {
        let room = StubRoom()
        let chat = model(room) { true }
        chat.amEndeSichtbar = true // the first visibility measurement says the end is on screen
        await chat.open()
        #expect(room.timeline.receipts == [.readPrivate])
        #expect(!chat.canRedactOwn)
        #expect(!chat.canRedactOthers)
    }

    /// A rights lookup that fails is "unknown", not a reason to stop the chat from opening or its receipt.
    @Test func aFailingRightsLookupDoesNotStopOpen() async {
        struct RechteFehler: Error {}
        let room = StubRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil,
                                     rechteAbfrage: { throw RechteFehler() })
        chat.isVisibleToUser = { true }
        chat.amEndeSichtbar = true // the first visibility measurement says the end is on screen
        await chat.open()
        #expect(room.timeline.receipts == [.readPrivate])
        #expect(!chat.canRedactOwn)
        #expect(!chat.canRedactOthers)
    }

    /// The view calls `markRead` when the app returns and the chat is on screen, also after `open()` held it back.
    @Test func theReceiptFollowsOnceTheUserIsBack() async {
        let room = StubRoom()
        let active = Flag(false)
        let chat = model(room) { active.value }
        await chat.open()
        #expect(room.timeline.receipts.isEmpty)

        active.set(true)
        chat.amEndeSichtbar = true // the view's measurement when the chat is on screen again
        await chat.markRead()

        #expect(room.timeline.receipts == [.readPrivate])
    }

    /// A reader who is scrolled up has not seen the newest rows: no receipt, and none for new rows either. Reaching
    /// the end catches the receipt up.
    @Test func aScrolledUpReaderSendsNoReceipt() async {
        let room = StubRoom()
        let chat = model(room) { true }
        chat.amEndeSichtbar = false
        await chat.open()
        #expect(room.timeline.receipts.isEmpty)

        await chat.markRead()
        #expect(room.timeline.receipts.isEmpty)

        chat.amEndeSichtbar = true
        await chat.markRead()
        #expect(room.timeline.receipts == [.readPrivate])
    }

    /// A fully visible chat with unread messages is read exactly once, also though `open()` itself sends nothing.
    @Test func aFullyVisibleUnreadChatIsReadExactlyOnce() async {
        let room = StubRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, unreadAtOpen: 3)
        chat.isVisibleToUser = { true }
        await chat.open()
        #expect(room.timeline.receipts.isEmpty)

        chat.amEndeSichtbar = true // the first measurement says the whole chat fits on screen
        await chat.markRead()
        await chat.markRead()

        #expect(room.timeline.receipts == [.readPrivate])
    }

    /// A chat with unread messages opens at its read marker; the newest row is below, so opening sends nothing.
    @Test func aChatWithUnreadDoesNotReceiptOnOpen() async {
        let room = StubRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, unreadAtOpen: 3)
        chat.isVisibleToUser = { true }
        await chat.open()
        #expect(room.timeline.receipts.isEmpty)

        chat.amEndeSichtbar = true
        await chat.markRead()
        #expect(room.timeline.receipts == [.readPrivate])
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { lock.withLock { stored } }
    func set(_ value: Bool) { lock.withLock { stored = value } }
}

@MainActor
@Suite struct SessionRejectionTests {
    private let suite = Testsuite.name("softlogout")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-softlogout-\(UUID().uuidString)")
    private let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs", deviceID: "GERAET",
                                        accessToken: "erfunden-alt", refreshToken: "erfrischung-alt")
    private let store: MemorySessionStore

    init() { store = MemorySessionStore(session) }

    private func inbox() throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("erfunden".utf8).write(to: directory.appendingPathComponent("chatverlauf"))
        return InboxModel(store: store, dataDirectory: directory, defaults: Testsuite.defaults(name: suite),
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }

    private var localDataIsThere: Bool {
        store.load() != nil && FileManager.default.fileExists(atPath: directory.appendingPathComponent("chatverlauf").path)
    }

    private func cleanUp() {
        Testsuite.entferne(suite)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aSoftLogoutRaisesNoAlarmAndDeletesNothing() async throws {
        defer { cleanUp() }
        let inbox = try inbox()
        let before = inbox.state

        inbox.sessionRejected(softLogout: true)

        #expect(!inbox.needsSignIn)
        #expect(inbox.state == before)
        #expect(localDataIsThere)
    }

    @Test func aServerThatRecoversInsideTheLimitNeverAsksForASignIn() async throws {
        defer { cleanUp() }
        let inbox = try inbox()
        let start = ContinuousClock.now

        inbox.sessionRejected(softLogout: true, at: start)
        inbox.sessionRejected(softLogout: true, at: start + InboxModel.softLogoutLimit - .seconds(1))

        #expect(!inbox.needsSignIn)
    }

    @Test func aRefusalLongAgoDoesNotCountAgainstTheNextOne() async throws {
        defer { cleanUp() }
        let inbox = try inbox()
        let start = ContinuousClock.now

        inbox.sessionRejected(softLogout: true, at: start)
        inbox.sessionRejected(softLogout: true, at: start + InboxModel.softLogoutLimit + .seconds(3600))

        #expect(!inbox.needsSignIn)
    }

    @Test func aServerThatKeepsRefusingAsksForASignInAndStillDeletesNothing() async throws {
        defer { cleanUp() }
        let inbox = try inbox()
        let start = ContinuousClock.now

        inbox.sessionRejected(softLogout: true, at: start)
        inbox.sessionRejected(softLogout: true, at: start + InboxModel.softLogoutLimit)

        #expect(inbox.needsSignIn)
        #expect(inbox.state == .offline("Deine Anmeldung ist abgelaufen. Melde dich neu an."))
        #expect(localDataIsThere)
    }

    @Test func aFinalRejectionAsksForANewSignInAtOnce() async throws {
        defer { cleanUp() }
        let inbox = try inbox()

        inbox.sessionRejected(softLogout: false)

        #expect(inbox.needsSignIn)
        #expect(inbox.state == .offline("Deine Anmeldung ist abgelaufen. Melde dich neu an."))
    }

    @Test func theListenerKeepsBothKindsApart() {
        let kinds = Kinds()
        let listener = AuthErrorListener { kinds.append($0) }

        listener.didReceiveAuthError(isSoftLogout: true)
        listener.didReceiveAuthError(isSoftLogout: false)

        #expect(kinds.all == [true, false])
    }

    private func renewed(_ userID: String = "@ich:hs") -> Session {
        Session(accessToken: "erfunden-neu", refreshToken: "erfrischung-neu", userId: userID, deviceId: "GERAET",
                homeserverUrl: "https://hs.invalid", oauthData: nil, slidingSyncVersion: .native)
    }

    @Test func aRenewedTokenSurvivesTheNextStart() async throws {
        defer { cleanUp() }
        let inbox = try inbox()

        inbox.tokensRenewed(renewed())

        #expect(store.load()?.accessToken == "erfunden-neu")
        #expect(store.load()?.refreshToken == "erfrischung-neu")
        #expect(store.load()?.deviceID == "GERAET")
    }

    @Test func aLateRenewalOfTheOldDeviceWritesNothingBack() async throws {
        defer { cleanUp() }
        let inbox = try inbox()

        inbox.tokensRenewed(Session(accessToken: "fremd", refreshToken: nil, userId: "@ich:hs", deviceId: "ALTGERAET",
                                    homeserverUrl: "https://hs.invalid", oauthData: nil, slidingSyncVersion: .native))

        #expect(store.load()?.accessToken == "erfunden-alt")
    }

    @Test func aRenewalAfterTheSignOutWritesNothingBack() async throws {
        defer { cleanUp() }
        let inbox = try inbox()
        await inbox.logout()

        inbox.tokensRenewed(renewed())

        #expect(store.load() == nil)
    }

    @Test func theRefreshLockOfTheSDKReadsTheStoredSession() throws {
        let listener = SessionTokenListener(store: store) { _ in }

        #expect(try listener.retrieveSessionFromKeychain(userId: "@ich:hs").accessToken == "erfunden-alt")
        #expect(throws: (any Error).self) { try listener.retrieveSessionFromKeychain(userId: "@fremd:hs") }
    }
}

private final class Kinds: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Bool] = []
    var all: [Bool] { lock.withLock { stored } }
    func append(_ kind: Bool) { lock.withLock { stored.append(kind) } }
}

@Suite struct AttachmentPathTests {
    @Test(arguments: ["../../x", "..", ".", "/", "a/../b", "ordner/bild.jpg", "C:\\temp\\x", "x\u{0}y"])
    func noNameLeavesTheTemporaryDirectory(name: String) {
        let directory = URL(fileURLWithPath: "/tmp/mn-test")
        let url = ConversationModel.temporaryURL(forAttachmentNamed: name, in: directory)
        #expect(url.standardizedFileURL.deletingLastPathComponent().path == directory.path)
        #expect(url.lastPathComponent.hasPrefix("mn-"))
    }
}
