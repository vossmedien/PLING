import Foundation
import MNCore
import MNNotify
import Testing

private final class Ablage: MitteilungsMerkerAblage, @unchecked Sendable {
    private let lock = NSLock()
    private var daten: Data?
    func merkerDaten() -> Data? { lock.withLock { daten } }
    func sichereMerkerDaten(_ neu: Data) { lock.withLock { daten = neu } }
}

/// What `NotificationService.post` hands to the system: the identifier, or nothing for a repeat.
@Suite struct ZustellungTests {
    @Test func theSameMessageTwiceIsPostedOnce() {
        let ablage = Ablage()
        let kennung = Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: Date(timeIntervalSince1970: 1),
                                                       absender: "Kontakt 1", text: "Hallo")
        #expect(NotificationService.zustellung(kennung: kennung, merken: true, ablage: ablage) == kennung)
        #expect(NotificationService.zustellung(kennung: kennung, merken: true, ablage: ablage) == nil)
    }

    @Test func aRestartWithTheSameStoredMemoryStaysSilent() {
        let ablage = Ablage()
        #expect(NotificationService.zustellung(kennung: "k", merken: true, ablage: ablage) == "k")
        // A new process reads the same keychain entry.
        let neu = Ablage()
        if let daten = ablage.merkerDaten() { neu.sichereMerkerDaten(daten) }
        #expect(NotificationService.zustellung(kennung: "k", merken: true, ablage: neu) == nil)
    }

    @Test func aWebNoticeIsNeverSwallowed() {
        let ablage = Ablage()
        let tag = Mitteilungskennung.fuerWeb(konto: "k", tag: "chat-1")
        #expect(NotificationService.zustellung(kennung: tag, merken: false, ablage: ablage) == tag)
        #expect(NotificationService.zustellung(kennung: tag, merken: false, ablage: ablage) == tag)
        // Without a tag every notice gets its own identifier.
        let a = NotificationService.zustellung(kennung: nil, merken: false, ablage: ablage)
        let b = NotificationService.zustellung(kennung: nil, merken: false, ablage: ablage)
        #expect(a != nil && b != nil && a != b)
        #expect(ablage.merkerDaten() == nil)
    }

    @Test func aReminderWithoutNameAlwaysShows() {
        let ablage = Ablage()
        let a = NotificationService.zustellung(kennung: nil, merken: true, ablage: ablage)
        let b = NotificationService.zustellung(kennung: nil, merken: true, ablage: ablage)
        #expect(a != nil && b != nil && a != b)
    }
}
