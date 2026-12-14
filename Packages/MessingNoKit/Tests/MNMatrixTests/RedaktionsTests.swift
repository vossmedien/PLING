import Foundation
import Testing
@testable import MNMatrix

/// „Für alle löschen“ is a Matrix redaction that the bridge forwards. These tests pin the two parts the app owns:
/// the service's documented time window and the room's permission rule. The bridge's answer itself is shown in the
/// chat; the app never claims a deletion the service did not confirm.
@Suite struct RedaktionsTests {
    private let tag: TimeInterval = 24 * 60 * 60

    @Test func whatsappKeepsItsTwoDayWindow() {
        #expect(Redaktionsgrenze.zustand(fuer: .whatsapp, alter: 2 * tag + 11 * 3600) == .erlaubt)
        #expect(!Redaktionsgrenze.zustand(fuer: .whatsapp, alter: 2 * tag + 13 * 3600).istErlaubt)
    }

    @Test func signalStopsAfterADay() {
        #expect(Redaktionsgrenze.zustand(fuer: .signal, alter: 23 * 3600) == .erlaubt)
        #expect(!Redaktionsgrenze.zustand(fuer: .signal, alter: 25 * 3600).istErlaubt)
    }

    @Test func telegramAndMatrixHaveNoTimeLimit() {
        #expect(Redaktionsgrenze.zustand(fuer: .telegram, alter: 10 * 365 * tag) == .erlaubt)
        #expect(Redaktionsgrenze.zustand(fuer: .matrix, alter: 10 * 365 * tag) == .erlaubt)
    }

    /// Messenger, Instagram and Slack publish no comparable limit for the bridge path. The app must not invent one;
    /// the redaction is sent and a refusal is shown.
    @Test func unprovenLimitsDoNotBlock() {
        for netz in [Network.messenger, .instagram, .slack] {
            #expect(Redaktionsgrenze.zustand(fuer: netz, alter: 10 * 365 * tag) == .erlaubt)
            #expect(Redaktionsgrenze.grenze(fuer: netz) == .unbekannt)
        }
    }

    @Test func theExpiredTextNamesTheServiceAndItsWindow() {
        guard case .abgelaufen(let text) = Redaktionsgrenze.zustand(fuer: .whatsapp, alter: 3 * tag) else {
            Issue.record("WhatsApp must report its window")
            return
        }
        #expect(text.contains("WhatsApp"))
        #expect(text.contains("2 Tagen und 12 Stunden"))
        #expect(text.contains("nicht mehr löschen"))

        guard case .abgelaufen(let signal) = Redaktionsgrenze.zustand(fuer: .signal, alter: 2 * tag) else {
            Issue.record("Signal must report its window")
            return
        }
        #expect(signal.contains("24 Stunden"))
    }

    @Test func ownMessagesNeedTheOwnRightAndForeignOnesTheAdminRight() {
        #expect(Redaktionsrechte.erlaubt(eigen: true, kannEigene: true, kannFremde: false,
                                         bereitsGeloescht: false, wirdGesendet: false))
        #expect(!Redaktionsrechte.erlaubt(eigen: true, kannEigene: false, kannFremde: true,
                                          bereitsGeloescht: false, wirdGesendet: false))
        #expect(Redaktionsrechte.erlaubt(eigen: false, kannEigene: false, kannFremde: true,
                                         bereitsGeloescht: false, wirdGesendet: false))
        #expect(!Redaktionsrechte.erlaubt(eigen: false, kannEigene: true, kannFremde: false,
                                          bereitsGeloescht: false, wirdGesendet: false))
    }

    @Test func aRedactedOrStillUploadingRowHasNoDeleteAction() {
        #expect(!Redaktionsrechte.erlaubt(eigen: true, kannEigene: true, kannFremde: true,
                                          bereitsGeloescht: true, wirdGesendet: false))
        #expect(!Redaktionsrechte.erlaubt(eigen: true, kannEigene: true, kannFremde: true,
                                          bereitsGeloescht: false, wirdGesendet: true))
    }

    @Test func onlyAnimatedMediaIsMarkedAsGif() {
        let bild = ChatMessage(id: "1", eventID: "$1", senderID: "@a:hs", senderName: "A", body: "bild.gif",
                               kind: .image("bild.gif"), timestamp: Date(), isOwn: false, animiert: true)
        #expect(bild.istGifBild)
        #expect(!bild.istGifVideo)

        let video = ChatMessage(id: "2", eventID: "$2", senderID: "@a:hs", senderName: "A", body: "video.mp4",
                                kind: .video("video.mp4"), timestamp: Date(), isOwn: false, animiert: true)
        #expect(video.istGifVideo)
        #expect(!video.istGifBild)

        let still = ChatMessage(id: "3", eventID: "$3", senderID: "@a:hs", senderName: "A", body: "bild.png",
                                kind: .image("bild.png"), timestamp: Date(), isOwn: false)
        #expect(!still.istGifBild)
    }
}
