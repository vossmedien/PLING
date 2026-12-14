import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

@Suite struct KeyFailureTests {
    @Test(arguments: [
        (UtdCause.unknown, KeyFailure.unknown),
        (.sentBeforeWeJoined, .sentBeforeJoin),
        (.verificationViolation, .verificationViolation),
        (.unsignedDevice, .unsignedDevice),
        (.unknownDevice, .unknownDevice),
        (.historicalMessageAndBackupIsDisabled, .historyWithoutBackup),
        (.withheldForUnverifiedOrInsecureDevice, .withheldForUnverifiedDevice),
        (.withheldBySender, .withheldBySender),
        (.historicalMessageAndDeviceIsUnverified, .historyDeviceUnverified),
    ])
    func mapsEveryCause(cause: UtdCause, expected: KeyFailure) {
        #expect(KeyFailure(cause) == expected)
    }

    @Test func everyCauseHasOwnWordsWithoutContent() {
        for cause in KeyFailure.allCases {
            #expect(!cause.headline.isEmpty)
            #expect(!cause.detail.isEmpty)
            #expect(!cause.headline.contains("@"))
            #expect(!cause.headline.contains("Demo"))
        }
    }
}

@Suite struct KeyNoticeTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func aFreshKeylessMessageWaitsAndOffersARetry() {
        let notice = SchluesselAnzeige.notice(.unknown, receivedAt: now.addingTimeInterval(-5), now: now)
        #expect(notice.state == .waiting)
        #expect(notice.headline == "Wartet auf Schlüssel")
        #expect(notice.canRetry)
    }

    @Test func afterTheWindowTheKeyCountsAsMissingButKeepsTheRetry() {
        // The waiting window only decides the wording. A key can still come from the server backup after it, so the
        // retry stays: it prepares the backup and names its outcome (SchluesselRettung).
        let notice = SchluesselAnzeige.notice(.unknown, receivedAt: now.addingTimeInterval(-SchluesselAnzeige.waitWindow - 1), now: now)
        #expect(notice.state == .missing)
        #expect(notice.headline == "Schlüssel fehlt auf diesem Gerät")
        #expect(notice.canRetry)
    }

    @Test func aCauseThatCannotResolveNeverPretendsToWait() {
        for cause in [KeyFailure.sentBeforeJoin, .withheldBySender, .withheldForUnverifiedDevice,
                      .historyWithoutBackup, .historyDeviceUnverified, .verificationViolation] {
            let notice = SchluesselAnzeige.notice(cause, receivedAt: now, now: now)
            #expect(notice.state == .missing, "\(cause) must not wait")
            #expect(!notice.canRetry)
        }
    }

    @Test func withoutAReceiptTimeNothingWaits() {
        let notice = SchluesselAnzeige.notice(.unknown, receivedAt: nil, now: now)
        #expect(notice.state == .missing)
        #expect(notice.headline == "Schlüssel fehlt auf diesem Gerät")
    }

    @Test func aTimestampFromTheFutureIsNoWaiter() {
        let notice = SchluesselAnzeige.notice(.unknown, receivedAt: now.addingTimeInterval(60), now: now)
        #expect(notice.state == .missing)
    }

    @Test func previewDistinguishesWaitingFromMissing() {
        let waiting = SchluesselAnzeige.notice(.unknown, receivedAt: now, now: now)
        let missing = SchluesselAnzeige.notice(.unknown, receivedAt: now.addingTimeInterval(-600), now: now)
        #expect(waiting.preview == "🔒 Wartet auf Schlüssel")
        #expect(missing.preview == "🔒 Schlüssel fehlt")
    }

    @Test func aChatRowOnlyCarriesANoticeWhenItCannotBeDecrypted() {
        let text = ChatMessage(id: "a", eventID: "a", senderID: "@a:hs", senderName: "A", body: "Hallo", kind: .text,
                               timestamp: now, isOwn: false)
        #expect(text.keyNotice(now: now) == nil)
        let broken = ChatMessage(id: "b", eventID: "b", senderID: "@a:hs", senderName: "A", body: "", kind: .undecryptable,
                                 timestamp: now, isOwn: false, keyFailure: .unknown, keyReceivedAt: now)
        #expect(broken.keyNotice(now: now)?.state == .waiting)
        let later = ChatMessage(id: "b", eventID: "b", senderID: "@a:hs", senderName: "A", body: "", kind: .undecryptable,
                                timestamp: now, isOwn: false, keyFailure: .unknown, keyReceivedAt: now)
        #expect(later.keyNotice(now: now.addingTimeInterval(600))?.state == .missing)
    }
}

@Suite struct KeyWaitStartTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func anOldMessageDoesNotWaitAgainWhenTheChatIsReopened() {
        let sent = now.addingTimeInterval(-3_600)
        let start = SchluesselAnzeige.waitStart(firstSeen: now, sentAt: sent)
        #expect(start == sent)
        #expect(SchluesselAnzeige.notice(.unknown, receivedAt: start, now: now).state == .missing)
    }

    @Test func aFreshMessageWaitsFromItsSendTime() {
        let sent = now.addingTimeInterval(-10)
        let start = SchluesselAnzeige.waitStart(firstSeen: now, sentAt: sent)
        #expect(start == sent)
        #expect(SchluesselAnzeige.notice(.unknown, receivedAt: start, now: now).state == .waiting)
    }

    @Test func withoutAFirstSightTheSendTimeCounts() {
        let sent = now.addingTimeInterval(-5)
        #expect(SchluesselAnzeige.waitStart(firstSeen: nil, sentAt: sent) == sent)
    }

    @Test func importedHistoryNeverWaits() {
        let sent = now.addingTimeInterval(-86_400)
        #expect(SchluesselAnzeige.waitStart(firstSeen: now, sentAt: sent) == sent)
        #expect(SchluesselAnzeige.notice(.unknown, receivedAt: sent, now: now).state == .missing)
    }
}

@Suite struct KeyPreviewTests {
    /// `previewLine` reads the clock: the row must not keep "waiting" after the window, even without a new diff.
    let now = Date()

    private func room(_ failure: KeyFailure?, age: TimeInterval, direct: Bool = true) -> RoomSummary {
        // As the room list builds it: a key message stores no readable preview, the row derives the notice.
        RoomSummary(id: "!r", name: "Demo Mira", network: .whatsapp,
                    preview: failure == nil ? "Hallo" : "",
                    lastSender: "Demo Mira", timestamp: now.addingTimeInterval(-age), isDirect: direct,
                    keyFailure: failure)
    }

    @Test func theInboxLineUsesTheSameRuleAsTheChat() {
        #expect(room(.unknown, age: 10).previewLine == "🔒 Wartet auf Schlüssel")
        #expect(room(.unknown, age: 600).previewLine == "🔒 Schlüssel fehlt")
        #expect(room(.sentBeforeJoin, age: 10).previewLine == "🔒 Vor deinem Beitritt")
    }

    @Test func aKeyNoticeNeverPretendsToBeTheSenderLine() {
        let group = room(.unknown, age: 600, direct: false)
        #expect(group.previewLine == "🔒 Schlüssel fehlt")
    }

    @Test func thePreviewCarriesNoFrozenKeyText() {
        // `preview` holds no copy of the notice; the row line derives it from cause and time at read time.
        var room = RoomSummary(id: "!r", name: "Demo Mira", network: .whatsapp, preview: "",
                               lastSender: "Demo Mira", timestamp: Date().addingTimeInterval(-600), isDirect: true)
        room.keyFailure = .unknown
        #expect(room.preview.isEmpty)
        #expect(room.previewText == "🔒 Schlüssel fehlt")
        room.timestamp = Date()
        #expect(room.previewText == "🔒 Wartet auf Schlüssel")
    }

    @Test func aNormalGroupStillNamesItsSender() {
        var group = RoomSummary(id: "!g", name: "Demo Gruppe", network: .telegram, preview: "Deploy ist durch",
                                lastSender: "Jonas", timestamp: now, isDirect: false)
        group.keyFailure = nil
        #expect(group.previewLine == "Jonas: Deploy ist durch")
    }

    @Test func theOldDecryptingTextIsGone() {
        #expect(SDKMapping.preview(.undecryptable, body: "") == "🔒 Schlüssel fehlt")
        #expect(!SDKMapping.preview(.undecryptable, body: "").contains("Wird entschlüsselt"))
    }
}

@Suite struct UnverifiedCauseTests {
    @Test func historyAndWithheldKeysNeverOfferARetry() {
        for cause in [KeyFailure.historyDeviceUnverified, .withheldForUnverifiedDevice] {
            let notice = SchluesselAnzeige.notice(cause, receivedAt: Date(), now: Date())
            #expect(notice.state == .missing, "\(cause) must be final")
            #expect(!notice.canRetry, "\(cause) must not show a retry button")
        }
    }
}

@Suite struct KeyDiagnosticsTests {
    @Test @MainActor func theDedupStaysBounded() {
        let diagnostics = KeyDiagnostics()
        for index in 0..<(KeyDiagnostics.rememberedEvents + 100) {
            diagnostics.record(.unknown, eventID: "e\(index)")
        }
        #expect(diagnostics.trackedEvents == KeyDiagnostics.rememberedEvents)
        #expect(diagnostics.counts[.unknown] == KeyDiagnostics.rememberedEvents + 100)
    }

    @Test @MainActor func countsOncePerEvent() {
        let diagnostics = KeyDiagnostics()
        diagnostics.record(.unknown, eventID: "!r/a")
        diagnostics.record(.unknown, eventID: "!r/a")
        diagnostics.record(.sentBeforeJoin, eventID: "!r/b")
        #expect(diagnostics.counts[.unknown] == 1)
        #expect(diagnostics.counts[.sentBeforeJoin] == 1)
        #expect(diagnostics.total == 2)
        diagnostics.clear()
        #expect(diagnostics.total == 0)
    }
}

@Suite struct StoreIdentityTests {
    let session = StoreIdentity(userID: "@a:hs", deviceID: "DEVICE1")

    @Test func aFreshStoreIsAdopted() {
        #expect(StoreIdentity.check(stored: nil, expected: session) == .fresh)
    }

    @Test func theOwnStoreMatches() {
        #expect(StoreIdentity.check(stored: session, expected: session) == .matches)
    }

    @Test func anotherAccountOrDeviceIsNoOwnStore() {
        #expect(StoreIdentity.check(stored: StoreIdentity(userID: "@b:hs", deviceID: "DEVICE1"), expected: session) == .differs)
        #expect(StoreIdentity.check(stored: StoreIdentity(userID: "@a:hs", deviceID: "DEVICE2"), expected: session) == .differs)
    }

    @Test func anUnreadableMarkerIsNotGuessedAway() {
        #expect(StoreIdentity.check(stored: session, expected: session, unreadable: true) == .unreadable)
    }

    @Test func aDamagedMarkerIsAdoptedAndRewrittenInsteadOfBlocking() {
        #expect(StoreIdentity.restoreDecision(for: .unreadable) == .adopt)
        #expect(StoreIdentity.restoreDecision(for: .fresh) == .adopt)
        #expect(StoreIdentity.restoreDecision(for: .matches) == .adopt)
        #expect(StoreIdentity.restoreDecision(for: .differs) == .refuse)
    }

    @Test func theUnreadableFileIsReadAsUnreadable() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mn-store-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{kaputt".utf8).write(to: StoreIdentity.file(in: dir))
        #expect(StoreIdentity.check(in: dir, expected: session) == .unreadable)
        #expect(StoreIdentity.restoreDecision(for: StoreIdentity.check(in: dir, expected: session)) == .adopt)
    }

    @Test func writesAndReadsOnlyTheTwoIds() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mn-store-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(StoreIdentity.check(in: dir, expected: session) == .fresh)
        session.write(in: dir)
        #expect(StoreIdentity.check(in: dir, expected: session) == .matches)
        let data = try Data(contentsOf: StoreIdentity.file(in: dir))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("@a:hs"))
        #expect(!text.lowercased().contains("token"))
        #expect(!text.lowercased().contains("key"))
    }

    @Test func aBrokenFileIsReportedUnreadableInsteadOfAdopted() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mn-store-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("kein json".utf8).write(to: StoreIdentity.file(in: dir))
        #expect(StoreIdentity.check(in: dir, expected: session) == .unreadable)
    }

    @Test func theShortDeviceIDKeepsFourToSixCharacters() {
        let status = KeyStatus(deviceID: "ABCDEFGHIJKLMNOP", crossSigning: .notSetUp, backup: .unknown)
        #expect(status.shortDeviceID == "ABCDEF…")
        #expect(KeyStatus(deviceID: "ABC", crossSigning: .unknown, backup: .unknown).shortDeviceID == "ABC")
        #expect(KeyStatus(deviceID: nil, crossSigning: .unknown, backup: .unknown).shortDeviceID == nil)
    }
}
