import Foundation

/// Which timeline a chat opened at one message (notification, search hit, reaction hint, assistant jump) runs on.
///
/// An event-focused SDK timeline (`TimelineFocus.event`) is a detached window of context around the message: it never
/// receives live events. Every chat opened from a notification used to run on one, so new messages only appeared
/// after leaving the chat or pressing „Zu den neuesten Nachrichten“ (3.11.2026). The live timeline is used whenever
/// the message is within reach of it; only a message older than that keeps the detached window.
public enum FokusZeitleiste {
    /// Older pages of the live timeline searched for the message before the detached window is used.
    public static let seiten = 2
    /// Time the view gets after the timeline choice to land at the message; then the jump is given up
    /// (`ConversationModel.landungBefristen`). Landing takes well under two seconds when the row is there.
    public static let landeFrist: Duration = .seconds(10)

    public enum Schritt: Equatable, Sendable {
        /// Stay on the live timeline; the view scrolls to the message once its row is there.
        case live
        /// Load one older page of the live timeline and decide again.
        case weiterBlaettern
        /// The message lies beyond the live history: open the detached window around it.
        case fokussiert
    }

    /// - Parameters:
    ///   - enthalten: the message is among the loaded rows of the live timeline.
    ///   - ereignisZeit: server time of the message, nil when it could not be read (offline, unknown event).
    ///   - neuesteZeit: latest time among the loaded messages, nil when nothing is loaded. The latest, not the last
    ///     row's: a bridge import appends messages with their old original times (`isImported`).
    ///   - amAnfang: the live timeline reached the start of the room.
    ///   - seiten: older pages already searched.
    /// Whether a drawn row (a single message is a group of one, an album one row for all its pictures) is where the
    /// jump lands. A given-up jump lands nowhere: a row found late is neither tinted nor announced as opened
    /// (review 7b72fb72).
    public static func landetAuf(_ gruppe: AlbumGruppe, fokus: String?, aufgegeben: Bool) -> Bool {
        guard !aufgegeben, let fokus else { return false }
        return gruppe.enthaelt(eventID: fokus)
    }

    public static func schritt(enthalten: Bool, ereignisZeit: Date?, neuesteZeit: Date?, amAnfang: Bool,
                               seiten: Int) -> Schritt {
        if enthalten { return .live }
        // Newer than everything loaded: it is on its way through the sync (a push opened the app before the sync
        // delivered it). The live timeline receives it; a detached window would stay without it. Anything else is
        // older history, also when its time lies inside the loaded window: an import can put old times after it.
        if let ereignisZeit, let neuesteZeit, ereignisZeit > neuesteZeit { return .live }
        if !amAnfang, seiten < Self.seiten { return .weiterBlaettern }
        // Unknown time: the live chat is better than a window that might not open at all.
        return ereignisZeit == nil ? .live : .fokussiert
    }
}

/// When an open chat may send its read receipt (`ConversationModel.markRead`). Bridges hand it to every sender, and it
/// cannot be taken back.
public enum Lesebestaetigung {
    /// - Parameters:
    ///   - stumm: the assistant's jump (N15): never a receipt.
    ///   - fenster: the detached window around a message; its newest event is not the room's.
    ///   - sprungAusstehend: the chat opened at one message and the view has not landed there yet. Until then it may
    ///     stand at the end for a moment while older pages load, and a receipt would confirm what nobody saw.
    ///   - endeSichtbar: the newest message is in view.
    public static func erlaubt(stumm: Bool, fenster: Bool, sprungAusstehend: Bool, endeSichtbar: Bool) -> Bool {
        !stumm && !fenster && !sprungAusstehend && endeSichtbar
    }

    /// Whether the receipt may leave while no message row is drawn. The end of an empty list is always in view, and
    /// the SDK marks its own newest event: before the first row was published that confirmed a message nobody saw
    /// drawn (review f5a06591). Only a room whose whole history is loaded and holds no message sends it then, so it
    /// still leaves "Neu"; any other chat waits for its first drawn row.
    ///
    /// Ceiling: a message whose diff the model has not received yet is invisible to this rule as well; in a really
    /// empty room that window is one diff long. `amAnfang` is `reachedStart`, which is not only the true start of the
    /// history: `loadOlder` also sets it after two pages on which `loadedRows` did not grow within 2 s each ("nothing
    /// visible left on the server"). A device whose diffs take longer than that can pass this rule too early. Upgrade
    /// path: tell that heuristic apart from the SDK's real start and accept only the latter here.
    public static func ohneZeile(amAnfang: Bool, nachrichtGeladen: Bool) -> Bool {
        amAnfang && !nachrichtGeladen
    }
}

/// Whether the reader's own gesture took a chat opened at one message over from its pending jump: then the jump and
/// the choice of the timeline are given up and the visible end is read as in any chat (`leserUebernimmt`).
///
/// Only a gesture that moved the chat counts. A tap is SwiftUI's `.tracking`, "the user hasn't started a scroll", and a
/// trackpad or wheel touch can report `.interacting` before anything moved; either used to release the receipt while
/// the list stood at its end during loading, and the jump came anyway (review N1, 3.11.2026). The gesture is judged
/// where it ends, by how far the visible area moved since it began.
public struct LeserGeste: Sendable {
    /// The scroll view's phase, without SwiftUI: `beruehrt` = `.tracking`, `bewegt` = `.interacting`,
    /// `gleitet` = `.decelerating`, `animiert` = `.animating` (a jump of the app, not the reader).
    public enum Phase: Sendable { case ruhe, beruehrt, bewegt, gleitet, animiert }

    /// Points the area may move without counting: measurement jitter of a touch that moves nothing.
    ///
    /// A rubber band at the end does count. Its release reports `.decelerating` while the area still stands pulled
    /// past the end, so both distances changed (review 288f7426). That is harmless: the reader pulled at the end that
    /// is in view, and the chat stays there.
    public static let toleranz = 2.0
    private var start: (oben: Double, unten: Double)?

    public init() {}

    /// One phase change with the visible area's distance from the content's top and bottom at that moment; true once,
    /// when a gesture that moved the chat ends.
    ///
    /// Both distances must change: an older page loading above (or a row growing) during a mere touch changes one
    /// of them, depending on whether the scroll view keeps the visible rows in place, but never both.
    public mutating func phase(_ phase: Phase, oben: Double, unten: Double) -> Bool {
        switch phase {
        case .beruehrt, .bewegt:
            if start == nil { start = (oben, unten) }
            return false
        case .gleitet, .ruhe:
            guard let anfang = start else { return false }
            start = nil
            return abs(oben - anfang.oben) > Self.toleranz && abs(unten - anfang.unten) > Self.toleranz
        case .animiert:
            return false
        }
    }
}

/// Where a chat stands when it opens, and when a warm chat comes forward again (issue #79, 20.11.2026): with unread
/// messages the read marker stands at the top, so the first unread message is the first thing in view; with nothing
/// unread the chat stands at its newest message and follows it. A chat opened at one message (`FokusZeitleiste`)
/// keeps the jump of its own. Mac and iPhone feed the same rule.
///
/// Before, each view decided once, at the first rows it saw. A marker that found its place a page later scrolled the
/// chat there but never released the follow, and a warm chat came forward wherever its hidden view had stood, also
/// far above at old messages the reader had scrolled to before leaving.
public struct ChatStartposition: Equatable, Sendable {
    public enum Schritt: Equatable, Sendable {
        case nichts
        /// To the newest message, and follow it from here (`ChatEnde.ansEnde` plus one jump to the end).
        case ansEnde
        /// The marker or a found message is where the chat goes: the end is not followed (`ChatEnde.loslassen`). The
        /// jump itself is the hold's (`Markenhalt`) or the focus jump's.
        case loslassen
    }

    private enum Ziel: Equatable, Sendable { case ende, marke, nachricht }

    private var ziel: Ziel?
    /// The opening still runs: a marker that finds its place now (the page with the first unread message arrived) is
    /// where the chat goes. Over once the reader moved the chat, sent a message or pressed the jump button; a marker
    /// that only becomes provable later moves nothing.
    public private(set) var offen = true

    public init() {}

    /// The rows changed.
    /// - Parameters:
    ///   - leer: the chat has no rows yet; nothing is decided before the first ones.
    ///   - fokus: the chat opened at one message.
    ///   - startetAnMarke: unread messages follow the read marker (`Zeilenaufbau.startetAnMarke`).
    public mutating func zeilen(leer: Bool, fokus: Bool, startetAnMarke: Bool) -> Schritt {
        guard !leer else { return .nichts }
        if fokus {
            guard ziel == nil else { return .nichts }
            ziel = .nachricht
            return .loslassen
        }
        switch (ziel, startetAnMarke) {
        case (nil, true):
            ziel = .marke
            return .loslassen
        case (nil, false):
            ziel = .ende
            return .ansEnde
        case (.ende, true) where offen:
            ziel = .marke
            return .loslassen
        case (.marke, false) where offen:
            // The marker went while the chat still opened: a warm chat that came forward with nothing unread got a
            // new view, which still saw the marker of the rows before their rebuild.
            ziel = .ende
            return .ansEnde
        default:
            return .nichts
        }
    }

    /// The reader moved the chat, sent a message or pressed the jump button: the opening is over.
    public mutating func abschliessen() { offen = false }

    // Keyboard and scrollbar navigation can move without a gesture phase. Only a settled
    // marker and an unchanged layout distinguish this from our own jump or a prepended page.
    private var markeGehalten = false
    public mutating func gelandet() { markeGehalten = true }

    public mutating func bewegung(versatz: CGFloat, wachstum: CGFloat) {
        if offen, ziel == .marke, markeGehalten, abs(versatz) > 1, abs(wachstum) < 0.5 { abschliessen() }
    }

    /// The SDK can deliver the first older page after pagination returned and the first jump
    /// already landed. An unchanged tail distinguishes this from a live arrival (#77, #92).
    public mutating func markeVerschoben(vorher: Int, jetzt: Int, letzteVorher: String?, letzteJetzt: String?,
                                          nutzerRollt: Bool) -> Bool {
        guard offen, ziel == .marke, !nutzerRollt, vorher > 0, jetzt > vorher,
              letzteVorher != nil, letzteVorher == letzteJetzt else { return false }
        markeGehalten = false
        return true
    }

    /// A warm chat came forward with unread messages and its marker has its place (`ConversationModel.markenSprung`).
    public mutating func markenSprung() -> Schritt {
        ziel = .marke
        markeGehalten = false
        offen = true
        return .loslassen
    }

    /// A warm chat came forward with nothing unread, or no marker could be placed (`ConversationModel.endeSprung`):
    /// it stands at its end like a fresh open, wherever the reader left it.
    public mutating func endeSprung() -> Schritt {
        ziel = .ende
        markeGehalten = false
        offen = true
        return .ansEnde
    }
}

/// The hold at the read marker while a chat opens (`ChatAmEndeHalten`): the jump repeats per batch of rows until it
/// ran all its rounds once, then it is over. One hold belongs to one chat; a view that shows another chat starts a
/// new one.
///
/// Before (issues #77 and #79) it ran again for every change of the row count as long as the reader had not scrolled
/// by gesture. A chat that opened at its marker therefore jumped back up to it with every message that arrived and
/// with every message the reader sent, away from the newest one.
public struct Markenhalt: Equatable, Sendable {
    /// Landed, or the reader moved the chat.
    private var beendet = false
    /// A jump was asked for (`neuerSprung`): it runs whether or not the opening still does.
    private var verlangt = false

    public init() {}

    /// Whether a run of jumps may start for the rows of this moment.
    /// - Parameters:
    ///   - aktiv: the chat has a marker to stand at and opened at no message.
    ///   - offen: the opening still runs (`ChatStartposition.offen`).
    public func darfLaufen(aktiv: Bool, offen: Bool, zeilen: Int, nutzerRollt: Bool) -> Bool {
        aktiv && zeilen > 0 && !nutzerRollt && !beendet && (offen || verlangt)
    }

    /// The run is still wanted between two of its rounds.
    public var laeuft: Bool { !beendet }

    /// Every round ran: the marker stands at the top. Rows that arrive from here on move nothing.
    public mutating func gelandet() {
        beendet = true
        verlangt = false
    }

    /// The reader moved the chat by gesture.
    public mutating func leserRollt() {
        beendet = true
        verlangt = false
    }

    /// A warm chat came back with a new marker (`ConversationModel.markenSprung`): one more hold, as at a fresh open.
    public mutating func neuerSprung() {
        beendet = false
        verlangt = true
    }
}
