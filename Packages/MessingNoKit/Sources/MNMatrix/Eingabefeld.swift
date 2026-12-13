import Foundation
import Observation
import MNCore
import MNSummary

/// The composer field of one open chat: its text, the dictation that writes into it, the draft an edit borrows the
/// field from, and the saved draft. Every way the Mac composer changes its field goes through here, so one rule
/// holds in one place: a message that was sent never comes back, neither into the field nor as the chat's draft.
///
/// It lives beside the conversation, not in it: a jump to a found message replaces the model, the field stays.
@MainActor @Observable
public final class Eingabefeld {
    /// What the field shows. Every change is the chat's draft, except the text of a message under edit.
    /// Only a changed text notifies, as view state does: the text field and the smiley conversion write the value
    /// back unchanged, and each such write re-ran the whole composer (13.11.2026).
    public var text: String {
        get { access(keyPath: \.text); return gespeicherterText }
        set {
            guard newValue != gespeicherterText else { return }
            withMutation(keyPath: \.text) { gespeicherterText = newValue }
            let leer = !newValue.contains { !$0.isWhitespace }
            if leer != istLeer { istLeer = leer }
            if entwurfVorBearbeitung == nil {
                entwurfSpeichern?(newValue)
                if !leer { beimTippen?() }
            }
        }
    }
    @ObservationIgnored private var gespeicherterText = ""
    /// Only blank or not: the composer's buttons read this instead of `text`, so a key no longer re-runs the whole
    /// composer (26.11.2026); it changes only when the field turns blank or stops being blank.
    public private(set) var istLeer = true
    /// The typing signal for the chat, called per typed key outside edit mode (the conversation throttles it).
    @ObservationIgnored public var beimTippen: (@MainActor () -> Void)?
    /// The field's text before the running dictation; nil while nothing is dictated.
    @ObservationIgnored private var diktatBasis: String?
    /// The draft the field held before an edit borrowed it; nil outside edit mode.
    @ObservationIgnored private var entwurfVorBearbeitung: String?
    @ObservationIgnored private var entwurfSpeichern: (@MainActor (String) -> Void)?

    public init() {}

    /// The chat opened: the field takes the saved draft and saves every later change through `speichern`.
    /// Text typed before this ran is newer than the saved draft and stays: the view opens its field in a task, and
    /// a reader who types at once must not lose those letters to the draft of the last visit.
    public func oeffne(entwurf: String, speichern: @escaping @MainActor (String) -> Void) {
        let getippt = entwurfVorBearbeitung ?? text
        entwurfSpeichern = nil
        diktatBasis = nil
        entwurfVorBearbeitung = nil
        text = getippt.isEmpty ? entwurf : getippt
        entwurfSpeichern = speichern
        if !getippt.isEmpty, getippt != entwurf { speichern(getippt) }
    }

    /// The message left the field. Text and draft are empty from here on, and a dictation that still runs is over
    /// for this field: what it recognises later belongs to the message that just went out. `true` when a dictation
    /// was running, so the composer stops its engine.
    @discardableResult
    public func gesendet() -> Bool {
        let diktierte = diktatBasis != nil
        diktatBasis = nil
        text = ""
        return diktierte
    }

    /// Dictation starts behind what is already typed.
    public func diktatBeginnt() {
        diktatBasis = text.isEmpty ? "" : text + " "
    }

    /// A recognition result. Only a running dictation writes into the field: the recogniser also reports after a
    /// send or a stop, and that late result put the sent message back into the field and the draft (13.11.2026).
    public func diktat(_ transkript: String) {
        guard let diktatBasis else { return }
        text = diktatBasis + transkript
    }

    /// The user stopped the dictation: its result stays as typed text.
    public func diktatEndet(_ ergebnis: String) {
        guard let basis = diktatBasis else { return }
        diktatBasis = nil
        text = (basis + ergebnis).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The dictation never started or was thrown away; the field keeps what it shows.
    public func diktatAbgebrochen() {
        diktatBasis = nil
    }

    /// Edit mode borrows the field: the draft waits aside and is not overwritten by the edited text.
    public func bearbeitungBeginnt(_ nachricht: String) {
        if entwurfVorBearbeitung == nil { entwurfVorBearbeitung = text }
        diktatBasis = nil
        text = nachricht
    }

    /// The edit was sent or cancelled: the draft comes back. A dictation into the edited text is over for this
    /// field, as after a send; `true` when one was running, so the composer stops its engine.
    @discardableResult
    public func bearbeitungEndet() -> Bool {
        guard let entwurf = entwurfVorBearbeitung else { return false }
        let diktierte = diktatBasis != nil
        diktatBasis = nil
        entwurfVorBearbeitung = nil
        text = entwurf
        return diktierte
    }
}

/// What the Mac chat view keeps for the one room on screen: the composer field with its draft, the open sheets and
/// popovers, the attachment drafts, the search and the summary. The chat's header and composer stay alive across a
/// chat switch (13.11.2026: rebuilding them cost 35 ms of every switch), so none of this may be view state: view
/// state would reach the next chat. There is one stand per room instead, and a switch swaps it as a whole. Whatever
/// finishes late (an upload, a recogniser result, a summary) still holds the stand of its own room.
@MainActor @Observable
public final class ChatRaumStand: Raumgebunden {
    public let raum: String
    /// The field with this room's draft, opened before the first view of the room reads it.
    public let eingabe = Eingabefeld()

    // The composer's sheets and popovers.
    public var showEmoji = false
    public var showGIF = false
    public var showAnhang = false
    public var showKontakt = false
    public var showStandort = false
    public var showUmfrage = false
    public var showCamera = false
    /// The attachment preview a picker or the GIF search opened from the composer.
    public var composerAnhang: AnhangEntwurf?
    public var composerAnhangText = ""
    public var micDenied = false
    public var suggestions: [String] = []
    /// Bumped when the composer wants the keyboard in its field (a chosen emoji, a reply, an edit). Only the field
    /// watches it, so the focus runs the field's small body and not the composer's.
    public private(set) var fokusWunsch = 0
    public func fokusAnfragen() { fokusWunsch += 1 }
    /// The field took the keyboard when its room opened; it does so once per room.
    @ObservationIgnored public var feldHatteFokus = false
    /// The room's own recorder and dictation. The composer stays for the next chat, and one engine for all rooms
    /// let a late step of the chat before (an upload that ends, an answered permission question, a last recogniser
    /// result) stop or feed what the next chat had started.
    public let recorder = VoiceRecorder()
    public let dictation = DictationEngine()

    // The chat around the composer.
    /// The attachment preview a drop or a paste on the chat opened.
    public var anhangEntwurf: AnhangEntwurf?
    public var anhangText = ""
    public var sendeErwartet = false
    public var showSearch = false
    public var searchText = ""
    public var searchHits: [ChatMessage] = []
    public var searching = false
    public var showGallery = false
    public var showProfile = false
    public var showSummary = false
    public var summarizing = false
    public var summaryBasis = ""
    public var chatOverview: ChatOverview?
    public var appHinweis: String?

    public init(raum: String, entwurf: String, speichern: @escaping @MainActor (String) -> Void) {
        self.raum = raum
        eingabe.oeffne(entwurf: entwurf, speichern: speichern)
    }

    /// The room left the screen. Its attachment drafts give their files back; their sheets close because the views
    /// read the next room's stand from here on. A dictation is over for its field: what the recogniser reports
    /// later changes neither the field nor the room's draft. Nothing observed is written: this runs while the view
    /// updates (the composer cancels the engines themselves once the update is through).
    public func verlassen() {
        istVerlassen = true
        eingabe.diktatAbgebrochen()
        composerAnhang?.freigeben()
        anhangEntwurf?.freigeben()
    }

    /// Set once the room left the screen: files that finish loading afterwards have no sheet to appear in.
    @ObservationIgnored public private(set) var istVerlassen = false
}

/// View state that belongs to exactly one room (`ChatRaumStand` and what an app adds to it).
@MainActor public protocol Raumgebunden: AnyObject {
    var raum: String { get }
    func verlassen()
}

/// Hands out the stand of the room on screen, and never the stand of another room: asking for a new room leaves the
/// old stand and builds a fresh one. The chat view asks at the top of its body, so the first picture of a room
/// already shows that room's state. Only that place may ask; anything that runs later keeps the stand it got.
@MainActor
public final class ChatRaumWechsel<Stand: Raumgebunden> {
    public private(set) var aktuell: Stand?

    public init() {}

    public func stand(fuer raum: String, neu: () -> Stand) -> Stand {
        if let aktuell, aktuell.raum == raum { return aktuell }
        aktuell?.verlassen()
        let stand = neu()
        aktuell = stand
        return stand
    }
}
