import Foundation
import Testing
@testable import MNMatrix

/// Editing an own message is an `m.replace` the bridge forwards. These tests pin what the app owns: which services
/// take an edit and for how long (room features first, bridge source defaults otherwise), which rows offer the action,
/// and the edit mode of the composer.
@Suite struct BearbeitungsregelTests {
    private let minute: TimeInterval = 60

    @Test func bridgeSourceDefaultsPerService() {
        #expect(Bearbeitungsregel.standard(.whatsapp) == .init(erlaubt: true, frist: 15 * minute))
        #expect(Bearbeitungsregel.standard(.signal) == .init(erlaubt: true, frist: 24 * 60 * minute, hoechstzahl: 10))
        #expect(Bearbeitungsregel.standard(.messenger) == .init(erlaubt: true, frist: 15 * minute, hoechstzahl: 5))
        #expect(Bearbeitungsregel.standard(.instagram) == .init(erlaubt: true, frist: 15 * minute, hoechstzahl: 5))
        for netz in [Network.telegram, .slack, .matrix] {
            #expect(Bearbeitungsregel.standard(netz) == .init(erlaubt: true))
        }
        for netz in [Network.x, .reddit, .discord, .linkedin, .nextcloudtalk] {
            #expect(Bearbeitungsregel.standard(netz) == .nein)
        }
    }

    @Test func roomFeaturesWinOverTheDefault() {
        // A Slack workspace with a 5 minute limit, a WhatsApp room that says no, and X with XChat keys.
        let slack = BridgeRoomFeatures(edit: true, editMaxAge: 5 * minute)
        #expect(Bearbeitungsregel.regel(netz: .slack, features: slack) == .init(erlaubt: true, frist: 5 * minute))
        #expect(Bearbeitungsregel.regel(netz: .whatsapp, features: BridgeRoomFeatures(edit: false)) == .nein)
        let x = BridgeRoomFeatures(edit: true, editMaxAge: 15 * minute, editMaxCount: 10)
        #expect(Bearbeitungsregel.regel(netz: .x, features: x).erlaubt)
        // Features from before the edit field (cached) say nothing about edits: the default applies.
        #expect(Bearbeitungsregel.regel(netz: .whatsapp, features: BridgeRoomFeatures(reply: true))
            == Bearbeitungsregel.standard(.whatsapp))
    }

    @Test func parsedFeaturesCarryEditLevelAgeAndCount() {
        let wa = BridgeRoomFetch.features(in: ["edit": 2, "edit_max_age": 900, "reply": 2])
        #expect(wa.edit == true)
        #expect(wa.editMaxAge == 900)
        #expect(wa.editMaxCount == nil)
        let signal = BridgeRoomFetch.features(in: ["edit": "fully_supported", "edit_max_age": 86400,
                                                   "edit_max_count": 10])
        #expect(signal.edit == true && signal.editMaxAge == 86400 && signal.editMaxCount == 10)
        // `omitzero`: Reddit and Nextcloud Talk write no `edit`; Slack's rejected workspace writes -2.
        #expect(BridgeRoomFetch.features(in: ["reaction": 2]).edit == false)
        #expect(BridgeRoomFetch.features(in: ["edit": -2]).edit == false)
        #expect(BridgeRoomFetch.features(in: ["edit": 2, "edit_max_age": 0]).editMaxAge == nil)
    }

    @Test func windowEndsWithTheBridgeLimit() {
        let wa = Bearbeitungsregel.standard(.whatsapp)
        #expect(Bearbeitungsregel.zustand(wa, netz: .whatsapp, alter: 14 * minute) == .erlaubt)
        guard case .abgelaufen(let text) = Bearbeitungsregel.zustand(wa, netz: .whatsapp, alter: 16 * minute) else {
            Issue.record("WhatsApp must report its window")
            return
        }
        #expect(text == "WhatsApp nimmt Änderungen nur innerhalb von 15 Minuten nach dem Senden an.")
        #expect(Bearbeitungsregel.text(netz: .signal, frist: 86400).contains("24 Stunden"))
        #expect(Bearbeitungsregel.zustand(.init(erlaubt: true), netz: .telegram, alter: 365 * 24 * 60 * minute) == .erlaubt)
        #expect(Bearbeitungsregel.zustand(.nein, netz: .reddit, alter: 0) == .nichtUnterstuetzt)
    }

    @Test func onlyOwnSentTextIsEditable() {
        func zeile(_ kind: MessageKind = .text, eigen: Bool = true, event: String? = "$e",
                   state: SendState = .sent, body: String = "Treffen um acht") -> ChatMessage {
            ChatMessage(id: "z", eventID: event, senderID: "@ich:labor", senderName: "Ich", body: body, kind: kind,
                        timestamp: Date(), isOwn: eigen, sendState: state)
        }
        #expect(Bearbeitungsregel.istBearbeitbar(zeile()))
        // Review G1 F2: the edit goes out as m.text; an emote would lose its /me form, so it is not offered.
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(.emote)))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(eigen: false)))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(event: nil)))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(state: .failed)))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(state: .sending)))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(.image("bild.jpg"))))
        #expect(!Bearbeitungsregel.istBearbeitbar(zeile(.redacted, body: "")))
    }

    @Test func menuOffersEditOnlyWhenAllowed() {
        let eigen = ChatMessage(id: "e", eventID: "$e", senderID: "@ich:labor", senderName: "Ich", body: "Hallo",
                                kind: .text, timestamp: Date(), isOwn: true)
        #expect(Nachrichtenaktion.verfuegbar(fuer: eigen, kannLoeschen: true, kannBearbeiten: true)
            == [.antworten, .bearbeiten, .kopieren, .weiterleiten, .merken, .info, .loeschen])
        #expect(!Nachrichtenaktion.verfuegbar(fuer: eigen, kannLoeschen: true).contains(.bearbeiten))
    }
}

/// The composer's edit mode in the model: the window, the reply that goes, unchanged text that sends nothing, and the
/// row the real view shows afterwards.
@Suite @MainActor struct BearbeitungImModellTests {
    private func modell(_ netz: Network, features: BridgeRoomFeatures? = nil,
                        rows: [TimelineRow]) -> ConversationModel {
        let summary = RoomSummary(id: "!labor", name: "Labor", network: netz, preview: "")
        return ConversationModel(labRoomID: "!labor", summary: summary, rows: rows,
                                 bridge: features.map { BridgeRoomInfo(features: $0) })
    }

    private func eigene(_ id: String, alter: TimeInterval, body: String = "Ich komme um acht.") -> ChatMessage {
        ChatMessage(id: id, eventID: id, senderID: "@ich:labor", senderName: "Ich", body: body, kind: .text,
                    timestamp: Date().addingTimeInterval(-alter), isOwn: true) // warte-ok: Sendezeit, kein Warten
    }

    @Test func freshOwnTextIsEditableAndOldIsNot() {
        let frisch = eigene("frisch", alter: 60)
        let alt = eigene("alt", alter: 20 * 60)
        let model = modell(.whatsapp, rows: [.message(frisch), .message(alt)])
        #expect(model.kannBearbeiten(frisch))
        #expect(!model.kannBearbeiten(alt))
        let ohne = modell(.whatsapp, features: BridgeRoomFeatures(edit: false), rows: [.message(frisch)])
        #expect(!ohne.kannBearbeiten(frisch))
        let reddit = modell(.reddit, rows: [.message(frisch)])
        #expect(!reddit.kannBearbeiten(frisch))
    }

    @Test func editModeDropsThePendingReplyAndCancels() {
        let frisch = eigene("frisch", alter: 60)
        let model = modell(.telegram, rows: [.message(frisch)])
        model.replyingTo = frisch
        model.beginneBearbeiten(frisch)
        #expect(model.bearbeitung?.id == "frisch")
        #expect(model.replyingTo == nil)
        model.bearbeitenAbbrechen()
        #expect(model.bearbeitung == nil)
        // Outside the window the mode does not start at all.
        let alt = eigene("alt", alter: 20 * 60)
        let wa = modell(.whatsapp, rows: [.message(alt)])
        wa.beginneBearbeiten(alt)
        #expect(wa.bearbeitung == nil)
    }

    @Test func sendingAnEditChangesTheRowAndMarksIt() async {
        let frisch = eigene("frisch", alter: 60)
        let model = modell(.signal, rows: [.message(frisch)])
        model.beginneBearbeiten(frisch)
        #expect(await model.bearbeite(frisch, text: "  Ich komme um neun.  "))
        #expect(model.bearbeitung == nil)
        guard case .message(let neu)? = model.rows.first else {
            Issue.record("row missing")
            return
        }
        #expect(neu.body == "Ich komme um neun.")
        #expect(neu.isEdited)
        #expect(neu.id == frisch.id)
    }

    /// Review G1 F1: a failed edit (window over while typing) keeps the edit mode, so the composer keeps the typed
    /// text instead of putting the draft back over it; only a successful or unchanged edit ends the mode.
    @Test func aFailedEditKeepsTheModeAndASuccessfulOneEndsIt() async {
        let frisch = eigene("frisch", alter: 60)
        let model = modell(.whatsapp, rows: [.message(frisch)])
        model.beginneBearbeiten(frisch)
        let spaeter = Date().addingTimeInterval(30 * 60) // warte-ok: ein Zeitpunkt in der Zukunft, kein Warten
        #expect(!(await model.bearbeite(frisch, text: "Ich komme um neun.", jetzt: spaeter)))
        #expect(model.bearbeitung?.id == "frisch", "Der getippte Text bleibt im Feld")
        #expect(model.errorMessage?.contains("15 Minuten") == true)
        #expect(await model.bearbeite(frisch, text: "Ich komme um neun."))
        #expect(model.bearbeitung == nil)

        let zweite = modell(.whatsapp, rows: [.message(frisch)])
        zweite.beginneBearbeiten(frisch)
        #expect(!(await zweite.bearbeite(frisch, text: frisch.body)))
        #expect(zweite.bearbeitung == nil, "Unverändert: nichts zu senden, der Modus endet")
    }

    @Test func unchangedEmptyOrExpiredTextSendsNothing() async {
        let frisch = eigene("frisch", alter: 60)
        let model = modell(.whatsapp, rows: [.message(frisch)])
        #expect(!(await model.bearbeite(frisch, text: frisch.body)))
        #expect(!(await model.bearbeite(frisch, text: "   ")))
        // The window ran out while the user typed: the honest notice, the row stays.
        let spaeter = Date().addingTimeInterval(30 * 60) // warte-ok: ein Zeitpunkt in der Zukunft, kein Warten
        #expect(!(await model.bearbeite(frisch, text: "Neu", jetzt: spaeter)))
        #expect(model.errorMessage?.contains("15 Minuten") == true)
        guard case .message(let row)? = model.rows.first else { return }
        #expect(row.body == frisch.body && !row.isEdited)
    }
}
