import AVFoundation
import Foundation
import ImageIO
import MNCore
import MatrixRustSDK
import Testing
import UniformTypeIdentifiers
@testable import MNMatrix

/// The send path proves through its port that a video event carries a real Matrix thumbnail: JPEG bytes in the
/// upload source and matching `thumbnail_info`, not just a bare film.
@Suite struct VideoSendeTests {
    /// A real, small H.264 film written by AVAssetWriter — no fixture file, no invented base64 blob.
    private func film() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sende-\(UUID().uuidString).mp4")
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
            while !eingang.isReadyForMoreMediaData { usleep(2000) } // warte-ok: AVAssetWriter wartet auf seinen Encoder, keine Test-Wartezeit auf ein Produkt.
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

    private func parameter() -> UploadParameters {
        UploadParameters(source: .file(filename: "/tmp/lab.mp4"), caption: nil, formattedCaption: nil,
                         mentions: nil, inReplyTo: nil)
    }

    private func bildMasse(_ daten: Data) -> (Int?, Int?) {
        guard let src = CGImageSourceCreateWithData(daten as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (nil, nil) }
        return (props[kCGImagePropertyPixelWidth] as? Int, props[kCGImagePropertyPixelHeight] as? Int)
    }

    @Test func aSentVideoCarriesAThumbnail() async throws {
        let datei = try film()
        defer { try? FileManager.default.removeItem(at: datei) }
        let typ = try #require(UTType(filenameExtension: "mp4"))
        let groesse = (try? datei.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init)

        let gesehen = Gesehen()
        try await ConversationModel.videoSchritt(params: parameter(), url: datei, type: typ, size: groesse) { _, quelle, info in
            await gesehen.merke(quelle: quelle, info: info)
        }

        let ergebnis = await gesehen.wert
        let quelle = try #require(ergebnis.quelle)
        guard case .data(let bytes, let name) = quelle else {
            Issue.record("the thumbnail must be uploaded as its own bytes")
            return
        }
        #expect(name.hasSuffix(".jpg"))
        #expect(!bytes.isEmpty)
        // JPEG magic.
        #expect(bytes.prefix(2) == Data([0xFF, 0xD8]))

        let (breite, hoehe) = bildMasse(bytes)
        #expect(breite != nil && hoehe != nil)
        #expect((breite ?? 0) <= 640 && (hoehe ?? 0) <= 640)
        #expect(breite == 320 && hoehe == 180)

        let thumb = try #require(ergebnis.info.thumbnailInfo)
        #expect(thumb.mimetype == "image/jpeg")
        #expect(thumb.size == UInt64(bytes.count))
        #expect(Int(thumb.width ?? 0) == breite)
        #expect(Int(thumb.height ?? 0) == hoehe)
        // The film's own data stays intact next to the preview.
        #expect(ergebnis.info.width == 320)
        #expect(ergebnis.info.height == 180)
        #expect(ergebnis.info.mimetype?.hasPrefix("video/") == true)
        #expect(ergebnis.info.duration != nil)
    }

    /// A still that cannot be made must never block the film: the port still runs, without a thumbnail.
    @Test func aBrokenStillSendsTheFilmWithoutPreview() async throws {
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent("mn-kein-film-\(UUID().uuidString).mp4")
        try Data(repeating: 1, count: 2048).write(to: datei)
        defer { try? FileManager.default.removeItem(at: datei) }
        let typ = try #require(UTType(filenameExtension: "mp4"))

        let gesehen = Gesehen()
        try await ConversationModel.videoSchritt(params: parameter(), url: datei, type: typ, size: 2048) { _, quelle, info in
            await gesehen.merke(quelle: quelle, info: info)
        }
        let ergebnis = await gesehen.wert
        #expect(ergebnis.quelle == nil)
        #expect(ergebnis.info.thumbnailInfo == nil)
    }

    private actor Gesehen {
        struct Ergebnis {
            let quelle: UploadSource?
            let info: VideoInfo
        }

        private(set) var wert = Ergebnis(
            quelle: nil,
            info: VideoInfo(duration: nil, height: nil, width: nil, mimetype: nil, size: nil,
                            thumbnailInfo: nil, thumbnailSource: nil, blurhash: nil))

        func merke(quelle: UploadSource?, info: VideoInfo) {
            wert = Ergebnis(quelle: quelle, info: info)
        }
    }
}
