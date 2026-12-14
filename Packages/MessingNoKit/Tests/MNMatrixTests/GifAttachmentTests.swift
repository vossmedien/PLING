import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MNMatrix

/// The GIF picker and a GIF dropped from the Finder take the same path: an animated m.image.
@Suite struct GifAttachmentTests {
    @Test @MainActor func aGifIsSentAsAnAnimatedImage() {
        #expect(ConversationModel.isAnimatedImage(.gif, pathExtension: "gif"))
        #expect(ConversationModel.isAnimatedImage(.gif, pathExtension: "GIF"))
        #expect(ConversationModel.isAnimatedImage(.gif, pathExtension: ""))
    }

    @Test @MainActor func otherImagesStayStill() {
        #expect(!ConversationModel.isAnimatedImage(.png, pathExtension: "png"))
        #expect(!ConversationModel.isAnimatedImage(.jpeg, pathExtension: "jpg"))
        #expect(!ConversationModel.isAnimatedImage(.heic, pathExtension: "heic"))
    }

    /// The picker downloads a GIF as this file; the send path uses the extension as the second signal.
    @Test @MainActor func thePickerFileNameIsRecognised() {
        #expect(ConversationModel.isAnimatedImage(.gif, pathExtension: "Gif"))
    }

    /// This is the exact metadata handed to `sendImage`; the test proves the animated flag for a real GIF file.
    @Test @MainActor func theImageEventMarksAGifAsAnimated() throws {
        let url = try animatedGIF()
        defer { try? FileManager.default.removeItem(at: url) }
        let info = ConversationModel.imageInfo(for: url, type: .gif, size: 1234)
        #expect(info.isAnimated == true)
        #expect(info.mimetype == "image/gif")
        #expect(info.size == 1234)
        #expect(info.width == 2)
        #expect(info.height == 2)
    }

    @Test @MainActor func aPNGEventIsNotAnimated() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-bild-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let info = ConversationModel.imageInfo(for: url, type: .png, size: 99)
        #expect(info.isAnimated == false)
        #expect(info.mimetype == "image/png")
    }

    private func animatedGIF() throws -> URL {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for frame in 0 ..< 2 {
            let image = try #require(pixel(red: frame == 0 ? 1 : 0))
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-gif-\(UUID().uuidString).gif")
        try (data as Data).write(to: url)
        return url
    }

    private func pixel(red: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: red, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()
    }
}
