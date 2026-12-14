import Foundation
import ImageIO
import UniformTypeIdentifiers

extension CockpitImagePart {
    /// The rule of `safe` in pling_sessions.py, checked before sending: there a refusal would cost picture and text.
    static func captionAllowed(_ caption: String) -> Bool {
        caption.unicodeScalars.count <= 590 && caption.range(
            of: #"https?://|/Users/|/Volumes/|bearer |password=|secret=|token=|sk-\w{8}|[a-z0-9_-]{36,}"#,
            options: [.regularExpression, .caseInsensitive]) == nil
    }
}

extension CockpitRequestRecord {
    var isImageNote: Bool {
        intent == .note && target?.imageSHA256 != nil
    }
}

extension CockpitEngine {
    /// Reassembles only fragments that follow a fresh, accepted v2 image note in this process lifetime.
    /// The resulting bytes exist only for this call and are never put into the Cockpit store or an outbound event.
    func handleImagePart(_ part: CockpitImagePart, senderDeviceID: String) async -> [CockpitOutbound] {
        guard let record = await store.load().requests[part.requestID], record.stage == .accepted,
              record.isImageNote, let target = record.target, let digest = target.imageSHA256,
              record.conversation.kind == .session, target.binding?.isEmpty == false,
              imageOrders.contains(part.requestID), now().timeIntervalSince(record.sentAt) < CockpitImagePart.maximumAge
        else { return [] }

        switch imageBuffer.append(part, from: senderDeviceID, expectedSHA256: digest, now: now()) {
        case .pending:
            return []
        case .rejected:
            imageOrders.remove(part.requestID)
            return [await finish(part.requestID, .failed, "Bild ist ungültig oder unvollständig. Bitte neu senden.")]
        case .complete(let jpeg):
            imageHandoffs.insert(part.requestID)
            defer { imageHandoffs.remove(part.requestID) }
            imageOrders.remove(part.requestID)
            guard isTerminalJPEG(jpeg) else {
                return [await finish(part.requestID, .failed, "Bild ist ungültig oder zu groß. Bitte neu senden.")]
            }
            return await terminalImageDelivery(record, imageJPEG: jpeg)
        }
    }

    private func isTerminalJPEG(_ data: Data) -> Bool {
        guard data.count <= CockpitImagePart.maximumImageBytes, data.count >= 4,
              Data(data.prefix(2)) == Data([0xFF, 0xD8]), Data(data.suffix(2)) == Data([0xFF, 0xD9]),
              let source = CGImageSourceCreateWithData(data as CFData,
                                                        [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .jpeg) == true,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= 2_048,
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil
        else { return false }
        return true
    }
}
