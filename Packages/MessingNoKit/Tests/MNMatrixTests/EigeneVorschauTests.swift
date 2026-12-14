import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// Issue #82: the user's own newest message is the chat list's preview ("Du: …" with its time) and moves the chat up,
/// whichever path brought it: sent from Pling (local echo, then the server's copy), written on another device with
/// double puppeting (WhatsApp, Messenger, Instagram), or relayed under the user's own bridge ghost (Telegram, Signal).
/// Invented account, ghosts, rooms and texts only.
@Suite struct EigeneVorschauTests {
    private let server = "hs.invalid"
    private let ich = "@ich:hs.invalid"
    private let jetzt = Date(timeIntervalSince1970: 1_800_000_000)

    private func text(_ body: String) -> TimelineItemContent {
        .msgLike(content: MsgLikeContent(
            kind: .message(content: MessageContent(msgType: .text(content: TextMessageContent(body: body, formatted: nil)),
                                                   body: body, isEdited: false, mentions: nil)),
            inReplyTo: nil, threadRoot: nil, threadSummary: nil))
    }

    private func profil(_ name: String) -> ProfileDetails {
        .ready(displayName: name, displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil)
    }

    private func millis(_ date: Date) -> UInt64 { UInt64(date.timeIntervalSince1970 * 1000) }

    /// A row as `InboxModel.summary` builds it from what the room list names.
    private func zeile(_ id: String, _ network: Network, latest: LatestFact, gruppe: Bool = false,
                       unread: Int = 0) -> RoomSummary {
        let prefix = network.ghostPrefix ?? "kein_"
        let facts = RoomFacts(homeserver: server, name: id, topic: nil, isInvite: false, isDirectFlag: !gruppe, inviter: nil,
                              heroes: ["@\(prefix)1:\(server)"], serviceMembers: ["@\(prefix)dienst:\(server)"],
                              joinedMembers: gruppe ? 6 : 3, memberEstimate: gruppe ? 6 : 3, canSend: true,
                              bridgeType: network == .matrix || gruppe ? nil : .dm, latest: latest)
        var room = RoomSummary(id: id, name: id, network: network, preview: "", unread: unread)
        room.apply(RoomClassifier.classify(facts))
        return room
    }

    private func oben(_ rows: [RoomSummary]) -> String? {
        InboxOrder.sorted(rows, section: \.section, date: { $0.anzeigezeit(jetzt: jetzt) }, id: \.id).first?.id
    }

    /// An older incoming chat the own message has to pass.
    private var aelter: RoomSummary {
        zeile("!aelter", .whatsapp, latest: LatestFact(.remote(
            timestamp: millis(jetzt.addingTimeInterval(-3600)), sender: "@whatsapp_4915550000002:hs.invalid", isOwn: false,
            profile: profil("Erfundene Kontaktperson"), content: text("Bis später"))))
    }

    // MARK: aus Pling gesendet

    @Test func abgelehntesEchoLaesstDieLetzteNachrichtUndIhreZeitStehen() {
        let alt = LastMessage(date: jetzt.addingTimeInterval(-3600), preview: "Bis später", sender: "Anna", isOwn: false)
        let abgelehnt = LatestFact(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                          content: text("Nicht gesendet"), state: .cannotBeSent))
        #expect(abgelehnt.needsLookUp)
        #expect(abgelehnt.completed(by: nil) == .none)
        #expect(abgelehnt.completed(by: alt) == .message(alt))
        #expect(!abgelehnt.isDisplaced(by: .message(alt)))
        var laeufe = LastMessageRuns()
        let gesendet = ListenVorschau(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                             content: text("Noch offen"), state: .isSending), vorher: alt, unread: 0)
        #expect(gesendet.marker.abgleich == nil)
        let bestaetigung = ListenVorschau(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                                content: text("Noch offen"), state: .hasBeenSent), vorher: alt, unread: 0)
        _ = laeufe.isDue("!dm", gesendet.marker)
        var erfolg = laeufe
        let doppelt = erfolg.isDue("!dm", bestaetigung.marker)
        #expect(!doppelt)
        #expect(bestaetigung.marker.gelistet == bestaetigung.marker.abgleich)
        let fehler = ListenVorschau(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                           content: text("Abgelehnt"), state: .cannotBeSent),
                                    vorher: gesendet.marker.bestaetigt, unread: 0)
        #expect(fehler.gelistet.completed(by: nil) == .message(alt))
        let fehlt = fehler.marker
        let nachladen = laeufe.isDue("!dm", fehlt)
        let nochmals = laeufe.isDue("!dm", fehlt)
        #expect(nachladen && !nochmals)
        let wiederhergestellt = zeile("!dm", .whatsapp, latest: fehler.gelistet.completed(by: nil))
        #expect(wiederhergestellt.rowLine == "Bis später")
        #expect(wiederhergestellt.timestamp == alt.date)
        let bestaetigt = LatestFact(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                          content: text("Erneut gesendet"), state: .hasBeenSent))
        let zeileNachVersand = zeile("!dm", .whatsapp, latest: bestaetigt.completed(by: alt))
        #expect(zeileNachVersand.rowLine == "Du: Erneut gesendet")
        #expect(zeileNachVersand.timestamp == jetzt)
    }

    @Test func abgelehntesEchoErhaeltReihenfolgeUndLesestandBeiLangsamerUhr() {
        let bestaetigt = ListenVorschau(.local(timestamp: millis(jetzt.addingTimeInterval(20)), sender: ich,
                                         profile: .unavailable, content: text("A"), state: .hasBeenSent),
                                 vorher: nil, unread: 2)
        let alt = bestaetigt.marker
        let eingang = LastMessage(date: jetzt.addingTimeInterval(-10), preview: "B", sender: "Anna", isOwn: false,
                                  eventID: "$b", senderID: "@anna:hs.invalid")
        let seite = LastMessagePage(events: [.init(id: "$b", date: eingang.date, sender: eingang.senderID),
                                             .init(id: "$a", date: alt.message, sender: ich)], end: nil)
        let fehler = ListenVorschau(.local(timestamp: millis(jetzt), sender: ich, profile: .unavailable,
                                           content: text("Abgelehnt"), state: .cannotBeSent), vorher: alt.bestaetigt, unread: 2)
        let anker = fehler.marker.abgleich
        #expect(!LastMessageLookUp.listeIstAktuell(seite, bekannt: anker?.date, gelistet: anker))
        let b = seite.nachServerfolge(eingang, gelistet: anker)
        var raum = zeile("!dm", .whatsapp, latest: fehler.gelistet.completed(by: b), unread: 2)
        raum.lookUpMarker = fehler.marker
        #expect(raum.preview == "B")
        #expect(fehler.marker.gelistet == b.ueberholt)
        #expect(bestaetigt.gelistet.completed(by: b) == .message(b))
        #expect(!RoomUnread.applyWatermark(to: &raum, watermark: jetzt))
        #expect(raum.unread == 2)
        var laeufe = LastMessageRuns()
        _ = laeufe.isDue("!dm", alt)
        let start = laeufe.isDue("!dm", fehler.marker, gefunden: b.date)
        let ende = laeufe.isDue("!dm", alt, gefunden: b.date)
        let erneut = laeufe.isDue("!dm", alt, gefunden: b.date)
        #expect(start && ende && !erneut)
    }

    @Test(arguments: [Network.whatsapp, .telegram, .signal, .instagram, .messenger, .matrix])
    func einLokalesEchoIstDieVorschauMitDu(_ network: Network) {
        let gesendet = jetzt.addingTimeInterval(-5)
        let fact = LatestFact(.local(timestamp: millis(gesendet), sender: ich, profile: .unavailable,
                                     content: text("Erfundene Nachricht aus Pling"), state: .isSending))
        let room = zeile("!dm", network, latest: fact)
        #expect(room.isDirect)
        #expect(room.rowLine == "Du: Erfundene Nachricht aus Pling")
        #expect(room.previewLine == "Du: Erfundene Nachricht aus Pling")
        #expect(room.timestamp == gesendet)
        #expect(oben([aelter, room]) == "!dm")
    }

    // MARK: anderes Gerät, Double Puppeting

    @Test(arguments: [Network.whatsapp, .instagram, .messenger, .matrix])
    func eineEigeneNachrichtVomAnderenGeraetIstDieVorschauMitDu(_ network: Network) {
        let geschrieben = jetzt.addingTimeInterval(-10)
        let fact = LatestFact(.remote(timestamp: millis(geschrieben), sender: ich, isOwn: true,
                                      profile: profil("Ich Erfunden"), content: text("Erfunden vom Telefon")))
        let room = zeile("!dm", network, latest: fact)
        #expect(room.rowLine == "Du: Erfunden vom Telefon")
        #expect(room.isOwnLast && room.unread == 0)
        #expect(oben([aelter, room]) == "!dm")
    }

    // MARK: eigener Bridge-Ghost (Telegram, Signal ohne Double Puppeting)

    @Test(arguments: [Network.telegram, .signal])
    func eineNachrichtDesEigenenGhostsIstDieVorschauMitDu(_ network: Network) throws {
        let prefix = try #require(network.ghostPrefix)
        let ghost = "@\(prefix)eigen:\(server)"
        let geschrieben = jetzt.addingTimeInterval(-20)
        let fact = LatestFact(.remote(timestamp: millis(geschrieben), sender: ghost, isOwn: false,
                                      profile: profil("Ich Erfunden"), content: text("Erfunden in der Dienst-App")))
        // Read on the phone already: the server counts nothing, the row must still be the user's own.
        var room = zeile("!dm", network, latest: fact)
        room.erkenneEigenenGhost([ghost])
        #expect(room.isOwnLast)
        #expect(room.rowLine == "Du: Erfunden in der Dienst-App")
        #expect(oben([aelter, room]) == "!dm")

        var gruppe = zeile("!gruppe", network, latest: fact, gruppe: true)
        #expect(gruppe.rowLine == "Ich Erfunden: Erfunden in der Dienst-App")
        gruppe.erkenneEigenenGhost([ghost])
        #expect(gruppe.rowLine == "Du: Erfunden in der Dienst-App")
    }

    @Test func eineNachrichtEinesFremdenGhostsBleibtOhneNamen() throws {
        let fremd = "@telegram_987654321:hs.invalid"
        let fact = LatestFact(.remote(timestamp: millis(jetzt), sender: fremd, isOwn: false,
                                      profile: profil("Erfundene Kontaktperson"), content: text("Hallo")))
        var room = zeile("!dm", .telegram, latest: fact, unread: 1)
        room.erkenneEigenenGhost(["@telegram_eigen:hs.invalid"])
        #expect(!room.isOwnLast)
        #expect(room.rowLine == "Hallo")
    }

    // MARK: Sprachnachricht

    @Test func eineEigeneSprachnachrichtBehaeltDuVorDerLaenge() throws {
        var room = zeile("!dm", .whatsapp, latest: .message(LastMessage(
            date: jetzt, preview: "🎤 Sprachnachricht", sender: "Du", isOwn: true, isVoice: true, voiceSeconds: 13)))
        // The same microphone line another person's voice message in a group gets, with "Du" in front.
        let gruppe = zeile("!gruppe", .whatsapp, latest: .message(LastMessage(
            date: jetzt, preview: "🎤 Sprachnachricht", sender: "Kontakt", isOwn: false, isVoice: true, voiceSeconds: 13)),
            gruppe: true)
        let rueckfall = String(try #require(gruppe.rowLine.split(separator: ": ", maxSplits: 1).last))
        #expect(gruppe.rowLine == "Kontakt: \(rueckfall)")
        #expect(room.rowLine == "Du: \(rueckfall)")
        room.sprachvorschau = "Bin gleich da"
        #expect(room.rowLine == "Du: 🎤 Bin gleich da")
    }
}
