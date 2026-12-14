import AVFoundation
import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

/// Lab (#64): a recorded voice message leaves through the real send path of `ConversationModel.sendVoice` against
/// the invented homeserver (`Scripts/perf/fake_homeserver.py`) and arrives there as Ogg/Opus with the fields a bridge
/// reads. The event and the uploaded bytes are read back from the server. Invented sound, invented account.
///
/// `handoffs/2026-11-12-sprachnachricht-format/labor.sh mac` starts the server, runs this suite and checks the
/// uploaded file with ffprobe; the iPhone run goes through the app (`LaborSprachnachricht`).
@MainActor @Suite(.serialized) struct SprachnachrichtLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER_SPRACHE"].flatMap(URL.init(string:))
    }

    @Test(.enabled(if: SprachnachrichtLabTests.server != nil), .timeLimit(.minutes(4)))
    func sprachnachrichtKommtAlsOggOpusBeimServerAn() async throws {
        let base = try #require(Self.server)
        _ = try await URLSession.shared.data(from: base.appendingPathComponent("_perf/sends-clear"))
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sprachlabor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let suite = Testsuite.name("sprachlabor")
        defer { Testsuite.entferne(suite) }
        let inbox = await konto(base, ordner: ordner, suite: suite)
        // A WhatsApp room when the server has one (the service of #64), otherwise a Matrix room: both get Ogg/Opus.
        let raum = try await warte {
            inbox.rooms.first { $0.network == .whatsapp } ?? inbox.rooms.first { $0.network == .matrix && !$0.name.contains("Status") }
        }
        inbox.selectRoom(id: raum.id)
        let chat = try await warte { inbox.conversation }
        _ = try await warte { chat.rows.isEmpty ? nil : true }
        #expect(chat.sprachnachrichtErlaubt)
        #expect(ConversationModel.sprachversand(raum.network) == .oggOpus)

        let aufnahme = try aufnahme(in: ordner)
        await chat.sendVoice(aufnahme, duration: 2)
        #expect(!FileManager.default.fileExists(atPath: aufnahme.path), "die AAC-Aufnahme ist durch die Ogg-Datei ersetzt")

        // The event as the server received it.
        let inhalt = try await warte { await self.sprachereignis(base) }
        let info = try #require(inhalt["info"] as? [String: Any])
        #expect(inhalt["msgtype"] as? String == "m.audio")
        #expect(inhalt["org.matrix.msc3245.voice"] != nil, "ohne die Marke wäre es eine Audiodatei, keine Sprachnachricht")
        #expect(info["mimetype"] as? String == "audio/ogg")
        #expect((info["duration"] as? NSNumber)?.intValue == 2000)
        #expect((inhalt["body"] as? String)?.hasSuffix(".ogg") == true)
        let audio = try #require(inhalt["org.matrix.msc1767.audio"] as? [String: Any])
        #expect((audio["duration"] as? NSNumber)?.intValue == 2000)
        #expect((audio["waveform"] as? [Any])?.count == Sprachwelle.anzahl)

        // The bytes as the server holds them: an Ogg stream that starts with the Opus header, of the declared size.
        let mxc = try #require((inhalt["url"] as? String).flatMap(URL.init(string:)))
        let pfad = "_matrix/client/v1/media/download/\(try #require(mxc.host))/\(mxc.lastPathComponent)"
        let (daten, _) = try await URLSession.shared.data(from: base.appendingPathComponent(pfad))
        #expect((info["size"] as? NSNumber)?.intValue == daten.count)
        #expect(daten.prefix(4) == Data("OggS".utf8))
        #expect(daten.dropFirst(28).prefix(8) == Data("OpusHead".utf8))

        // The chat shows it as a voice note with its length and waveform.
        let zeile = try await warte {
            chat.rows.lazy.compactMap { row -> ChatMessage? in
                guard case .message(let nachricht) = row, nachricht.isOwn, nachricht.mediaMime == "audio/ogg" else { return nil }
                return nachricht
            }.first
        }
        #expect(SDKMapping.isVoice(zeile.kind))
        #expect(zeile.voiceNote?.duration == 2)
        #expect(zeile.voiceNote?.waveform?.count == Sprachwelle.anzahl)

        // What came back from the server plays: the system reads the stream and prepares a player for it.
        let geladen = ordner.appendingPathComponent("vom-server.ogg")
        try daten.write(to: geladen)
        let m4a = ordner.appendingPathComponent("vom-server.m4a")
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: geladen), presetName: AVAssetExportPresetAppleM4A))
        try await export.export(to: m4a, as: .m4a)
        let player = try AVAudioPlayer(contentsOf: m4a)
        #expect(player.prepareToPlay())
        #expect(abs(player.duration - 2) < 0.1)
        print("labor.sprache netz=\(raum.network.rawValue) mimetype=\(info["mimetype"] ?? "-") bytes=\(daten.count) dauer=\(player.duration) mxc=\(mxc.absoluteString)")
    }

    /// The bridge bot's notice about a refused delivery (the server's invented "failed to download media", replying
    /// to an own event) reaches the chat as a short German line. The same replacement turns the notice of #64 into
    /// words; `DienstSprachregelnTests` holds the texts.
    @Test(.enabled(if: SprachnachrichtLabTests.server != nil), .timeLimit(.minutes(4)))
    func abgelehnteZustellungStehtAlsKurzeMeldungImChat() async throws {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sprachlabor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let suite = Testsuite.name("sprachlabor-meldung")
        defer { Testsuite.entferne(suite) }
        let inbox = await konto(base, ordner: ordner, suite: suite)
        let raum = try await warte { inbox.rooms.first { $0.name == "Medien" } }
        inbox.selectRoom(id: raum.id)
        let chat = try await warte { inbox.conversation }
        let hinweis = try await warte {
            chat.rows.lazy.compactMap { row -> ChatMessage? in
                guard case .message(let nachricht) = row, nachricht.bridgeFehlerFuer != nil else { return nil }
                return nachricht
            }.first
        }
        #expect(hinweis.body == "Nicht zugestellt: Die Datei kam bei der Bridge nicht an.")
        print("labor.meldung text=\(hinweis.body)")
    }

    // MARK: - Lab plumbing

    /// An invented account signed in at the lab server, with nothing shared with a real one.
    private func konto(_ base: URL, ordner: URL, suite: String) async -> InboxModel {
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: ordner.appendingPathComponent("matrix"),
                               defaults: Testsuite.defaults(name: suite),
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}),
                               repairTokens: MemoryRepairTokenStore())
        await inbox.login(homeserver: base.absoluteString, username: "sprach-labor", password: "erfundenes-passwort")
        return inbox
    }

    /// Two seconds of 440 Hz that grow from silence to full level, as AAC like the real recorder writes it.
    private func aufnahme(in ordner: URL) throws -> URL {
        let url = ordner.appendingPathComponent("messingno-\(UUID().uuidString).m4a")
        let rate = 44_100.0
        let ziel = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        let frames = AVAudioFrameCount(rate * 2)
        let puffer = try #require(AVAudioPCMBuffer(pcmFormat: ziel.processingFormat, frameCapacity: frames))
        let kanal = try #require(puffer.floatChannelData?[0])
        puffer.frameLength = frames
        for i in 0 ..< Int(frames) {
            kanal[i] = Float(i) / Float(frames) * sin(2 * .pi * 440 * Float(i) / Float(rate)) * 0.9
        }
        try ziel.write(from: puffer)
        return url
    }

    private struct Gesendet: Decodable { let path: String; let body: String }

    private func sprachereignis(_ base: URL) async -> [String: Any]? {
        guard let (daten, _) = try? await URLSession.shared.data(from: base.appendingPathComponent("_perf/sends")),
              let antwort = try? JSONDecoder().decode([String: [Gesendet]].self, from: daten),
              let senden = antwort["sends"]?.first(where: { $0.path.hasPrefix("send/m.room.message") && $0.body.contains("m.audio") })
        else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(senden.body.utf8)) as? [String: Any]
    }

    /// Waits for a lab state through `Warten`; the boundary guards against a hang and is never an expected duration.
    private func warte<T>(_ pruefung: () async throws -> T?) async throws -> T {
        guard let wert = try await Warten.wert(takt: .milliseconds(100), pruefung) else {
            throw LaborFehler("Zustand trat bis zur Hängegrenze nicht ein")
        }
        return wert
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}
