import Foundation

/// Releases a draft when the state of its sheet goes away, whatever took the sheet down. A sheet covered by the
/// picture editor cannot tell from `onDisappear` whether it is covered or gone; the end of its state can.
public final class AnhangEntwurfWache {
    /// The draft as it stands; nil once it is sent (the sender releases it) or released.
    public var offen: AnhangEntwurf?

    public init() {}

    deinit { offen?.freigeben() }
}

/// One attachment batch waiting for its preview and caption. Security-scoped URLs stay open while the sheet is up;
/// removing an item or closing the sheet releases them exactly once, even when the sheet disappears by a room
/// switch or sign-out instead of its buttons.
public struct AnhangEntwurf: Identifiable {
    /// Shared by every copy of the draft, so the sheet's edits are also cleaned up through the copy its owner holds.
    private final class Freigabe {
        var erledigt = false
        /// Edited copy (a file of `BildExport`) → the picked original behind it.
        var originale: [URL: URL] = [:]
    }

    public let id = UUID()
    public private(set) var urls: [URL]
    private var zugriffe: [URL]
    private let aufraeumen: () -> Void
    private let freigabe = Freigabe()

    public init(urls: [URL], zugriffe: [URL] = [], aufraeumen: @escaping () -> Void = {}) {
        self.urls = urls
        self.zugriffe = zugriffe
        self.aufraeumen = aufraeumen
    }

    public static func vorbereiten(_ urls: [URL], aufraeumen: @escaping () -> Void = {}) -> AnhangEntwurf {
        AnhangEntwurf(urls: urls,
                      zugriffe: urls.filter { $0.startAccessingSecurityScopedResource() },
                      aufraeumen: aufraeumen)
    }

    public mutating func entferne(_ url: URL) {
        urls.removeAll { $0 == url }
        let quelle = verwerfeKopie(url) ?? url
        if let index = zugriffe.firstIndex(of: quelle) {
            quelle.stopAccessingSecurityScopedResource()
            zugriffe.remove(at: index)
        }
    }

    /// The picked original behind an edited attachment; nil for an untouched one.
    public func original(von url: URL) -> URL? { freigabe.originale[url] }

    /// Puts an edited copy (or the original again) in the place of `url`. The original stays untouched and its
    /// security scope stays open, so the picture can be edited again; a superseded copy is deleted.
    public mutating func ersetze(_ url: URL, durch neu: URL) {
        guard let index = urls.firstIndex(of: url), neu != url else { return }
        let quelle = verwerfeKopie(url) ?? url
        if neu != quelle { freigabe.originale[neu] = quelle }
        urls[index] = neu
    }

    private func verwerfeKopie(_ url: URL) -> URL? {
        guard let quelle = freigabe.originale.removeValue(forKey: url) else { return nil }
        BildExport.entfernen(url)
        return quelle
    }

    /// Idempotent: a second call (button, onDisappear, new drop) must not release a scope twice or remove a file
    /// another path already handed on.
    public func freigeben() {
        guard !freigabe.erledigt else { return }
        freigabe.erledigt = true
        for url in zugriffe { url.stopAccessingSecurityScopedResource() }
        for kopie in freigabe.originale.keys { BildExport.entfernen(kopie) }
        freigabe.originale = [:]
        aufraeumen()
    }

    public var istLeer: Bool { urls.isEmpty }

    /// A copy for the preview when the source is deleted by its provider after the callback (GIF picker).
    public static func kopie(_ url: URL) -> URL? {
        let endung = url.pathExtension.isEmpty ? "dat" : url.pathExtension
        let ziel = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-vorschau-\(UUID().uuidString).\(endung)")
        do {
            try FileManager.default.copyItem(at: url, to: ziel)
            return ziel
        } catch {
            return nil
        }
    }
}
