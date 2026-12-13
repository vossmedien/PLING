import Foundation

struct IMChat: Identifiable, Hashable {
    let id: Int64
    let name: String
    let preview: String
    let last: Date?
    let isGroup: Bool
    /// Lowercased name + preview, built once per chat: search no longer lowercases every row
    /// on every keystroke.
    let searchText: String

    nonisolated init(id: Int64, name: String, preview: String, last: Date?, isGroup: Bool) {
        self.id = id
        self.name = name
        self.preview = preview
        self.last = last
        self.isGroup = isGroup
        self.searchText = (name + " " + preview).lowercased()
    }
}

struct IMMessage: Identifiable, Hashable {
    let id: Int64
    let text: String
    let fromMe: Bool
    let sender: String
    let date: Date
    /// Media-only messages have no text; the timeline labels them as attachments instead of
    /// drawing an empty bubble.
    let attachmentCount: Int

    nonisolated init(id: Int64, text: String, fromMe: Bool, sender: String, date: Date, attachmentCount: Int = 0) {
        self.id = id
        self.text = text
        self.fromMe = fromMe
        self.sender = sender
        self.date = date
        self.attachmentCount = attachmentCount
    }
}

/// Keep the shared inbox types. This edition has no reader for the system Messages database.
@MainActor
@Observable
final class NativeMessagesModel {
    let chats: [IMChat] = []
    let timelineRows: [IMTimelineRow] = []
    let loadedChat: Int64? = nil
    let error: String? = "Diese Ausgabe greift nicht auf Apple-Nachrichten zu."
    var selected: Int64?

    func chat(id: Int64) -> IMChat? { chats.first { $0.id == id } }
}
