#if DEBUG
import AVFoundation
import MNMatrix

/// Lab only (#64): the iPhone app sends an invented tone through the real `ConversationModel.sendVoice`, then loads
/// its own voice note back and prepares it the way the bubble and the transcript do. Active only with
/// `MN_DEBUG_SPRACHE=1`, for the lab login on a loopback homeserver and in the chat `MN_DEBUG_ROOM` names: a real
/// account or another chat never gets the tone. No microphone, no real recording.
/// Writes `sprachnachricht.txt` into the app's documents; `handoffs/2026-11-12-sprachnachricht-format/labor.sh`
/// reads it and checks the uploaded file on the server.
@MainActor
enum LaborSprachnachricht {
    static var aktiv: Bool { ProcessInfo.processInfo.environment["MN_DEBUG_SPRACHE"] == "1" }

    private static var pfad: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sprachnachricht.txt")
    }

    private static func protokoll(_ zeile: String) {
        print(zeile)
        let bisher = (try? String(contentsOf: pfad, encoding: .utf8)) ?? ""
        try? (bisher + zeile + "\n").write(to: pfad, atomically: true, encoding: .utf8)
    }

    static func laufen(inbox: InboxModel) async {
        try? FileManager.default.removeItem(at: pfad)
        guard let raumname = ProcessInfo.processInfo.environment["MN_DEBUG_ROOM"] else {
            return protokoll("labor.sprache.ios fehler=kein-raum")
        }
        // Only the lab account on a loopback server, and only the one invented chat the run asked for.
        let chat = await warte(sekunden: 90) { () -> ConversationModel? in
            guard LaborAnmeldungRegel.istLaborkonto(laborAktiv: LaborAnmeldung.laborAktiv,
                                                    gespeicherterServer: inbox.storedHomeserver),
                  let offen = inbox.conversation, !offen.rows.isEmpty,
                  inbox.rooms.first(where: { $0.id == offen.roomID })?.name == raumname else { return nil }
            return offen
        }
        guard let chat else { return protokoll("labor.sprache.ios fehler=chat raeume=\(inbox.rooms.count)") }
        guard chat.sprachnachrichtErlaubt, let neu = try? aufnahme(), let alt = try? aufnahme() else {
            return protokoll("labor.sprache.ios fehler=vorbereitung erlaubt=\(chat.sprachnachrichtErlaubt)")
        }
        await chat.sendVoice(neu, duration: 2)
        let zeile = await warte(sekunden: 60) {
            chat.rows.lazy.compactMap { row -> ChatMessage? in
                guard case .message(let nachricht) = row, nachricht.isOwn, nachricht.voiceNote != nil,
                      nachricht.sendState == .sent, nachricht.mediaURL != nil else { return nil }
                return nachricht
            }.first
        }
        guard let zeile else { return protokoll("labor.sprache.ios fehler=zeile fehlertext=\(chat.errorMessage ?? "-")") }
        protokoll("labor.sprache.ios gesendet mimetype=\(zeile.mediaMime ?? "-") dauer=\(zeile.voiceNote?.duration ?? -1) "
            + "welle=\(zeile.voiceNote?.waveform?.count ?? 0)")

        // Playback of the new note: the file comes back from the server and becomes a prepared player.
        var neuDauer = -1.0
        if let datei = await chat.mediaFile(for: zeile, fileName: "labor-sprache.ogg"),
           let player = try? await AudioWiedergabe.player(fuer: datei) {
            neuDauer = player.duration
        }
        // The transcript and the spoken preview read a voice note through `AudioTranscode.m4a`.
        var vorschauDauer = -1.0
        if let datei = await chat.mediaFile(for: zeile, fileName: "labor-vorschau.ogg") {
            if let m4a = try? await AudioTranscode.m4a(from: datei), let lesbar = try? AVAudioFile(forReading: m4a) {
                vorschauDauer = Double(lesbar.length) / lesbar.processingFormat.sampleRate
                if m4a != datei { try? FileManager.default.removeItem(at: m4a) }
            }
            try? FileManager.default.removeItem(at: datei)
        }
        // A voice note from an older build is AAC in an MP4 container.
        let altDauer = (try? await AudioWiedergabe.player(fuer: alt))?.duration ?? -1
        let bestanden = zeile.mediaMime == "audio/ogg" && abs(neuDauer - 2) < 0.1 && abs(vorschauDauer - 2) < 0.1
            && abs(altDauer - 2) < 0.1
        protokoll("labor.sprache.ios wiedergabe_neu=\(neuDauer) vorschau=\(vorschauDauer) wiedergabe_alt_mp4=\(altDauer) "
            + "pruefung=\(bestanden ? "bestanden" : "fehler")")
    }

    /// Two seconds of 440 Hz that grow from silence to full level, as AAC like the real recorder writes it.
    private static func aufnahme() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("messingno-\(UUID().uuidString).m4a")
        let rate = 44_100.0
        let ziel = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        let frames = AVAudioFrameCount(rate * 2)
        guard let puffer = AVAudioPCMBuffer(pcmFormat: ziel.processingFormat, frameCapacity: frames),
              let kanal = puffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        puffer.frameLength = frames
        for i in 0 ..< Int(frames) {
            kanal[i] = Float(i) / Float(frames) * sin(2 * .pi * 440 * Float(i) / Float(rate)) * 0.9
        }
        try ziel.write(from: puffer)
        return url
    }

    /// Polls a lab state; the limit only guards against a hang.
    private static func warte<T>(sekunden: Double, _ pruefung: () -> T?) async -> T? {
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if let wert = pruefung() { return wert }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }
}
#endif
