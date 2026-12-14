import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// A bridge bot is no author, and a message without key may not promise a decryption that never comes. Both are
/// preview rules of the room list, the look-up and the menu bar, so they are decided here and tested here.
@Suite struct PreviewAuthorTests {
    @Test func aRelayedMessageCarriesNoBotName() {
        let bot = PreviewAuthors.author(userID: "@whatsappbot:hs", displayName: "WhatsApp bridge bot",
                                        kind: .image("bild.jpg"), isOwn: false)
        #expect(bot == .relayed)
        #expect(PreviewAuthors.author(userID: "@metabot:hs", displayName: "Meta bridge bot",
                                      kind: .text, isOwn: false) == .relayed)
    }

    @Test func aBridgeNoticeIsNoMessageForThePreview() {
        #expect(PreviewAuthors.author(userID: "@whatsappbot:hs", displayName: "WhatsApp bridge bot",
                                      kind: .notice, isOwn: false) == .service)
        #expect(PreviewAuthors.author(userID: "@signalbot:hs", displayName: "Signal bridge bot",
                                      kind: .other("event"), isOwn: false) == .service)
        #expect(PreviewAuthors.author(userID: "@signalbot:hs", displayName: "Signal bridge bot",
                                      kind: .redacted, isOwn: false) == .service)
    }

    @Test func aPersonAndAnOwnMessageKeepTheirName() {
        #expect(PreviewAuthors.author(userID: "@whatsapp_49170:hs", displayName: "Anna",
                                      kind: .text, isOwn: false) == .person("Anna"))
        #expect(PreviewAuthors.author(userID: "@whatsapp_49170:hs", displayName: nil,
                                      kind: .text, isOwn: false) == .person("whatsapp_49170"))
        #expect(PreviewAuthors.author(userID: "@ich:hs", displayName: "Ich", kind: .text, isOwn: true) == .person("Du"))
    }

    @Test func onlyTheBridgesBotsCountAsBots() {
        #expect(Network.isBridgeBot("@whatsappbot:hs"))
        #expect(Network.isBridgeBot("@facebookbot:hs"))
        #expect(Network.isBridgeBot("@whatsappbot"))
        #expect(!Network.isBridgeBot("@robot:hs")) // a person, not a bridge
        #expect(!Network.isBridgeBot("@whatsapp_49170:hs"))
        // A bridge bot this build does not know: its own name says what it is.
        #expect(Network.isBridgeBot("@whatsappbridgebot:hs", displayName: "WhatsApp bridge bot"))
        #expect(!Network.isBridgeBot("@robot:hs", displayName: "Robin Beispiel"))
    }
}

/// `LatestFact` is what the room list hands the preview. These cases lock the two reported faults at that place.
@Suite struct LatestFactPreviewTests {
    private func content(_ kind: MsgLikeKind) -> TimelineItemContent {
        .msgLike(content: MsgLikeContent(kind: kind, inReplyTo: nil, threadRoot: nil, threadSummary: nil))
    }

    private func text(_ body: String) -> MsgLikeKind {
        .message(content: MessageContent(msgType: .text(content: TextMessageContent(body: body, formatted: nil)),
                                         body: body, isEdited: false, mentions: nil))
    }

    private func notice(_ body: String) -> MsgLikeKind {
        .message(content: MessageContent(msgType: .notice(content: NoticeMessageContent(body: body, formatted: nil)),
                                         body: body, isEdited: false, mentions: nil))
    }

    private func fact(sender: String, name: String, kind: MsgLikeKind, isOwn: Bool = false) -> LatestFact {
        LatestFact(.remote(timestamp: 1_700_000_000_000, sender: sender, isOwn: isOwn,
                           profile: .ready(displayName: name, displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil),
                           content: content(kind)))
    }

    @Test func aBotNoticeGivesThePreviewNothing() {
        #expect(fact(sender: "@whatsappbot:hs", name: "WhatsApp bridge bot", kind: notice("Bild hochgeladen"))
                == .nonMessage(Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(fact(sender: "@whatsappbot:hs", name: "WhatsApp bridge bot", kind: .redacted)
                == .nonMessage(Date(timeIntervalSince1970: 1_700_000_000)))
    }

    @Test func aRelayedTextKeepsTheTextWithoutTheBot() throws {
        guard case .message(let message) = fact(sender: "@whatsappbot:hs", name: "WhatsApp bridge bot",
                                                kind: text("Bin gleich da")) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(message.sender == nil)
        #expect(message.previewLine == "Bin gleich da")
    }

    @Test func aGroupRowWithoutSenderShowsThePreviewAlone() {
        var room = RoomSummary(id: "!g", name: "Familie", network: .whatsapp, preview: "📷 Bild", lastSender: nil,
                               timestamp: Date(), unread: 1)
        room.isGroup = true
        #expect(room.previewLine == "📷 Bild")
        #expect(room.rowLine == "📷 Bild")
    }

    @Test func aHumanKeepsTheirName() throws {
        guard case .message(let message) = fact(sender: "@whatsapp_49170:hs", name: "Anna", kind: text("Bis später")) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(message.sender == "Anna")
        #expect(message.previewLine == "Anna: Bis später")
    }

    @Test func aMessageWithoutKeyAsksForTheLookUpAndKeepsTheCause() {
        let utd = fact(sender: "@signal_1:hs", name: "Anna",
                       kind: .unableToDecrypt(msg: .megolmV1AesSha2(sessionId: "sitzung", cause: .unknown)))
        guard case .message(let message) = utd else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(message.keyFailure == .unknown)
        #expect(utd.needsLookUp)
        #expect(message.preview.isEmpty, "die Zeile entsteht aus KeyFailure und Zeit, nicht aus einem eingefrorenen Text")
        #expect(message.sender == "Anna")
    }

    @Test func theCauseDecidesWhetherAKeyCanStillArrive() {
        #expect(KeyFailure(UtdCause.unknown).canStillArrive)
        #expect(!KeyFailure(UtdCause.withheldBySender).canStillArrive)
        #expect(!KeyFailure(UtdCause.sentBeforeWeJoined).canStillArrive)
        #expect(SDKMapping.keyFailure(of: .olmV1Curve25519AesSha2(senderKey: "k")) == .unknown)
        #expect(SchluesselAnzeige.notice(.unknown, receivedAt: Date()).preview == "🔒 Wartet auf Schlüssel")
        #expect(SchluesselAnzeige.notice(.withheldBySender, receivedAt: Date()).preview != "🔒 Wartet auf Schlüssel")
    }

    @Test func aDecryptedMessageAtTheSameTimeLeavesTheKeyNotice() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let pending = LatestFact.message(LastMessage(date: date, preview: "", sender: "Anna", isOwn: false,
                                                     keyFailure: .unknown))
        let decrypted = LastMessage(date: date, preview: "Bis später", sender: "Anna", isOwn: false)
        guard case .message(let message) = pending.completed(by: decrypted) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(message.preview == "Bis später")
        #expect(message.keyFailure == nil)

        // An older find says nothing while the newest message still lacks its key.
        let older = LastMessage(date: date.addingTimeInterval(-60), preview: "Alt", sender: "Anna", isOwn: false)
        #expect(pending.completed(by: older) == pending)
    }
}

private extension LastMessage {
    var previewLine: String {
        guard let sender else { return preview }
        return "\(sender): \(preview)"
    }
}

/// The menu bar's pause: device-local, ends by itself, and the same guard as mute, archive and snooze.
@MainActor @Suite struct NotificationPauseTests {
    private let suite = Testsuite.name("messingno.pause")

    @Test func pauseEndsAtItsDateAndSurvivesARestart() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let preferences = InboxPreferences(defaults: defaults)
        preferences.pauseNotifications(until: now.addingTimeInterval(3600))
        #expect(preferences.isPaused(now: now))
        #expect(!preferences.isPaused(now: now.addingTimeInterval(3601)))

        let again = InboxPreferences(defaults: defaults)
        #expect(again.pausedUntil == now.addingTimeInterval(3600))

        again.resumeNotifications()
        #expect(!again.isPaused(now: now))
        #expect(InboxPreferences(defaults: defaults).pausedUntil == nil)
    }

    @Test func theQuickChoicesAreOneHourAndTheNextMorning() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let neunUhr = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 9, minute: 30))!
        let achtUhr = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 8, minute: 0))!
        #expect(NotificationPause.inOneHour(now: neunUhr) == neunUhr.addingTimeInterval(3600))
        #expect(NotificationPause.nextMorning(now: neunUhr, calendar: calendar) == achtUhr)

        let frueh = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 6, minute: 0))!
        let heuteAcht = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 8, minute: 0))!
        #expect(NotificationPause.nextMorning(now: frueh, calendar: calendar) == heuteAcht)
    }

    private func inbox(_ defaults: UserDefaults) -> InboxModel {
        InboxModel(store: MemorySessionStore(nil),
                   dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-pause-\(UUID().uuidString)"),
                   defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    private func room(_ id: String, muted: Bool = false, archived: Bool = false) -> RoomSummary {
        RoomSummary(id: id, name: "Chat \(id)", network: .whatsapp, preview: "Text", lastSender: "Anna", timestamp: Date(),
                    unread: 2, isDirect: true, isArchived: archived, isMuted: muted)
    }

    @Test func aPausedDeviceShowsNoLocalNotification() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.show([room("!a")])
        var seen: [String] = []
        inbox.onNotify = { roomID, _, _, _, _ in seen.append(roomID) }

        inbox.pauseNotifications(until: Date().addingTimeInterval(3600))
        inbox.notifyAboutNewMessages(previous: [:])
        #expect(seen.isEmpty, "eine Pause zeigt nichts")

        inbox.resumeNotifications()
        inbox.notifyAboutNewMessages(previous: [:])
        #expect(seen == ["!a"])
    }

    @Test func theBatchLeavesMutedArchivedSnoozedAndReadChatsAlone() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        var read = room("!read")
        read.unread = 0
        inbox.show([room("!a"), room("!stumm", muted: true), room("!archiv", archived: true), read, room("!snoozed")])
        inbox.preferences.snooze("!snoozed", until: Date().addingTimeInterval(3600))

        #expect(inbox.badgeChats.map(\.id) == ["!a"])
        #expect(inbox.readReceiptServices == [.whatsapp])
    }

    @Test func aBatchWithoutTheRoomReportsTheFailureInsteadOfSuccess() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.show([room("!a"), room("!b")])

        // No session, so no SDK room: both receipts fail, and the caller sees it.
        let result = await inbox.markEveryBadgeRead()
        #expect(result.read == 0)
        #expect(result.failed == 2)
        // A failed receipt leaves the badge: the user can try again instead of the chat vanishing.
        #expect(inbox.badgeChats.count == 2)
    }

    @Test func theExtensionSeesTheSamePause() throws {
        let keychain = MemoryExtensionKeychain()
        let session = SharedExtensionSession(keychain: keychain)
        let until = Date().addingTimeInterval(3600)
        session.savePause(until: until)
        #expect(session.pausedUntil() == until)
        #expect(SharedExtensionSession(keychain: keychain).pausedUntil() == until)
        session.savePause(until: nil)
        #expect(session.pausedUntil() == nil)
    }

    @Test func theHeaderCountLeavesSnoozedChatsOutLikeTheBatch() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.show([room("!a"), room("!b")])
        #expect(inbox.totalUnread == 4)

        inbox.preferences.snooze("!b", until: Date().addingTimeInterval(3600))
        #expect(inbox.totalUnread == 2)
        #expect(inbox.badgeChats.map(\.id) == ["!a"])
    }
}

/// A message without key must not call for a look-up every eight seconds forever once the server keeps failing.
@MainActor @Suite struct DecryptionRetryTests {
    private actor Calls {
        private(set) var count = 0
        func next() -> Int { count += 1; return count }
    }

    @Test(.timeLimit(.minutes(1))) func aFailingLookUpSpendsTheTriesAndThenStops() async {
        let calls = Calls()
        let date = Date()
        let pending = LastMessage(date: date, preview: "", sender: "Anna", isOwn: false, keyFailure: .unknown)
        // Every look-up is an event; the test waits for the fourth, not for a time span (a loaded full run starved
        // the 3 s deadline that stood here before).
        let (versuche, versuch) = AsyncStream<Int>.makeStream()
        let resolver = LastMessageResolver<Int>(lookUp: { _ in
            let n = await calls.next()
            versuch.yield(n)
            return n == 1 ? .found(pending) : .failed
        }, spacing: .milliseconds(20), tries: 4)

        resolver.look(at: [.init(id: "!a", marker: LastMessageMarker(.nonMessage(date), unread: 1), source: 1)])
        var attempts = 0
        for await n in versuche {
            attempts = n
            if n >= 4 { break }
        }
        #expect(attempts == 4, "ein Fehlversuch zählt mit")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await calls.count == 4, "nach dem Limit kein weiterer Versuch")
        // The wording is derived from KeyFailure and the wait window, not frozen here.
        #expect(resolver.found["!a"]?.keyFailure == .unknown)
        resolver.reset()
    }
}
