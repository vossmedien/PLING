import Foundation
import Testing
@testable import MNSummary
import MNTestSupport

private let berlin = TimeZone(identifier: "Europe/Berlin")!
private let base = ISO8601DateFormatter().date(from: "2026-11-02T09:00:00+01:00")!

private func at(_ minutes: Int) -> Date { base.addingTimeInterval(TimeInterval(minutes * 60)) }
private func message(_ minutes: Int, _ sender: String, own: Bool = false, text: String = "",
                     kind: SummaryMessageKind = .text, mention: Bool = false,
                     replyToOwn: Bool = false) -> SummaryMessage {
    SummaryMessage(id: "\(minutes)-\(sender)-\(text.prefix(8))", timestamp: at(minutes), sender: sender,
                   isOwn: own, text: text, kind: kind, mentionsOwnUser: mention, replyToOwn: replyToOwn)
}
private func chat(_ messages: [SummaryMessage], group: Bool = false,
                  participants: [String] = ["Mira Sönmez"], since: Date? = nil,
                  ownNames: [String] = [], now: Date? = nil) -> SummaryChat {
    SummaryChat(name: group ? "Familie Müller" : "Mira Sönmez", isGroup: group,
                participants: participants, messages: messages, now: now ?? at(600), timeZone: berlin,
                sinceLastRead: since, ownNames: ownNames)
}

@Suite("Überblick: Kopf")
struct OverviewHeaderTests {
    @Test("Ohne Lesemarke zählt der Kopf die Nachrichten, nicht 'seit dem letzten Lesen'")
    func basisWithoutMarker() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "Hallo"),
            message(1, "Du", own: true, text: "Hi"),
        ]))
        #expect(overview.basis == .lastMessages(2))
        #expect(OverviewText.header(overview.basis, language: .german) == "In den letzten 2 Nachrichten")
        #expect(OverviewText.empty(overview.basis, language: .german)
                == "Nichts Besonderes in den letzten 2 Nachrichten")
    }

    @Test("Mit Lesemarke zählt der Kopf seit dem letzten Lesen")
    func basisWithMarker() throws {
        let marker = at(0).addingTimeInterval(30)
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "Vorher"),
            message(1, "Mira Sönmez", text: "Neu"),
        ], since: marker))
        #expect(overview.basis == .sinceLastRead(marker))
        #expect(overview.counts == [OverviewCount(name: "Mira Sönmez", count: 1)])
        #expect(OverviewText.header(overview.basis, language: .german) == "Seit dem letzten Lesen")
    }

    @Test("Ohne geladene Nachrichten steht kein '0 Nachrichten'-Satz")
    func noMessages() {
        let overview = OverviewBuilder().build(SummaryChat(name: "Mira Sönmez", isGroup: false,
                                                           participants: [], messages: [], now: at(600), timeZone: berlin))
        #expect(overview.basis == .lastMessages(0))
        #expect(OverviewText.header(overview.basis, language: .german) == "Noch keine Nachrichten")
        #expect(OverviewText.empty(overview.basis, language: .german) == "Noch keine Nachrichten")
        #expect(overview.nothingSpecial)
    }

    @Test("Absendernamen werden vollständig gezählt, nichts wird gefiltert")
    func countsAreComplete() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Modell Transfer", text: "Hallo"),
            message(1, "Bickel", text: "Hallo"),
            message(2, "Du", own: true, text: "Hi"),
        ]))
        #expect(overview.counts == [OverviewCount(name: "Modell Transfer", count: 1),
                                    OverviewCount(name: "Bickel", count: 1),
                                    OverviewCount(name: "Du", count: 1)])
    }

    @Test("Singular und Plural in allen Zähltexten, beide Sprachen")
    func singularTexts() {
        #expect(OverviewText.header(.lastMessages(1), language: .german) == "In der letzten Nachricht")
        #expect(OverviewText.header(.lastMessages(2), language: .german) == "In den letzten 2 Nachrichten")
        #expect(OverviewText.empty(.lastMessages(1), language: .german)
                == "Nichts Besonderes in der letzten Nachricht")
        #expect(OverviewText.media(1, language: .german) == "1 Medium")
        #expect(OverviewText.media(2, language: .german) == "2 Medien")
        #expect(OverviewText.unreadable(1, language: .german) == "1 Nachricht nicht lesbar")
        #expect(OverviewText.unreadable(3, language: .german) == "3 Nachrichten nicht lesbar")
        #expect(OverviewText.header(.lastMessages(1), language: .english) == "In the last message")
        #expect(OverviewText.empty(.lastMessages(1), language: .english)
                == "Nothing special in the last message")
        #expect(OverviewText.header(.lastMessages(2), language: .english) == "In the last 2 messages")
        #expect(OverviewText.media(1, language: .english) == "1 media item")
        #expect(OverviewText.media(2, language: .english) == "2 media")
        #expect(OverviewText.unreadable(1, language: .english) == "1 message unreadable")
        #expect(OverviewText.unreadable(2, language: .english) == "2 messages unreadable")
        #expect(OverviewText.unreadable(1, language: .german) != "1 Nachrichten nicht lesbar")
    }

    @Test("Eine einzelne Nachricht ohne Frage bleibt sinnvoll: Kopf mit Singular, Leertext")
    func singleMessage() {
        let overview = OverviewBuilder().build(chat([message(0, "Mira Sönmez", text: "Hallo")]))
        #expect(overview.basis == .lastMessages(1))
        #expect(overview.nothingSpecial)
        #expect(OverviewText.header(overview.basis, language: .german) == "In der letzten Nachricht")
    }

    @Test("Medien und unlesbare Nachrichten stehen als Zahl")
    func mediaAndUnreadable() {
        let overview = OverviewBuilder().build(SummaryChat(
            name: "Mira Sönmez", isGroup: false, participants: ["Mira Sönmez"],
            messages: [message(0, "Mira Sönmez", kind: .image),
                       message(1, "Mira Sönmez", text: "Text")],
            now: at(600), timeZone: berlin, unreadableCount: 3))
        #expect(overview.mediaCount == 1)
        #expect(overview.unreadableCount == 3)
    }
}

@Suite("Überblick: Fragen")
struct OverviewQuestionTests {
    @Test("Frage im Einzelchat erscheint, sobald keine eigene Nachricht folgt")
    func unAnsweredQuestion() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "Kommst du morgen?"),
        ]))
        #expect(overview.questions.map(\.text) == ["Kommst du morgen?"])
    }

    @Test("Beantwortete Frage erscheint nicht")
    func answeredQuestion() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "Kommst du morgen?"),
            message(1, "Du", own: true, text: "Ja."),
        ]))
        #expect(overview.questions.isEmpty)
    }

    @Test("Gruppe: Frage ohne Erwähnung ist keine Frage an dich")
    func groupWithoutMention() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Anna Müller", text: "Wer bringt den Kuchen?"),
        ], group: true, participants: ["Anna Müller", "Ben Özdemir"]))
        #expect(overview.questions.isEmpty)
    }

    @Test("Gruppe: Anzeigename als ganzes Wort und Antwort auf eine eigene Nachricht zählen")
    func groupWithNameOrReply() {
        let named = OverviewBuilder().build(chat([
            message(0, "Anna Müller", text: "Marcel, bringst du den Kuchen?"),
        ], group: true, ownNames: ["Marcel"]))
        #expect(named.questions.map(\.text) == ["Marcel, bringst du den Kuchen?"])
        let replied = OverviewBuilder().build(chat([
            message(0, "Anna Müller", text: "Wer bringt den Kuchen?", replyToOwn: true),
        ], group: true))
        #expect(replied.questions.count == 1)
        let mention = OverviewBuilder().build(chat([
            message(0, "Anna Müller", text: "Wer bringt den Kuchen?", mention: true),
        ], group: true))
        #expect(mention.questions.count == 1)
    }

    @Test("Eine Bitte ohne Fragezeichen erscheint nicht")
    func requestWithoutQuestionMark() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "Bring bitte die Unterlagen mit"),
        ]))
        #expect(overview.questions.isEmpty)
    }
}

@Suite("Überblick: Ausgabe")
struct OverviewOutputTests {
    @Test("Jede Ausgabezeile ist wortgleich in einer Nachricht enthalten")
    func literalQuotes() {
        let c = chat([
            message(0, "Mira Sönmez", text: "Kommst du morgen?"),
            message(1, "Du", own: true, text: "Ja."),
            message(2, "Mira Sönmez", text: "Und übermorgen?"),
        ])
        let overview = OverviewBuilder().build(c)
        let texts = Set(c.usableMessages.map(\.text))
        let quoteTexts = overview.questions.map(\.text)
        #expect(!quoteTexts.isEmpty)
        for text in quoteTexts { #expect(texts.contains(text)) }
    }

    @Test("Nichts Besonderes ohne Frage")
    func nothingSpecial() {
        let overview = OverviewBuilder().build(chat([
            message(0, "Mira Sönmez", text: "ok"),
            message(1, "Du", own: true, text: "👍"),
        ]))
        #expect(overview.nothingSpecial)
        #expect(overview.questions.isEmpty)
    }

    @Test("Drei Läufe sind identisch")
    func deterministic() {
        let c = chat([message(0, "Mira Sönmez", text: "Kommst du morgen?"),
                      message(1, "Du", own: true, text: "Ja.")])
        #expect(OverviewBuilder().build(c) == OverviewBuilder().build(c))
        #expect(OverviewBuilder().build(c) == OverviewBuilder().build(c))
    }

    @Test("200 Nachrichten wachsen linear mit der Zahl")
    func runtime() {
        // The complexity promise, not a host-dependent stopwatch: 20 and 200 messages are measured in the same run.
        // The absolute budget for 200 messages (50 ms) lives in MNSummaryBench --zeit and is run separately by
        // Scripts/perf/ueberblick-tempo.sh on a quiet host.
        func nachrichten(_ anzahl: Int) -> [SummaryMessage] {
            (0..<anzahl).map { index in
                message(index, index.isMultiple(of: 2) ? "Mira Sönmez" : "Du",
                        own: !index.isMultiple(of: 2),
                        text: index.isMultiple(of: 7) ? "Treffen am 12.11. um 10 Uhr?" : "Nachricht \(index) mit Inhalt.")
            }
        }
        let klein = chat(nachrichten(20))
        let gross = chat(nachrichten(200))
        _ = OverviewBuilder().build(gross) // warm-up
        let kleinDauer = Zeitverhaeltnis.beste { _ = OverviewBuilder().build(klein) }
        let grossDauer = Zeitverhaeltnis.beste { _ = OverviewBuilder().build(gross) }
        let faktor = Zeitverhaeltnis.faktor(klein: kleinDauer, gross: grossDauer)
        #expect(faktor < 40, "200 Nachrichten brauchten \(faktor)× so lange wie 20 (\(kleinDauer) zu \(grossDauer))")
        #expect(!OverviewBuilder().build(gross).counts.isEmpty)
    }

    @Test("Kein Modell im Pfad: der Dienst ist rein lokal")
    func noModel() {
        let overview = ChatOverviewService().overview(of: chat([message(0, "Mira Sönmez", text: "Kommst du?")]))
        #expect(overview.language.code == "de")
    }
}

@Suite("Überblick: Korpus")
struct OverviewCorpusTests {
    static func cases() throws -> [OverviewCorpusCase] {
        var all: [OverviewCorpusCase] = []
        for name in ["ueberblick", "ueberblick-5"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "json",
                                                     subdirectory: "Corpus"))
            all += try OverviewCorpus.load(from: url)
        }
        return all
    }

    @Test("Jeder Fall trifft seine erwartete Ausgabe exakt")
    func expectations() throws {
        for item in try Self.cases() {
            let chat = OverviewCorpus.chat(for: item)
            let overview = OverviewBuilder().build(chat)
            let differences = OverviewCorpus.differences(overview, expect: item.expect)
            #expect(differences.isEmpty, "\(item.id): \(differences.joined(separator: "; "))")
        }
    }

    @Test("Korpus deckt die Fehlerklassen der Abnahme ab")
    func coverage() throws {
        let cases = try Self.cases()
        #expect(cases.count >= 30)
        #expect(cases.contains { $0.expect.nothingSpecial == true })
        #expect(cases.contains { !($0.expect.questions ?? []).isEmpty })
        #expect(cases.contains { ($0.expect.questions ?? []).isEmpty && $0.expect.nothingSpecial == true })
        #expect(cases.contains { ($0.expect.unreadableCount ?? 0) > 0 })
        #expect(cases.contains { ($0.expect.mediaCount ?? 0) > 0 })
        #expect(cases.contains { $0.isGroup && !($0.expect.questions ?? []).isEmpty })
    }

    @Test("Unbekanntes Feld ist ein Ladefehler")
    func unknownField() throws {
        let json = """
        [{"id":"x","title":"x","chatName":"x","isGroup":false,"language":"de","now":"2026-11-02T09:00:00+01:00",
          "timeZone":"Europe/Berlin","participants":[],"messages":[],"unexpected":true}]
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-overview-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: OverviewCorpus.LoadError.self) { try OverviewCorpus.load(from: url) }
    }
}
