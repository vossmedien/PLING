import AVFoundation
import Foundation
import MNAccess
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// The voice preview pipeline with invented audio: real queue, real encrypted cache, a stub recognizer.
/// The waits below wait for their condition, never for a time span: the queue runs at utility priority, and in a loaded
/// full run it may start only seconds later. A real hang ends at the time limit.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct SprachvorschauTests {
    private let server = "hs.invalid"
    private let ts = Date(timeIntervalSince1970: 1_800_000_000)

    private func voiceRoom(_ id: String = "!raum:hs.invalid", direct: Bool = true,
                           sekunden: TimeInterval? = 42, zeit: Date? = nil) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Kontakt", network: .whatsapp,
                               preview: "🎤 Sprachnachricht", lastSender: "Kontakt", timestamp: zeit ?? ts, isDirect: direct)
        room.isVoiceLast = true
        room.voiceSeconds = sekunden
        return room
    }

    /// A real, if silent, audio file. The recognizer is a stub, so only its existence and lifetime matter here.
    private func inventiertesAudio(_ directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("mn-speech-test.m4a")
        var datei = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
        ])
        let puffer = AVAudioPCMBuffer(pcmFormat: datei.processingFormat, frameCapacity: 1_600)!
        puffer.frameLength = 1_600
        try datei.write(from: puffer)
        return url
    }

    private func warteBis(_ bedingung: @escaping @MainActor () -> Bool) async {
        while !bedingung() {
            guard !Task.isCancelled else {
                Issue.record("Bedingung bis zum Zeitlimit nicht erfüllt")
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func warteBisAsync(_ bedingung: @escaping () async -> Bool) async {
        while !(await bedingung()) {
            guard !Task.isCancelled else {
                Issue.record("Asynchrone Bedingung bis zum Zeitlimit nicht erfüllt")
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func aVoiceMessageBecomesAShortLineAndSurvivesTheRefresh() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let long = "Ich bin heute später dran, weil der Zug Verspätung hat. Danach komme ich direkt ins Büro und wir sprechen."
        let zaehler = Zaehler()
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { _ in SprachvorschauQuelle(eventID: "ereignis-1", datei: audio, sekunden: 42) },
            transkribiere: { _ in await zaehler.erhoehe(); return long },
            ausgenommen: { _ in false })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        #expect(lauf.text(fuer: raeume[0].id) == "Ich bin heute später dran, weil der Zug Verspätung hat.…")
        let ersterLauf = await zaehler.wert
        #expect(ersterLauf == 1)
        lauf.wendeAn(&raeume)
        #expect(raeume[0].rowLine == "🎤 Ich bin heute später dran, weil der Zug Verspätung hat.…")
        // A second offer for the same event neither fetches nor transcribes again.
        lauf.anbieten(raeume)
        try? await Task.sleep(for: .milliseconds(150))
        let zweiterLauf = await zaehler.wert
        #expect(zweiterLauf == 1)
        // A rebuilt row (the app refreshes it) gets the same line from the cache.
        var neu = [voiceRoom()]
        lauf.wendeAn(&neu)
        #expect(neu[0].sprachvorschau == raeume[0].sprachvorschau)
        await lauf.zuruecksetzen()
    }

    @Test func aShortTranscriptStandsVerbatimWithoutEllipsis() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in SprachvorschauQuelle(eventID: "kurz", datei: audio) },
            transkribiere: { _ in "Bin gleich da." },
            ausgenommen: { _ in false })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == "Bin gleich da.")
        #expect(raeume[0].rowLine == "🎤 Bin gleich da.")
    }

    @Test func anExcludedChatKeepsTheMicrophoneFallback() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let zaehler = Zaehler()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in Issue.record("excluded chat must not fetch audio"); return nil },
            transkribiere: { _ in await zaehler.erhoehe(); return "darf nicht erscheinen" },
            ausgenommen: { _ in true })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        try? await Task.sleep(for: .milliseconds(120))
        let aufrufe = await zaehler.wert
        #expect(aufrufe == 0)
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == nil)
        #expect(raeume[0].rowLine == "🎤 Sprachnachricht · 0:42")
    }

    @Test func anUnknownExclusionStateShowsNothing() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let zaehler = Zaehler()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in Issue.record("unknown exclusion must not fetch audio"); return nil },
            transkribiere: { _ in await zaehler.erhoehe(); return "darf nicht erscheinen" },
            ausgenommen: { _ in nil })
        lauf.anbieten([voiceRoom()])
        try? await Task.sleep(for: .milliseconds(120))
        let aufrufe = await zaehler.wert
        #expect(aufrufe == 0)
    }

    @Test func aFailedTranscriptionKeepsTheFallbackAndDoesNotInventText() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in SprachvorschauQuelle(eventID: "fehler", datei: audio) },
            transkribiere: { _ in nil },
            ausgenommen: { _ in false })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        try? await Task.sleep(for: .milliseconds(150))
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == nil)
        #expect(raeume[0].rowLine == "🎤 Sprachnachricht · 0:42")
    }

    @Test func aMessageWithoutKeyIsNotOffered() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        var raeume = [voiceRoom()]
        raeume[0].keyFailure = .unknown
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in Issue.record("a keyless message must not be fetched"); return nil },
            transkribiere: { _ in "nein" },
            ausgenommen: { _ in false })
        lauf.anbieten(raeume)
        try? await Task.sleep(for: .milliseconds(120))
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == nil)
        // The honest key notice stays the row's line; no voice preview is guessed for an unreadable message.
        #expect(raeume[0].rowLine.hasPrefix("🔒"))
    }

    @Test func aNewerMessageNeverInheritsTheOldLine() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in SprachvorschauQuelle(eventID: "alt", datei: audio) },
            transkribiere: { _ in "Alte Nachricht" },
            ausgenommen: { _ in false })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        var spaeter = raeume
        spaeter[0].timestamp = ts.addingTimeInterval(60)
        lauf.wendeAn(&spaeter)
        #expect(spaeter[0].sprachvorschau == nil)
        #expect(spaeter[0].rowLine == "🎤 Sprachnachricht · 0:42")
    }

    @Test func theCacheStoresOneLinePerEventAndKeepsItEncrypted() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = SprachvorschauAblage(directory: ordner, secrets: secrets)
        let erste = await ablage.speichere("Erste Fassung", eventID: "e1", roomID: "r1", messageDate: ts)
        let zweite = await ablage.speichere("Zweite Fassung", eventID: "e1", roomID: "r1", messageDate: ts)
        #expect(erste)
        #expect(zweite == false)
        let gespeichert = await ablage.text(for: "e1")
        #expect(gespeichert == "Erste Fassung")
        let roh = try Data(contentsOf: ordner.appendingPathComponent(SprachvorschauAblage.dateiname))
        #expect(!String(decoding: roh, as: UTF8.self).contains("Erste Fassung"))
        #expect(secrets.read(SprachvorschauAblage.keyAccount) != nil)
        await ablage.reset()
        let nachReset = await ablage.text(for: "e1")
        #expect(nachReset == nil)
        #expect(!FileManager.default.fileExists(atPath: ordner.appendingPathComponent(SprachvorschauAblage.dateiname).path))
        #expect(secrets.read(SprachvorschauAblage.keyAccount) == nil)
    }

    @Test func theSignOutAlsoDropsTheVoicePreviewKey() {
        #expect(SignOutCleanup.assistantKeyAccounts.contains(SprachvorschauAblage.keyAccount))
    }


    // MARK: Der echte Weg: LatestFact-Audio -> Classifier -> apply -> Zeile

    @Test func theRealRoomListPathKeepsTheVoiceMessageAndTheMicrophone() throws {
        let audio = AudioMessageContent(
            filename: "sprache.ogg", caption: nil, formattedCaption: nil,
            source: try MediaSource.fromUrl(url: "mxc://hs.invalid/sprache"),
            info: AudioInfo(duration: 42, size: 1_000, mimetype: "audio/ogg"),
            audio: nil, voice: nil)
        let content = TimelineItemContent.msgLike(content: MsgLikeContent(
            kind: .message(content: MessageContent(msgType: .audio(content: audio), body: "", isEdited: false, mentions: nil)),
            inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        let fact = LatestFact(.remote(timestamp: 1_800_000_000_000, sender: "@a:\(server)", isOwn: false,
                                      profile: .unavailable, content: content))
        let facts = RoomFacts(homeserver: server, name: "Kontakt", topic: nil, isInvite: false,
                              isDirectFlag: false, inviter: nil, heroes: ["@a:\(server)"],
                              serviceMembers: ["@whatsapp_dienst:\(server)"], joinedMembers: 2, memberEstimate: 2,
                              canSend: true, bridgeType: .dm, latest: fact)
        var room = RoomSummary(id: "!real:\(server)", name: "Kontakt", network: .whatsapp, preview: "")
        room.apply(RoomClassifier.classify(facts))
        #expect(room.isVoiceLast)
        #expect(room.voiceSeconds == 42)
        #expect(room.rowLine == "🎤 Sprachnachricht · 0:42")
    }

    // MARK: N16: erst Text, dann ausgenommen/unbekannt

    @Test func anExcludedChatLosesItsStoredLineAndTheFile() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let schalter = AusnahmeSchalter(false)
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { _ in SprachvorschauQuelle(eventID: "ereignis-1", datei: audio) },
            transkribiere: { _ in "Erste Fassung" },
            ausgenommen: { _ in await schalter.wert },
            wiederholung: 0.05, pruefungsAbstand: 0)
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].rowLine == "🎤 Erste Fassung")
        await schalter.setzen(true)
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) == nil }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == nil)
        #expect(raeume[0].rowLine == "🎤 Sprachnachricht · 0:42")
        await warteBisAsync { await ablage.text(for: "ereignis-1") == nil }
        let datei = await ablage.text(for: "ereignis-1")
        #expect(datei == nil)
    }

    @Test func anUnreadableExclusionStateRemovesTheStoredLine() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        await ablage.speichere("Alte Fassung", eventID: "e-alt", roomID: "!raum:hs.invalid", messageDate: ts)
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { _ in nil },
            transkribiere: { _ in "darf nicht erscheinen" },
            ausgenommen: { _ in nil }, pruefungsAbstand: 0)
        await lauf.lade()
        var raeume = [voiceRoom()]
        #expect(lauf.text(fuer: raeume[0].id) == "Alte Fassung")
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) == nil }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].sprachvorschau == nil)
        #expect(raeume[0].rowLine == "🎤 Sprachnachricht · 0:42")
        await warteBisAsync { await ablage.text(for: "e-alt") == nil }
        let datei = await ablage.text(for: "e-alt")
        #expect(datei == nil)
    }

    // MARK: Abmelden und neu anmelden

    @Test func aResetLetsTheNextSignInLoadStoredLinesAgain() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        await ablage.speichere("Erste Zeile", eventID: "e1", roomID: "r1", messageDate: ts)
        let lauf = SprachvorschauLauf(
            ablage: ablage, hole: { _ in nil }, transkribiere: { _ in nil }, ausgenommen: { _ in false })
        await lauf.lade()
        #expect(lauf.text(fuer: "r1") == "Erste Zeile")
        await lauf.zuruecksetzen()
        #expect(lauf.text(fuer: "r1") == nil)
        await ablage.speichere("Zweite Zeile", eventID: "e2", roomID: "r1", messageDate: ts)
        lauf.ladeFallsNoetig()
        await warteBis { lauf.text(fuer: "r1") == "Zweite Zeile" }
        #expect(lauf.text(fuer: "r1") == "Zweite Zeile")
    }

    // MARK: Vorübergehender Fehler wird wiederholt

    @Test func aTransientTranscriptionFailureIsRetried() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let fehlversuch = Fehlversuch()
        let uhr = Testuhr()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in SprachvorschauQuelle(eventID: "e1", datei: audio) },
            transkribiere: { _ in await fehlversuch.naechster() },
            ausgenommen: { _ in false }, wiederholung: 120, pruefungsAbstand: 0, jetzt: { uhr.jetzt })
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBisAsync { await fehlversuch.aufrufe == 1 }
        #expect(lauf.text(fuer: raeume[0].id) == nil)
        // The pause passes on the test clock, not on the wall. Offered again until the queue took the room back: the
        // first try may still be finishing when its call is counted.
        uhr.weiter(121)
        await warteBisAsync { lauf.anbieten(raeume); return await fehlversuch.aufrufe == 2 }
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        let aufrufe = await fehlversuch.aufrufe
        #expect(aufrufe == 2)
        #expect(lauf.text(fuer: raeume[0].id) == "Wieder da")
    }


    // MARK: Nachreview: Generationen, serielle Lesung, sofortiger Schalter, atomare Epoche

    @Test func aStaleExclusionCheckCannotEnterTheFreshState() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        await ablage.speichere("Alte Fassung", eventID: "e-alt", roomID: "!raum:hs.invalid", messageDate: ts)
        let tor = AusnahmeTor()
        let lauf = SprachvorschauLauf(
            ablage: ablage, hole: { _ in nil }, transkribiere: { _ in nil },
            ausgenommen: { _ in await tor.lesen() }, pruefungsAbstand: 0)
        await lauf.lade()
        lauf.anbieten([voiceRoom()])
        await warteBisAsync { await tor.wartet }
        await lauf.zuruecksetzen()
        await ablage.speichere("Neue Fassung", eventID: "e-neu", roomID: "!raum:hs.invalid", messageDate: ts)
        await lauf.lade()
        await tor.oeffnen(false)
        try? await Task.sleep(for: .milliseconds(120))
        var raeume = [voiceRoom()]
        lauf.wendeAn(&raeume)
        // The old check said "included" after sign-out; it must not revive the freshly loaded line.
        #expect(raeume[0].sprachvorschau == nil)
    }

    @Test func exclusionReadsRunOneAtATime() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let leser = ParallelLeser()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in nil }, transkribiere: { _ in nil },
            ausgenommen: { _ in await leser.lesen() }, pruefungsAbstand: 0)
        lauf.anbieten([voiceRoom("!a:hs.invalid"), voiceRoom("!b:hs.invalid")])
        await leser.warteAufZwei()
        let maximum = await leser.maximum
        #expect(maximum == 1)
    }

    @Test func theSwitchChangeClearsTheLineWithoutARoomRefresh() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let schalter = AusnahmeSchalter(false)
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { _ in SprachvorschauQuelle(eventID: "ereignis-1", datei: audio) },
            transkribiere: { _ in "Erste Fassung" },
            ausgenommen: { _ in await schalter.wert }, pruefungsAbstand: 0)
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) != nil }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].rowLine == "🎤 Erste Fassung")
        await schalter.setzen(true)
        lauf.ausnahmeGeaendert()
        lauf.wendeAn(&raeume)
        // No `anbieten` here: the switch change alone clears the row immediately.
        #expect(raeume[0].sprachvorschau == nil)
        #expect(raeume[0].rowLine == "🎤 Sprachnachricht · 0:42")
        await warteBis { lauf.text(fuer: raeume[0].id) == nil }
        await warteBisAsync { await ablage.text(for: "ereignis-1") == nil }
    }

    @Test func aWriteFromBeforeSignOutIsRejectedAtomically() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = SprachvorschauAblage(directory: ordner, secrets: secrets)
        let epoche = await ablage.aktuelleEpoche()
        await ablage.reset()
        let spaet = await ablage.speichere("Spät", eventID: "e", roomID: "r", messageDate: ts, epoche: epoche)
        #expect(spaet == false)
        let text = await ablage.text(for: "e")
        #expect(text == nil)
        #expect(secrets.read(SprachvorschauAblage.keyAccount) == nil)
        #expect(!FileManager.default.fileExists(atPath: ordner.appendingPathComponent(SprachvorschauAblage.dateiname).path))
        let neu = await ablage.aktuelleEpoche()
        let geschrieben = await ablage.speichere("Neu", eventID: "e2", roomID: "r", messageDate: ts, epoche: neu)
        #expect(geschrieben)
    }

    // MARK: Modellpfad InboxModel: Abmelden -> neu anmelden -> show

    @Test func theInboxReloadsStoredLinesAfterSignOutAndShow() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage())
        await ablage.speichere("Erste Zeile", eventID: "e1", roomID: "!raum:hs.invalid", messageDate: ts)
        let inbox = testInbox(ordner)
        await inbox.configureSprachvorschau(ablage: ablage, transcribe: { _ in "Neu" }, isExcluded: { _ in false })
        inbox.show([voiceRoom()])
        await warteBis { inbox.rooms.first?.sprachvorschau == "Erste Zeile" }
        #expect(inbox.rooms.first?.rowLine == "🎤 Erste Zeile")
        await inbox.logout()
        await warteBisAsync { await ablage.text(for: "e1") == nil }
        let ts2 = ts.addingTimeInterval(60)
        await ablage.speichere("Zweite Zeile", eventID: "e2", roomID: "!raum:hs.invalid", messageDate: ts2)
        inbox.show([voiceRoom(zeit: ts2)])
        await warteBis { inbox.rooms.first?.sprachvorschau == "Zweite Zeile" }
        #expect(inbox.rooms.first?.rowLine == "🎤 Zweite Zeile")
    }


    // MARK: Nachreview 3: Leselauf-IDs, Ladegeneration, Ablagerreihenfolge, Listenreihenfolge

    @Test func aSwitchChangeNeverStartsASecondExclusionRead() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let leser = LeserTor()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in SprachvorschauQuelle(eventID: "e2", datei: audio) },
            transkribiere: { _ in "Neu" },
            ausgenommen: { _ in await leser.lesen() }, pruefungsAbstand: 0)
        lauf.anbieten([voiceRoom()])
        await warteBisAsync { await leser.anzahl == 1 }
        lauf.ausnahmeGeaendert()
        try? await Task.sleep(for: .milliseconds(150))
        let maximum = await leser.maximum
        #expect(maximum == 1)
        await leser.oeffnen()
        await warteBis { lauf.text(fuer: "!raum:hs.invalid") == "Neu" }
    }

    @Test func aRunningLoadDoesNotWriteOldEntriesBackAfterSignOut() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let tor = Tor()
        let alt = SprachvorschauEintrag(eventID: "e-alt", roomID: "r1", text: "Alt", messageDate: ts)
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { _ in nil }, transkribiere: { _ in nil }, ausgenommen: { _ in false },
            ladeQuelle: { await tor.warten(); return [alt] })
        let laden = Task { await lauf.lade() }
        await warteBisAsync { await tor.wartet }
        await lauf.zuruecksetzen()
        await tor.oeffnen()
        await laden.value
        #expect(lauf.text(fuer: "r1") == nil)
    }

    @Test func aRemovalBeforeASaveDoesNotDeleteTheSave() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let audio = try inventiertesAudio(ordner)
        let tor = Tor()
        let ablage = SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage(),
                                          entferneHaken: { await tor.warten() })
        await ablage.speichere("Alt", eventID: "e1", roomID: "!raum:hs.invalid", messageDate: ts)
        let schalter = AusnahmeSchalter(false)
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { _ in SprachvorschauQuelle(eventID: "e2", datei: audio) },
            transkribiere: { _ in "Neu" },
            ausgenommen: { _ in await schalter.wert }, pruefungsAbstand: 0)
        await lauf.lade()
        var raeume = [voiceRoom()]
        lauf.anbieten(raeume)
        await warteBis { lauf.text(fuer: raeume[0].id) == "Alt" && lauf.anzeigeBereit(roomID: raeume[0].id) }
        lauf.wendeAn(&raeume)
        #expect(raeume[0].rowLine == "🎤 Alt")
        var auftraege = 0
        lauf.onAblageAuftrag = { auftraege += 1 }
        await schalter.setzen(true)
        lauf.ausnahmeGeaendert()
        await tor.warteBisBlockiert()
        await schalter.setzen(false)
        let spaeter = [voiceRoom(zeit: ts.addingTimeInterval(60))]
        lauf.anbieten(spaeter)
        // The save is queued behind the blocked removal; open only then, so the order is deterministic.
        await warteBis { auftraege >= 2 }
        await tor.oeffnen()
        await warteBis { lauf.text(fuer: spaeter[0].id) == "Neu" }
        let neu = await ablage.text(for: "e2")
        let alt = await ablage.text(for: "e1")
        #expect(neu == "Neu")
        #expect(alt == nil)
    }

    @Test func roomsAreOfferedInListOrder() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("sprachvorschau-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let folge = Quellenfolge()
        let lauf = SprachvorschauLauf(
            ablage: SprachvorschauAblage(directory: ordner, secrets: MemorySecretStorage()),
            hole: { id in await folge.merke(id); return nil },
            transkribiere: { _ in nil }, ausgenommen: { _ in false }, pruefungsAbstand: 0)
        let ids = ["!r7:hs.invalid", "!r3:hs.invalid", "!r5:hs.invalid", "!r1:hs.invalid",
                   "!r6:hs.invalid", "!r2:hs.invalid", "!r4:hs.invalid", "!r0:hs.invalid"]
        let raeume = ids.enumerated().map { index, id in
            voiceRoom(id, zeit: ts.addingTimeInterval(Double(-index)))
        }
        lauf.anbieten(raeume)
        await warteBisAsync { await folge.anzahl == ids.count }
        let gesehen = await folge.ids
        #expect(gesehen == ids)
    }

    private func testInbox(_ ordner: URL) -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        let defaults = Testsuite.defaults("messingno.sprachvorschau")
        return InboxModel(store: MemorySessionStore(session), dataDirectory: ordner.appendingPathComponent("daten"),
                          defaults: defaults,
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                         removeTemporaryMedia: {})).mitEigenenCaches()
    }

    @Test func groupsKeepTheSenderInFrontOfTheShortLine() {
        var room = voiceRoom("!gruppe:hs.invalid", direct: false)
        room.sprachvorschau = "Bis später…"
        #expect(room.rowLine == "Kontakt: 🎤 Bis später…")
        #expect(room.previewLine == "Kontakt: 🎤 Sprachnachricht")
    }
}

/// The test's clock for `SprachvorschauLauf`: time moves only when the test says so.
private final class Testuhr: @unchecked Sendable {
    private let sperre = NSLock()
    private var stand = Date(timeIntervalSince1970: 1_800_000_000)
    var jetzt: Date { sperre.withLock { stand } }
    func weiter(_ sekunden: TimeInterval) { sperre.withLock { stand.addTimeInterval(sekunden) } }
}

/// Counts recognizer calls across the queue's task.
private actor Zaehler {
    private(set) var wert = 0
    func erhoehe() { wert += 1 }
}

private actor AusnahmeSchalter {
    var wert: Bool?
    init(_ wert: Bool?) { self.wert = wert }
    func setzen(_ neu: Bool?) { wert = neu }
}

private actor Fehlversuch {
    private(set) var aufrufe = 0
    func naechster() -> String? {
        aufrufe += 1
        return aufrufe == 1 ? nil : "Wieder da"
    }
}

/// Blocks the first N16 read until the test opens it, so a check can survive a sign-out.
private actor AusnahmeTor {
    private(set) var wartet = false
    private var offen = false
    private var wert: Bool? = false
    func lesen() async -> Bool? {
        wartet = true
        while !offen { try? await Task.sleep(for: .milliseconds(10)) }
        return wert
    }
    func oeffnen(_ neu: Bool?) { wert = neu; offen = true }
}

/// Blocks until opened, for load and removal ordering. Continuations replace polling sleeps.
private actor Tor {
    private(set) var wartet = false
    private var offen = false
    private var wartende: [CheckedContinuation<Void, Never>] = []
    private var blockiertWartende: [CheckedContinuation<Void, Never>] = []

    func warten() async {
        wartet = true
        let blockiert = blockiertWartende
        blockiertWartende = []
        blockiert.forEach { $0.resume() }
        while !offen {
            await withCheckedContinuation { wartende.append($0) }
        }
    }

    /// Suspends until `warten()` has actually started; returns at once when it already has.
    func warteBisBlockiert() async {
        if wartet { return }
        await withCheckedContinuation { blockiertWartende.append($0) }
    }

    func oeffnen() {
        offen = true
        wartet = false
        let frei = wartende
        wartende = []
        frei.forEach { $0.resume() }
    }
}

/// Counts how many N16 reads run at the same time; the first one waits until the test opens it.
private actor LeserTor {
    private(set) var anzahl = 0
    private(set) var maximum = 0
    private(set) var wartet = false
    private var aktiv = 0
    private var offen = false
    func lesen() async -> Bool? {
        anzahl += 1
        aktiv += 1
        maximum = max(maximum, aktiv)
        if anzahl == 1 {
            wartet = true
            while !offen { try? await Task.sleep(for: .milliseconds(10)) }
        }
        aktiv -= 1
        return false
    }
    func oeffnen() { offen = true }
}

private actor Quellenfolge {
    private(set) var ids: [String] = []
    var anzahl: Int { ids.count }
    func merke(_ id: String) { ids.append(id) }
}

/// Counts how many N16 reads run at the same time.
private actor ParallelLeser {
    private(set) var anzahl = 0
    private(set) var maximum = 0
    private var aktiv = 0
    private var zweiWartende: [CheckedContinuation<Void, Never>] = []

    func lesen() async -> Bool? {
        anzahl += 1
        aktiv += 1
        maximum = max(maximum, aktiv)
        if anzahl == 2 {
            let wartende = zweiWartende
            zweiWartende = []
            wartende.forEach { $0.resume() }
        }
        try? await Task.sleep(for: .milliseconds(40))
        aktiv -= 1
        return false
    }

    /// Suspends until the second read has started; no polling sleep decides this test.
    func warteAufZwei() async {
        if anzahl >= 2 { return }
        await withCheckedContinuation { zweiWartende.append($0) }
    }
}
