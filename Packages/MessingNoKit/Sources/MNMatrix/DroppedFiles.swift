import Foundation
import UniformTypeIdentifiers

/// What a drop onto a chat carries. Finder hands over a link to the file. Other apps often hand over only the content,
/// which is then copied here for the upload. Plain text stays out, it belongs into the composer.
public enum DroppedFiles {
    public struct File: Equatable, Sendable {
        public var url: URL
        /// A copy made for the upload, to be removed after it. Never the user's own file.
        public var isCopy: Bool
    }

    public static let types: [UTType] = [.fileURL] + contentTypes
    private static let contentTypes: [UTType] = [.image, .movie, .audio, .pdf]

    /// Folders and whatever could not be read are left out.
    @MainActor public static func load(_ providers: [NSItemProvider]) async -> [File] {
        var files: [File] = []
        for provider in providers {
            if let file = await load(provider) { files.append(file) }
        }
        return files
    }

    /// Drops the copy once the upload is through.
    public static func finish(_ file: File) {
        guard file.isCopy else { return }
        try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
    }

    @MainActor private static func load(_ provider: NSItemProvider) async -> File? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let link = await fileLink(provider)
            if let link, link.isFileURL {
                let isFolder = (try? link.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return isFolder ? nil : File(url: link, isCopy: false)
            }
        }
        let type = provider.registeredTypeIdentifiers.compactMap(UTType.init).first { type in contentTypes.contains { type.conforms(to: $0) } }
        guard let type else { return nil }
        return await copy(provider, type: type)
    }

    @MainActor private static func fileLink(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    /// The name comes from the other app. Only its last part may reach a path: with `../` in it the copy would land
    /// outside its folder, and `finish` would remove the folder it landed in. A missing suggestion is not a reason to
    /// call every PDF "Anhang.pdf": the source file's own name is used first.
    static func fileStem(_ suggested: String?, fallback: String? = nil) -> String {
        let candidate = (suggested?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? suggested : fallback) ?? ""
        let last = (candidate as NSString).lastPathComponent
        return ["", ".", "..", "/"].contains(last) ? "Anhang" : last
    }

    /// The system removes its file when the callback ends, so the copy happens inside it.
    @MainActor private static func copy(_ provider: NSItemProvider, type: UTType) async -> File? {
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, _ in
                guard let source else { return continuation.resume(returning: nil) }
                // `suggestedName` is often nil for content-only providers (e.g. two PDFs from another app). The
                // representation URL normally still carries the real name; only if both are empty does the neutral
                // "Anhang" remain.
                let stem = fileStem(provider.suggestedName, fallback: source.lastPathComponent)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("messingno-drop-\(UUID().uuidString)", isDirectory: true)
                let suffix = source.pathExtension.isEmpty ? type.preferredFilenameExtension : source.pathExtension
                let target = folder.appendingPathComponent(suffix.map { "\(stem).\($0)" } ?? stem)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: target)
                    continuation.resume(returning: File(url: target, isCopy: true))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
