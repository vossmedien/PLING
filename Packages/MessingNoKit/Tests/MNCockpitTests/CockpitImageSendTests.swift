import CryptoKit
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

@Suite("Cockpit-Bildversand")
struct CockpitImageSendTests {
    @MainActor
    private final class InterruptingSender: CockpitSender {
        var sent: [(type: String, body: String, relatesTo: String?)] = []

        func send(eventType: String, body: String, relatesTo: String?) async throws {
            sent.append((eventType, body, relatesTo))
            if eventType == CockpitEventType.imagePart { throw ImageFailure.interrupted }
        }
    }

    private enum ImageFailure: LocalizedError { case interrupted
        var errorDescription: String? { "Bildtransport unterbrochen." }
    }

    @MainActor
    @Test("Eine V2-Notiz öffnet den begrenzten Bildversand an den aktuellen Codex-Lauf")
    func sendsPartsThenBoundV2Note() async throws {
        let model = await CockpitDemo.model()
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let recipient = try #require(model.recipients.first { $0.provider == "Codex" })
        let conversation = CockpitConversationID.session(recipient.id)
        let jpeg = Data(repeating: 0x7f, count: CockpitImagePart.maximumPartBytes + 1)
        model.drafts[conversation.rawValue] = "Bitte prüfen"
        model.selectRecipient(recipient)

        #expect(await model.sendImage(jpeg, text: "Bitte prüfen", to: recipient))
        #expect(sender.sent.map(\.type) == [CockpitEventType.order, CockpitEventType.imagePart, CockpitEventType.imagePart])
        let note = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(sender.sent[0].body.utf8))
        let first = try CockpitCoding.decoder().decode(CockpitImagePart.self, from: Data(sender.sent[1].body.utf8))
        let second = try CockpitCoding.decoder().decode(CockpitImagePart.self, from: Data(sender.sent[2].body.utf8))
        #expect([first, second].map(\.requestID) == [note.requestID, note.requestID])
        #expect(first.index == 0)
        #expect(second.index == 1)
        #expect(first.count == 2)
        #expect(second.count == 2)
        #expect(note.v == 2)
        #expect(note.conversation == conversation)
        #expect(note.target?.binding == recipient.run)
        #expect(note.target?.imageSHA256 == SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined())
        #expect(note.text == "[Bild] Bitte prüfen")
        #expect(model.drafts[conversation.rawValue] == "")
        #expect(model.request(note.requestID) == nil)
    }

    @MainActor
    @Test("Ein Text, den der Mac ablehnen würde, wird vor dem Versand benannt und bleibt stehen",
          arguments: [String(repeating: "a b ", count: 148), "Siehe https://beispiel.invalid", "Liegt in /Users/labor/Bild"])
    func refusesCaptionBeforeSending(text: String) async throws {
        let model = await CockpitDemo.model()
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let recipient = try #require(model.recipients.first { $0.provider == "Codex" })
        model.selectRecipient(recipient)
        model.drafts[CockpitConversationID.session(recipient.id).rawValue] = text
        #expect(!(await model.sendImage(Data([0xff]), text: text, to: recipient)))
        #expect(sender.sent.isEmpty)
        #expect(model.error?.contains("Text zum Bild") == true)
        #expect(model.drafts[CockpitConversationID.session(recipient.id).rawValue] == text)
    }

    @MainActor
    @Test("Ein abgelehntes Bild bietet kein erneutes Senden ohne Bilddaten an, eine abgelehnte Notiz schon")
    func refusedPictureOffersNoRetry() async {
        let model = await CockpitDemo.model()
        func refused(_ target: CockpitTarget) -> CockpitRequestRecord {
            CockpitRequestRecord(requestID: UUID().uuidString.lowercased(), conversation: .session(CockpitDemo.exportSession),
                                 intent: .note, text: "[Bild] Bitte prüfen", target: target, stage: .failed,
                                 sentAt: Date(), now: Date())
        }
        #expect(model.kannErneutSenden(refused(.init(binding: "labor"))))
        #expect(!model.kannErneutSenden(refused(.init(binding: "labor", imageSHA256: String(repeating: "a", count: 64)))))
    }

    @MainActor
    @Test("Nicht aktuelles oder nicht-Codex-Ziel sendet kein Bild und behält den Entwurf")
    func rejectsOtherOrRestartedRecipient() async throws {
        let model = await CockpitDemo.model()
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let recipient = try #require(model.recipients.first { $0.provider == "Codex" })
        let stale = CockpitRecipient(id: recipient.id, project: recipient.project, provider: recipient.provider,
                                     status: recipient.status, run: recipient.run + "-neu")
        let claude = try #require(model.recipients.first { $0.provider == "Claude" })
        let conversation = CockpitConversationID.session(recipient.id)
        model.drafts[conversation.rawValue] = "Bitte prüfen"

        model.selectRecipient(claude)
        #expect(!(await model.sendImage(Data([0xff]), text: "Bitte prüfen", to: claude)))
        model.selectRecipient(recipient)
        #expect(!(await model.sendImage(Data([0xff]), text: "Bitte prüfen", to: stale)))
        #expect(sender.sent.isEmpty)
        #expect(model.drafts[conversation.rawValue] == "Bitte prüfen")
        #expect(model.error == "Die Codex-Session hat sich geändert. Bitte erneut auswählen.")
    }

    @MainActor
    @Test("Ein Teilabbruch behält Entwurf und fordert keine Textwiederholung an")
    func interruptedPartsKeepDraftWithoutRetry() async throws {
        let model = await CockpitDemo.model()
        let sender = InterruptingSender()
        model.attachSender(sender)
        let recipient = try #require(model.recipients.first { $0.provider == "Codex" })
        let conversation = CockpitConversationID.session(recipient.id)
        model.selectRecipient(recipient)
        model.drafts[conversation.rawValue] = "Bitte prüfen"

        #expect(!(await model.sendImage(Data(repeating: 0x7f, count: 20_001), text: "Bitte prüfen", to: recipient)))
        #expect(sender.sent.map(\.type) == [CockpitEventType.order, CockpitEventType.imagePart])
        #expect(model.drafts[conversation.rawValue] == "Bitte prüfen")
        #expect(model.error == "Bild senden fehlgeschlagen: Bildtransport unterbrochen.")
    }
}
