import Foundation
import Testing
import UniformTypeIdentifiers
@testable import MNMatrix

@Suite struct DroppedFilesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mn-drop-\(UUID().uuidString)", isDirectory: true)

    private func file(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data("inhalt".utf8).write(to: url)
        return url
    }

    @Test func aFileFromFinderIsSentAsItIs() async throws {
        let url = try file("Rechnung.zip")
        let dropped = await DroppedFiles.load([NSItemProvider(object: url as NSURL)])
        #expect(dropped.map(\.url.path) == [url.path])
        #expect(dropped.first?.isCopy == false)
        DroppedFiles.finish(try #require(dropped.first))
        #expect(FileManager.default.fileExists(atPath: url.path)) // the user's own file stays
    }

    @Test func aFolderIsLeftOut() async throws {
        _ = try file("drin.txt")
        #expect(await DroppedFiles.load([NSItemProvider(object: folder as NSURL)]).isEmpty)
    }

    @Test func contentWithoutALinkLandsInACopyThatGoesAway() async throws {
        let provider = NSItemProvider()
        provider.suggestedName = "Foto"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            done(Data([0x89, 0x50, 0x4E, 0x47]), nil)
            return nil
        }
        let dropped = await DroppedFiles.load([provider])
        let copy = try #require(dropped.first)
        #expect(copy.isCopy)
        #expect(copy.url.lastPathComponent == "Foto.png")
        #expect(FileManager.default.contents(atPath: copy.url.path) == Data([0x89, 0x50, 0x4E, 0x47]))
        DroppedFiles.finish(copy)
        #expect(!FileManager.default.fileExists(atPath: copy.url.path))
    }

    /// `finish` removes the folder around the copy, so the name must not lead out of it.
    @Test func aNameWithPathPartsStaysInItsOwnFolder() async throws {
        let provider = NSItemProvider()
        provider.suggestedName = "../../Foto"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            done(Data([0x89, 0x50, 0x4E, 0x47]), nil)
            return nil
        }
        let temporary = FileManager.default.temporaryDirectory
        let dropped = await DroppedFiles.load([provider])
        let copy = try #require(dropped.first)
        #expect(copy.url.lastPathComponent == "Foto.png")
        let folder = copy.url.deletingLastPathComponent()
        #expect(folder.deletingLastPathComponent().standardizedFileURL.path == temporary.standardizedFileURL.path)
        #expect(folder.lastPathComponent.hasPrefix("messingno-drop-"))
        DroppedFiles.finish(copy)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: temporary.path))
    }

    @Test func aNameIsReducedToItsLastPart() {
        #expect(DroppedFiles.fileStem("../../../etc/passwd") == "passwd")
        #expect(DroppedFiles.fileStem("/tmp/x") == "x")
        #expect(DroppedFiles.fileStem("Rechnung") == "Rechnung")
        for empty in [nil, "", ".", "..", "/", "../"] {
            #expect(DroppedFiles.fileStem(empty) == "Anhang")
        }
    }

    /// A missing `suggestedName` is not a reason to call every PDF "Anhang.pdf": the source representation keeps
    /// the real name. The neutral placeholder remains only when both names are empty.
    @Test func aMissingSuggestionUsesTheSourceName() {
        #expect(DroppedFiles.fileStem(nil, fallback: "Bericht Müller (final).pdf") == "Bericht Müller (final).pdf")
        #expect(DroppedFiles.fileStem("", fallback: "Foto äöü.png") == "Foto äöü.png")
        #expect(DroppedFiles.fileStem(nil, fallback: "../evil.pdf") == "evil.pdf")
        #expect(DroppedFiles.fileStem(nil, fallback: nil) == "Anhang")
    }

    @Test func plainTextStaysOut() async {
        #expect(await DroppedFiles.load([NSItemProvider(object: "nur Text" as NSString)]).isEmpty)
    }
}
