import Foundation

/// One timeline item as the row builder needs it: the row it may show and the day it belongs to.
/// Plain values, so the whole build can run away from the main actor.
public struct Zeilenposten: Sendable {
    public let row: TimelineRow?
    public let day: Date?
    /// Session id of a row that could not be decrypted; collected for a later retry.
    public let undecryptedSession: String?
    /// End of the short "key is still coming" window for this row, when there is one.
    public let waitEndsAt: Date?

    public init(row: TimelineRow?, day: Date?, undecryptedSession: String? = nil, waitEndsAt: Date? = nil) {
        self.row = row
        self.day = day
        self.undecryptedSession = undecryptedSession
        self.waitEndsAt = waitEndsAt
    }
}

/// A row as the timeline draws it: the row itself plus the sender group its neighbours give it.
/// The group is decided once per build, not per body evaluation.
public struct ChatZeile: Identifiable, Hashable, Sendable {
    public let row: TimelineRow
    /// Nil for day dividers and the read marker.
    public let gruppe: Nachrichtengruppe?

    public var id: String { row.id }

    public init(row: TimelineRow, gruppe: Nachrichtengruppe?) {
        self.row = row
        self.gruppe = gruppe
    }
}

/// One drawn timeline entry: a normal row or an album made of several consecutive media rows. The underlying message
/// rows stay untouched, so read marker, search and paging keep their positions.
public struct AlbumZeile: Identifiable, Hashable, Sendable {
    public enum Inhalt: Hashable, Sendable {
        case einzeln(ChatZeile)
        case album(AlbumGruppe, ChatZeile)
    }

    public let inhalt: Inhalt

    public init(inhalt: Inhalt) {
        self.inhalt = inhalt
    }

    public var id: String {
        switch inhalt {
        case .einzeln(let zeile): zeile.id
        case .album(_, let zeile): zeile.id
        }
    }

    public static func baue(_ zeilen: [ChatZeile]) -> [AlbumZeile] {
        var ergebnis: [AlbumZeile] = []
        ergebnis.reserveCapacity(zeilen.count)
        var lauf: [ChatZeile] = []

        func abschliessen() {
            guard !lauf.isEmpty else { return }
            if lauf.count == 1 {
                ergebnis.append(AlbumZeile(inhalt: .einzeln(lauf[0])))
                lauf.removeAll(keepingCapacity: true)
                return
            }
            var nachrichten: [ChatMessage] = []
            nachrichten.reserveCapacity(lauf.count)
            var nachZeile: [String: ChatZeile] = [:]
            nachZeile.reserveCapacity(lauf.count)
            for zeile in lauf {
                guard case .message(let message) = zeile.row else { continue }
                nachrichten.append(message)
                nachZeile[message.id] = zeile
            }
            for gruppe in AlbumGruppierung.gruppiere(nachrichten) {
                if gruppe.istAlbum, let erste = nachZeile[gruppe.nachrichten[0].id] {
                    ergebnis.append(AlbumZeile(inhalt: .album(gruppe, erste)))
                } else {
                    for nachricht in gruppe.nachrichten {
                        if let zeile = nachZeile[nachricht.id] {
                            ergebnis.append(AlbumZeile(inhalt: .einzeln(zeile)))
                        }
                    }
                }
            }
            lauf.removeAll(keepingCapacity: true)
        }

        for zeile in zeilen {
            if case .message(let message) = zeile.row, AlbumGruppierung.istMedium(message) {
                lauf.append(zeile)
            } else {
                abschliessen()
                ergebnis.append(AlbumZeile(inhalt: .einzeln(zeile)))
            }
        }
        abschliessen()
        return ergebnis
    }
}

/// Everything the view needs from one build. Built off the main actor; assigning it costs nothing.
public struct Zeilenbild: Sendable {
    public let zeilen: [ChatZeile]
    /// Grouped timeline rows with consecutive media collapsed into albums; precomputed off the main actor.
    public let albumZeilen: [AlbumZeile]
    public let rows: [TimelineRow]
    /// Index of the read marker in `zeilen`, nil when the chat has no marker.
    public let markeIndex: Int?
    /// The chat opens at the marker because unread messages follow it (same rule as before).
    public let startetAnMarke: Bool
    /// First unread message, once the loaded rows reach back far enough.
    public let ersterUngelesener: String?
    public let eingehend: Int
    public let zeilenIndex: [String: Int]
    /// Messages of others from index i to the end; the jump button counts one lookup instead of a scan.
    public let eingehendAb: [Int]
    public let utdSessions: Set<String>
    /// Earliest end of a key wait in this build; the caller re-renders once when it has passed.
    public let waitEndsAt: Date?
    /// Sender id to display name from this build, so a typing user's name is one lookup instead of a row scan.
    public let absender: [String: String]
    /// Newest message from someone else; the composer no longer scans all rows for it.
    public let letzteEingehende: ChatMessage?
    /// The message rows in the order the SDK delivered them, before the display order sorts them. The arrival rule
    /// and the receipt both need this order: a message with an older network time may still be the newest delivery.
    public let geliefert: [TimelineRow]
    /// Newest message the SDK delivered. `timeline.markAsRead` marks the newest event of the room, so the receipt's
    /// double-send guard has to hang on this id and not on the last row of the display.
    public let neuesteGeliefert: String?
    /// Delivery position per row id, so the jump button counts arrivals in delivery order as well.
    let lieferIndex: [String: Int]
    /// Foreign messages from a delivery index to the end.
    let geliefertEingehendAb: [Int]

    /// Foreign messages delivered after `id`. A message that the display sorts in front of the newest row (because
    /// the bridge stamped it a little earlier) still arrived now and is counted.
    public func neueNachrichten(ab id: String?) -> Int {
        guard let id, let start = lieferIndex[id], start + 1 < geliefertEingehendAb.count else { return 0 }
        return geliefertEingehendAb[start + 1]
    }
}

/// The one display order of a chat (`Anzeigezeit`): the server's delivery order with each message at
/// `min(its own time, the next message's)`, so order and shown time never contradict each other and a sender clock
/// minutes ahead no longer lifts a message above the reply that came after it. A bridge backfill (more than an hour
/// older than the live message before it) is sorted in by its own time, so it stands under its own day and a day
/// divider cannot appear twice (chat-feed audit 4.11.2026, S1). Equal times keep the SDK order. A local echo has no
/// network time yet: a running one stays at the end until it is confirmed, and the stream before it shows nothing
/// after it. A failed one keeps its retry button for as long as the user leaves it; it is sorted in by its own time
/// like a backfill, so a send that failed yesterday neither pulls today's messages back nor stands below them.
/// Only `ChatMessage.anzeigezeit` changes; `timestamp` stays the network time for deadlines and matching (M1).
public enum Anzeigeordnung {
    public static func sortiere(_ posten: [Zeilenposten], jetzt: Date = Date(),
                                calendar: Calendar = .current) -> [Zeilenposten] {
        var strom: [Zeilenposten] = []
        var echos: [Zeilenposten] = []
        var fehlgeschlagen: [Zeilenposten] = []
        strom.reserveCapacity(posten.count)
        for eintrag in posten {
            if istFehlgeschlagen(eintrag.row) {
                fehlgeschlagen.append(eintrag)
            } else if istLokalesEcho(eintrag.row) {
                echos.append(eintrag)
            } else {
                strom.append(eintrag)
            }
        }
        // A running echo sent at 12:48 must not stand under messages shown at 12:57 (review 8.11.2026, N1). Only a
        // running one: it is the newest thing in the chat. A failed one may be a day old (review 2, M-A).
        let ende = min(jetzt, echos.compactMap { netzwerkzeit($0.row) }.min() ?? jetzt)
        let regel = Anzeigezeit.regel(strom.map { netzwerkzeit($0.row) }, jetzt: ende)
        var live: [Zeilenposten] = []
        var nachgereicht: [(zeit: Date, index: Int, eintrag: Zeilenposten)] = []
        live.reserveCapacity(strom.count)
        for (index, eintrag) in strom.enumerated() {
            let gezeigt = mitZeit(eintrag, regel[index].zeit, calendar: calendar)
            if regel[index].nachgereicht, let zeit = regel[index].zeit {
                nachgereicht.append((zeit, index, gezeigt))
            } else {
                live.append(gezeigt)
            }
        }
        for (nummer, eintrag) in fehlgeschlagen.enumerated() {
            let zeit = netzwerkzeit(eintrag.row).map { Anzeigezeit.neueste($0, jetzt: jetzt) }
            if let zeit {
                nachgereicht.append((zeit, strom.count + nummer, mitZeit(eintrag, zeit, calendar: calendar)))
            } else {
                echos.append(eintrag)
            }
        }
        guard !nachgereicht.isEmpty else { return live + echos }
        nachgereicht.sort { $0.zeit != $1.zeit ? $0.zeit < $1.zeit : $0.index < $1.index }
        var ergebnis: [Zeilenposten] = []
        ergebnis.reserveCapacity(posten.count)
        var naechste = nachgereicht.startIndex
        for eintrag in live {
            if let zeit = gezeigt(eintrag.row) {
                while naechste < nachgereicht.endIndex, nachgereicht[naechste].zeit < zeit {
                    ergebnis.append(nachgereicht[naechste].eintrag)
                    naechste += 1
                }
            }
            ergebnis.append(eintrag)
        }
        ergebnis.append(contentsOf: nachgereicht[naechste...].map(\.eintrag))
        return ergebnis + echos
    }

    /// The row with its shown time; its day follows that time. The network time stays.
    private static func mitZeit(_ eintrag: Zeilenposten, _ zeit: Date?, calendar: Calendar) -> Zeilenposten {
        guard let zeit, case .message(var message)? = eintrag.row, message.anzeigezeit != zeit else { return eintrag }
        message.gezeigt = zeit == message.timestamp ? nil : zeit
        return Zeilenposten(row: .message(message), day: calendar.startOfDay(for: zeit),
                            undecryptedSession: eintrag.undecryptedSession, waitEndsAt: eintrag.waitEndsAt)
    }

    /// A row the SDK has only queued locally: `transactionID` is set until the server event replaces it, and a
    /// send that is still running or failed is not on the network either.
    public static func istLokalesEcho(_ row: TimelineRow?) -> Bool {
        guard case .message(let message)? = row else { return false }
        return message.transactionID != nil || message.sendState != .sent
    }

    private static func istFehlgeschlagen(_ row: TimelineRow?) -> Bool {
        guard case .message(let message)? = row else { return false }
        return message.sendState == .failed
    }

    private static func netzwerkzeit(_ row: TimelineRow?) -> Date? {
        guard case .message(let message)? = row else { return nil }
        return message.timestamp
    }

    private static func gezeigt(_ row: TimelineRow?) -> Date? {
        guard case .message(let message)? = row else { return nil }
        return message.anzeigezeit
    }
}

/// Builds the visible rows of a chat: day dividers, read receipts spread over the messages above them,
/// the read marker and the sender groups. Pure value work, so a long chat can build it in the background
/// while the interface stays responsive.
public enum Zeilenaufbau {
    /// A first build runs in a few milliseconds for 10 000 rows. The normal test suite only checks the growth in
    /// rows (1 000 against 10 000 in the same run), so it does not depend on the host's speed; this absolute ceiling
    /// is measured by `Scripts/perf/zeilenaufbau-budget.sh` on a measured quiet host.
    public static let blockGrenze: Duration = .milliseconds(100)

    public static func baue(_ posten: [Zeilenposten], unread: Int, ersterUngelesener bekannt: String?,
                            dienstNutzer: Set<String> = [], eigeneGhosts: Set<String> = [], reachedStart: Bool = false,
                            calendar: Calendar = .current, jetzt: Date = Date()) -> Zeilenbild {
        // A message under a ghost of the user's own login is the user's own (`Eigenschaft`). Applied per build, not in
        // the SDK mapping, so a login learned later still reaches rows that are already there.
        let serverPosten = posten
        let posten = eigeneGhosts.isEmpty ? Threadzitat.fuellen(posten) : Threadzitat.fuellen(posten).map { eintrag in
            guard case .message(let message)? = eintrag.row, !message.angezeigtEigen,
                  Eigenschaft.istEigen(sender: message.senderID, eigeneKennung: nil, eigeneGhosts: eigeneGhosts)
            else { return eintrag }
            return Zeilenposten(row: .message(message.alsEigene()), day: eintrag.day,
                                undecryptedSession: eintrag.undecryptedSession, waitEndsAt: eintrag.waitEndsAt)
        }
        // Delivery order, untouched by the display: the marker, the receipt and the jump button read the server's
        // order, the rows below are the display order that sorting produces from it.
        let geliefert = posten.compactMap(\.row).filter { if case .message = $0 { true } else { false } }
        var lieferIndex: [String: Int] = [:]
        lieferIndex.reserveCapacity(geliefert.count)
        var geliefertEingehendAb = [Int](repeating: 0, count: geliefert.count + 1)
        for (nummer, row) in geliefert.enumerated() {
            lieferIndex[row.id] = nummer
            if case .message(let message) = row, !message.angezeigtEigen { geliefertEingehendAb[nummer] = 1 }
        }
        for nummer in stride(from: geliefert.count - 1, through: 0, by: -1) {
            geliefertEingehendAb[nummer] += geliefertEingehendAb[nummer + 1]
        }
        let geordnet = Anzeigeordnung.sortiere(posten, jetzt: jetzt, calendar: calendar)
        var rows: [TimelineRow] = []
        rows.reserveCapacity(geordnet.count + geordnet.count / 20)
        // One divider per day, even when a trailing local echo carries an older network time: a second
        // `day-<timestamp>` row would give SwiftUI a duplicate identity.
        var gezeigteTage = Set<Date>()
        for posten in geordnet {
            guard let row = posten.row else { continue }
            if let day = posten.day, gezeigteTage.insert(day).inserted {
                rows.append(.day(day))
            }
            rows.append(row)
        }
        ReadSpread.apply(to: &rows, dienstNutzer: dienstNutzer)
        let eingehend = rows.reduce(0) { count, row in
            if case .message(let message) = row, !message.angezeigtEigen { return count + 1 }
            return count
        }
        // The server's count follows delivery order, so the first unread is found there; the marker itself is then
        // placed in the display order, in front of that message.
        var erster = bekannt ?? ReadMarker.firstUnreadID(in: geliefert, unread: unread, reachedStart: reachedStart)
        if bekannt == nil, !eigeneGhosts.isEmpty {
            // The server counted the own ghost messages as unread: find the position in its view, then let the marker
            // stand only in front of a message of someone else from there on (none: no marker).
            let serverGeliefert = serverPosten.compactMap(\.row).filter { if case .message = $0 { true } else { false } }
            let serverErster = ReadMarker.firstUnreadID(in: serverGeliefert, unread: unread, reachedStart: reachedStart)
            erster = serverErster.flatMap { id in
                geliefert.drop { $0.id != id }.first { if case .message(let m) = $0 { !m.angezeigtEigen } else { false } }?.id
            }
        }
        let mitMarke = ReadMarker.place(in: rows, before: erster)
        var zeilen: [ChatZeile] = []
        zeilen.reserveCapacity(mitMarke.count)
        var index: [String: Int] = [:]
        index.reserveCapacity(mitMarke.count)
        var absender: [String: String] = [:]
        var letzteEingehende: ChatMessage?
        var eingehendAb = [Int](repeating: 0, count: mitMarke.count + 1)
        var vorherige: TimelineRow?
        var markerIndex: Int?
        for (nummer, row) in mitMarke.enumerated() {
            index[row.id] = nummer
            if row.id == "read-marker" { markerIndex = nummer }
            var gruppe: Nachrichtengruppe?
            var eingehend = 0
            if case .message(let message) = row {
                let nachherige = nummer + 1 < mitMarke.count ? mitMarke[nummer + 1] : nil
                gruppe = TimelineGruppierung.info(fuer: message, vorherige: vorherige, nachherige: nachherige,
                                                  calendar: calendar)
                eingehend = message.angezeigtEigen ? 0 : 1
                if absender[message.senderID] == nil, !message.senderName.isEmpty {
                    absender[message.senderID] = message.senderName
                }
                if !message.angezeigtEigen { letzteEingehende = message }
            }
            eingehendAb[nummer] = eingehend
            zeilen.append(ChatZeile(row: row, gruppe: gruppe))
            vorherige = row
        }
        for nummer in stride(from: mitMarke.count - 1, through: 0, by: -1) {
            eingehendAb[nummer] += eingehendAb[nummer + 1]
        }
        let albumZeilen = AlbumZeile.baue(zeilen)
        waermeLinksVor(in: zeilen, markeIndex: markerIndex)
        let sessions = Set(posten.lazy.compactMap(\.undecryptedSession))
        return Zeilenbild(zeilen: zeilen, albumZeilen: albumZeilen, rows: mitMarke, markeIndex: markerIndex,
                          startetAnMarke: startetAnMarke(mitMarke, marker: markerIndex),
                          ersterUngelesener: erster, eingehend: eingehend, zeilenIndex: index,
                          eingehendAb: eingehendAb, utdSessions: sessions,
                          waitEndsAt: posten.compactMap(\.waitEndsAt).min(), absender: absender,
                          letzteEingehende: letzteEingehende, geliefert: geliefert,
                          neuesteGeliefert: geliefert.last?.id, lieferIndex: lieferIndex,
                          geliefertEingehendAb: geliefertEingehendAb)
    }

    /// Pre-warms `LinkText` detection off the main actor for the rows most likely to render first: the newest window
    /// and the rows around an active read marker. Bounded so 10 000-row builds stay within `blockGrenze` and do not
    /// evict the newest rows from the cache.
    private static func waermeLinksVor(in zeilen: [ChatZeile], markeIndex: Int?) {
        guard !zeilen.isEmpty else { return }
        let endeBereich = max(0, zeilen.count - 120)..<zeilen.count
        var bereiche = [endeBereich]
        if let markeIndex {
            let markeStart = max(0, markeIndex - 40)
            let markeEnde = min(zeilen.count, markeIndex + 80)
            if markeStart < markeEnde {
                let nichtUeberlapptEnde = min(markeEnde, endeBereich.lowerBound)
                if markeStart < nichtUeberlapptEnde {
                    bereiche.append(markeStart..<nichtUeberlapptEnde)
                }
            }
        }
        for bereich in bereiche {
            for index in bereich {
                guard case .message(let message) = zeilen[index].row else { continue }
                if !message.body.isEmpty { LinkText.vorwaermen(message.body) }
                if let caption = message.caption, !caption.isEmpty { LinkText.vorwaermen(caption) }
            }
        }
    }

    /// Whether a new build would look exactly like the one on screen. Such a build must not trigger a layout:
    /// decryption and receipts often deliver diffs whose rows are unchanged.
    public static func sichtbarGleich(_ alt: Zeilenbild?, _ neu: Zeilenbild) -> Bool {
        guard let alt else { return false }
        return alt.rows == neu.rows && alt.zeilen == neu.zeilen && alt.startetAnMarke == neu.startetAnMarke
    }

    /// Groups already loaded rows, e.g. the newest window a chat shows at once when it reopens.
    public static func zeilen(fuer rows: [TimelineRow], calendar: Calendar = .current) -> [ChatZeile] {
        var vorherige: TimelineRow?
        return rows.enumerated().map { nummer, row in
            var gruppe: Nachrichtengruppe?
            if case .message(let message) = row {
                let nachherige = nummer + 1 < rows.count ? rows[nummer + 1] : nil
                gruppe = TimelineGruppierung.info(fuer: message, vorherige: vorherige, nachherige: nachherige,
                                                  calendar: calendar)
            }
            vorherige = row
            return ChatZeile(row: row, gruppe: gruppe)
        }
    }

    /// Same rule the Mac and iPhone timelines used inline: a marker followed by nothing or only own messages
    /// means everything is read, and the chat opens at its newest message instead.
    public static func startetAnMarke(_ rows: [TimelineRow], marker: Int?) -> Bool {
        guard let marker else { return false }
        return rows[(marker + 1)...].contains { row in
            if case .message(let message) = row { !message.angezeigtEigen } else { false }
        }
    }
}
