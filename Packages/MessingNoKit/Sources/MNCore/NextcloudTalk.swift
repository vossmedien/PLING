import Foundation

/// Self-hosted Nextcloud installations all use the same Talk route, but they live under any host and often
/// under a sub-path (`https://cloud.example.com/nextcloud`). These rules turn the address a person entered
/// into the Talk app and recognise a Nextcloud from its URL alone. Reading the account stays out: the
/// `status.php` probe in `MNWeb` only asks the installation's public status page.
public enum NextcloudTalk {
    /// Talk's route inside a Nextcloud installation, with the trailing slash the web app expects.
    public static let appPath = "/apps/spreed/"
    /// Route used by installations without pretty URLs.
    public static let indexAppPath = "/index.php/apps/spreed/"

    /// The Talk URL for a Nextcloud address. Existing Talk links keep their room fragment; a base address gets
    /// Talk appended, including the sub-path and the `index.php` variant.
    public static func talkURL(for base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              components.host != nil else { return nil }
        let path = components.percentEncodedPath
        let lower = path.lowercased()

        if let range = lower.range(of: "/apps/spreed") {
            // Already Talk: keep the sub-path in front and everything after the route (room links live in the fragment).
            let end = path.index(path.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.lowerBound))
            components.percentEncodedPath = String(path[..<end]) + appPath
            return components.url
        }

        components.percentEncodedQuery = nil
        if lower.hasSuffix("/index.php") || lower.hasSuffix("/index.php/") {
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            components.percentEncodedPath = trimmed + "/apps/spreed/"
        } else {
            var trimmed = path
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            components.percentEncodedPath = (trimmed == "/" ? "" : trimmed) + appPath
        }
        return components.url
    }

    /// Whether an address names a Nextcloud without asking the server: the product in the host or path, or a
    /// Talk route. Bare hosts such as `https://cloud.example.com` stay undecided here; `status.php` decides.
    public static func looksLikeNextcloud(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        return host.contains("nextcloud") || path.contains("nextcloud")
            || path.contains("/apps/spreed") || path.contains("/index.php/apps/spreed")
    }

    /// The public status page of the installation a URL belongs to, for the probe that recognises a Nextcloud
    /// whose address says nothing about the product.
    public static func statusURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host != nil else { return nil }
        let lower = components.percentEncodedPath.lowercased()
        var root = components.percentEncodedPath
        for marker in ["/index.php/apps/spreed", "/apps/spreed"] {
            if let range = lower.range(of: marker) {
                let end = root.index(root.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.lowerBound))
                root = String(root[..<end])
                break
            }
        }
        if let range = root.lowercased().range(of: "/index.php") {
            let end = root.index(root.startIndex, offsetBy: root.lowercased().distance(from: root.lowercased().startIndex, to: range.lowerBound))
            root = String(root[..<end])
        }
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        components.percentEncodedPath = (root == "/" ? "" : root) + "/status.php"
        components.percentEncodedQuery = nil
        components.fragment = nil
        return components.url
    }

    /// The answer of `status.php` names the product. Only that name counts, so a random 200 page is not enough.
    public static func isNextcloudStatus(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let product = (object["productname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return product == "nextcloud"
    }
}
