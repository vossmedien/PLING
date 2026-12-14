import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

private let kalender: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private let basis = Date(timeIntervalSince1970: 1_790_000_000)

private func nachricht(_ id: String, _ minute: Int, tag: Int = 10, eigen: Bool = false,
                       art: MessageKind = .text) -> ChatMessage {
    ChatMessage(id: id, eventID: id, senderID: eigen ? "@ich:example.org" : "@mira:example.org",
                senderName: eigen ? "Ich" : "Mira", body: "Text \(id)", kind: art,
                timestamp: basis.addingTimeInterval(Double(tag * 24 * 60 + minute) * 60), isOwn: eigen)
}

private func posten(_ messages: [ChatMessage]) -> [Zeilenposten] {
    messages.map { Zeilenposten(row: .message($0), day: kalender.startOfDay(for: $0.timestamp)) }
}

@Test func tagestrennerUndLesemarkeWieBisher() {
    let rows = [nachricht("a", 0), nachricht("b", 1), nachricht("c", 0, tag: 11), nachricht("d", 1, tag: 11)]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 2, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.rows.filter { if case .day = $0 { true } else { false } }.count == 2)
    #expect(bild.ersterUngelesener == "c")
    let marker = bild.markeIndex ?? -1
    #expect(marker > 1)
    #expect(bild.rows[marker - 1].id == "b") // the marker sits ahead of the day divider that opens "c"
    #expect(bild.rows[marker + 1].id.hasPrefix("day-"))
    #expect(bild.rows[marker + 2].id == "c")
}

@Test func lesemarkeFehltOhneUngeleseneNachrichten() {
    let rows = [nachricht("a", 0), nachricht("b", 1)]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(!bild.rows.contains { $0.id == "read-marker" })
    #expect(bild.markeIndex == nil)
    #expect(!bild.startetAnMarke)
}

@Test func startetAmMarkeNurWennDanachFremdeNachrichtenFolgen() {
    let rows = [nachricht("a", 0), nachricht("b", 1, eigen: true)]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 2, ersterUngelesener: "b", calendar: kalender)
    let ids = bild.rows.map(\.id)
    #expect(ids.suffix(3) == ["a", "read-marker", "b"])
    #expect(!bild.startetAnMarke) // only an own message follows the marker
}

@Test func gruppenEntsprechenDerRegelDerAnsicht() {
    let rows = [nachricht("a", 0), nachricht("b", 1), nachricht("c", 9), nachricht("d", 0, tag: 11)]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    for (nummer, zeile) in bild.zeilen.enumerated() {
        if case .message(let message) = zeile.row {
            let nachherige = nummer + 1 < bild.zeilen.count ? bild.zeilen[nummer + 1].row : nil
            let erwartet = TimelineGruppierung.info(fuer: message, vorherige: nummer > 0 ? bild.zeilen[nummer - 1].row : nil,
                                                    nachherige: nachherige, calendar: kalender)
            #expect(zeile.gruppe == erwartet)
        } else {
            #expect(zeile.gruppe == nil)
        }
    }
}

@Test func neueNachrichtenZaehltNurFremdeNachDerMarke() {
    let rows = [nachricht("a", 0), nachricht("b", 1), nachricht("c", 2, eigen: true), nachricht("d", 3)]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.neueNachrichten(ab: "a") == 2)
    #expect(bild.neueNachrichten(ab: "b") == 1)
    #expect(bild.neueNachrichten(ab: "c") == 1)
    #expect(bild.neueNachrichten(ab: "d") == 0)
    #expect(bild.neueNachrichten(ab: "fehlt") == 0)
    #expect(bild.neueNachrichten(ab: nil) == 0)
}

@Test func lesebestaetigungHaengtAnDerNeuestenGeliefertenNachricht() {
    // Review B1: Mira's message is delivered last, although its network time is two seconds older than the own
    // message. Since 8.11.2026 the display keeps the server order (`Anzeigezeit`), so it is the last row as well.
    let reihen = [nachricht("eigen", 305, eigen: true), nachricht("mira", 304)]
    let bild = Zeilenaufbau.baue(posten(reihen), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.rows.last?.id == "mira")
    #expect(bild.neuesteGeliefert == "mira") // the receipt marks the newest delivered event
}

@Test func lesemarkeZaehltInDerLieferreihenfolge() {
    // Review B2: delivered a, b, c, then the bridge backfills "alt" (Tue 23:00, the one unread). The server counts in
    // delivery order, so the marker belongs in front of "alt", not in front of c. The display order is a, alt, b, c.
    let reihen = [nachricht("a", 600, tag: 10), nachricht("b", 540, tag: 11),
                  nachricht("c", 545, tag: 11), nachricht("alt", 1380, tag: 10)]
    let bild = Zeilenaufbau.baue(posten(reihen), unread: 1, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.ersterUngelesener == "alt")
    guard let marker = bild.markeIndex else {
        Issue.record("Lesemarke fehlt")
        return
    }
    let danach = bild.rows[(marker + 1)...].first { row in
        if case .message = row { true } else { false }
    }
    #expect(danach?.id == "alt")
}

@Test func sprungKnopfZaehltEingesortierteAnkunft() {
    // Review B3: the reader saw "eigen" at the end; Mira's later delivery carries an older network time. The button
    // counts it. Since 8.11.2026 it also stands below "eigen" (`Anzeigezeit`, server order).
    let reihen = [nachricht("a", 0), nachricht("eigen", 305, eigen: true), nachricht("mira", 304)]
    let bild = Zeilenaufbau.baue(posten(reihen), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.rows.last?.id == "mira")
    #expect(bild.neueNachrichten(ab: "eigen") == 1)
}

@Test func zwischengespeichertesFensterBekommtDieselbenGruppen() {
    let rows = (0..<30).map { nachricht("n\($0)", $0 * 6) } // each message starts its own group
    let zeilen = Zeilenaufbau.zeilen(fuer: rows.map { TimelineRow.message($0) }, calendar: kalender)
    #expect(zeilen.count == rows.count)
    #expect(zeilen.allSatisfy { $0.gruppe?.beginnt == true })
    #expect(zip(zeilen, rows).allSatisfy { $0.0.id == $0.1.id })
}

@Test func vieleNachrichtenWachsenLinear() {
    // The lab chat: rows with days, replies, reactions, media and unreadable rows. 1 000 and 10 000 rows are
    // measured in the same run, so the host's speed drops out; a build that rescans rows per row would grow about
    // a hundredfold instead of tenfold. The absolute ceiling stays in `Zeilenaufbau.blockGrenze` and is measured by
    // Scripts/perf/zeilenaufbau-budget.sh on a quiet host.
    func zeilen(_ anzahl: Int) -> [ChatMessage] {
        (0..<anzahl).map { index in
            let art: MessageKind = switch index % 23 {
            case 0: .image("bild-\(index).png")
            case 1: .undecryptable
            case 2: .notice
            default: .text
            }
            let reaktionen = index % 37 == 0 ? [ChatMessage.Reaction(key: "👍", count: 1, mine: false)] : []
            let antwort = index % 31 == 0 ? "Mira: vorher" : nil
            let eigen = index % 4 == 3
            return ChatMessage(id: "n\(index)", eventID: "n\(index)",
                               senderID: eigen ? "@ich:example.org" : "@mira:example.org",
                               senderName: eigen ? "Ich" : "Mira", body: "Nachricht \(index)", kind: art,
                               timestamp: basis.addingTimeInterval(Double(index) * 60), isOwn: eigen,
                               replyPreview: antwort, reactions: reaktionen)
        }
    }
    let klein = posten(zeilen(1_000))
    let gross = posten(zeilen(10_000))
    _ = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, calendar: kalender) // warm-up
    let kleinDauer = Zeitverhaeltnis.beste {
        _ = Zeilenaufbau.baue(klein, unread: 0, ersterUngelesener: nil, calendar: kalender)
    }
    let grossDauer = Zeitverhaeltnis.beste {
        _ = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, calendar: kalender)
    }
    let faktor = Zeitverhaeltnis.faktor(klein: kleinDauer, gross: grossDauer)
    #expect(faktor < 40, "10 000 Zeilen brauchten \(faktor)× so lange wie 1 000 (\(kleinDauer) zu \(grossDauer))")

    let bild = Zeilenaufbau.baue(gross, unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.rows.count > 10_000)
}

@Test func gleicheZeilenLoesenKeineVeroeffentlichungAus() {
    let zeilen = [nachricht("a", 0), nachricht("b", 1)]
    let posten = zeilen.map { Zeilenposten(row: .message($0), day: kalender.startOfDay(for: $0.timestamp)) }
    let eins = Zeilenaufbau.baue(posten, unread: 0, ersterUngelesener: nil, calendar: kalender)
    let zwei = Zeilenaufbau.baue(posten, unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(Zeilenaufbau.sichtbarGleich(eins, zwei))
    #expect(!Zeilenaufbau.sichtbarGleich(nil, eins))
    var geaendert = zeilen
    geaendert[1] = nachricht("b", 1, eigen: true)
    let drei = Zeilenaufbau.baue(geaendert.map { Zeilenposten(row: .message($0), day: kalender.startOfDay(for: $0.timestamp)) },
                                 unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(!Zeilenaufbau.sichtbarGleich(eins, drei))
}

@Test func entschluesselungstaktWaechstUndEndet() {
    #expect(EntschluesselungsTakt.abstaende == [20, 60, 180, 600])
    #expect(EntschluesselungsTakt.abstand(nach: 1) == 20)
    #expect(EntschluesselungsTakt.abstand(nach: 2) == 60)
    #expect(EntschluesselungsTakt.abstand(nach: 3) == 180)
    #expect(EntschluesselungsTakt.abstand(nach: 4) == 600)
    #expect(EntschluesselungsTakt.abstand(nach: 9) == 600)
    #expect(EntschluesselungsTakt.maxVersuche == 4)
}

@Test func entschluesselteZeileAendertDieAnzeigeGenauEinmal() {
    let basis = Date(timeIntervalSince1970: 1_790_000_000)
    let utd = ChatMessage(id: "u1", eventID: "u1", senderID: "@mira:example.org", senderName: "Mira",
                          body: "", kind: .undecryptable, timestamp: basis, isOwn: false)
    let text = ChatMessage(id: "u1", eventID: "u1", senderID: "@mira:example.org", senderName: "Mira",
                           body: "Jetzt lesbar", kind: .text, timestamp: basis, isOwn: false)
    let a = Zeilenaufbau.baue([Zeilenposten(row: .message(utd), day: kalender.startOfDay(for: basis))],
                              unread: 0, ersterUngelesener: nil, calendar: kalender)
    let b = Zeilenaufbau.baue([Zeilenposten(row: .message(text), day: kalender.startOfDay(for: basis))],
                              unread: 0, ersterUngelesener: nil, calendar: kalender)
    let b2 = Zeilenaufbau.baue([Zeilenposten(row: .message(text), day: kalender.startOfDay(for: basis))],
                               unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(!Zeilenaufbau.sichtbarGleich(a, b)) // the key arrived: one visible change
    #expect(Zeilenaufbau.sichtbarGleich(b, b2)) // the same state again: no publication
}

@MainActor @Test func albumZeilenWerdenImZeilenaufbauUndConversationModelVorberechnet() {
    let text1 = nachricht("t1", 0)
    let bild1 = ChatMessage(id: "i1", eventID: "i1", senderID: "@mira:example.org", senderName: "Mira",
                            body: "1.jpg", kind: .image("1.jpg"),
                            timestamp: basis.addingTimeInterval(60), isOwn: false)
    let bild2 = ChatMessage(id: "i2", eventID: "i2", senderID: "@mira:example.org", senderName: "Mira",
                            body: "2.jpg", kind: .image("2.jpg"),
                            timestamp: basis.addingTimeInterval(70), isOwn: false)
    let text2 = nachricht("t2", 5)
    let einzelBild = ChatMessage(id: "i3", eventID: "i3", senderID: "@mira:example.org", senderName: "Mira",
                                 body: "3.jpg", kind: .image("3.jpg"),
                                 timestamp: basis.addingTimeInterval(400), isOwn: false)

    let bild = Zeilenaufbau.baue(posten([text1, bild1, bild2, text2, einzelBild]),
                                 unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.albumZeilen == AlbumZeile.baue(bild.zeilen))
    let albumAnzahl = bild.albumZeilen.filter { if case .album = $0.inhalt { true } else { false } }.count
    #expect(albumAnzahl == 1)
    // Day divider + t1 + album(i1, i2) + t2 + i3 = 5 entries (instead of 6 raw rows).
    #expect(bild.albumZeilen.count == bild.zeilen.count - 1)

    let model = ConversationModel(labRoomID: "!album:example.org", summary: nil, rows: bild.rows)
    #expect(model.albumZeilen == AlbumZeile.baue(model.zeilen))
    #expect(model.albumZeilen.count == bild.albumZeilen.count)
}

@Test func zeilenaufbauWaermtLinksFuerTextUndUnterschriftVor() {
    let linkBody = "Dokumentation unter https://example.invalid/prewarm-body"
    let captionText = "Rückruf unter +49 30 7654321 möglich"
    let markenLink = "Ungelesene Nachricht auf https://example.invalid/prewarm-marke"
    var nachrichten: [ChatMessage] = []
    for index in 0..<160 {
        let body: String = switch index {
        case 10: markenLink
        case 158: linkBody
        default: "Nachricht \(index)"
        }
        let kind: MessageKind = index == 159 ? .image("foto.jpg") : .text
        let caption: String? = index == 159 ? captionText : nil
        nachrichten.append(ChatMessage(id: "p\(index)", eventID: "p\(index)",
                                       senderID: "@mira:example.org", senderName: "Mira",
                                       body: body, kind: kind,
                                       timestamp: basis.addingTimeInterval(Double(index) * 60),
                                       isOwn: false, caption: caption))
    }

    _ = Zeilenaufbau.baue(posten(nachrichten), unread: 0, ersterUngelesener: "p10", calendar: kalender)
    #expect(LinkText.istErkanntGecacht(linkBody))
    #expect(LinkText.istErkanntGecacht(captionText))
    #expect(LinkText.istErkanntGecacht(markenLink))
}
