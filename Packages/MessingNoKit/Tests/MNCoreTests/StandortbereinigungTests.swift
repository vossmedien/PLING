import CryptoKit
import Foundation
import MNTestSupport
import Testing
import UniformTypeIdentifiers
@testable import MNCore

/// #44: a picture leaves without the place it was taken, and nothing else about it changes. Invented pictures with
/// invented coordinates only (`Standortbild`); the reading side asks ImageIO itself and looks at the raw bytes.
@Suite struct StandortbereinigungTests {
    private let ordner: URL

    init() throws {
        ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-standort-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
    }

    private func datei(_ name: String) -> URL { ordner.appendingPathComponent(name) }

    private func sha(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    static let formate: [(String, UTType)] = [("jpg", .jpeg), ("heic", .heic), ("png", .png), ("tiff", .tiff)]

    @Test(arguments: formate)
    func derStandortIstWegUndDasBildBleibt(endung: String, typ: UTType) throws {
        let url = datei("foto.\(endung)")
        try Standortbild.schreibe(typ, nach: url)
        let vorher = Standortbild.befund(url)
        let pixelVorher = try #require(Standortbild.rohpixel(url))
        #expect(!vorher.standort.isEmpty && vorher.datumInBytes, "das Testbild trägt einen GPS-Block: \(vorher)")
        #expect(Standortbereinigung.hatStandort(url))

        let ergebnis = Standortbereinigung.bereinige(url)

        guard case .bereinigt(let weg) = ergebnis else {
            Issue.record("\(endung): \(ergebnis)")
            return
        }
        // JPEG and HEIC must take the way that does not touch the compressed picture.
        if typ == .jpeg || typ == .heic { #expect(weg == .verlustfrei) }
        let nachher = Standortbild.befund(url)
        #expect(nachher.standort.isEmpty, "kein GPS-Feld mehr, weder EXIF noch XMP: \(nachher.standort)")
        #expect(!nachher.datumInBytes, "auch in den rohen Bytes steht der GPS-Block nicht mehr")
        #expect(!Standortbereinigung.hatStandort(url))
        #expect(nachher.ausrichtung == Standortbild.ausrichtung)
        #expect(nachher.aufnahmezeit == Standortbild.aufnahmezeit)
        #expect(nachher.kamera == Standortbild.kamera)
        #expect(nachher.profil == Standortbild.profil)
        #expect(nachher.breite == vorher.breite && nachher.hoehe == vorher.hoehe && nachher.anzahl == 1)
        #expect(Standortbild.rohpixel(url) == pixelVorher, "jeder Pixel wie vorher")
        let inhalt = try FileManager.default.contentsOfDirectory(atPath: ordner.path)
        #expect(inhalt == ["foto.\(endung)"], "keine Zwischendatei bleibt liegen: \(inhalt)")
    }

    @Test func einJPEGWirdNichtNeuKomprimiert() throws {
        let url = datei("foto.jpg")
        try Standortbild.schreibe(.jpeg, nach: url)
        let scanVorher = try #require(Standortbild.jpegScan(try Data(contentsOf: url)))
        #expect(Standortbereinigung.bereinige(url) == .bereinigt(.verlustfrei))
        #expect(Standortbild.jpegScan(try Data(contentsOf: url)) == scanVorher, "die komprimierten Bilddaten sind dieselben Bytes")
    }

    @Test(arguments: formate)
    func ohneStandortBleibtDieDateiBytegleich(endung: String, typ: UTType) throws {
        let url = datei("ohne.\(endung)")
        try Standortbild.schreibe(typ, nach: url, mitStandort: false)
        #expect(Standortbild.befund(url).standort.isEmpty)
        let vorher = try sha(url)
        #expect(Standortbereinigung.bereinige(url) == .unveraendert)
        #expect(try sha(url) == vorher)
    }

    /// An iPhone photo carries an HDR gain map beside the picture; it must survive the lossless way.
    @Test(arguments: [("jpg", UTType.jpeg), ("heic", UTType.heic)])
    func dieVerstaerkungskarteBleibt(endung: String, typ: UTType) throws {
        let url = datei("hdr.\(endung)")
        try Standortbild.schreibe(typ, nach: url, zusatz: true)
        #expect(Standortbild.befund(url).verstaerkungskarte)
        #expect(Standortbereinigung.bereinige(url) == .bereinigt(.verlustfrei))
        let nachher = Standortbild.befund(url)
        #expect(nachher.verstaerkungskarte && nachher.standort.isEmpty)
    }

    /// PNG and TIFF are written again when the lossless copy keeps GPS fields: every sample depth and layout comes
    /// back bit for bit, also a picture without a profile.
    @Test(arguments: [("alpha.png", Standortbild.Form(alpha: true)),
                      ("tief.png", Standortbild.Form(bits: 16)),
                      ("grau.png", Standortbild.Form(grau: true)),
                      ("tief.tiff", Standortbild.Form(bits: 16, alpha: true)),
                      ("grau.tiff", Standortbild.Form(grau: true))])
    func jedeBildformBleibtPixelgleich(name: String, form: Standortbild.Form) throws {
        let url = datei(name)
        let typ: UTType = name.hasSuffix("png") ? .png : .tiff
        try Standortbild.schreibe(typ, nach: url, bilder: [Standortbild.bild(form: form)])
        let pixelVorher = try #require(Standortbild.rohpixel(url))
        guard case .bereinigt = Standortbereinigung.bereinige(url) else {
            Issue.record("\(name) wurde nicht bereinigt")
            return
        }
        #expect(Standortbild.befund(url).standort.isEmpty)
        #expect(Standortbild.rohpixel(url) == pixelVorher)
    }

    @Test func einMehrseitigesTIFFBehaeltAlleSeiten() throws {
        let url = datei("zwei.tiff")
        let seiten = [Standortbild.bild(), Standortbild.bild(breite: 80, hoehe: 50, form: .init(saat: 7))]
        try Standortbild.schreibe(.tiff, nach: url, bilder: seiten)
        let vorher = try (0..<2).map { try #require(Standortbild.rohpixel(url, bild: $0)) }
        guard case .bereinigt = Standortbereinigung.bereinige(url) else {
            Issue.record("mehrseitiges TIFF wurde nicht bereinigt")
            return
        }
        let nachher = Standortbild.befund(url)
        #expect(nachher.anzahl == 2 && nachher.standort.isEmpty, "beide Seiten ohne Standort: \(nachher.standort)")
        #expect((0..<2).map { Standortbild.rohpixel(url, bild: $0) } == vorher)
    }

    /// ImageIO has no lossless metadata rewrite for GIF (nor AVIF, WebP, RAW). Such a picture with a GPS block is
    /// refused and left as it was, so the caller can stop the send; it is never rewritten lossy and never passed on.
    @Test func einFormatOhneVerlustfreienWegScheitertUndBleibtWieEsWar() throws {
        let url = datei("bewegt.gif")
        try Standortbild.schreibe(.gif, nach: url)
        #expect(!Standortbild.befund(url).standort.isEmpty)
        let vorher = try sha(url)
        #expect(Standortbereinigung.bereinige(url) == .gescheitert)
        #expect(try sha(url) == vorher)
        #expect(Standortbereinigung.hatStandort(url), "der Aufrufer sieht weiter, dass der Standort drin ist")
        let inhalt = try FileManager.default.contentsOfDirectory(atPath: ordner.path)
        #expect(inhalt == ["bewegt.gif"], "keine Zwischendatei bleibt liegen: \(inhalt)")
    }

    @Test func wasKeinBildIstBleibtUnberuehrt() throws {
        let text = datei("notiz.txt")
        try Data("erfundener Text, WGS-84".utf8).write(to: text)
        let vorher = try sha(text)
        #expect(Standortbereinigung.bereinige(text) == .unveraendert)
        #expect(try sha(text) == vorher)
        #expect(Standortbereinigung.bereinige(datei("fehlt.jpg")) == .unveraendert)
        #expect(!Standortbereinigung.hatStandort(datei("fehlt.jpg")))
    }

    @Test func dieMeldungNenntDateiUndFolge() {
        let text = Standortbereinigung.meldung(dateiname: "foto.avif")
        #expect(text.contains("foto.avif") && text.contains("Aufnahmeort") && text.contains("nicht gesendet"))
    }
}
