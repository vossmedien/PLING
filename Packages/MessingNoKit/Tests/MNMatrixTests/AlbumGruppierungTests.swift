import Foundation
import Testing
@testable import MNMatrix

/// WhatsApp-like album grouping: same sender, pictures/videos only, no text between, at most two minutes apart.
@Suite struct AlbumGruppierungTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func bild(_ id: String, sender: String = "@mira:hs", sekunden: TimeInterval = 0,
                      caption: String? = nil, video: Bool = false) -> ChatMessage {
        ChatMessage(id: id, eventID: id, senderID: sender, senderName: "Mira",
                    body: caption ?? "\(id).jpg",
                    kind: video ? .video("\(id).mp4") : .image("\(id).jpg"),
                    timestamp: start.addingTimeInterval(sekunden), isOwn: false, caption: caption)
    }

    @Test func einSprungLandetAufDemAlbumJedesSeinerBilder() {
        // Review 288f7426: a jump to the second picture of an album never landed; the album row checked its first only.
        let album = AlbumGruppe([bild("a"), bild("b", sekunden: 10), bild("c", sekunden: 20)])
        #expect(album.enthaelt(eventID: "b") && album.enthaelt(eventID: "c") && album.enthaelt(eventID: "a"))
        #expect(!album.enthaelt(eventID: "d"))
    }

    @Test func einAufgegebenerSprungLandetNirgends() {
        // Review 7b72fb72: after `landeFrist` or the reader's takeover a late row must not be tinted or announced.
        let album = AlbumGruppe([bild("a"), bild("b", sekunden: 10)])
        #expect(FokusZeitleiste.landetAuf(album, fokus: "b", aufgegeben: false))
        #expect(!FokusZeitleiste.landetAuf(album, fokus: "b", aufgegeben: true))
        #expect(!FokusZeitleiste.landetAuf(album, fokus: nil, aufgegeben: false))
        #expect(!FokusZeitleiste.landetAuf(AlbumGruppe([bild("c")]), fokus: "b", aufgegeben: false))
    }

    @Test func twoPicturesBecomeOneAlbum() {
        let gruppen = AlbumGruppierung.gruppiere([bild("a"), bild("b", sekunden: 10)])
        #expect(gruppen.count == 1)
        #expect(gruppen[0].nachrichten.count == 2)
        #expect(gruppen[0].istAlbum)
    }

    @Test func threeFourAndSevenPicturesStayOneGroup() {
        for anzahl in [3, 4, 7] {
            let nachrichten = (0 ..< anzahl).map { bild("\($0)", sekunden: Double($0) * 5) }
            let gruppen = AlbumGruppierung.gruppiere(nachrichten)
            #expect(gruppen.count == 1)
            #expect(gruppen[0].nachrichten.count == anzahl)
        }
    }

    @Test func theTwoMinuteWindowEndsTheAlbum() {
        #expect(AlbumGruppierung.gruppiere([bild("a"), bild("b", sekunden: 120)]).count == 1)
        #expect(AlbumGruppierung.gruppiere([bild("a"), bild("b", sekunden: 121)]).count == 2)
    }

    @Test func aDifferentSenderEndsTheAlbum() {
        let gruppen = AlbumGruppierung.gruppiere([bild("a"), bild("b", sender: "@tom:hs", sekunden: 5)])
        #expect(gruppen.count == 2)
    }

    @Test func textBetweenPicturesEndsTheAlbum() {
        let text = ChatMessage(id: "t", eventID: "t", senderID: "@mira:hs", senderName: "Mira",
                               body: "Zwischentext", kind: .text, timestamp: start.addingTimeInterval(5),
                               isOwn: false)
        let gruppen = AlbumGruppierung.gruppiere([bild("a"), text, bild("b", sekunden: 10)])
        #expect(gruppen.count == 2)
        #expect(gruppen.allSatisfy { $0.nachrichten.count == 1 })
    }

    @Test func aCaptionOnTheLastPictureStaysUnderTheGrid() {
        let gruppen = AlbumGruppierung.gruppiere([bild("a"), bild("b", sekunden: 5, caption: "Abend")])
        #expect(gruppen.count == 1)
        #expect(gruppen[0].nachrichten.count == 2)
        #expect(gruppen[0].unterschrift == "Abend")
    }

    @Test func aCaptionedPictureInTheMiddleStaysSingle() {
        let gruppen = AlbumGruppierung.gruppiere([
            bild("a"),
            bild("b", sekunden: 5, caption: "Mitte"),
            bild("c", sekunden: 10),
        ])
        #expect(gruppen.count == 2)
        #expect(gruppen[0].nachrichten.map(\.id) == ["a", "b"])
        #expect(gruppen[1].nachrichten.map(\.id) == ["c"])
    }

    @Test func aCaptionOnTheFirstPictureStaysSingle() {
        let gruppen = AlbumGruppierung.gruppiere([bild("a", caption: "Anfang"), bild("b", sekunden: 5)])
        #expect(gruppen.count == 2)
        #expect(gruppen[0].nachrichten.count == 1)
        #expect(gruppen[1].nachrichten.count == 1)
    }

    @Test func videosCountLikePictures() {
        let gruppen = AlbumGruppierung.gruppiere([bild("a", video: true), bild("b", sekunden: 5, video: true)])
        #expect(gruppen.count == 1)
        #expect(gruppen[0].nachrichten.count == 2)
    }
}
