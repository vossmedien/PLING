import Foundation
import Testing
@testable import MNPushAbruf

/// The store move into the shared container and the extension's check of whose store it is. Temporary folders only.
@Suite struct PushAblageTests {
    private func ordner() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pushablage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func store(in verzeichnis: URL, user: String = "@ich:lab", device: String = "GERAET") throws {
        try FileManager.default.createDirectory(at: verzeichnis.appendingPathComponent("data"), withIntermediateDirectories: true)
        try Data("erfunden".utf8).write(to: verzeichnis.appendingPathComponent("data/matrix-sdk-crypto.sqlite3"))
        try JSONSerialization.data(withJSONObject: ["userID": user, "deviceID": device])
            .write(to: verzeichnis.appendingPathComponent("store-identity.json"))
    }

    @Test func bestehenderSpeicherZiehtGanzUm() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix")
        let neu = basis.appendingPathComponent("gruppe/Library/Application Support/MessingNo/matrix")
        try store(in: alt)
        let ergebnis = PushAblage.verzeichnis(alt: alt, neu: neu)
        #expect(ergebnis.umzug == .umgezogen)
        #expect(ergebnis.verzeichnis == neu)
        #expect(!FileManager.default.fileExists(atPath: alt.path), "kein zweiter Kryptospeicher bleibt zurück")
        #expect(FileManager.default.fileExists(atPath: neu.appendingPathComponent("data/matrix-sdk-crypto.sqlite3").path))
        // The second start finds it there and moves nothing.
        #expect(PushAblage.verzeichnis(alt: alt, neu: neu) == (neu, .keinerNoetig))
    }

    @Test func ohneGruppeBleibtAllesAmAltenOrt() throws {
        let alt = try ordner().appendingPathComponent("matrix")
        try store(in: alt)
        #expect(PushAblage.verzeichnis(alt: alt, neu: nil) == (alt, .keinerNoetig))
    }

    @Test func neueInstallationBeginntGemeinsam() throws {
        let basis = try ordner()
        let neu = basis.appendingPathComponent("gruppe/matrix")
        #expect(PushAblage.verzeichnis(alt: basis.appendingPathComponent("fehlt"), neu: neu) == (neu, .keinerNoetig))
    }

    /// A failed rename keeps the old place; nothing is copied half.
    @Test func fehlgeschlagenerUmzugBleibtAlt() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix")
        try store(in: alt)
        let blockiert = basis.appendingPathComponent("datei")
        try Data().write(to: blockiert) // a file where the parent directory must go
        let ergebnis = PushAblage.verzeichnis(alt: alt, neu: blockiert.appendingPathComponent("matrix"))
        #expect(ergebnis == (alt, .fehlgeschlagen))
        #expect(FileManager.default.fileExists(atPath: alt.appendingPathComponent("data/matrix-sdk-crypto.sqlite3").path))
    }

    @Test func nurDerEigeneSpeicherOhneReparatur() throws {
        let verzeichnis = try ordner()
        #expect(!PushAblage.gehoert(verzeichnis, userID: "@ich:lab", deviceID: "GERAET"), "ohne Speicher")
        try store(in: verzeichnis)
        #expect(PushAblage.gehoert(verzeichnis, userID: "@ich:lab", deviceID: "GERAET"))
        #expect(!PushAblage.gehoert(verzeichnis, userID: "@ich:lab", deviceID: "ANDERES"))
        #expect(!PushAblage.gehoert(verzeichnis, userID: "@du:lab", deviceID: "GERAET"))
        try Data("{}".utf8).write(to: verzeichnis.appendingPathComponent("repair-journal.json"))
        #expect(!PushAblage.gehoert(verzeichnis, userID: "@ich:lab", deviceID: "GERAET"), "mitten im Gerätewechsel")
    }

    /// Review finding 8, mutation M1: an identity file alone is no store; without the crypto store nothing is opened.
    @Test func identitaetOhneKryptospeicherGehoertNicht() throws {
        let verzeichnis = try ordner()
        try store(in: verzeichnis)
        try FileManager.default.removeItem(at: verzeichnis.appendingPathComponent("data/matrix-sdk-crypto.sqlite3"))
        #expect(FileManager.default.fileExists(atPath: verzeichnis.appendingPathComponent("store-identity.json").path))
        #expect(!PushAblage.gehoert(verzeichnis, userID: "@ich:lab", deviceID: "GERAET"))
    }

    /// Mutation M2: with both places taken, the move never prefers the old one, and it leaves the old one alone.
    @Test func beideVorhandenDerUmzugNimmtDenGemeinsamen() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: alt, device: "B")
        try store(in: neu, device: "A")
        #expect(PushAblage.verzeichnis(alt: alt, neu: neu) == (neu, .keinerNoetig))
        #expect(FileManager.default.fileExists(atPath: alt.appendingPathComponent("data/matrix-sdk-crypto.sqlite3").path))
    }

    /// Review finding 5: update, downgrade (the old build signs in again at the old place: device B), update again.
    /// The keychain session is B, so B's store takes the shared place; A's store is kept beside it, nothing deleted,
    /// and no sign-in creates a device C. On 5c57aa43 the shared place kept A and the sign-in check refused.
    @Test func nachDowngradeGewinntDerSpeicherDerSitzung() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        let ergebnis = PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B", jetzt: Date(timeIntervalSince1970: 1_000))
        guard case .altUebernommen(let abgelegt) = ergebnis else {
            Issue.record("alter Speicher nicht übernommen: \(ergebnis)")
            return
        }
        #expect(abgelegt.standardizedFileURL.path == basis.appendingPathComponent("gruppe/matrix-abgelegt-1000").standardizedFileURL.path)
        #expect(PushAblage.gehoert(neu, userID: "@ich:lab", deviceID: "B"))
        #expect(PushAblage.traegt(abgelegt, userID: "@ich:lab", deviceID: "A", fileManager: .default), "A bleibt erhalten")
        #expect(!FileManager.default.fileExists(atPath: alt.path))
        // Deterministic: a second start finds only the shared place and changes nothing.
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B") == .keineNoetig)
    }

    @Test func beiPassendemGemeinsamenSpeicherBleibtAllesStehen() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "A") == .keineNoetig)
        #expect(PushAblage.traegt(alt, userID: "@ich:lab", deviceID: "B", fileManager: .default), "der alte bleibt unberührt")
        #expect(PushAblage.traegt(neu, userID: "@ich:lab", deviceID: "A", fileManager: .default))
    }

    @Test func ohnePassendenSpeicherOderWaehrendDerReparaturBewegtSichNichts() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "C") == .unentschieden)
        try Data("{}".utf8).write(to: neu.appendingPathComponent("repair-journal.json"))
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B") == .unentschieden)
        #expect(PushAblage.traegt(alt, userID: "@ich:lab", deviceID: "B", fileManager: .default))
        #expect(PushAblage.traegt(neu, userID: "@ich:lab", deviceID: "A", fileManager: .default))
    }

    // MARK: Runde 3 (Re-Review 6e017560): Reste entfernen, Rückrollen

    /// N1: after the winner took the shared place, no copy with the other device's keys is left.
    @Test func nachDemUmzugBleibtKeinAbgelegterSpeicher() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        guard case .altUebernommen(let abgelegt) = PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B",
                                                                       jetzt: Date(timeIntervalSince1970: 2_000)) else {
            Issue.record("alter Speicher nicht übernommen")
            return
        }
        let entfernt = PushAblage.nachAufloesung(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B")
        #expect(entfernt.map(\.lastPathComponent) == ["matrix-abgelegt-2000"])
        #expect(!FileManager.default.fileExists(atPath: abgelegt.path))
        #expect(PushAblage.gehoert(neu, userID: "@ich:lab", deviceID: "B"))
    }

    /// N1: the shared store is the session's, the old place holds another device's keys and goes, together with a copy
    /// an earlier cycle put aside.
    @Test func passenderGemeinsamerSpeicherRaeumtAltenOrtUndAbgelegteAuf() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        try store(in: basis.appendingPathComponent("gruppe/matrix-abgelegt-1000"), device: "C")
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "A") == .keineNoetig)
        #expect(PushAblage.nachAufloesung(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "A").count == 2)
        #expect(!FileManager.default.fileExists(atPath: alt.path))
        #expect(!FileManager.default.fileExists(atPath: basis.appendingPathComponent("gruppe/matrix-abgelegt-1000").path))
        #expect(PushAblage.gehoert(neu, userID: "@ich:lab", deviceID: "A"))
    }

    /// N1: without the session's store at the shared place, or during a repair, nothing is removed.
    @Test func ohneEigenenSpeicherOderWaehrendDerReparaturWirdNichtsEntfernt() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        let abgelegt = basis.appendingPathComponent("gruppe/matrix-abgelegt-1000")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        try store(in: abgelegt, device: "C")
        #expect(PushAblage.nachAufloesung(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "D").isEmpty)
        try Data("{}".utf8).write(to: neu.appendingPathComponent("repair-journal.json"))
        #expect(PushAblage.nachAufloesung(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "A").isEmpty)
        for verzeichnis in [alt, neu, abgelegt] { #expect(FileManager.default.fileExists(atPath: verzeichnis.path)) }
    }

    /// N1: sign-out and a new sign-in remove the copies by their exact name only.
    @Test func resteNurNachExaktemNamen() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: alt, device: "B")
        let weg = ["matrix-abgelegt-1000", "matrix-abgelegt-1700000000"]
        let bleibt = ["matrix", "matrix-abgelegt-", "matrix-abgelegt-12a", "matrix-abgelegt-1000.bak", "anders-abgelegt-1000",
                      "matrixabgelegt-1000", "medien"]
        for name in weg + bleibt {
            try FileManager.default.createDirectory(at: basis.appendingPathComponent("gruppe/\(name)"), withIntermediateDirectories: true)
        }
        let entfernt = PushAblage.resteEntfernen(neu: neu, alt: alt)
        #expect(Set(entfernt.map(\.lastPathComponent)) == Set(weg + ["matrix"]), "die beiden abgelegten und der alte Ort")
        #expect(!FileManager.default.fileExists(atPath: alt.path))
        for name in weg { #expect(!FileManager.default.fileExists(atPath: basis.appendingPathComponent("gruppe/\(name)").path)) }
        for name in bleibt { #expect(FileManager.default.fileExists(atPath: basis.appendingPathComponent("gruppe/\(name)").path), "\(name)") }
        // `neu` is never its own old place.
        #expect(PushAblage.resteEntfernen(neu: neu, alt: neu).isEmpty)
        #expect(FileManager.default.fileExists(atPath: neu.path))
    }

    /// A2: the second move fails, so the shared store returns to its place and nothing is lost or left aside.
    @Test func scheitertDerZweiteUmzugStehtAllesWieVorher() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        let dateien = ZweiterUmzugScheitert(alt: alt)
        #expect(PushAblage.aufloesen(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B", fileManager: dateien) == .unentschieden)
        #expect(dateien.versuche == 3, "ablegen, der gescheiterte Umzug, zurück")
        #expect(PushAblage.traegt(neu, userID: "@ich:lab", deviceID: "A", fileManager: .default), "A wieder an seinem Platz")
        #expect(PushAblage.traegt(alt, userID: "@ich:lab", deviceID: "B", fileManager: .default), "B unberührt")
        #expect(PushAblage.abgelegte(neben: neu, fileManager: .default).isEmpty, "nichts bleibt abgelegt")
    }

    // MARK: Kurz-Review cc57a7fd: zwei gescheiterte Umbenennungen nacheinander

    /// The exact path: the shared store is put aside, the session's store cannot follow, and putting the shared one
    /// back fails too. The start stops instead of offering a sign-in; a retry with working renames heals it.
    @Test func zweiGescheiterteUmbenennungenHaltenDenStartAn() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        let abgelegt = basis.appendingPathComponent("gruppe/matrix-abgelegt-3000")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        let dateien = UmbenennenScheitert(alt: alt)
        let erster = PushAblage.zumStart(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B",
                                         jetzt: Date(timeIntervalSince1970: 3_000), fileManager: dateien)
        #expect(erster == (.unentschieden, false), "kein Anmeldeangebot in diesem Start")
        #expect(!FileManager.default.fileExists(atPath: neu.path), "beide Umbenennungen scheiterten")
        #expect(PushAblage.traegt(alt, userID: "@ich:lab", deviceID: "B", fileManager: .default), "B unberührt")
        #expect(PushAblage.traegt(abgelegt, userID: "@ich:lab", deviceID: "A", fileManager: .default), "A unberührt")

        dateien.scheitert = false // the retry, or the next start
        let zweiter = PushAblage.zumStart(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B", fileManager: dateien)
        #expect(zweiter.bereit)
        #expect(PushAblage.gehoert(neu, userID: "@ich:lab", deviceID: "B"), "B steht am gemeinsamen Platz")
        #expect(!FileManager.default.fileExists(atPath: alt.path))
        #expect(!FileManager.default.fileExists(atPath: abgelegt.path), "A ging erst, als B an seinem Platz stand")
    }

    /// The same path with „Neu anmelden“ in that start (sign-out, then a new sign-in): the clean-up never deletes the
    /// store of the session in the keychain, only the copy without a session.
    @Test func neuanmeldungImSelbenStartLoeschtDenSitzungsspeicherNie() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        try store(in: alt, device: "B")
        #expect(PushAblage.zumStart(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "B",
                                    jetzt: Date(timeIntervalSince1970: 3_000), fileManager: UmbenennenScheitert(alt: alt)).bereit == false)
        let entfernt = PushAblage.resteEntfernen(neu: neu, alt: alt, schonen: (userID: "@ich:lab", deviceID: "B"))
        #expect(entfernt.map(\.lastPathComponent) == ["matrix-abgelegt-3000"])
        #expect(PushAblage.traegt(alt, userID: "@ich:lab", deviceID: "B", fileManager: .default), "Schlüssel von B bleiben")
    }

    /// A ready start never stops, and a session's store beside the shared place is spared like the old place.
    @Test func gewoehnlicherStartIstBereitUndSchontDieSitzung() throws {
        let basis = try ordner()
        let alt = basis.appendingPathComponent("alt/matrix"), neu = basis.appendingPathComponent("gruppe/matrix")
        try store(in: neu, device: "A")
        #expect(PushAblage.zumStart(alt: alt, neu: neu, userID: "@ich:lab", deviceID: "A") == (.keineNoetig, true))
        let eigener = basis.appendingPathComponent("gruppe/matrix-abgelegt-5")
        try store(in: eigener, device: "A")
        #expect(PushAblage.resteEntfernen(neu: neu, alt: nil, schonen: (userID: "@ich:lab", deviceID: "A")).isEmpty)
        #expect(FileManager.default.fileExists(atPath: eigener.path))
    }
}

/// Fails every rename of `alt` and every rename back from a put-aside copy while `scheitert` holds, as on a volume that
/// refuses renames for a moment.
private final class UmbenennenScheitert: FileManager, @unchecked Sendable {
    let alt: URL
    var scheitert = true

    init(alt: URL) {
        self.alt = alt
        super.init()
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        let quelle = srcURL.standardizedFileURL.path
        if scheitert, quelle == alt.standardizedFileURL.path || srcURL.lastPathComponent.contains("-abgelegt-") {
            throw CocoaError(.fileWriteVolumeReadOnly)
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}

/// Moves like the system, except the move of `alt`, which fails as on a full or locked volume.
private final class ZweiterUmzugScheitert: FileManager, @unchecked Sendable {
    let alt: URL
    private(set) var versuche = 0

    init(alt: URL) {
        self.alt = alt
        super.init()
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        versuche += 1
        if srcURL.standardizedFileURL.path == alt.standardizedFileURL.path { throw CocoaError(.fileWriteVolumeReadOnly) }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}
