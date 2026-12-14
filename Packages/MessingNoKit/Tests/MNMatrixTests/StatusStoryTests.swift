import Foundation
import Testing
@testable import MNMatrix

/// The status section's own rules: unseen stories stay out of the message badge and carry a local seen state.
@Suite struct StatusStoryTests {
    @Test func unseenCountsOnlyFreshStoryEvents() {
        let seen: Set<String> = ["a"]
        #expect(StatusStoryState.unseen(eventIDs: ["a", "b", "c"], seen: seen) == 2)
        #expect(StatusStoryState.unseen(eventIDs: [], seen: seen) == 0)
        #expect(StatusStoryState.unseen(eventIDs: ["b"], seen: ["a", "b"]) == 0)
    }

    @Test func duplicateStoryIDsCountOnce() {
        // A timeline refresh repeats the same event; it must not raise the count.
        #expect(StatusStoryState.unseen(eventIDs: ["a", "a", "b"], seen: []) == 2)
    }

    @Test func headNamesTheNumber() {
        #expect(StatusStoryState.kopf(unseen: 3) == "Status · 3 neu")
        #expect(StatusStoryState.kopf(unseen: 0) == "Status")
    }

    @Test func durationReadsMinutesAndSeconds() {
        #expect(StatusStoryState.dauer(42) == "0:42")
        #expect(StatusStoryState.dauer(83) == "1:23")
        #expect(StatusStoryState.dauer(nil) == nil)
        #expect(StatusStoryState.dauer(-1) == nil)
        #expect(StatusStoryState.dauer(.infinity) == nil)
    }

    // #66: the row shows the newest story of any kind, and a stale first window does not fix it.
    private func story(_ id: String, _ kind: MessageKind, _ sekunde: TimeInterval) -> TimelineRow {
        .message(ChatMessage(id: id, eventID: "$\(id)", senderID: "@status:hs", senderName: "Kontakt", body: "Erfunden",
                             kind: kind, timestamp: Date(timeIntervalSince1970: sekunde), isOwn: false, sendState: .sent))
    }

    @Test func aNewerTextStoryIsTheNewestStoryAndHasNoPicture() {
        let rows = [story("alt", .image("a.jpg"), 100), story("film", .video("b.mp4"), 200),
                    story("text", .text, 300), .message(ChatMessage(id: "weg", eventID: "$weg", senderID: "@status:hs",
                                                                     senderName: "Kontakt", body: "", kind: .redacted,
                                                                     timestamp: Date(timeIntervalSince1970: 400),
                                                                     isOwn: false, sendState: .sent))]
        let stories = InboxModel.statusStories(rows)
        #expect(stories.map(\.id) == ["alt", "film", "text"])
        #expect(stories.last.map { StatusStoryState.hatVorschaubild($0.kind) } == false)
        // The deleted status on top is the window's newest row: the window holds the room's newest event.
        #expect(InboxModel.neuesteZeile(rows) == Date(timeIntervalSince1970: 400))
        #expect(StatusStoryState.hatVorschaubild(.image("a.jpg")))
        #expect(StatusStoryState.hatVorschaubild(.video("b.mp4")))
        #expect(!StatusStoryState.hatVorschaubild(.audio("c.ogg")))
        #expect(!StatusStoryState.istStory(.undecryptable))
        #expect(!StatusStoryState.istStory(.notice))
    }

    @Test func aWindowWithoutTheRoomsNewestEventIsNotCurrent() {
        let raum = Date(timeIntervalSince1970: 1_000)
        // Only older, locally stored stories loaded: not current, the preview is not fixed for this room time.
        #expect(!StatusStoryState.fensterAktuell(neuesteZeile: Date(timeIntervalSince1970: 500), raumZeit: raum))
        #expect(!StatusStoryState.fensterAktuell(neuesteZeile: nil, raumZeit: raum))
        // The newest story arrived (a rounding second apart counts as the same event).
        #expect(StatusStoryState.fensterAktuell(neuesteZeile: raum, raumZeit: raum))
        #expect(StatusStoryState.fensterAktuell(neuesteZeile: raum.addingTimeInterval(-0.5), raumZeit: raum))
        // A room without a time cannot prove anything newer.
        #expect(StatusStoryState.fensterAktuell(neuesteZeile: nil, raumZeit: nil))
    }
}
