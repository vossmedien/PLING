import Foundation
import MatrixRustSDK
import MNCore

extension ConversationModel {
    /// Carries out a bot button's action (`BotKnoepfe.aktion`). Links and copy text stay on the device; the caller
    /// opens or copies them, so this returns them. `true` when a message went out or nothing had to be sent.
    @discardableResult
    public func botKnopfGetippt(_ knopf: BotKnopf, in nachricht: ChatMessage) async -> Bool {
        guard let tastatur = nachricht.botTastatur else { return false }
        switch BotKnoepfe.aktion(knopf, tastatur: tastatur, eventID: nachricht.eventID) {
        case .nummerAntworten(let nummer, let eventID):
            return await sendeRoh(BotKnopfDruck.inhalt(nummer: nummer, text: knopf.text, aufEvent: eventID))
        case .textSenden(let text):
            // Plain body only: the composer's Markdown would turn `*Premium*` into formatting, and bots compare
            // the button text exactly.
            return await sendeRoh(["msgtype": "m.text", "body": text])
        case .oeffnen, .kopieren, .keine:
            return true
        }
    }

    private func sendeRoh(_ inhalt: [String: Any]) async -> Bool {
        guard let room else {
            errorMessage = BotKnopfText.wert("botknopf.fehler.senden")
            return false
        }
        guard let data = try? JSONSerialization.data(withJSONObject: inhalt, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return false }
        do {
            _ = try await room.sendRaw(eventType: "m.room.message", content: json)
            return true
        } catch {
            errorMessage = BotKnopfText.wert("botknopf.fehler.senden")
            return false
        }
    }
}
