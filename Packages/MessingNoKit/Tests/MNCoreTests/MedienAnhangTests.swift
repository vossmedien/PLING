import Foundation
import ImageIO
import Testing
@testable import MNCore

@Suite struct MedienNameTests {
    @Test(arguments: [
        "../../Library/LaunchAgents/x.plist",
        "/etc/x.plist",
        "C:\\Windows\\x.plist",
        "a:b/x.plist",
    ])
    func aSenderCannotLeaveTheTemporaryDirectory(name: String) {
        let sicher = MedienName.sicher(name)
        #expect(!sicher.contains("/"))
        #expect(!sicher.contains(":"))
        #expect(!sicher.contains("\\"))
        #expect(!sicher.hasPrefix(".."))
        #expect(sicher.hasSuffix("x.plist"))
    }

    @Test func directionAndControlCharactersNeverReachAFileName() {
        let boese = "foto\u{0}\u{202E}gnp.exe"
        let sicher = MedienName.sicher(boese)
        #expect(!sicher.contains("\u{0}"))
        #expect(!sicher.contains("\u{202E}"))
        #expect(sicher == "fotognp.exe")
    }

    @Test func dotsOnlyBecomeAFile() {
        for name in ["", ".", "..", "...", "   ", "/", "//"] {
            #expect(MedienName.sicher(name) == "anhang")
        }
    }

    @Test func anOverlongNameKeepsItsExtension() {
        let lang = String(repeating: "a", count: 400) + ".pdf"
        let sicher = MedienName.sicher(lang)
        #expect(sicher.count <= MedienName.grenze)
        #expect(sicher.hasSuffix(".pdf"))
    }

    @Test func activeContentBecomesText() {
        #expect(MedienName.endung(fuer: "rechnung.html") == "txt")
        #expect(MedienName.endung(fuer: "logo.SVG") == "txt")
        #expect(MedienName.endung(fuer: "start.sh") == "txt")
        #expect(MedienName.dateiname(fuer: "rechnung.html") == "rechnung.txt")
        #expect(MedienName.anzeige("rechnung.html") == "rechnung.html (als Text)")
    }

    @Test func ordinaryExtensionsStay() {
        #expect(MedienName.dateiname(fuer: "Bericht.PDF") == "Bericht.pdf")
        #expect(MedienName.dateiname(fuer: "foto.jpeg") == "foto.jpeg")
        #expect(MedienName.endung(fuer: "ohne-endung") == "")
        #expect(MedienName.endung(fuer: "datei.weird!ext") == "")
    }

    @Test func theShareCopyIsOneFlatFileWithTheSenderName() {
        let name = MedienName.teilenDateiname(fuer: "urlaub/../Bericht: 2026.pdf")
        #expect(name.range(of: "^mn-share-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}-",
                          options: .regularExpression) != nil)
        #expect(!name.contains("/"))
        #expect(name.hasSuffix("-Bericht_ 2026.pdf"))
    }

    @Test(arguments: [
        ("foto.JPG", MedienArt.bild),
        ("animation.gif", MedienArt.gif),
        ("clip.mp4", MedienArt.video),
        ("sprache.m4a", MedienArt.audio),
        ("bericht.pdf", MedienArt.pdf),
        ("tabelle.xlsx", MedienArt.office),
        ("notiz.txt", MedienArt.text),
        ("paket.zip", MedienArt.archiv),
        ("unbekannt.bin", MedienArt.anderer),
        ("seite.html", MedienArt.aktiverInhalt),
        ("bild.svg", MedienArt.aktiverInhalt),
    ])
    func everyKindIsNamed(name: String, art: MedienArt) {
        #expect(MedienArt.aus(name: name) == art)
    }
}

@MainActor
@Suite struct MedienLadenTests {
    /// Counts loads and hands back an invented file; no network, no real content.
    final class Quelle: @unchecked Sendable {
        private let lock = NSLock()
        private var aufrufe = 0
        var sollFehlschlagen = false
        var verzoegerung: Duration = .milliseconds(30)
        private let datei: URL

        init() throws {
            datei = FileManager.default.temporaryDirectory.appendingPathComponent("mn-test-\(UUID().uuidString).txt")
            try Data("erfunden".utf8).write(to: datei)
        }

        deinit { try? FileManager.default.removeItem(at: datei) }

        var anzahl: Int { lock.withLock { aufrufe } }

        func laden() async throws -> MedienInhalt {
            lock.withLock { aufrufe += 1 }
            try await Task.sleep(for: verzoegerung)
            if sollFehlschlagen { throw MedienFehler.nichtVorhanden }
            return .datei(datei)
        }
    }

    @Test func oneTapStartsExactlyOneLoad() async throws {
        let quelle = try Quelle()
        let laden = MedienLaden()
        async let erster = laden.oeffnen { try await quelle.laden() }
        async let zweiter = laden.oeffnen { try await quelle.laden() }
        let ergebnisse = await [erster, zweiter]
        #expect(quelle.anzahl == 1)
        #expect(ergebnisse.allSatisfy { $0 != nil })
        #expect(laden.zustand == .fertig)
    }

    @Test func aFailureStaysVisibleAndCanBeRepeated() async throws {
        let quelle = try Quelle()
        let laden = MedienLaden()
        quelle.sollFehlschlagen = true
        let erst = await laden.oeffnen { try await quelle.laden() }
        #expect(erst == nil)
        #expect(laden.zustand == .fehler(MedienFehler.nichtVorhanden.rawValue))
        #expect(laden.fehlertext == MedienFehler.nichtVorhanden.rawValue)

        quelle.sollFehlschlagen = false
        let zweit = await laden.wiederholen()
        #expect(zweit != nil)
        #expect(laden.zustand == .fertig)
        #expect(quelle.anzahl == 2)
    }

    @Test func closingRemovesTheDecryptedFile() async throws {
        let quelle = try Quelle()
        let laden = MedienLaden()
        let inhalt = await laden.oeffnen { try await quelle.laden() }
        guard case .datei(let url)? = inhalt else {
            Issue.record("keine Datei geladen")
            return
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        laden.schliessen()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(laden.zustand == .leer)
    }

    @Test func anUnknownErrorIsNamedNeutrally() async {
        let laden = MedienLaden()
        let inhalt = await laden.oeffnen { throw NSError(domain: "erfunden", code: 7) }
        #expect(inhalt == nil)
        #expect(laden.fehlertext == MedienFehler.unbekannt.rawValue)
    }

    @Test func theLoaderClaimsNoNetworkCauseItCannotKnow() async {
        // The conversation maps a real URLError before the loader sees it; the loader itself stays neutral.
        let laden = MedienLaden()
        let inhalt = await laden.oeffnen { throw URLError(.cannotConnectToHost) }
        #expect(inhalt == nil)
        #expect(laden.fehlertext == MedienFehler.unbekannt.rawValue)
    }

    @Test func theErrorTextsAreDistinct() {
        let texte = Set([MedienFehler.nichtVorhanden, .zuGross, .schreiben, .netz, .unbekannt]
            .map(\.rawValue))
        #expect(texte.count == 5)
    }

    @Test func aDeclaredSizeOverTheCeilingIsRefusedBeforeLoading() {
        #expect(throws: MedienFehler.zuGross) {
            try MedienGroesse.pruefe(deklariert: MedienGroesse.maxBytesLesen + 1)
        }
        #expect(throws: Never.self) {
            try MedienGroesse.pruefe(deklariert: MedienGroesse.maxBytesLesen)
        }
        #expect(throws: Never.self) {
            try MedienGroesse.pruefe(deklariert: nil)
        }
    }

    /// The run wrote a file, then the viewer closed: the late result must not stay on disk or in the state.
    @Test func aLoadCancelledDuringLoadingLeavesNoFileAndNoState() async throws {
        let datei = try Datei()
        let laden = MedienLaden()
        let gestartet = StartMarke()
        let lauf = Task {
            await laden.oeffnen {
                gestartet.setzen()
                try? await Task.sleep(for: .milliseconds(250))
                return .datei(datei.url)
            }
        }
        // Wait until the run has started instead of guessing a sleep.
        let ende = ContinuousClock.now + .seconds(10)
        while !gestartet.gesetzt, ContinuousClock.now < ende {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(laden.zustand == .laedt)
        laden.schliessen()
        _ = await lauf.value
        #expect(laden.zustand == .leer)
        #expect(laden.inhalt == nil)
        #expect(!datei.existiert)
    }

    /// Closing during the first run and opening a second: the newer file wins, the older one is removed.
    @Test func anOlderRunCannotOverwriteTheNewerOne() async throws {
        let alt = try Datei()
        let neu = try Datei()
        let laden = MedienLaden()
        let erster = Task {
            await laden.oeffnen {
                try? await Task.sleep(for: .milliseconds(300))
                return .datei(alt.url)
            }
        }
        try? await Task.sleep(for: .milliseconds(60))
        laden.schliessen()
        let zweiter = await laden.oeffnen { .datei(neu.url) }
        guard case .datei(let geliefert)? = zweiter else {
            Issue.record("zweiter Lauf lieferte keine Datei")
            return
        }
        #expect(geliefert == neu.url)
        _ = await erster.value
        #expect(laden.zustand == .fertig)
        guard case .datei(let aktuell)? = laden.inhalt else {
            Issue.record("kein Inhalt nach dem zweiten Lauf")
            return
        }
        #expect(aktuell == neu.url)
        #expect(!alt.existiert, "die Datei des abgebrochenen Laufs bleibt nicht liegen")
    }

    /// The owner removes the decrypted file (the conversation knows its temporaries), not the loader itself.
    @Test func closingHandsTheFileToTheOwnersCleanup() async throws {
        let datei = try Datei()
        var entfernt: [URL] = []
        let laden = MedienLaden()
        _ = await laden.oeffnen({ .datei(datei.url) }, raeume: { entfernt.append($0) })
        laden.schliessen()
        #expect(entfernt == [datei.url])
    }

    /// An invented file with a unique name; removes itself when the test leaves it behind.
    private final class Datei {
        let url: URL
        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-test-\(UUID().uuidString).txt")
            try Data("erfunden".utf8).write(to: url)
        }
        var existiert: Bool { FileManager.default.fileExists(atPath: url.path) }
        deinit { try? FileManager.default.removeItem(at: url) }
    }
}

@Suite struct MedienBlaetternTests {
    @Test func pagingWrapsInBothDirections() {
        #expect(MedienBlaettern.naechste(0, anzahl: 3) == 1)
        #expect(MedienBlaettern.naechste(2, anzahl: 3) == 0)
        #expect(MedienBlaettern.vorige(0, anzahl: 3) == 2)
        #expect(MedienBlaettern.vorige(2, anzahl: 3) == 1)
        #expect(MedienBlaettern.naechste(0, anzahl: 0) == 0)
        #expect(MedienBlaettern.vorige(0, anzahl: 0) == 0)
        #expect(MedienBlaettern.naechste(9, anzahl: 4) == 2)
    }
}

@Suite struct MedienBildpruefungTests {
    @Test func aDrawnPictureCountsAsAPicture() throws {
        let farbraum = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: farbraum,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let bild = try #require(context.makeImage())
        let daten = NSMutableData()
        let ziel = try #require(CGImageDestinationCreateWithData(daten, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(ziel, bild, nil)
        #expect(CGImageDestinationFinalize(ziel))
        #expect(MedienBildpruefung.dekodierbar(daten as Data))
    }

    @Test func textAndEmptyBytesAreNoPicture() {
        #expect(!MedienBildpruefung.dekodierbar(Data("kein bild".utf8)))
        #expect(!MedienBildpruefung.dekodierbar(Data()))
    }
}

@Suite struct MedienBildTests {
    /// 100 Megapixel, solid grey: the decode must land at display size, not as a 400 MB bitmap.
    @Test func aHundredMegapixelPictureIsDecodedAtDisplaySize() throws {
        let breite = 10_000, hoehe = 10_000
        let farbraum = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: farbraum,
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: breite, height: hoehe))
        let bild = try #require(context.makeImage())
        let daten = NSMutableData()
        let ziel = try #require(CGImageDestinationCreateWithData(daten, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(ziel, bild, nil)
        #expect(CGImageDestinationFinalize(ziel))
        let klein = try #require(MedienBild.verkleinert(daten as Data, maxPixel: 2048))
        let groesse = try #require(MedienBild.pixelgroesse(klein))
        #expect(max(groesse.breite, groesse.hoehe) <= 2048)
    }

    @Test func textIsNoPictureForTheResizer() {
        #expect(MedienBild.verkleinert(Data("kein bild".utf8), maxPixel: 512) == nil)
    }
}

@Suite struct MedienTorTests {
    @Test func onlyTheAllowedNumberRunsAtATime() async throws {
        let tor = MedienTor(grenze: 1)
        let erster = try await tor.eintreten()
        let zweiter = Task { try await tor.eintreten() }
        try? await Task.sleep(for: .milliseconds(50))
        let vorher = await tor.laufend
        #expect(vorher == 1, "der zweite Abruf darf nicht gleichzeitig starten")
        await tor.freigeben(erster)
        let naechster = try await zweiter.value
        let nachher = await tor.laufend
        #expect(nachher == 1)
        await tor.freigeben(naechster)
        let leer = await tor.laufend
        #expect(leer == 0)
    }

    @Test func aCancelledWaiterNeverStarts() async throws {
        let tor = MedienTor(grenze: 1)
        let erster = try await tor.eintreten()
        let warten = Task { try await tor.eintreten() }
        try? await Task.sleep(for: .milliseconds(50))
        warten.cancel()
        let ergebnis = await warten.result
        #expect((try? ergebnis.get()) == nil)
        let laufend = await tor.laufend
        let wartende = await tor.wartende
        #expect(laufend == 1)
        #expect(wartende == 0, "der abgebrochene Wartende bleibt nicht in der Schlange")
        await tor.freigeben(erster)
        let nach = await tor.laufend
        #expect(nach == 0, "der abgebrochene Wartende startet nie")
    }

    @Test func aThirdFetchWaitsWhileTwoAreStillRunning() async throws {
        let tor = MedienTor(grenze: 2)
        let a = try await tor.eintreten()
        let b = try await tor.eintreten()
        let dritter = Task { try await tor.eintreten() }
        try? await Task.sleep(for: .milliseconds(50))
        let vorher = await tor.laufend
        #expect(vorher == 2, "der dritte Abruf startet nicht, solange zwei laufen")
        await tor.freigeben(a)
        let c = try await dritter.value
        let jetzt = await tor.laufend
        #expect(jetzt == 2)
        await tor.freigeben(b)
        await tor.freigeben(c)
        let leer = await tor.laufend
        #expect(leer == 0)
    }
}

@Suite struct MedienMimeTests {
    @Test func theMimeDecidesWhenNameAndMimeDisagree() {
        #expect(MedienArt.aus(name: "foto.pdf", mime: "image/png") == .bild)
        #expect(MedienArt.aus(name: "clip.txt", mime: "video/mp4") == .video)
        #expect(MedienArt.aus(name: "ton.bin", mime: "audio/wav") == .audio)
        #expect(MedienArt.aus(name: "bericht.dat", mime: "application/pdf") == .pdf)
    }

    @Test func activeContentWinsEvenWithAHarmlessName() {
        #expect(MedienArt.aus(name: "harmlos.jpg", mime: "text/html") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "seite.html", mime: "image/png") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "bild.svg", mime: nil) == .aktiverInhalt)
    }

    @Test func mimeParametersDoNotChangeTheType() {
        #expect(MedienArt.aus(name: "seite.html", mime: "text/html; charset=utf-8") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "tabelle.docx",
                              mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document; charset=utf-8")
                == .office)
        #expect(MedienArt.aus(name: "notiz.txt", mime: "text/plain; charset=UTF-8") == .text)
    }

    @Test func aMimeWithoutATypeFallsBackToTheExtension() {
        #expect(MedienArt.aus(name: "bericht.pdf", mime: "; charset=utf-8") == .pdf)
        #expect(MedienArt.aus(name: "seite.html", mime: "; charset=utf-8") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "tabelle.xlsx", mime: ";") == .office)
        #expect(MedienArt.aus(name: "ton.m4a", mime: "  ;charset") == .audio)
    }

    @Test func theActiveExtensionWinsOverAContradictingMime() {
        #expect(MedienArt.aus(name: "bericht.pdf.html", mime: "application/pdf") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "seite.html", mime: "application/pdf") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "bericht.html.pdf", mime: "text/html; charset=utf-8") == .aktiverInhalt)
        #expect(MedienArt.aus(name: "bericht.pdf", mime: "text/html") == .aktiverInhalt)
    }

    @Test func unknownContentIsNotPreviewed() {
        #expect(!MedienArt.aus(name: "daten.bin", mime: "application/octet-stream").darfVorschau)
        #expect(MedienArt.aus(name: "bericht.pdf", mime: "application/pdf").darfVorschau)
    }

    @Test func aColonStaysInsideTheName() {
        #expect(MedienName.sicher("Bericht: 2026.pdf") == "Bericht_ 2026.pdf")
        #expect(MedienName.sicher("a:b").hasSuffix("a_b"))
    }

    @Test func newerBidiCharactersAreRemoved() {
        for zeichen in ["\u{200E}", "\u{200F}", "\u{061C}", "\u{0085}"] {
            #expect(!MedienName.sicher("bild\(zeichen).png").contains(zeichen))
        }
    }
}

@Suite struct MedienOfficeMimeTests {
    @Test(arguments: [
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ])
    func openXmlOfficeIsOfficeAndNotActiveContent(mime: String) {
        #expect(MedienArt.aus(name: "datei.docx", mime: mime) == .office)
        #expect(MedienArt.aus(name: "datei.xlsx", mime: mime) == .office)
        #expect(MedienArt.aus(name: "datei.pptx", mime: mime) == .office)
    }

    @Test func aGenericMimeLeavesTheExtensionInCharge() {
        #expect(MedienArt.aus(name: "bericht.pdf", mime: "application/octet-stream") == .pdf)
        #expect(MedienArt.aus(name: "tabelle.xlsx", mime: "application/octet-stream") == .office)
        #expect(MedienArt.aus(name: "seite.html", mime: "application/octet-stream") == .aktiverInhalt)
    }

    @Test func videosWithoutTheirOwnThumbnailNeverUseTheVideoSource() {
        #expect(MedienVorschau.quelle(istVideo: true, hatThumbnail: false, hatMedien: true) == .keine)
        #expect(MedienVorschau.quelle(istVideo: true, hatThumbnail: true, hatMedien: true) == .vorschau)
        #expect(MedienVorschau.quelle(istVideo: false, hatThumbnail: false, hatMedien: true) == .medien)
        #expect(MedienVorschau.quelle(istVideo: false, hatThumbnail: true, hatMedien: true) == .vorschau)
    }
}

@Suite struct MedienBildDekodierungTests {
    @Test func theDisplayPictureIsDecodedAndBounded() throws {
        let context = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let bild = try #require(context.makeImage())
        let daten = NSMutableData()
        let ziel = try #require(CGImageDestinationCreateWithData(daten, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(ziel, bild, nil)
        #expect(CGImageDestinationFinalize(ziel))
        let cg = try #require(MedienBild.cgBild(daten as Data, maxPixel: 10))
        #expect(max(cg.width, cg.height) <= 10)
    }
}

@Suite struct AnhangAnzeigeTests {
    @Test func theSymbolFollowsTheType() {
        #expect(AnhangAnzeige.symbol(mime: "application/pdf", name: "x") == "doc.richtext")
        #expect(AnhangAnzeige.symbol(mime: nil, name: "Foto äöü.PNG") == "photo")
        #expect(AnhangAnzeige.symbol(mime: "video/mp4", name: "clip") == "film")
        #expect(AnhangAnzeige.symbol(mime: "audio/mp4", name: "ton") == "waveform")
        #expect(AnhangAnzeige.symbol(mime: nil, name: "archiv.zip") == "archivebox")
        #expect(AnhangAnzeige.symbol(mime: nil, name: "notiz.txt") == "doc.text")
        #expect(AnhangAnzeige.symbol(mime: nil, name: "unbekannt") == "doc")
    }

    @Test func theTypeNameIsReadable() {
        #expect(AnhangAnzeige.typName(mime: "application/pdf", name: "x") == "PDF")
        #expect(AnhangAnzeige.typName(mime: "image/png", name: "x") == "Bild")
        #expect(AnhangAnzeige.typName(mime: "video/mp4", name: "x") == "Video")
        #expect(AnhangAnzeige.typName(mime: nil, name: "notiz.txt") == "TXT")
    }

    @Test func theSizeIsOnlyFormattedWhenKnown() {
        #expect(AnhangAnzeige.groesse(nil) == nil)
        #expect(AnhangAnzeige.groesse(-1) == nil)
        #expect(AnhangAnzeige.groesse(0)?.isEmpty == false)
        #expect(AnhangAnzeige.groesse(1_500_000)?.isEmpty == false)
    }
}

@Suite struct AnimierteGrenzeTests {
    @Test func aNormalGifStaysInsideTheBudget() {
        #expect(AnimierteGrenze.erlaubt(width: 480, height: 270, frames: 40))
        #expect(AnimierteGrenze.erlaubt(width: 1, height: 1, frames: 1))
    }

    @Test func aHugeFrameSetIsRejected() {
        #expect(!AnimierteGrenze.erlaubt(width: 10_000, height: 10_000, frames: 10))
        #expect(!AnimierteGrenze.erlaubt(width: 4096, height: 4096, frames: 10))
    }

    @Test func zeroDimensionsAreNoAnimation() {
        #expect(!AnimierteGrenze.erlaubt(width: 0, height: 100, frames: 2))
        #expect(!AnimierteGrenze.erlaubt(width: 100, height: 0, frames: 2))
        #expect(!AnimierteGrenze.erlaubt(width: 100, height: 100, frames: 0))
    }
}


/// Set inside the load closure, so the test knows the run has started without a wall clock.
private final class StartMarke: @unchecked Sendable {
    private let lock = NSLock()
    private var wert = false

    func setzen() { lock.withLock { wert = true } }
    var gesetzt: Bool { lock.withLock { wert } }
}
