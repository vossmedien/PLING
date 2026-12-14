import Foundation
import MNCore
import MatrixRustSDK

/// A diff on its way off the main actor. The SDK handles inside point at the thread-safe core.
struct DiffPaket: @unchecked Sendable {
    let diffs: [TimelineDiff]
    let ownUserID: String
    /// The timeline instance that emitted the diff; see `Zeitleistenstufe`.
    let generation: Int
}

/// The row identity of one timeline item.
///
/// `TimelineItem.uniqueId()` is only unique inside the timeline instance that issued it: the SDK offers
/// `internalIdPrefix` exactly so different instances can be told apart. The lab
/// (`Scripts/zeitleisten-identitaet-labor.sh`, 4.11.2026) shows it: of sixteen events of one invented room, four
/// carried a different `uniqueId` in the second instance. A remembered window from the last visit and a focused
/// window of another instance therefore bring ids that name *other* messages, and SwiftUI keeps a row's state for
/// the wrong one.
///
/// The id comes from what every instance agrees on: the room event id. A local echo has only its transaction id,
/// which every instance sees as well. The SDK drops the transaction id when it confirms the echo, so the pair is
/// remembered for the life of the process: the echo keeps its id through the confirmation, and a reopened chat, a
/// focused window and a jump to the message find it again.
///
/// Ceiling: the pairs are one process-wide ring of `Paare.grenze` entries, and they only serve the *first* naming of
/// an item by a new timeline instance; an instance that already named an item keeps that name. A fresh instance that
/// no longer finds the pair names the echo by its event id - stable in every later instance too, only different from
/// the name the old instance showed. Upgrade path: keep the pairs in the room's store.
struct Zeilenidentitaet: Sendable {
    /// Echoes still waiting for their confirmation, by the id the instance gave them.
    private var offeneEchos: [String: String] = [:]
    /// The name this instance gave an item, by the instance's own id. A later diff on the same item - a read
    /// receipt, a reaction, an edit - must not rename the row, even after the shared ring forgot the pair.
    private var vergeben: [String: String] = [:]
    private let paare: Paare

    /// - Parameter paare: the shared ring a new timeline instance starts from; tests inject their own.
    init(paare: Paare = Zeilenidentitaet.geteiltePaare) { self.paare = paare }

    private static let geteiltePaare = Paare()

    /// - Parameters:
    ///   - uniqueID: the id the timeline instance gave the item.
    ///   - eventID: the room event id, once the server accepted the event.
    ///   - transactionID: the id of a local echo that has no event id yet.
    mutating func id(fuer uniqueID: String, eventID: String?, transactionID: String?) -> String {
        let frisch: String
        var gelernt: (transaktion: String, ereignis: String)?
        if let transactionID, !transactionID.isEmpty {
            offeneEchos[uniqueID] = transactionID
            frisch = Self.echoID(transactionID)
        } else if let eventID, !eventID.isEmpty {
            // The SDK confirms an echo on its own item: that is the only moment both ids are known.
            if let transaktion = offeneEchos.removeValue(forKey: uniqueID) {
                gelernt = (transaktion, eventID)
                frisch = Self.echoID(transaktion)
            } else if let transaktion = paare.transaktion(fuer: eventID) {
                frisch = Self.echoID(transaktion)
            } else {
                frisch = eventID
            }
        } else {
            // Neither id: only the instance knows the item. Own namespace, so it never matches an event id.
            frisch = "sdk:" + uniqueID
        }
        // Learn the pair even when this instance already named the item: only a new instance needs the ring.
        if let gelernt { paare.merke(transaktion: gelernt.transaktion, ereignis: gelernt.ereignis) }
        // Once named, kept: the id of a row must not change inside the open chat (B2).
        if let fest = vergeben[uniqueID] { return fest }
        vergeben[uniqueID] = frisch
        return frisch
    }

    private static func echoID(_ transaktion: String) -> String { "txn:" + transaktion }
}

/// Transaction id to event id, learnt when the SDK confirms an echo and shared by all timeline instances.
///
/// A fresh instance sees only the event id; the window a chat remembers from its last visit still shows the echo's
/// name. Without the pair the same message would carry two ids. `merke` keeps the ring bounded; a message that
/// falls out is named by its event id from then on, consistently in every instance.
final class Paare: @unchecked Sendable {
    static let grenze = 200
    private let sperre = NSLock()
    private var nachEreignis: [String: String] = [:]
    private var reihenfolge: [String] = []

    func merke(transaktion: String, ereignis: String) {
        sperre.lock()
        defer { sperre.unlock() }
        if nachEreignis[ereignis] == nil { reihenfolge.append(ereignis) }
        nachEreignis[ereignis] = transaktion
        while reihenfolge.count > Self.grenze {
            nachEreignis.removeValue(forKey: reihenfolge.removeFirst())
        }
    }

    func transaktion(fuer ereignis: String) -> String? {
        sperre.lock()
        defer { sperre.unlock() }
        return nachEreignis[ereignis]
    }
}

/// The timeline instance whose diffs count right now.
///
/// The SDK keeps one listener across a handover to the focused window: a diff of the old instance can arrive after
/// the new one replaced the items, and its indexes then name other messages (S11).
final class Zeitleistenstufe: @unchecked Sendable {
    private let sperre = NSLock()
    private var stand = 0

    init() {}

    var generation: Int {
        sperre.lock()
        defer { sperre.unlock() }
        return stand
    }

    /// A later timeline instance took over; returns its generation.
    @discardableResult
    func weiter() -> Int {
        sperre.lock()
        defer { sperre.unlock() }
        stand += 1
        return stand
    }

    /// Whether a packet belongs to the instance that is current now.
    func nimmtAn(_ paket: DiffPaket) -> Bool { paket.generation == generation }
}

/// A media handle on its way back to the view.
final class Quelle: @unchecked Sendable {
    let wert: MediaSource
    init(_ wert: MediaSource) { self.wert = wert }
}

/// Owns the timeline items and maps **only what a diff brings** into plain rows, away from the main actor.
///
/// Reading an item crosses into the Rust core (sender, reactions, reply quote, receipts, key state). In the
/// simulator that cost tens of milliseconds per window and used to run on the main thread. The actor serialises
/// the diffs in arrival order and hands back values the view can use; the key diagnosis stays on the caller.
actor Zeitleistenbau {
    struct Fehler: Sendable {
        let failure: KeyFailure
        let eventID: String
    }

    struct Ergebnis: Sendable {
        let posten: [Zeilenposten]
        let quellen: [String: Quelle]
        let vorschauen: [String: Quelle]
        let videos: [String]
        /// The media identity of each media row, from the event's own JSON. `MediaSource` from the
        /// SDK handle never carries the key, so an encrypted film could not be streamed from it.
        let roh: [String: MedienRoh]
        let fehler: [Fehler]
    }

    private var items: [TimelineItem] = []
    private var posten: [Zeilenposten] = []
    /// When this app first showed each undecryptable event; the short wait starts here, not at the sender's time.
    private var keyFirstSeen: [String: Date] = [:]
    /// The row ids of this timeline instance; see `Zeilenidentitaet`.
    private var identitaet = Zeilenidentitaet()
    /// The instance the held items belong to; a handover starts with empty items.
    private var generation = -1

    func verarbeite(_ paket: DiffPaket) -> Ergebnis {
        if paket.generation != generation {
            // A new timeline instance replaced the items: its fresh ids name other messages, so neither the held
            // items nor the ids of the old instance may survive the handover.
            generation = paket.generation
            identitaet = Zeilenidentitaet()
            items = []
            posten = []
            keyFirstSeen = [:]
        }
        Diff.apply(paket.diffs, to: &items) { $0 }
        var quellen: [String: Quelle] = [:]
        var vorschauen: [String: Quelle] = [:]
        var videos: [String] = []
        var roh: [String: MedienRoh] = [:]
        var fehler: [Fehler] = []
        Diff.apply(paket.diffs, to: &posten) { item in
            posten(fuer: item, ownUserID: paket.ownUserID, quellen: &quellen, vorschauen: &vorschauen,
                   videos: &videos, roh: &roh, fehler: &fehler)
        }
        return Ergebnis(posten: posten, quellen: quellen, vorschauen: vorschauen, videos: videos,
                        roh: roh, fehler: fehler)
    }

    /// The attachment content of this message, for „Weiterleiten“. Items and rows stay index-aligned: both take
    /// every diff in the same order. The row is found by its id, else by its event (a remembered row may still carry
    /// its `txn:` id), and the item must carry that event, so nothing but this message's media can go out.
    func weiterleitInhalt(fuer id: String, eventID: String) -> Weiterleitungsinhalt? {
        let index = posten.firstIndex { $0.row?.id == id }
            ?? posten.firstIndex { if case .message(let m) = $0.row { m.eventID == eventID } else { false } }
        guard let index, items.indices.contains(index),
              SDKMapping.kennungen(items[index]).eventID == eventID else { return nil }
        return Weiterleitungsinhalt.aus(items[index])
    }

    private func posten(fuer item: TimelineItem, ownUserID: String, quellen: inout [String: Quelle],
                        vorschauen: inout [String: Quelle], videos: inout [String],
                        roh: inout [String: MedienRoh], fehler: inout [Fehler]) -> Zeilenposten {
        let kennung = SDKMapping.kennungen(item)
        // One rule for the row id: the media handles, the key wait and the view all use the same name, so a row
        // whose id changes with the timeline instance would also lose its media (S5).
        let id = identitaet.id(fuer: item.uniqueId().id, eventID: kennung.eventID,
                               transactionID: kennung.transaktion)
        if let source = SDKMapping.imageSource(item) { quellen[id] = Quelle(source) }
        // Only rows with media pay for the raw event; a text message never asks for it.
        if quellen[id] != nil, let json = SDKMapping.rohesEvent(item), let medium = MedienRoh.ausEventJSON(json) {
            roh[id] = medium
        }
        if let source = SDKMapping.thumbnailSource(item) { vorschauen[id] = Quelle(source) }
        if SDKMapping.isVideo(item) { videos.append(id) }
        var session: String?
        var failure: KeyFailure?
        let event = item.asEvent()
        if let event, case .msgLike(let msg) = event.content,
           case .unableToDecrypt(let encrypted) = msg.kind {
            failure = SDKMapping.keyFailure(of: encrypted)
            if case .megolmV1AesSha2(let sessionId, _) = encrypted { session = sessionId }
        }
        var receivedAt: Date?
        if let failure {
            // The start is the earlier of first sight and the sender's time: reopening a chat must not make an old
            // message wait for another two minutes, and imported history never waits at all.
            let sentAt = event.map { SDKMapping.date($0.timestamp) } ?? Date()
            receivedAt = SchluesselAnzeige.waitStart(firstSeen: keyFirstSeen[id], sentAt: sentAt)
            keyFirstSeen[id] = receivedAt
            fehler.append(Fehler(failure: failure, eventID: id))
        }
        let row = SDKMapping.row(from: item, ownUserID: ownUserID, keyReceivedAt: receivedAt, id: id)
        let waitEndsAt = failure?.canStillArrive == true
            ? receivedAt?.addingTimeInterval(SchluesselAnzeige.waitWindow) : nil
        switch row {
        case .message(let message):
            return Zeilenposten(row: row, day: Calendar.current.startOfDay(for: message.timestamp),
                                undecryptedSession: session, waitEndsAt: waitEndsAt)
        case .day, .readMarker, .none:
            return Zeilenposten(row: nil, day: nil, undecryptedSession: session, waitEndsAt: waitEndsAt)
        }
    }
}
