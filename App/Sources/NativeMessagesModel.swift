import Foundation
import SQLite3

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

/// Shared state for Apple's Messages database so the inbox and the chat view use the same list.
@MainActor
@Observable
final class NativeMessagesModel {
    private(set) var chats: [IMChat] = []
    private(set) var timelineRows: [IMTimelineRow] = []
    /// The chat `timelineRows` belongs to; a view of another chat must not show them.
    private(set) var loadedChat: Int64?
    private(set) var error: String?
    private(set) var loading = false
    var selected: Int64?

    private var chatsByID: [Int64: IMChat] = [:]
    @ObservationIgnored private var leseAuftrag = 0

    /// The list is reloaded often; the detail view looks a chat up on every body pass.
    func chat(id: Int64) -> IMChat? { chatsByID[id] }

    func loadChats() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try IMDatabase.chats() }.value
            if loaded != chats {
                chatsByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
                chats = loaded
            }
            if error != nil { error = nil }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Kein Zugriff auf die Nachrichten-Datenbank."
        }
    }

    func loadMessages(for chatID: Int64) async {
        guard !Task.isCancelled else { return }
        selected = chatID
        leseAuftrag &+= 1
        let auftrag = leseAuftrag
        let rows = await Task.detached(priority: .userInitiated) {
            IMTimelineRow.rows(for: (try? IMDatabase.messages(chatID: chatID)) ?? [])
        }.value
        // Returning to the same chat or activating the app can start a newer read of that ID.
        guard auftrag == leseAuftrag, selected == chatID, !Task.isCancelled else { return }
        timelineRows = rows
        loadedChat = chatID
    }
}

enum IMDatabase {
    struct AccessError: LocalizedError {
        let errorDescription: String?
    }

    nonisolated private static var path: String {
        #if DEBUG
        // Test hook: point the read-only reader at a copy (e.g. when the candidate binary has not
        // been granted Full Disk Access yet). Release builds always read the live database.
        if let override = ProcessInfo.processInfo.environment["MN_MESSAGES_DB"], !override.isEmpty {
            return override
        }
        #endif
        return NSHomeDirectory() + "/Library/Messages/chat.db"
    }

    nonisolated static func chats() throws -> [IMChat] {
        // The timeline excludes tapbacks and group events too. Pick one message *before* the limit:
        // MAX(date) joined every message with the same timestamp and duplicated the chat (#92).
        try withDatabase { db in
            let sql = """
            SELECT c.ROWID, COALESCE(NULLIF(c.display_name, ''), c.chat_identifier, ''),
                   m.text, m.attributedBody, m.date,
                   (SELECT COUNT(*) FROM chat_handle_join chj WHERE chj.chat_id = c.ROWID)
            FROM chat c
            JOIN message m ON m.ROWID = (
                SELECT m2.ROWID FROM chat_message_join j2 JOIN message m2 ON m2.ROWID = j2.message_id
                WHERE j2.chat_id = c.ROWID AND m2.item_type = 0
                  AND COALESCE(m2.associated_message_type, 0) NOT BETWEEN 2000 AND 3999
                  AND (length(m2.text) > 0 OR length(m2.attributedBody) > 0 OR EXISTS (
                      SELECT 1 FROM message_attachment_join a WHERE a.message_id = m2.ROWID))
                ORDER BY m2.date DESC, m2.ROWID DESC LIMIT 1
            )
            ORDER BY m.date DESC, c.ROWID DESC LIMIT 120
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw accessError }
            defer { sqlite3_finalize(stmt) }
            var out: [IMChat] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let name = string(stmt, 1) ?? "Unbekannt"
                let text = string(stmt, 2) ?? attributedText(stmt, 3) ?? "Anhang"
                let handles = Int(sqlite3_column_int(stmt, 5))
                out.append(IMChat(id: id, name: name, preview: text.replacingOccurrences(of: "\n", with: " "),
                                  last: date(stmt, 4), isGroup: handles > 1))
            }
            return out
        }
    }

    nonisolated static func messages(chatID: Int64) throws -> [IMMessage] {
        try withDatabase { db in
            // The whole conversation: the rows are rendered lazily (LazyVStack) and query and grouping
            // run off the main thread, so length does not cost a longer first paint.
            // Tapbacks (`associated_message_type` 2000 and up) and group events (`item_type`) are no
            // messages; stickers (1000) are.
            let sql = """
            SELECT m.ROWID, m.text, m.attributedBody, m.is_from_me, m.date, h.id,
                   (SELECT COUNT(*) FROM message_attachment_join maj WHERE maj.message_id = m.ROWID)
            FROM message m
            JOIN chat_message_join j ON j.message_id = m.ROWID
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id = ? AND m.item_type = 0 AND COALESCE(m.associated_message_type, 0) NOT BETWEEN 2000 AND 3999
            ORDER BY m.date ASC, m.ROWID ASC
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw accessError }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, chatID)
            var out: [IMMessage] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let fromMe = sqlite3_column_int(stmt, 3) == 1
                let text = string(stmt, 1) ?? attributedText(stmt, 2) ?? ""
                let attachments = Int(sqlite3_column_int(stmt, 6))
                // Nothing to show (e.g. a retracted message): no row instead of an empty bubble.
                if text.isEmpty && attachments == 0 { continue }
                out.append(IMMessage(id: sqlite3_column_int64(stmt, 0), text: text, fromMe: fromMe,
                                     sender: fromMe ? "Ich" : (string(stmt, 5) ?? "Kontakt"),
                                     date: date(stmt, 4) ?? .distantPast,
                                     attachmentCount: attachments))
            }
            return out
        }
    }

    nonisolated private static var accessError: AccessError {
        AccessError(errorDescription: "Kein Zugriff auf die Nachrichten-Datenbank. Gib Pling unter Systemeinstellungen › Datenschutz & Sicherheit › Festplattenvollzugriff frei und öffne das Fenster erneut.")
    }

    nonisolated private static func withDatabase<T>(_ body: (OpaquePointer?) throws -> T) throws -> T {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, db != nil else {
            sqlite3_close(db)
            throw accessError
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    nonisolated private static func string(_ stmt: OpaquePointer?, _ column: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, column) else { return nil }
        let text = String(cString: c)
        return text.isEmpty ? nil : text
    }

    /// Messages stores plain text in `attributedBody` (typedstream) on current macOS versions.
    nonisolated private static func attributedText(_ stmt: OpaquePointer?, _ column: Int32) -> String? {
        guard let blob = sqlite3_column_blob(stmt, column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        let bytes = [UInt8](Data(bytes: blob, count: count))
        var i = bytes.count - 2
        while i >= 0 {
            if bytes[i] == 0x01, bytes[i + 1] == 0x2B {
                var j = i + 2
                if j < bytes.count {
                    // Typedstream length: one byte, or a 0x81/0x82 prefix for 2/4 little-endian bytes.
                    var length = Int(bytes[j])
                    j += 1
                    if length == 0x81 || length == 0x82 {
                        let breite = length == 0x81 ? 2 : 4
                        guard j + breite <= bytes.count else { i -= 1; continue }
                        length = bytes[j ..< j + breite].reversed().reduce(0) { $0 << 8 | Int($1) }
                        j += breite
                    }
                    if length > 0, j + length <= bytes.count,
                       let text = String(bytes: bytes[j..<(j + length)], encoding: .utf8), !text.isEmpty {
                        return text
                    }
                }
            }
            i -= 1
        }
        return nil
    }

    nonisolated private static func date(_ stmt: OpaquePointer?, _ column: Int32) -> Date? {
        let raw = sqlite3_column_int64(stmt, column)
        guard raw > 0 else { return nil }
        let seconds = raw > 10_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
