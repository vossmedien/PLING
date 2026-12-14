import Foundation
import Testing
@testable import MNCore

private final class Zaehler {
    var wert = 0
}

@Suite struct AnhangEntwurfTests {
    private func datei(_ name: String = "test.txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("entwurf-\(UUID().uuidString)-\(name)")
        try Data("x".utf8).write(to: url)
        return url
    }

    /// A sheet can disappear by a button, a room switch or a sign-out. Releasing twice must not unbalance a
    /// security scope or another cleanup a second time.
    @Test func freigebenIsIdempotent() throws {
        let url = try datei()
        defer { try? FileManager.default.removeItem(at: url) }
        let zaehler = Zaehler()
        let entwurf = AnhangEntwurf.vorbereiten([url], aufraeumen: { zaehler.wert += 1 })
        entwurf.freigeben()
        entwurf.freigeben()
        #expect(zaehler.wert == 1)
    }

    @Test func removingOneAttachmentKeepsTheOthers() throws {
        let eins = try datei("eins.txt")
        let zwei = try datei("zwei.txt")
        defer {
            try? FileManager.default.removeItem(at: eins)
            try? FileManager.default.removeItem(at: zwei)
        }
        var entwurf = AnhangEntwurf.vorbereiten([eins, zwei])
        entwurf.entferne(eins)
        #expect(entwurf.urls == [zwei])
        #expect(!entwurf.istLeer)
        entwurf.entferne(zwei)
        #expect(entwurf.istLeer)
    }

    @Test func thePreviewCopyKeepsTheExtension() throws {
        let quelle = try datei("Bericht Müller (final).pdf")
        defer { try? FileManager.default.removeItem(at: quelle) }
        let kopie = try #require(AnhangEntwurf.kopie(quelle))
        defer { try? FileManager.default.removeItem(at: kopie) }
        #expect(kopie.pathExtension == "pdf")
        #expect(kopie.lastPathComponent.hasPrefix("messingno-vorschau-"))
    }

    /// A file in the place the picture editor writes to: its own folder under the temporary directory.
    private func kopie(_ name: String = "Foto bearbeitet.jpg") throws -> URL {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent(BildExport.ordnerpraefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let url = ordner.appendingPathComponent(name)
        try Data("y".utf8).write(to: url)
        return url
    }

    private func gibtEs(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The edited copy takes the original's place in the batch; the original file itself stays as it was.
    @Test func anEditedCopyTakesThePlaceOfItsOriginal() throws {
        let eins = try datei("eins.jpg"), zwei = try datei("zwei.jpg")
        defer {
            try? FileManager.default.removeItem(at: eins)
            try? FileManager.default.removeItem(at: zwei)
        }
        let bearbeitet = try kopie()
        var entwurf = AnhangEntwurf.vorbereiten([eins, zwei])
        entwurf.ersetze(zwei, durch: bearbeitet)
        #expect(entwurf.urls == [eins, bearbeitet])
        #expect(entwurf.original(von: bearbeitet) == zwei)
        #expect(entwurf.original(von: eins) == nil)
        #expect(gibtEs(zwei))
        entwurf.freigeben()
        #expect(!gibtEs(bearbeitet))
        #expect(gibtEs(zwei))
    }

    /// Editing again replaces the first copy and deletes it; going back to the original deletes the copy too.
    @Test func aSecondEditAndTheWayBackDeleteTheSupersededCopy() throws {
        let quelle = try datei("foto.jpg")
        defer { try? FileManager.default.removeItem(at: quelle) }
        let erste = try kopie(), zweite = try kopie()
        var entwurf = AnhangEntwurf.vorbereiten([quelle])
        entwurf.ersetze(quelle, durch: erste)
        entwurf.ersetze(erste, durch: zweite)
        #expect(entwurf.urls == [zweite])
        #expect(entwurf.original(von: zweite) == quelle)
        #expect(!gibtEs(erste))
        entwurf.ersetze(zweite, durch: quelle)
        #expect(entwurf.urls == [quelle])
        #expect(entwurf.original(von: quelle) == nil)
        #expect(!gibtEs(zweite))
        #expect(gibtEs(quelle))
        entwurf.freigeben()
    }

    /// Removing an edited attachment deletes its copy, and the owner's copy of the draft cleans up the sheet's edits.
    @Test func removingAndReleasingThroughAnotherCopyCleanUp() throws {
        let eins = try datei("eins.jpg"), zwei = try datei("zwei.jpg")
        defer {
            try? FileManager.default.removeItem(at: eins)
            try? FileManager.default.removeItem(at: zwei)
        }
        let erste = try kopie(), zweite = try kopie()
        let besitzer = AnhangEntwurf.vorbereiten([eins, zwei])
        var blatt = besitzer
        blatt.ersetze(eins, durch: erste)
        blatt.ersetze(zwei, durch: zweite)
        blatt.entferne(erste)
        #expect(blatt.urls == [zweite])
        #expect(!gibtEs(erste))
        besitzer.freigeben()
        #expect(!gibtEs(zweite))
        #expect(gibtEs(eins) && gibtEs(zwei))
    }

    /// An unknown URL or a replacement by itself changes nothing.
    @Test func replacingSomethingElseIsIgnored() throws {
        let quelle = try datei("foto.jpg")
        defer { try? FileManager.default.removeItem(at: quelle) }
        let fremd = try kopie()
        defer { BildExport.entfernen(fremd) }
        var entwurf = AnhangEntwurf.vorbereiten([quelle])
        entwurf.ersetze(fremd, durch: quelle)
        entwurf.ersetze(quelle, durch: quelle)
        #expect(entwurf.urls == [quelle])
        #expect(gibtEs(fremd))
        entwurf.freigeben()
    }

    /// The sheet's guard: when its state ends with the draft still open (room switch or sign-out under the open
    /// editor), the draft is released exactly once; a sent draft stays with its sender.
    @Test func theGuardReleasesAnOpenDraftOnceAndLeavesASentOne() throws {
        let quelle = try datei("foto.jpg")
        defer { try? FileManager.default.removeItem(at: quelle) }
        let offen = Zaehler(), gesendet = Zaehler()
        var entwurf = AnhangEntwurf.vorbereiten([quelle], aufraeumen: { offen.wert += 1 })
        let bearbeitet = try kopie()
        entwurf.ersetze(quelle, durch: bearbeitet)
        var wache: AnhangEntwurfWache? = AnhangEntwurfWache()
        wache?.offen = entwurf
        wache = nil
        #expect(offen.wert == 1)
        #expect(!gibtEs(bearbeitet))
        entwurf.freigeben()
        #expect(offen.wert == 1)

        let zweiter = AnhangEntwurf.vorbereiten([quelle], aufraeumen: { gesendet.wert += 1 })
        wache = AnhangEntwurfWache()
        wache?.offen = zweiter
        wache?.offen = nil
        wache = nil
        #expect(gesendet.wert == 0)
        zweiter.freigeben()
        #expect(gesendet.wert == 1)
    }
}
