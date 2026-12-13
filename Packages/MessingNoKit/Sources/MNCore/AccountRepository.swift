import Foundation

/// Persists the ordered account list. Contains no secrets: sessions live in WebKit stores / the Matrix store.
public protocol AccountRepository: Sendable {
    func load() throws -> [Account]
    func save(_ accounts: [Account]) throws
}

public struct FileAccountRepository: AccountRepository {
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    /// `~/Library/Application Support/PlingSource/accounts.json`
    public static func standard() -> FileAccountRepository {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileAccountRepository(fileURL: base.appendingPathComponent("PlingSource/accounts.json"))
    }

    public func load() throws -> [Account] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        return try decoder.decode(StoredAccounts.self, from: data).accounts
    }

    public func save(_ accounts: [Account]) throws {
        let valid = try accounts.map { try $0.validated() }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(StoredAccounts(version: 1, accounts: valid)).write(to: fileURL, options: .atomic)
    }
}

private struct StoredAccounts: Codable {
    var version: Int
    var accounts: [Account]
}
