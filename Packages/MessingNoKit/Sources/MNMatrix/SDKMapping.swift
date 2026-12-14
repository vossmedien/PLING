import Foundation
import MNCore
import MatrixRustSDK
import os

/// Converts matrix-rust-sdk values into MessingNo's plain models. Keeps SDK types out of the UI.
enum SDKMapping {
    static func date(_ ts: Timestamp) -> Date { Date(timeIntervalSince1970: Double(ts) / 1000) }

    static func name(_ profile: ProfileDetails, fallback userID: String) -> String {
        if case .ready(let displayName, _, _, _, _) = profile, let displayName, !displayName.isEmpty {
            return cleanServiceSuffix(displayName)
        }
        return userID.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? userID
    }

    /// Bridges append the network to display names ("Kontakt (WA)"); the UI already shows the service.
    static func cleanServiceSuffix(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s*\((WA|Signal|Slack|Telegram|Messenger|Instagram|Discord|LinkedIn)\)\s*$"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// The plain words of a text, notice or emote whose body is empty but whose HTML is not.
    private static func htmlText(_ type: MessageType) -> String? {
        let formatted: FormattedBody? = switch type {
        case .text(let c): c.formatted
        case .notice(let c): c.formatted
        case .emote(let c): c.formatted
        default: nil
        }
        guard let formatted, formatted.format == .html else { return nil }
        let klar = Mitteilungsereignis.klartext(html: formatted.body)
        return klar.isEmpty ? nil : klar
    }

    /// The bubble's text of a text, notice or emote: its body, or the HTML's words with their links when the
    /// `formatted_body` links somewhere the body does not name (`LinkText.text(body:html:)`, #86). The bridge's bot
    /// button paragraph is dropped first, as for a caption. Room list, replies and notifications keep `kind`'s body.
    static func mitLinks(_ body: String, kind: MsgLikeKind, tastatur: BotTastatur?) -> String {
        guard case .message(let content) = kind else { return body }
        let formatted: FormattedBody? = switch content.msgType {
        case .text(let c): c.formatted
        case .notice(let c): c.formatted
        case .emote(let c): c.formatted
        default: nil
        }
        guard let formatted, formatted.format == .html else { return body }
        let text = LinkText.text(body: body, html: BotKnoepfe.htmlOhneErsatz(formatted.body, tastatur: tastatur))
        return text == body ? body : cleanBody(text)
    }

    /// Removes bridge placeholder lines such as `<cta_url>` and "Use the WhatsApp app to click buttons".
    static func cleanBody(_ text: String) -> String {
        let blocked = ["use the whatsapp app to click buttons", "use the signal app to click buttons",
                       "use the telegram app to click buttons", "use the messenger app to click buttons"]
        let kept = text.components(separatedBy: .newlines).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
                let inner = trimmed.dropFirst().dropLast()
                if !inner.isEmpty, inner.allSatisfy({ $0.isLetter || $0 == "_" }) { return false }
            }
            return !blocked.contains(trimmed.lowercased())
        }
        return LinkText.vereinfacht(kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Short human text for a timeline content, used for previews, replies and notifications.
    /// `receivedAt` lets an undecryptable event say "waiting" while its key may still arrive.
    static func preview(_ content: TimelineItemContent, receivedAt: Date? = nil) -> String? {
        guard case .msgLike(let msg) = content else { return nil }
        if case .unableToDecrypt(let encrypted) = msg.kind {
            return SchluesselAnzeige.notice(keyFailure(of: encrypted), receivedAt: receivedAt).preview
        }
        let mapped = kind(msg.kind)
        // A poll and a contact card get their own line in the room list; the plain kind text would say "Anhang".
        if case .poll(let frage, _, _, _, _, _, _) = msg.kind {
            return "📊 Umfrage: \(cleanBody(frage))"
        }
        if case .file(let name) = mapped.kind, istVCard(mapped.mime) {
            return "👤 Kontakt: \(kontaktName(name))"
        }
        return preview(mapped.kind, body: mapped.body, caption: caption(for: msg.kind)?.text)
    }

    /// The MIME of a contact card. WhatsApp and Signal send `text/vcard`; some clients use `text/x-vcard`.
    static func istVCard(_ mime: String?) -> Bool {
        guard let mime else { return false }
        let wert = mime.lowercased()
        return wert == "text/vcard" || wert == "text/x-vcard" || wert == "text/directory"
    }

    /// "Anna Beispiel.vcf" → "Anna Beispiel", bounded and without control characters: the name comes from the
    /// network and appears in the room list and in notifications.
    static func kontaktName(_ dateiname: String) -> String {
        let ohneEndung = dateiname.replacingOccurrences(of: ".vcf", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ohneEndung.isEmpty else { return "Kontakt" }
        return MedienName.sicher(ohneEndung, grenze: 80)
    }


    /// The message kind of a content, nil for anything that is no message.
    static func messageKind(_ content: TimelineItemContent) -> MessageKind? {
        guard case .msgLike(let msg) = content else { return nil }
        return kind(msg.kind).kind
    }

    /// The encrypted payload of an event without key, nil for every other content.
    static func encrypted(_ content: TimelineItemContent) -> EncryptedMessage? {
        guard case .msgLike(let msg) = content, case .unableToDecrypt(let encrypted) = msg.kind else { return nil }
        return encrypted
    }

    static func preview(_ kind: MessageKind, body: String, caption: String? = nil) -> String {
        // Room list and notification show words: a `[text](url)` link is its text there.
        let body = LinkText.klar(cleanBody(body))
        // A caption is foreign text too: the same bridge-placeholder cleaning as a normal body before it reaches a
        // room list or a notification.
        let caption = caption.map { LinkText.klar(cleanBody($0)) }
        return switch kind {
        // A story reaction says what it refers to, not only „😍“ (#67).
        case .text, .notice: StoryBezug.vorschau(body) ?? Weiterleitung.vorschau(body) ?? body
        case .emote: "* \(body)"
        case .image: caption.map { "📷 \($0)" } ?? "📷 Bild"
        case .video: caption.map { "🎬 \($0)" } ?? "🎬 Video"
        case .audio: "🎤 Sprachnachricht"
        case .file(let name): caption.map { "📎 \($0)" } ?? "📎 \(name)"
        case .location: "📍 Standort"
        case .sticker: "Sticker"
        case .undecryptable: SchluesselAnzeige.notice(nil, receivedAt: nil).preview
        case .redacted: "Nachricht gelöscht"
        case .other: body.isEmpty ? "Nachricht" : body
        }
    }

    /// MSC2530 caption of a media event, nil for everything else and for a body that is only the file name.
    /// `tastatur` drops the bridge's button paragraph before the caption is read, because the shown caption comes
    /// from the HTML, where a link button reads `[3] [Karte](…)` and no longer matches the plain fallback.
    static func caption(for kind: MsgLikeKind, tastatur: BotTastatur? = nil) -> MedienUnterschrift.Ergebnis? {
        guard case .message(let content) = kind else { return nil }
        let (filename, formatted, istHTML): (String, String?, Bool) = switch content.msgType {
        case .image(let c): (c.filename, c.formattedCaption?.body, c.formattedCaption?.format == .html)
        case .video(let c): (c.filename, c.formattedCaption?.body, c.formattedCaption?.format == .html)
        case .file(let c): (c.filename, c.formattedCaption?.body, c.formattedCaption?.format == .html)
        default: ("", nil, false)
        }
        guard !filename.isEmpty else { return nil }
        return MedienUnterschrift.erkenne(filename: filename, body: content.body,
                                          formatiert: BotKnoepfe.htmlOhneErsatz(formatted, tastatur: tastatur),
                                          istHTML: istHTML)
    }

    /// The SDK's reason for an undecryptable event, nil for every other kind.
    static func keyFailure(of content: TimelineItemContent) -> KeyFailure? {
        guard case .msgLike(let msg) = content, case .unableToDecrypt(let encrypted) = msg.kind else { return nil }
        return keyFailure(of: encrypted)
    }

    static func keyFailure(of encrypted: EncryptedMessage) -> KeyFailure? {
        switch encrypted {
        case .megolmV1AesSha2(_, let cause): return KeyFailure(cause)
        case .olmV1Curve25519AesSha2, .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    /// The length of a voice message in a room-list event, without building the whole row mapping.
    static func voiceSeconds(of content: TimelineItemContent) -> TimeInterval? {
        guard case .msgLike(let message) = content, case .message(let body) = message.kind,
              case .audio(let audio) = body.msgType else { return nil }
        return audio.info?.duration ?? audio.audio?.duration
    }

    /// `MessageKind` carries its voice length in the case, so it cannot be compared with `==`.
    static func isVoice(_ kind: MessageKind?) -> Bool {
        guard let kind else { return false }
        if case .audio(_) = kind { return true }
        return false
    }

    static func voiceNote(for typ: MessageType) -> VoiceNote? {
        guard case .audio(let content) = typ else { return nil }
        // MSC1767 `info.duration` is the fallback; MSC3245 details carry duration and waveform.
        let roh = content.audio?.waveform
        return VoiceNote(duration: content.info?.duration ?? content.audio?.duration,
                         waveform: (roh?.isEmpty == false) ? roh : nil)
    }

    static func kind(_ kind: MsgLikeKind) -> (kind: MessageKind, body: String, edited: Bool, voiceNote: VoiceNote?, size: UInt64?, mime: String?, videoDuration: Double?) {
        switch kind {
        case .message(let content):
            // A bridge may send only `formatted_body`: the words of its HTML stand in for the empty body.
            let body = cleanBody(content.body.isEmpty ? (htmlText(content.msgType) ?? "") : content.body)
            let voice = voiceNote(for: content.msgType)
            let size: UInt64? = switch content.msgType {
            case .image(let c): c.info?.size
            case .video(let c): c.info?.size
            case .audio(let c): c.info?.size
            case .file(let c): c.info?.size
            default: nil
            }
            let mime: String? = switch content.msgType {
            case .image(let c): c.info?.mimetype
            case .video(let c): c.info?.mimetype
            case .audio(let c): c.info?.mimetype
            case .file(let c): c.info?.mimetype
            default: nil
            }
            let k: MessageKind = switch content.msgType {
            case .text: .text
            case .notice: .notice
            case .emote: .emote
            case .image(let c):
                .image(MedienUnterschrift.dateiname(filename: c.filename, body: content.body, platzhalter: "bild.jpg"))
            case .video(let c):
                .video(MedienUnterschrift.dateiname(filename: c.filename, body: content.body, platzhalter: "video.mp4"))
            case .audio(let c):
                .audio(MedienUnterschrift.dateiname(filename: c.filename, body: content.body, platzhalter: "audio.m4a"))
            case .file(let c):
                .file(MedienUnterschrift.dateiname(filename: c.filename, body: content.body, platzhalter: "anhang"))
            case .gallery: .image("Galerie")
            case .location: .location
            case .other(let type, _): .other(type)
            }
            let videoDuration: Double? = if case .video(let c) = content.msgType { c.info?.duration } else { nil }
            return (k, body, content.isEdited, voice, size, mime, videoDuration)
        case .sticker(let body, _, _): return (.sticker, body, false, nil, nil, nil, nil)
        case .poll(let question, _, _, _, _, _, _): return (.other("poll"), "📊 \(question)", false, nil, nil, nil, nil)
        case .redacted: return (.redacted, "", false, nil, nil, nil, nil)
        // Der Live-Standort ist im SDK ein eigener Zweig (`liveLocation`), hat aber hier keine eigene
        // Darstellung: Er bleibt ein Ort, damit die Zeile nicht als unbekannter Anhang erscheint. Eigener
        // Commit, weil die Ergänzung zur Ereigniszuordnung gehört und nicht zur Medienarbeit.
        case .liveLocation: return (.location, "", false, nil, nil, nil, nil)
        case .unableToDecrypt: return (.undecryptable, "", false, nil, nil, nil, nil)
        case .other: return (.other("event"), "", false, nil, nil, nil, nil)
        @unknown default: return (.other("unknown"), "", false, nil, nil, nil, nil)
        }
    }

    /// The send queue's reason as plain text; `Sendefehler` classifies it. Only the SDK's words, no room content.
    static func queueFehlerText(_ fehler: QueueWedgeError) -> String {
        switch fehler {
        case .genericApiError(let msg): msg
        case .insecureDevices: "insecure devices"
        case .identityViolations: "identity violations"
        case .crossVerificationRequired: "cross verification required"
        case .expiredAccessToken: "expired access token"
        case .missingMediaContent: "missing media content"
        case .invalidMimeType(let mime): "invalid mime type \(mime)"
        }
    }

    /// The two ids the SDK offers for one item besides its instance-bound `uniqueId`: the room event id once the
    /// server accepted the event, and the transaction id of a local echo that is still on its way.
    static func kennungen(_ item: TimelineItem) -> (eventID: String?, transaktion: String?) {
        guard let event = item.asEvent() else { return (nil, nil) }
        switch event.eventOrTransactionId {
        case .eventId(let id): return (id, nil)
        case .transactionId(let id): return (nil, id)
        }
    }

    /// The quote line above a message: the original of a reply, else the start of the thread it answers in.
    /// A thread reply in the main timeline is quoted onto the thread's start (audit S7, decision "als Zitat"): its
    /// fallback reply is no quote the SDK hands out, so without this it stood unrelated between other messages. The
    /// row build fills in the start once it is loaded (`Threadzitat.fuellen`).
    static func zitat(_ msg: MsgLikeContent, ownUserID: String) -> (text: String?, anEigene: Bool) {
        if let details = msg.inReplyTo, case .ready(let content, let sender, let profile, _, _) = details.event() {
            return ("\(name(profile, fallback: sender)): \(preview(content) ?? "")", sender == ownUserID)
        }
        return (msg.threadRoot == nil ? nil : Threadzitat.ohneAnfang, false)
    }

    static func message(from item: TimelineItem, ownUserID: String, keyReceivedAt: Date? = nil,
                        id: String) -> ChatMessage? {
        guard let event = item.asEvent(), case .msgLike(let msg) = event.content else { return nil }
        let mapped = kind(msg.kind)
        let animiert = isAnimated(msg.kind, item: item)
        let eventID: String? = if case .eventId(let id) = event.eventOrTransactionId { id } else { nil }
        // A forwarded text carries its marker line in `body`; the row shows it as a header above the text instead.
        let weiterleitung: Weiterleitung.Erkannt? = switch mapped.kind {
        case .text, .notice: Weiterleitung.erkenne(mapped.body)
        default: nil
        }
        // A local echo has no event id yet; retry and abort address it by this transaction id (not by `uniqueId`).
        let transactionID: String? = if case .transactionId(let id) = event.eventOrTransactionId { id } else { nil }
        var (reply, replyToOwn) = zitat(msg, ownUserID: ownUserID)
        // A reaction or an answer to a story: the bubble shows the emoji or the answer, the quote line names the story
        // the bridge cannot link to (#67, docs/STORY-REAKTIONEN.md).
        let story: StoryBezug.Erkannt? = switch mapped.kind {
        case .text, .notice: weiterleitung == nil ? StoryBezug.erkenne(mapped.body) : nil
        default: nil
        }
        if let story {
            reply = reply ?? StoryBezug.zitat(story)
            replyToOwn = replyToOwn || story.eigeneStory
        }
        var mentionsOwnUser = false
        if case .message(let content) = msg.kind, content.mentions?.userIds.contains(ownUserID) == true {
            mentionsOwnUser = true
        }
        // The mxc URI of an own attachment (a resend reuses it instead of uploading again), read from the event JSON.
        // Only own media rows pay for the parse.
        var mediaURL: String?
        if event.isOwn, case .message(let content) = msg.kind {
            switch content.msgType {
            case .image, .video, .audio, .file:
                mediaURL = MedienEreignis.url(in: event.lazyProvider.latestJson() ?? event.lazyProvider.debugInfo().originalJson)
            default: break
            }
        }
        // A bridge failure notice names the event it reports; that is the only place "not bridged" becomes visible.
        var bridgeFehlerFuer: String?
        // The reason in words a person reads; an unknown reason stays as the bridge wrote it (`BridgeAblehnung`).
        var bridgeFehlerText: String?
        if !event.isOwn, case .message(let content) = msg.kind, case .notice(let inhalt) = content.msgType,
           MedienEreignis.istBridgeFehlerNotice(body: inhalt.body) {
            bridgeFehlerFuer = msg.inReplyTo?.eventId()
            bridgeFehlerText = BridgeAblehnung.text(inhalt.body)
        }
        let sendState: SendState = switch event.localSendState {
        case .none, .sent: .sent
        case .notSentYet: .sending
        case .sendingFailed: .failed
        }
        // The queue's own reason: it is the only place a late refusal (413 after the upload started) becomes visible.
        let sendFehler: String? = if case .sendingFailed(let fehler, _) = event.localSendState {
            Self.queueFehlerText(fehler)
        } else {
            nil
        }
        let bildGroesse: CGSize? = if case .message(let content) = msg.kind {
            switch content.msgType {
            case .image(let c): Self.bildGroesse(c.info)
            case .video(let c): Self.bildGroesse(c.info)
            default: nil
            }
        } else { nil }
        // The SDK reports the upload progress of a media message on its local echo; 0…1 for the bar.
        var sendFortschritt: Double?
        if case .notSentYet(let fortschritt) = event.localSendState, let fortschritt, fortschritt.progress.total > 0 {
            sendFortschritt = min(1, Double(fortschritt.progress.current) / Double(fortschritt.progress.total))
        }
        let reactions = event.reactions.map {
            ChatMessage.Reaction(key: $0.key, count: $0.senders.count, mine: $0.senders.contains { $0.senderId == ownUserID },
                                 senders: $0.senders.map(\.senderId))
        }
        let keyFailure = keyFailure(of: event.content)
        // Standort und Umfrage tragen ihren Zustand selbst; die Karte liest ihn, statt ihn aus dem Text zu raten.
        var geoURI: String?
        var umfrage: Umfrage?
        switch msg.kind {
        case .message(let content):
            if case .location(let inhalt) = content.msgType { geoURI = inhalt.geoUri }
        case .poll(let frage, let art, let maxAuswahl, let antworten, let stimmen, let ende, let bearbeitet):
            umfrage = Umfrage(frage: frage,
                              optionen: antworten.map { Umfrage.Option(id: $0.id, text: $0.text) },
                              maxAuswahl: Int(maxAuswahl),
                              verdeckt: art == .undisclosed,
                              stimmen: stimmen,
                              ende: ende.map { date($0) },
                              bearbeitet: bearbeitet)
        default:
            break
        }
        // Bot buttons (docs/bot-buttons-20261119/): the typed SDK drops the bridge's key, so the raw event is read,
        // only for received messages; an own press shows the button's label instead of its bare number.
        var botTastatur: BotTastatur?
        var knopfDruck: String?
        if case .message = msg.kind {
            if !event.isOwn {
                botTastatur = BotKnoepfe.nurVonBridge(BotKnoepfe.tastatur(inEvent: event.lazyProvider.latestJson()
                    ?? event.lazyProvider.debugInfo().originalJson), absender: event.sender, eigeneID: ownUserID)
            } else if mapped.body.count <= 3, Int(mapped.body) != nil {
                knopfDruck = BotKnopfDruck.text(inEvent: event.lazyProvider.debugInfo().originalJson)
            }
        }
        let unterschrift = caption(for: msg.kind, tastatur: botTastatur)
        let text = knopfDruck ?? BotKnoepfe.textOhneErsatz(
            weiterleitung?.text ?? story.map(StoryBezug.text) ?? bridgeFehlerText ?? mapped.body, tastatur: botTastatur)
        // The links of the HTML only for a plain message: a forwarded, story, error or button-press text keeps its own.
        let verlinkt = knopfDruck == nil && weiterleitung == nil && story == nil && bridgeFehlerText == nil
            ? mitLinks(mapped.body, kind: msg.kind, tastatur: botTastatur) : mapped.body
        var nachricht = ChatMessage(id: id, eventID: eventID, transactionID: transactionID, senderID: event.sender,
                           senderName: name(event.senderProfile, fallback: event.sender), body: text, kind: mapped.kind,
                           timestamp: date(event.timestamp), isOwn: event.isOwn, isEdited: mapped.edited,
                           replyPreview: reply, reactions: reactions, sendState: sendState, sendFortschritt: sendFortschritt,
                           sendFehler: sendFehler,
                           readBy: event.readReceipts.compactMap { userID, receipt in
                               // The own account's receipt is the sender's own state, never "read by others".
                               guard userID != ownUserID else { return nil }
                               return Lesequittung(userID: userID, timestamp: receipt.timestamp.map(date))
                           }, voiceNote: mapped.voiceNote,
                           mediaSize: mapped.size.flatMap { Int64(exactly: $0) }, mediaMime: mapped.mime,
                           mediaURL: mediaURL, bridgeFehlerFuer: bridgeFehlerFuer,
                           keyFailure: keyFailure,
                           keyReceivedAt: keyFailure.map { _ in keyReceivedAt ?? date(event.timestamp) },
                           bildGroesse: bildGroesse, videoDuration: mapped.videoDuration,
                           mentionsOwnUser: mentionsOwnUser, replyToOwn: replyToOwn, animiert: animiert,
                           caption: unterschrift?.originalLink == nil
                               ? unterschrift.map { BotKnoepfe.textOhneErsatz($0.text, tastatur: botTastatur) } : nil,
                           captionFormatted: unterschrift?.formatiert, originalLink: unterschrift?.originalLink,
                           geoURI: geoURI, umfrage: umfrage, weitergeleitetVon: weiterleitung?.absender,
                           threadRoot: msg.threadRoot, botTastatur: botTastatur)
        if verlinkt != mapped.body { nachricht.linkText = BotKnoepfe.textOhneErsatz(verlinkt, tastatur: botTastatur) }
        return nachricht
    }

    /// Whether a media event carries an animation.
    ///
    /// `m.image` says so through `info.isAnimated` or its MIME. Bridges that send a GIF as `m.video` do not put the
    /// flag into `VideoInfo`; the raw event still carries it (`fi.mau.gif`, `fi.mau.loop`). Reading the raw JSON here
    /// is the only way to keep WhatsApp GIFs playing as GIFs. It runs off the main actor, once per new item.
    static func isAnimated(_ kind: MsgLikeKind, item: TimelineItem) -> Bool {
        guard case .message(let content) = kind else { return false }
        switch content.msgType {
        case .image(let c):
            if c.info?.isAnimated == true { return true }
            if c.info?.mimetype?.lowercased() == "image/gif" { return true }
            return c.filename.lowercased().hasSuffix(".gif")
        case .video(let c):
            if c.info?.mimetype?.lowercased() == "image/gif" { return true }
            if c.filename.lowercased().hasSuffix(".gif") { return true }
            return rawVideoIsGIF(item)
        default:
            return false
        }
    }

    /// `fi.mau.gif`/`fi.mau.loop` in the event's `info`, read from the raw event JSON. The typed `VideoInfo` of the
    /// pinned SDK drops both fields, so this is the bridge's own marker and the only reliable one. The event JSON
    /// keeps `info` under `content`; the root path stays accepted for older captures.
    private static func rawVideoIsGIF(_ item: TimelineItem) -> Bool {
        guard let event = item.asEvent() else { return false }
        let json = event.lazyProvider.latestJson() ?? event.lazyProvider.debugInfo().originalJson
        return videoGIFFlag(in: json)
    }

    static func videoGIFFlag(in json: String?) -> Bool {
        guard let json,
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let content = root["content"] as? [String: Any]
        let info = content?["info"] as? [String: Any] ?? root["info"] as? [String: Any]
        guard let info else { return false }
        if info["fi.mau.gif"] as? Bool == true { return true }
        if info["fi.mau.loop"] as? Bool == true,
           (info["mimetype"] as? String)?.lowercased() == "video/mp4" { return true }
        return false
    }

    /// The announced pixel size of a picture or video, when the sender provided one.
    private static func bildGroesse(_ info: ImageInfo?) -> CGSize? {
        guard let info, let breite = info.width, let hoehe = info.height,
              breite > 0, hoehe > 0 else { return nil }
        return CGSize(width: Double(breite), height: Double(hoehe))
    }

    private static func bildGroesse(_ info: VideoInfo?) -> CGSize? {
        guard let info, let breite = info.width, let hoehe = info.height,
              breite > 0, hoehe > 0 else { return nil }
        return CGSize(width: Double(breite), height: Double(hoehe))
    }

    /// Thumbnail media: images use themselves, videos use their thumbnail info when the bridge sends one.
    static func thumbnailSource(_ item: TimelineItem) -> MediaSource? {
        guard let event = item.asEvent(), case .msgLike(let msg) = event.content else { return nil }
        switch msg.kind {
        case .message(let content):
            switch content.msgType {
            case .image(let c): return c.source
            case .video(let c): return c.info?.thumbnailSource
            case .audio(let c): return c.source
            case .file(let c): return c.source
            default: return nil
            }
        case .sticker(_, _, let source): return source
        default: return nil
        }
    }

    /// The event's own JSON. The only place the decryption key of a media file is reachable: the
    /// `MediaSource` handle from the SDK carries just the URI.
    static func rohesEvent(_ item: TimelineItem) -> String? {
        item.asEvent()?.lazyProvider.latestJson()
    }

    static func isVideo(_ item: TimelineItem) -> Bool {
        guard let event = item.asEvent(), case .msgLike(let msg) = event.content else { return false }
        if case .message(let content) = msg.kind, case .video = content.msgType { return true }
        return false
    }

    static func imageSource(_ item: TimelineItem) -> MediaSource? {
        guard let event = item.asEvent(), case .msgLike(let msg) = event.content else { return nil }
        switch msg.kind {
        case .message(let content):
            switch content.msgType {
            case .image(let c): return c.source
            case .audio(let c): return c.source
            case .video(let c): return c.source
            case .file(let c): return c.source
            default: return nil
            }
        case .sticker(_, _, let source): return source
        default: return nil
        }
    }

    static func row(from item: TimelineItem, ownUserID: String, keyReceivedAt: Date? = nil, id: String) -> TimelineRow? {
        if let virtual = item.asVirtual() {
            switch virtual {
            case .dateDivider(let ts): return .day(date(ts))
            case .readMarker: return .readMarker
            default: return nil
            }
        }
        return message(from: item, ownUserID: ownUserID, keyReceivedAt: keyReceivedAt, id: id).map(TimelineRow.message)
    }
}

/// Applies SDK vector diffs to a local array (shared by room list and timeline).
enum Diff {
    private static let log = Logger(subsystem: "org.example.pling", category: "timeline")

    /// A diff whose index lies outside the array means the items and the diffs drifted apart (a late diff of a
    /// replaced timeline instance, see `Zeitleistenstufe`). It is logged and then applied as before: a crash would
    /// be worse than a clamped row, and the index is the only evidence that the order no longer matches.
    private static func vermerke(_ fall: String, index: UInt32, zeilen: Int) {
        log.error("diff \(fall, privacy: .public) index=\(index, privacy: .public) zeilen=\(zeilen, privacy: .public)")
    }

    static func apply<T>(_ updates: [RoomListEntriesUpdate], to array: inout [T], map: (Room) -> T) {
        for update in updates {
            switch update {
            case .append(let values): array.append(contentsOf: values.map(map))
            case .clear: array.removeAll()
            case .pushFront(let value): array.insert(map(value), at: 0)
            case .pushBack(let value): array.append(map(value))
            case .popFront: if array.isEmpty { vermerke("popFront", index: 0, zeilen: 0) } else { array.removeFirst() }
            case .popBack: if array.isEmpty { vermerke("popBack", index: 0, zeilen: 0) } else { array.removeLast() }
            case .insert(let i, let value):
                if Int(i) > array.count { vermerke("insert", index: i, zeilen: array.count) }
                array.insert(map(value), at: min(Int(i), array.count))
            case .set(let i, let value):
                if Int(i) >= array.count { vermerke("set", index: i, zeilen: array.count) } else { array[Int(i)] = map(value) }
            case .remove(let i):
                if Int(i) >= array.count { vermerke("remove", index: i, zeilen: array.count) } else { array.remove(at: Int(i)) }
            case .truncate(let n):
                if Int(n) > array.count { vermerke("truncate", index: n, zeilen: array.count) }
                if Int(n) < array.count { array.removeSubrange(Int(n)...) }
            case .reset(let values): array = values.map(map)
            }
        }
    }

    static func apply<T>(_ updates: [TimelineDiff], to array: inout [T], map: (TimelineItem) -> T) {
        for update in updates {
            switch update {
            case .append(let values): array.append(contentsOf: values.map(map))
            case .clear: array.removeAll()
            case .pushFront(let value): array.insert(map(value), at: 0)
            case .pushBack(let value): array.append(map(value))
            case .popFront: if array.isEmpty { vermerke("popFront", index: 0, zeilen: 0) } else { array.removeFirst() }
            case .popBack: if array.isEmpty { vermerke("popBack", index: 0, zeilen: 0) } else { array.removeLast() }
            case .insert(let i, let value):
                if Int(i) > array.count { vermerke("insert", index: i, zeilen: array.count) }
                array.insert(map(value), at: min(Int(i), array.count))
            case .set(let i, let value):
                if Int(i) >= array.count { vermerke("set", index: i, zeilen: array.count) } else { array[Int(i)] = map(value) }
            case .remove(let i):
                if Int(i) >= array.count { vermerke("remove", index: i, zeilen: array.count) } else { array.remove(at: Int(i)) }
            case .truncate(let n):
                if Int(n) > array.count { vermerke("truncate", index: n, zeilen: array.count) }
                if Int(n) < array.count { array.removeSubrange(Int(n)...) }
            case .reset(let values): array = values.map(map)
            }
        }
    }
}

/// Thread replies in the main timeline (Slack, Discord, Telegram forum topics) carry a quote onto the thread's start,
/// like a reply: "Im Thread · Mira: Wer kommt morgen?". The quote also starts its own sender group
/// (`TimelineGruppierung.gleicheGruppe`), so the answer no longer reads as part of the messages around it.
public enum Threadzitat {
    /// The quote while the thread's start is not among the loaded rows.
    public static let ohneAnfang = "Im Thread"

    public static func text(anfang: ChatMessage) -> String {
        "\(ohneAnfang) · \(anfang.senderName): \(SDKMapping.preview(anfang.kind, body: anfang.body, caption: anfang.caption))"
    }

    /// Replaces the placeholder quote of every thread reply whose start is loaded. Rows without a thread stay as
    /// they are; a reply that quotes something itself keeps its own quote.
    static func fuellen(_ posten: [Zeilenposten]) -> [Zeilenposten] {
        guard posten.contains(where: { if case .message(let m)? = $0.row { m.threadRoot != nil } else { false } }) else {
            return posten
        }
        var anfaenge: [String: ChatMessage] = [:]
        for eintrag in posten {
            if case .message(let message)? = eintrag.row, let eventID = message.eventID { anfaenge[eventID] = message }
        }
        return posten.map { eintrag in
            guard case .message(var message)? = eintrag.row, let wurzel = message.threadRoot,
                  message.replyPreview == ohneAnfang, let anfang = anfaenge[wurzel] else { return eintrag }
            message.replyPreview = text(anfang: anfang)
            return Zeilenposten(row: .message(message), day: eintrag.day, undecryptedSession: eintrag.undecryptedSession,
                                waitEndsAt: eintrag.waitEndsAt)
        }
    }
}
