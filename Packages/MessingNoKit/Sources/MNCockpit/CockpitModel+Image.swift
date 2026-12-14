import CryptoKit
import Foundation

extension CockpitModel {
    /// Sends a bounded JPEG only to the exact current Codex run. The V2 order opens the short-lived receiver buffer;
    /// parts are deliberately not mirrored or persisted.
    @discardableResult
    public func sendImage(_ jpeg: Data, text: String, to recipient: CockpitRecipient) async -> Bool {
        guard isCurrentCodexRecipient(recipient) else {
            imageError("Die Codex-Session hat sich geändert. Bitte erneut auswählen.")
            return false
        }
        guard !jpeg.isEmpty, jpeg.count <= CockpitImagePart.maximumImageBytes else {
            imageError("Das Bild ist zu groß.")
            return false
        }
        let caption = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CockpitImagePart.captionAllowed(caption) else {
            imageError("Text zum Bild: höchstens 590 Zeichen, ohne Links, Dateipfade und Zugangsdaten.")
            return false
        }
        guard let (sender, sentAt) = imageTransport() else { return false }

        let requestID = UUID().uuidString.lowercased()
        let count = (jpeg.count + CockpitImagePart.maximumPartBytes - 1) / CockpitImagePart.maximumPartBytes
        let digest = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
        let destination = CockpitConversationID.session(recipient.id)
        let event = CockpitOrderEvent(v: 2, requestID: requestID, conversation: destination, intent: .note,
                                      text: caption.isEmpty ? "Bild" : "[Bild] \(caption)",
                                      target: .init(binding: recipient.run, imageSHA256: digest), sentAt: sentAt)
        guard event.validated(now: sentAt) == nil else {
            imageError(CockpitRejection.tooLong.text)
            return false
        }

        do {
            guard isCurrentCodexRecipient(recipient) else {
                imageError("Die Codex-Session hat sich geändert. Bitte erneut auswählen.")
                return false
            }
            try await sender.send(eventType: CockpitEventType.order, body: CockpitCoding.string(event), relatesTo: nil)
            for index in 0..<count {
                guard isCurrentCodexRecipient(recipient) else {
                    imageError("Die Codex-Session hat sich geändert. Bitte erneut auswählen.")
                    return false
                }
                // The service ignores late parts; reporting success here would lose picture and text.
                guard now().timeIntervalSince(sentAt) < CockpitImagePart.maximumAge else {
                    imageError("Das Senden hat zu lange gedauert. Bitte das Bild erneut senden.")
                    return false
                }
                let start = index * CockpitImagePart.maximumPartBytes
                let end = min(start + CockpitImagePart.maximumPartBytes, jpeg.count)
                let part = CockpitImagePart(requestID: requestID, index: index, count: count,
                                            bytes: jpeg.subdata(in: start..<end), sentAt: sentAt)
                try await sender.send(eventType: CockpitEventType.imagePart, body: CockpitCoding.string(part), relatesTo: nil)
            }
        } catch {
            imageError("Bild senden fehlgeschlagen: \(error.localizedDescription)")
            return false
        }

        if drafts[destination.rawValue] == text { drafts[destination.rawValue] = "" }
        imageError(nil)
        return true
    }

    private func isCurrentCodexRecipient(_ recipient: CockpitRecipient) -> Bool {
        selectedRecipient == recipient && selectedRecipientIsCurrent && recipient.provider == "Codex"
            && recipients.contains { $0.id == recipient.id && $0.run == recipient.run }
    }
}
