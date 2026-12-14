import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func eigene(_ id: String, _ zustand: SendState, transaktion: String? = nil) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: zustand == .sent ? "$\(id)" : nil, transactionID: transaktion,
                         senderID: "@ich:hs", senderName: "Du", body: "Hallo", kind: .text,
                         timestamp: Date(timeIntervalSince1970: 1), isOwn: true, sendState: zustand))
}

private func fremde(_ id: String, _ zustand: SendState) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: "$\(id)", senderID: "@anna:hs", senderName: "Anna", body: "Hi", kind: .text,
                         timestamp: Date(timeIntervalSince1970: 1), isOwn: false, sendState: zustand))
}

/// When the app's sounds for sending fire: only for own messages seen on their way, once per result and build.
@Suite struct SendeergebnisTests {
    @Test func aBatchedConfirmationRefreshesThePreviewWithoutPlayingASound() {
        let alt = [fremde("alt", .sent)]
        let neu = alt + [eigene("neu", .sent)]
        #expect(Sendeergebnis.neueEigene(vorher: alt, nachher: neu))
        #expect(Sendeergebnis.zwischen(vorher: alt, nachher: neu).isEmpty)
        #expect(Sendeergebnis.neueEigene(vorher: alt + [eigene("lokal", .sending)], nachher: neu))
        #expect(Sendeergebnis.neueEigene(vorher: nil, nachher: neu, listenzeit: .distantPast))
        #expect(Sendeergebnis.neueEigene(vorher: nil, nachher: neu))
        #expect(!Sendeergebnis.neueEigene(vorher: nil, nachher: neu, listenzeit: .distantFuture))
    }

    @Test func onlyANewConfirmedOwnTailTriggersTheExtraLook() {
        let alt = [eigene("alt", .sent)]
        #expect(!Sendeergebnis.neueEigene(vorher: alt, nachher: [fremde("a", .sent)] + alt))
        #expect(!Sendeergebnis.neueEigene(vorher: alt, nachher: alt + [fremde("b", .sent)]))
        for state in [SendState.sending, .failed] {
            let versuch = alt + [eigene("neu", state)]
            #expect(!Sendeergebnis.neueEigene(vorher: alt, nachher: versuch))
            #expect(!Sendeergebnis.neueEigene(vorher: versuch, nachher: alt))
        }
    }

    @Test func bestaetigteNachrichtZaehltAuchVorEinerNeuerenZeile() {
        let vorher = [eigene("a", .sending), eigene("b", .sent)]
        let nachher = [eigene("a", .sent), eigene("b", .sent)]
        let ausgang = Sendeergebnis.auswertung(vorher: vorher, nachher: nachher)
        #expect(ausgang.bestaetigt?.eventID == "$a")
        #expect(ausgang.ergebnisse == [.gesendet])
    }

    @Test func aConfirmedMessageReportsOneSuccess() {
        #expect(Sendeergebnis.zwischen(vorher: [eigene("a", .sending)], nachher: [eigene("a", .sent)]) == [.gesendet])
    }

    @Test func aFailedMessageReportsTheFailure() {
        #expect(Sendeergebnis.zwischen(vorher: [eigene("a", .sending)], nachher: [eigene("a", .failed)]) == [.fehlgeschlagen])
    }

    @Test func stillSendingReportsNothing() {
        #expect(Sendeergebnis.zwischen(vorher: [eigene("a", .sending)], nachher: [eigene("a", .sending)]).isEmpty)
    }

    /// Opening a chat with older sent or failed messages must not sound.
    @Test func messagesNeverSeenSendingStayQuiet() {
        #expect(Sendeergebnis.zwischen(vorher: [], nachher: [eigene("a", .sent), eigene("b", .failed)]).isEmpty)
        #expect(Sendeergebnis.zwischen(vorher: [eigene("a", .failed)], nachher: [eigene("a", .failed)]).isEmpty)
        #expect(Sendeergebnis.zwischen(vorher: [eigene("a", .sent)], nachher: [eigene("a", .sent)]).isEmpty)
    }

    @Test func aQueueConfirmingAtOnceReportsOnce() {
        let vorher = [eigene("a", .sending), eigene("b", .sending), eigene("c", .sending)]
        let nachher = [eigene("a", .sent), eigene("b", .sent), eigene("c", .failed)]
        #expect(Sendeergebnis.zwischen(vorher: vorher, nachher: nachher) == [.gesendet, .fehlgeschlagen])
    }

    @Test func theTransactionIDCarriesTheMessageAcrossANewIdentity() {
        let vorher = [eigene("lokal", .sending, transaktion: "txn1")]
        let nachher = [eigene("neu", .failed, transaktion: "txn1")]
        #expect(Sendeergebnis.zwischen(vorher: vorher, nachher: nachher) == [.fehlgeschlagen])
    }

    @Test func foreignMessagesNeverCount() {
        #expect(Sendeergebnis.zwischen(vorher: [fremde("a", .sending)], nachher: [fremde("a", .sent)]).isEmpty)
    }
}

/// A message in the chat on screen goes to the in-app sound, never also to a notification.
@MainActor @Suite struct OffenerChatTonTests {
    private let suite = Testsuite.name("apptoene")

    private func raum(_ id: String, muted: Bool = false) -> RoomSummary {
        RoomSummary(id: id, name: "Chat \(id)", network: .whatsapp, preview: "Text", lastSender: "Anna", timestamp: Date(),
                    unread: 2, isDirect: true, isMuted: muted)
    }

    private func lauf(_ raeume: [RoomSummary], offen: String?) throws -> (benachrichtigt: [String], ton: [String]) {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(store: MemorySessionStore(nil),
                               dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-apptoene-\(UUID().uuidString)"),
                               defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
        var benachrichtigt: [String] = []
        var ton: [String] = []
        inbox.onNotify = { roomID, _, _, _, _ in benachrichtigt.append(roomID) }
        inbox.onNachrichtImOffenenChat = { ton.append($0) }
        inbox.isRoomVisible = { $0 == offen }
        inbox.show(raeume)
        inbox.notifyAboutNewMessages(previous: [:])
        return (benachrichtigt, ton)
    }

    @Test func theOpenChatSoundsInsteadOfNotifying() throws {
        let ergebnis = try lauf([raum("!offen"), raum("!anders")], offen: "!offen")
        #expect(ergebnis.ton == ["!offen"])
        #expect(ergebnis.benachrichtigt == ["!anders"])
    }

    @Test func withoutAnOpenChatNothingSoundsInTheApp() throws {
        let ergebnis = try lauf([raum("!a")], offen: nil)
        #expect(ergebnis.ton.isEmpty)
        #expect(ergebnis.benachrichtigt == ["!a"])
    }

    @Test func aMutedOpenChatStaysQuiet() throws {
        let ergebnis = try lauf([raum("!stumm", muted: true)], offen: "!stumm")
        #expect(ergebnis.ton.isEmpty && ergebnis.benachrichtigt.isEmpty)
    }
}
