import Testing
@testable import MNMatrix

/// The texts are the ones the bridges write (see `Anrufhinweis`); invented chats only.
@Suite struct AnrufhinweisTests {
    private func ist(_ netz: Network, _ text: String, kind: MessageKind = .notice, eigen: Bool = false) -> Bool {
        Anrufhinweis.ist(network: netz, kind: kind, body: text, isOwn: eigen)
    }

    @Test func whatsappKenntAnrufUndTyp() {
        #expect(ist(.whatsapp, "Incoming call. Use the WhatsApp app to answer.", kind: .text))
        #expect(ist(.whatsapp, "Incoming video call. Use the WhatsApp app to answer.", kind: .text))
        #expect(!ist(.whatsapp, "Incoming call. Use the WhatsApp app to answer. Bitte!", kind: .text))
    }

    @Test func signalKenntNurDenEingehendenAnruf() {
        #expect(ist(.signal, "Incoming call", kind: .text))
        #expect(ist(.signal, "Incoming call"))
        #expect(!ist(.signal, "Call ended"))
    }

    @Test func telegramKenntStartUndVerpasst() {
        #expect(ist(.telegram, "Started a call"))
        #expect(ist(.telegram, "Started a video call"))
        #expect(ist(.telegram, "Started a video chat"))
        #expect(ist(.telegram, "Video call missed"))
        #expect(ist(.telegram, "Call missed (0:12)"))
        #expect(!ist(.telegram, "Call ended (1:02)"))
        #expect(!ist(.telegram, "Ended the video chat (0:45)"))
        #expect(!ist(.telegram, "Video chat scheduled for Nov 8, 19:30"))
    }

    @Test func slackKenntDenHuddleLink() {
        #expect(ist(.slack, "Huddle gestartet\n\nJoin via the Slack app: https://app.slack.com/client/T1/C2", kind: .text))
        #expect(!ist(.slack, "Schau mal auf https://app.slack.com/client/T1/C2", kind: .text))
    }

    @Test func andereDiensteUndEigeneNachrichtenBleibenOhneHinweis() {
        for netz in [Network.messenger, .instagram, .discord, .linkedin, .x, .reddit, .nextcloudtalk, .matrix] {
            #expect(!ist(netz, "Incoming call"))
        }
        #expect(!ist(.signal, "Incoming call", eigen: true))
        #expect(!ist(.signal, "Incoming call", kind: .image("a.png")))
    }
}
