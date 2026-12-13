import Foundation
import MatrixRustSDK

/// "Notizen": a chat with oneself (user 26.11.2026). One encrypted room on the own homeserver with no other member,
/// so notes, links and files move between Mac and iPhone like any message. The room id lives in the account's data,
/// so every device opens the same room and none creates a second one. Kept apart from `InboxModel.swift`.
extension InboxModel {
    static let notizenEventType = "org.example.pling.source.notizen"

    /// Opens the notes chat, creating it once per account. False when no room could be opened.
    @discardableResult
    public func oeffneNotizen() async -> Bool {
        guard let roomID = await notizRaum() else { return false }
        selectRoom(id: roomID)
        return true
    }

    /// The notes room's id, created on first use. Nil (with `errorMessage`) when signed out or the server refused.
    public func notizRaum() async -> String? {
        guard let client = matrixClient else {
            errorMessage = "Notizen sind erst nach der Anmeldung da."
            return nil
        }
        if let roomID = Self.notizRaum(aus: try? await client.accountData(eventType: Self.notizenEventType)),
           istBeigetreten(roomID) {
            return roomID
        }
        do {
            let roomID = try await client.createRoom(request: CreateRoomParameters(
                name: "Notizen", topic: "Nachrichten an dich selbst", isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat, invite: []))
            try await client.setAccountData(eventType: Self.notizenEventType, content: Self.notizInhalt(roomID))
            markRoomCreated(roomID)
            // Pinned, so the notes stay at the top of the list on every device (the tag syncs via the server).
            try? await client.getRoom(roomId: roomID)?.setIsFavourite(isFavourite: true, tagOrder: nil)
            return roomID
        } catch {
            errorMessage = "Notizen-Chat konnte nicht angelegt werden."
            return nil
        }
    }

    nonisolated static func notizInhalt(_ roomID: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["room_id": roomID])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func notizRaum(aus inhalt: String?) -> String? {
        guard let data = inhalt?.data(using: .utf8),
              let objekt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roomID = objekt["room_id"] as? String, !roomID.isEmpty else { return nil }
        return roomID
    }
}
