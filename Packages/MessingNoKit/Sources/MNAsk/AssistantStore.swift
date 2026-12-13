import Foundation
import MNAccess

/// Where the assistant keeps its own files. Outside `matrix/`, because signing out empties that folder (§10.6).
public struct AssistantPaths: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: AssistantPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AssistantPaths(directory: base.appendingPathComponent("PlingSource/assistant", isDirectory: true))
    }

    public var historyFile: URL { directory.appendingPathComponent("verlauf.bin", isDirectory: false) }
    public var transcriptFile: URL { directory.appendingPathComponent("transkripte.bin", isDirectory: false) }
    public var settingsFile: URL { directory.appendingPathComponent("settings.json", isDirectory: false) }
    /// Shared temporary folder on the Mac; the assistant uses its own 0700 folder inside it.
    public var temporaryFile: URL { directory.appendingPathComponent("tmp", isDirectory: true) }

    @discardableResult
    public func prepareDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // N12: the history must not travel in a backup
        var target = directory
        try? target.setResourceValues(values)
        return directory
    }

    @discardableResult
    public func prepareTemporaryFolder() throws -> URL {
        try FileManager.default.createDirectory(at: temporaryFile, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryFile.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = temporaryFile
        try? target.setResourceValues(values)
        return temporaryFile
    }

    public func clearTemporaryFolder() {
        try? FileManager.default.removeItem(at: temporaryFile)
    }
}

public struct AssistantEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public var id: UUID
    public var date: Date
    public var role: Role
    /// The question, or the answer as it is shown (including the excerpt lines it cites).
    public var text: String
    public var isVoice: Bool
    /// „Durchsucht: …“ for an answer, nil for a question.
    public var coverage: String?
    /// Events this answer cites. A deleted event removes the answer from the history (N12, §10.6).
    public var sourceEventIDs: [String]?
    /// The matching rooms, one per event. Without both lists an answer has no proof and is not kept.
    public var sourceRoomIDs: [String]?
    /// The window of an answer, so a follow-up after a restart keeps its meaning.
    public var period: AskPeriod?
    /// The tappable sources under an answer, so the chips survive a restart too.
    public var sourceChips: [AssistantSourceChip]?

    public init(id: UUID = UUID(), date: Date = Date(), role: Role, text: String, isVoice: Bool = false,
                coverage: String? = nil, sourceEventIDs: [String]? = nil, sourceRoomIDs: [String]? = nil,
                period: AskPeriod? = nil, sourceChips: [AssistantSourceChip]? = nil) {
        self.id = id
        self.date = date
        self.role = role
        self.text = text
        self.isVoice = isVoice
        self.coverage = coverage
        self.sourceEventIDs = sourceEventIDs
        self.sourceRoomIDs = sourceRoomIDs
        self.period = period
        self.sourceChips = sourceChips
    }
}

public enum AssistantStoreError: Error, Equatable, LocalizedError {
    case keyMissing
    case unreadable
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .keyMissing: "Der Schlüssel für den Verlauf fehlt. Der Verlauf lässt sich nur noch löschen."
        case .unreadable: "Der Verlauf ist nicht lesbar."
        case .writeFailed: "Der Verlauf konnte nicht geschrieben werden."
        }
    }
}

/// The assistant's history, encrypted at rest (N12): questions, answers and voice texts. One file per device,
/// `WhenUnlockedThisDeviceOnly`, 30 days by default, deletable one by one and as a whole.
public actor AssistantStore {
    public static let keyAccount = "history.key"
    public static let defaultRetentionDays = 30

    private let paths: AssistantPaths
    private let secrets: any SecretStorage
    private let now: @Sendable () -> Date
    private var retentionDays: Int
    private var cached: [AssistantEntry]?
    private var store: SealedJSONStore<[AssistantEntry]> {
        SealedJSONStore(directory: paths.directory, fileURL: paths.historyFile,
                        keyAccount: Self.keyAccount, secrets: secrets)
    }

    public init(paths: AssistantPaths = .standard,
                secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant"),
                retentionDays: Int = defaultRetentionDays, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.secrets = secrets
        self.now = now
        self.retentionDays = min(90, max(1, retentionDays))
    }

    public func entries() throws -> [AssistantEntry] {
        try load()
    }

    public func append(_ entry: AssistantEntry) throws {
        var all = try load()
        all.append(entry)
        try write(all)
    }

    public func delete(_ id: UUID) throws {
        var all = try load()
        all.removeAll { $0.id == id }
        try write(all)
    }

    /// A deleted message must not stay in an answer that cited it.
    public func delete(citing eventID: String) throws {
        var all = try load()
        let before = all.count
        all.removeAll { $0.sourceEventIDs?.contains(eventID) == true }
        if all.count != before { try write(all) }
    }

    /// Deletes everything, including the key. The next question starts a fresh file.
    public func deleteAll() {
        cached = []
        store.delete()
    }

    public func setRetention(days: Int) throws {
        retentionDays = min(90, max(1, days))
        try write(try load())
    }

    /// Sign-out: drop the cache before the files and the key go, so nothing is written back.
    public func invalidate() {
        cached = nil
    }

    public func reset() {
        cached = []
        store.delete()
        try? FileManager.default.removeItem(at: paths.transcriptFile)
        secrets.delete(AssistantTranscriptCache.keyAccount)
        paths.clearTemporaryFolder()
    }

    public var directory: URL { paths.directory }

    private func load() throws -> [AssistantEntry] {
        if let cached { return pruned(cached) }
        let decoded = try store.read() ?? []
        let entries = pruned(decoded)
        if entries.count != decoded.count { try? write(entries) } else { cached = entries }
        return entries
    }

    private func pruned(_ entries: [AssistantEntry]) -> [AssistantEntry] {
        let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86_400)
        return entries.filter { $0.date >= cutoff }.sorted { $0.date < $1.date }
    }

    private func write(_ entries: [AssistantEntry]) throws {
        try store.write(entries)
        cached = entries
    }
}

/// Voice texts from other chats (F3), keyed by event. A redacted message loses its text, and the retention applies
/// like it does to the history (N12).
public struct CachedTranscript: Codable, Equatable, Sendable {
    public var eventID: String
    /// The room is needed to ask the server whether the event still exists. Old entries have none and are dropped.
    public var roomID: String?
    public var text: String
    public var seconds: Double
    public var date: Date

    public init(eventID: String, text: String, seconds: Double, roomID: String? = nil, date: Date = Date()) {
        self.eventID = eventID
        self.roomID = roomID
        self.text = text
        self.seconds = seconds
        self.date = date
    }
}

public actor AssistantTranscriptCache {
    public static let keyAccount = "transcripts.key"

    private let paths: AssistantPaths
    private let secrets: any SecretStorage
    private let now: @Sendable () -> Date
    private var retentionDays: Int
    private var cached: [String: CachedTranscript]?

    public init(paths: AssistantPaths = .standard,
                secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant"),
                retentionDays: Int = AssistantStore.defaultRetentionDays, now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.secrets = secrets
        self.now = now
        self.retentionDays = min(90, max(1, retentionDays))
    }

    private var store: SealedJSONStore<[String: CachedTranscript]> {
        SealedJSONStore(directory: paths.directory, fileURL: paths.transcriptFile,
                        keyAccount: Self.keyAccount, secrets: secrets)
    }

    public func text(for eventID: String) -> String? {
        // Entries written before the central cleaning must not reach the model raw.
        (try? load()[eventID]).map { Sanitizer.clean($0.text) }
    }

    public func all() -> [CachedTranscript] {
        (try? load()).map { Array($0.values) } ?? []
    }

    public func store(_ transcript: CachedTranscript) {
        var cleaned = transcript
        cleaned.text = Sanitizer.clean(transcript.text)
        var all = (try? load()) ?? [:]
        all[cleaned.eventID] = cleaned
        try? store.write(all)
        cached = all
    }

    public func remove(eventID: String) {
        var all = (try? load()) ?? [:]
        all[eventID] = nil
        try? store.write(all)
        cached = all
    }

    public func deleteAll() {
        cached = [:]
        store.delete()
    }

    public func reset() {
        cached = [:]
        store.delete()
    }

    private func load() throws -> [String: CachedTranscript] {
        if let cached { return cached }
        let decoded = try store.read() ?? [:]
        let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86_400)
        let pruned = decoded.filter { $0.value.date >= cutoff }
        if pruned.count != decoded.count { try? store.write(pruned) }
        cached = pruned
        return pruned
    }
}
