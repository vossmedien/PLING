import Foundation
import MNCore
import Testing
@testable import MNMatrix

/// MSC2530: `body` is a caption only when `filename` exists and differs. Without a filename the body is the old
/// client's file name and must never appear as a caption. The formatted body only belongs to a real caption.
@Suite struct MedienUnterschriftTests {
    @Test func filenameAndDifferentBodyIsACaption() throws {
        let caption = try #require(MedienUnterschrift.erkenne(filename: "IMG_1234.jpg",
                                                             body: "Treffen wir uns morgen?"))
        #expect(caption.text == "Treffen wir uns morgen?")
        #expect(caption.formatiert == nil)
    }

    @Test func withoutFilenameTheBodyIsTheFileName() {
        #expect(MedienUnterschrift.erkenne(filename: "", body: "IMG_1234.jpg") == nil)
        #expect(MedienUnterschrift.erkenne(filename: "   ", body: "IMG_1234.jpg") == nil)
    }

    @Test func bodyEqualToFilenameIsNoCaption() {
        #expect(MedienUnterschrift.erkenne(filename: "urlaub.png", body: "urlaub.png") == nil)
        #expect(MedienUnterschrift.erkenne(filename: "urlaub.png", body: " urlaub.png ") == nil)
    }

    @Test func anEmptyBodyIsNoCaption() {
        #expect(MedienUnterschrift.erkenne(filename: "urlaub.png", body: "") == nil)
        #expect(MedienUnterschrift.erkenne(filename: "urlaub.png", body: "  \n ") == nil)
    }

    @Test func formattedBodyBelongsToARealCaption() throws {
        let html = "<b>Fett</b> und <a href=\"https://example.invalid\">Link</a>"
        let caption = try #require(MedienUnterschrift.erkenne(
            filename: "bild.png", body: "Fett und Link", formatiert: html, istHTML: true))
        #expect(caption.formatiert == html)

        let ohne = try #require(MedienUnterschrift.erkenne(
            filename: "bild.png", body: "Fett und Link", formatiert: html, istHTML: false))
        #expect(ohne.formatiert == nil)
    }

    @Test func anImagePreviewUsesTheCaption() {
        #expect(SDKMapping.preview(.image("bild.png"), body: "bild.png", caption: "Ein See")
                == "📷 Ein See")
        #expect(SDKMapping.preview(.image("bild.png"), body: "bild.png") == "📷 Bild")
    }

    @Test func aVideoPreviewUsesTheCaption() {
        #expect(SDKMapping.preview(.video("clip.mp4"), body: "clip.mp4", caption: "Der Clip")
                == "🎬 Der Clip")
        #expect(SDKMapping.preview(.video("clip.mp4"), body: "clip.mp4") == "🎬 Video")
    }

    @Test func aFilePreviewUsesTheCaptionNotTheFileName() {
        #expect(SDKMapping.preview(.file("rechnung.pdf"), body: "rechnung.pdf", caption: "Rechnung Mai")
                == "📎 Rechnung Mai")
        #expect(SDKMapping.preview(.file("rechnung.pdf"), body: "rechnung.pdf") == "📎 rechnung.pdf")
    }

    @Test func sendingTrimsTheCaptionAndTreatsEmptyAsNone() {
        #expect(ConversationModel.captionText("  Hallo\n") == "Hallo")
        #expect(ConversationModel.captionText("   ") == nil)
        #expect(ConversationModel.captionText(nil) == nil)
    }

    @Test func aMultiFileCaptionGoesOnTheLastFileOnly() {
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 3, "Abend") == nil)
        #expect(AnhangSenden.unterschrift(fuer: 1, von: 3, "Abend") == nil)
        #expect(AnhangSenden.unterschrift(fuer: 2, von: 3, "Abend") == "Abend")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, "Abend") == "Abend")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 0, "Abend") == "Abend")
    }

    @Test func theFileNameFallsBackToTheBodyOnlyWhenFilenameIsMissing() {
        #expect(MedienUnterschrift.dateiname(filename: "", body: "Bericht Müller.pdf", platzhalter: "anhang")
                == "Bericht Müller.pdf")
        #expect(MedienUnterschrift.dateiname(filename: "echt.pdf", body: "Unterschrift", platzhalter: "anhang")
                == "echt.pdf")
        #expect(MedienUnterschrift.dateiname(filename: "", body: "", platzhalter: "anhang") == "anhang")
    }

    @Test func aChatMessageCarriesTheCaptionSeparatelyFromTheFileName() {
        let message = ChatMessage(id: "1", eventID: "$1", senderID: "@a:hs", senderName: "A",
                                  body: "Das ist die Unterschrift", kind: .image("foto.jpg"),
                                  timestamp: Date(), isOwn: false, caption: "Das ist die Unterschrift")
        #expect(message.caption == "Das ist die Unterschrift")
        if case .image(let name) = message.kind { #expect(name == "foto.jpg") }
    }

    @Test func onlyOneFileGetsTheCaption() {
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, "Hallo") == "Hallo")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 2, "Hallo") == nil)
        #expect(AnhangSenden.unterschrift(fuer: 1, von: 2, "Hallo") == "Hallo")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, "   ") == nil)
    }

    @Test func thePreviewCleansTheCaption() {
        #expect(SDKMapping.preview(.image("bild.png"), body: "bild.png",
                                    caption: "Hallo\n<cta_url>") == "📷 Hallo")
        #expect(SDKMapping.preview(.file("bericht.pdf"), body: "bericht.pdf",
                                    caption: "Rechnung\n<cta_url>") == "📎 Rechnung")
    }

    @Test func fiMauGifIsReadFromContentInfo() {
        let json = #"{"content":{"info":{"fi.mau.gif":true,"mimetype":"video/mp4"}}}"#
        #expect(SDKMapping.videoGIFFlag(in: json))
    }

    @Test func fiMauLoopNeedsAnMp4Video() {
        #expect(SDKMapping.videoGIFFlag(in: #"{"content":{"info":{"fi.mau.loop":true,"mimetype":"video/mp4"}}}"#))
        #expect(!SDKMapping.videoGIFFlag(in: #"{"content":{"info":{"fi.mau.loop":true,"mimetype":"image/gif"}}}"#))
    }

    @Test func theRootInfoPathIsStillAccepted() {
        #expect(SDKMapping.videoGIFFlag(in: #"{"info":{"fi.mau.gif":true,"mimetype":"video/mp4"}}"#))
        #expect(!SDKMapping.videoGIFFlag(in: #"{"content":{"info":{"mimetype":"video/mp4"}}}"#))
    }
}
