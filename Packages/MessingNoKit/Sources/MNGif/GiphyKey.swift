import Foundation

/// The GIPHY key is embedded by the build phase `Scripts/giphy-key-phase.sh` as `giphy-key.txt` in the app bundle.
/// The value never lives in the repository; a build without the key file still succeeds and the picker says so.
public enum GiphyKey {
    public static let resourceName = "giphy-key"
    public static let resourceExtension = "txt"

    /// Trims the file's trailing newline. An empty or whitespace-only file counts as "no key".
    public static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    public static func inBundle(_ bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return normalized(text)
    }
}
