import AVFoundation
import CoreGraphics
import Foundation
import Testing
import MNCore
import MNTestSupport
@testable import MNMatrix

/// The review's findings as their own tests: a still that cannot be produced is remembered, chat and album share one
/// load per event, the sender sees its own still while the upload runs, and `videoStandbild` itself keeps the size
/// limit, the cancel rule and the cache hit. Invented films and rows only, no server, no account.
@Suite @MainActor struct VideoVorschauNachtragTests {
    // MARK: - Invented data

    /// A real, small H.264 film written by AVAssetWriter — no fixture, no invented base64 blob.
    private func film() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-vorschau-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let eingang = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        eingang.expectsMediaDataInRealTime = false
        let anpasser = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: eingang,
                                                           sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(eingang)
        guard writer.startWriting() else { throw MedienFehler.schreiben }
        writer.startSession(atSourceTime: .zero)
        for bild in 0..<12 {
            while !eingang.isReadyForMoreMediaData { usleep(2000) } // warte-ok: AVAssetWriter wartet auf seinen Encoder.
            var puffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, anpasser.pixelBufferPool!, &puffer)
            guard let puffer else { continue }
            CVPixelBufferLockBaseAddress(puffer, [])
            if let basis = CVPixelBufferGetBaseAddress(puffer) {
                memset(basis, Int32(bild * 20 % 255), CVPixelBufferGetBytesPerRow(puffer) * 180)
            }
            CVPixelBufferUnlockBaseAddress(puffer, [])
            anpasser.append(puffer, withPresentationTime: CMTime(value: CMTimeValue(bild), timescale: 12))
        }
        eingang.markAsFinished()
        let fertig = DispatchSemaphore(value: 0)
        writer.finishWriting { fertig.signal() }
        fertig.wait()
        return url
    }

    private func ordner() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-vorschau-cache-\(UUID().uuidString)")
    }

    private func chat(with rows: [TimelineRow] = []) -> ConversationModel {
        ConversationModel(labRoomID: "!video-nachtrag:labor", summary: nil, rows: rows,
                          ausgang: Sendeausgang(ordner: FileManager.default.temporaryDirectory
                              .appendingPathComponent("mn-vorschau-ausgang-\(UUID().uuidString)")))
    }

    private func video(_ id: String, transaktion: String? = nil, sendState: SendState = .sent,
                       mediaSize: Int64? = nil) -> ChatMessage {
        ChatMessage(id: id, eventID: id, transactionID: transaktion, senderID: "@me:labor", senderName: "Du",
                    body: "", kind: .video("\(id).mp4"), timestamp: Date(), isOwn: true, sendState: sendState,
                    mediaSize: mediaSize, mediaMime: "video/mp4",
                    bildGroesse: CGSize(width: 640, height: 360), videoDuration: 4)
    }

    private actor Zaehler {
        private(set) var aufrufe = 0
        func zaehle() { aufrufe += 1 }
    }

    /// A load that waits for the test to let it finish; no fixed time in the test.
    private actor Tor {
        private var offen = false
        private var warte: [CheckedContinuation<Void, Never>] = []
        func oeffne() {
            offen = true
            for fortsetzung in warte { fortsetzung.resume() }
            warte = []
        }
        func warteBis() async {
            guard !offen else { return }
            await withCheckedContinuation { warte.append($0) }
        }
    }

    /// Set once the injected load has really started, so the test can start the second row afterwards.
    private actor Start {
        private(set) var gestartet = false
        func setze() { gestartet = true }
    }

    // MARK: - Befund 1: a still that cannot be made is remembered

    @Test func aStillThatCannotBeMadeIsNotFetchedAgain() async {
        let model = chat()
        model.standbildCache = MedienCache(ordner: ordner())
        let zaehler = Zaehler()
        model.standbildErzeuger = { _ in
            await zaehler.zaehle()
            return nil
        }
        let nachricht = video("v-ohne-standbild")

        #expect(await model.videoStandbild(fuer: nachricht) == nil)
        #expect(await model.videoStandbild(fuer: nachricht) == nil)
        // A row that becomes visible again must not fetch the film again after a failure.
        #expect(await zaehler.aufrufe == 1)
    }

    // MARK: - Befund 2: chat and album share one load per event

    @Test func chatAndAlbumShareOneLoadPerEvent() async {
        let model = chat()
        model.standbildCache = MedienCache(ordner: ordner())
        let zaehler = Zaehler()
        let start = Start()
        let tor = Tor()
        let bild = Data([0xFF, 0xD8, 0x11, 0x22])
        model.standbildErzeuger = { _ in
            await zaehler.zaehle()
            await start.setze()
            await tor.warteBis()
            return bild
        }
        let nachricht = video("v-geteilt")

        let ersteZeile = Task { await model.videoStandbild(fuer: nachricht) }
        #expect(await Warten.bis { await start.gestartet })
        let albumKachel = Task { await model.videoStandbild(fuer: nachricht) }
        // Both rows now wait on the same run before anything is released.
        #expect(await Warten.bis { await model.standbildLaeufe.wartende(fuer: "v-geteilt") == 2 })
        await tor.oeffne()

        #expect(await ersteZeile.value == bild)
        #expect(await albumKachel.value == bild)
        #expect(await zaehler.aufrufe == 1)
    }

    // MARK: - Befund 3: the sender sees its own still while the upload runs

    @Test func theSendersOwnSendingVideoShowsItsLocalStill() async throws {
        let datei = try film()
        defer { try? FileManager.default.removeItem(at: datei) }
        let nachricht = ChatMessage(id: "echo-eigen", eventID: nil, transactionID: "tx-eigen", senderID: "@me:labor",
                                    senderName: "Du", body: "", kind: .video("eigen.mp4"), timestamp: Date(),
                                    isOwn: true, sendState: .sending, mediaMime: "video/mp4",
                                    bildGroesse: CGSize(width: 320, height: 180), videoDuration: 1)
        let model = chat(with: [.message(nachricht)])
        model.standbildCache = MedienCache(ordner: ordner())

        // The outbox copy of the running send, exactly where the sender's own row finds it.
        model.ausgang.anlegen(url: datei, roomID: "!video-nachtrag:labor", art: .video)
        let eintrag = try #require(model.ausgang.eintraege.first)
        model.ausgang.transaktion(eintrag.id, "tx-eigen")
        let kopie = try #require(model.ausgang.datei(eintrag.id))
        try FileManager.default.createDirectory(at: kopie.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: datei, to: kopie)

        let daten = await model.videoVorschauBild(fuer: nachricht)
        let bytes = try #require(daten, "the sender must see its own still, not „Keine Vorschau“")
        #expect(bytes.prefix(2) == Data([0xFF, 0xD8]))
    }

    // MARK: - Befund 4: videoStandbild keeps its own rules

    @Test func aFilmOverTheLimitIsNotFetchedForItsStill() async {
        let model = chat()
        model.standbildCache = MedienCache(ordner: ordner())
        let zaehler = Zaehler()
        model.standbildErzeuger = { _ in
            await zaehler.zaehle()
            return Data([1])
        }
        let zuGross = video("v-zu-gross", mediaSize: VideoBild.maxVorschauBytes + 1)

        #expect(await model.videoStandbild(fuer: zuGross) == nil)
        #expect(await zaehler.aufrufe == 0)
    }

    @Test func aStillInTheCacheNeedsNoDownload() async throws {
        let cache = MedienCache(ordner: ordner())
        try await cache.speichereStandbild(Data([9, 8, 7]), fuer: "v-im-cache")
        let model = chat()
        model.standbildCache = cache
        let zaehler = Zaehler()
        model.standbildErzeuger = { _ in
            await zaehler.zaehle()
            return Data([1])
        }

        #expect(await model.videoStandbild(fuer: video("v-im-cache")) == Data([9, 8, 7]))
        #expect(await zaehler.aufrufe == 0)
    }

    @Test func aCancelledStillIsNotKept() async {
        let cache = MedienCache(ordner: ordner())
        let model = chat()
        model.standbildCache = cache
        let zaehler = Zaehler()
        model.standbildErzeuger = { _ in
            await zaehler.zaehle()
            // Stands for the download/extraction that runs until the row is gone.
            await Warten.bisAbbruch()
            return Data([4, 4, 4])
        }
        let nachricht = video("v-abbruch")

        let aufgabe = Task { await model.videoStandbild(fuer: nachricht) }
        #expect(await Warten.bis { await zaehler.aufrufe == 1 })
        aufgabe.cancel()
        _ = await aufgabe.value

        #expect(await cache.standbild(fuer: "v-abbruch") == nil)
    }
}
