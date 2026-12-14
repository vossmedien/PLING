import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// A forwarded attachment leaves as the content it arrived with; only a voice flag the target's bridge would refuse
/// and the original room's mentions stay behind.
@Suite struct MedienweiterleitungTests {
    private func sprachnachricht(mime: String?, stimme: Bool = true, dauer: TimeInterval = 4) throws -> MessageContent {
        let audio = AudioMessageContent(
            filename: "sprache.ogg", caption: nil, formattedCaption: nil,
            source: try MediaSource.fromUrl(url: "mxc://hs.invalid/sprache"),
            info: AudioInfo(duration: dauer, size: 2_000, mimetype: mime),
            audio: UnstableAudioDetailsContent(duration: dauer, waveform: [0, 512, 1024]),
            voice: stimme ? UnstableVoiceContent() : nil)
        return MessageContent(msgType: .audio(content: audio), body: "sprache.ogg", isEdited: false,
                              mentions: Mentions(userIds: ["@mira:labor"], room: false))
    }

    private func stimme(_ content: MessageContent) -> UnstableVoiceContent? {
        if case .audio(let audio) = content.msgType { return audio.voice }
        return nil
    }

    @Test func aWhatsAppVoiceMessageStaysAVoiceMessage() throws {
        for ziel in ["whatsapp", "signal", "telegram", "instagram", "discord", "matrix"] {
            let weiter = Weiterleitungsinhalt.nachricht(try sprachnachricht(mime: "audio/ogg; codecs=opus"),
                                                        zielDienst: ziel)
            #expect(stimme(weiter) != nil, "\(ziel)")
            #expect(weiter.mentions == nil)
        }
    }

    /// WhatsApp and Signal list no `audio/mp4` in their voice table: the bridge would refuse it as a voice message,
    /// so it arrives as an audio file.
    @Test func aFormatTheTargetRefusesAsVoiceArrivesAsAudioFile() throws {
        let aac = try sprachnachricht(mime: "audio/mp4")
        #expect(stimme(Weiterleitungsinhalt.nachricht(aac, zielDienst: "whatsapp")) == nil)
        #expect(stimme(Weiterleitungsinhalt.nachricht(aac, zielDienst: "signal")) == nil)
        #expect(stimme(Weiterleitungsinhalt.nachricht(aac, zielDienst: "telegram")) != nil)
        // A service without a voice path, and a voice message without MIME.
        #expect(stimme(Weiterleitungsinhalt.nachricht(aac, zielDienst: "nextcloudtalk")) == nil)
        #expect(stimme(Weiterleitungsinhalt.nachricht(try sprachnachricht(mime: nil), zielDienst: "whatsapp")) == nil)
        // An unknown service is not refused, like a recording.
        #expect(stimme(Weiterleitungsinhalt.nachricht(aac, zielDienst: "neuerdienst")) != nil)
    }

    /// LinkedIn takes 60 s, Slack 300 s: a longer voice message would be refused as one.
    @Test func aVoiceMessageOverTheServiceLimitArrivesAsAudioFile() throws {
        let lang = try sprachnachricht(mime: "audio/ogg", dauer: 90)
        #expect(stimme(Weiterleitungsinhalt.nachricht(lang, zielDienst: "linkedin")) == nil)
        #expect(stimme(Weiterleitungsinhalt.nachricht(lang, zielDienst: "slack")) != nil)
        #expect(stimme(Weiterleitungsinhalt.nachricht(lang, zielDienst: "whatsapp")) != nil)
    }

    @Test func aPlainAudioFileStaysAPlainAudioFile() throws {
        let datei = try sprachnachricht(mime: "audio/ogg", stimme: false)
        #expect(stimme(Weiterleitungsinhalt.nachricht(datei, zielDienst: "whatsapp")) == nil)
    }

    /// The SDK rebuilds an event from the forwarded content without failing, for a voice message as for any audio.
    @Test func theSdkBuildsTheForwardedEvent() throws {
        let weiter = Weiterleitungsinhalt.nachricht(try sprachnachricht(mime: "audio/ogg"), zielDienst: "whatsapp")
        _ = try contentWithoutRelationFromMessage(message: weiter)
    }

    @Test func aStickerKeepsItsMediaAndDropsEverythingElse() throws {
        let event = """
        {"type":"m.sticker","content":{"body":"Daumen","url":"mxc://hs.invalid/sticker",
        "info":{"mimetype":"image/webp","w":256,"h":256},
        "m.relates_to":{"m.in_reply_to":{"event_id":"$alt"}},"m.mentions":{"user_ids":["@mira:labor"]},
        "fi.mau.double_puppet_source":"mautrix-whatsapp","com.beeper.linkpreviews":[]}}
        """
        let json = try #require(Weiterleitungsinhalt.stickerInhalt(event))
        let inhalt = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(inhalt["url"] as? String == "mxc://hs.invalid/sticker")
        #expect(inhalt["body"] as? String == "Daumen")
        #expect((inhalt["info"] as? [String: Any])?["mimetype"] as? String == "image/webp")
        #expect(Set(inhalt.keys) == ["body", "url", "info"])
        // An encrypted sticker keeps its `file` with the key; one without media is no sticker to forward.
        let verschluesselt = #"{"content":{"body":"x","file":{"url":"mxc://hs.invalid/s","key":{"k":"a"}}}}"#
        #expect(Weiterleitungsinhalt.stickerInhalt(verschluesselt)?.contains("\"key\"") == true)
        #expect(Weiterleitungsinhalt.stickerInhalt(#"{"content":{"body":"x"}}"#) == nil)
    }

    /// The bridge's lookup order (mautrix-go `GetMimeSupport`): exact, then without parameters, then `type/*`.
    @Test func theMimeIsLookedUpLikeTheBridgeDoes() {
        func stimme(_ mime: String, _ dienst: String) -> Bool {
            Weiterleitung.alsSprachnachricht(mime: mime, dauer: nil, zielDienst: dienst)
        }
        #expect(stimme("audio/ogg; codecs=opus", "signal"))
        #expect(stimme("audio/ogg; codecs=opus", "whatsapp"))
        #expect(stimme("audio/flac", "discord"))
        #expect(!stimme("audio/flac", "whatsapp"))
        // Slack lists only `audio/webm; codecs=opus`: plain `audio/webm` is not in its table.
        #expect(!stimme("audio/webm", "slack"))
        #expect(stimme("audio/webm; codecs=opus", "slack"))
    }
}
