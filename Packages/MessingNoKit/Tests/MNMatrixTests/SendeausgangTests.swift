import Foundation
import Testing
import UniformTypeIdentifiers
@testable import MNMatrix

/// The send outbox: an attachment is a row from the first moment, a failure keeps its row with retry and discard, and
/// the entry survives a chat switch and a restart. No account, no network; invented files in the temporary directory.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SendeausgangTests {
    private func ordner() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-ausgang-\(UUID().uuidString)", isDirectory: true)
    }

    private func datei(_ name: String, inhalt: String = "erfunden") throws -> URL {
        let quelle = FileManager.default.temporaryDirectory.appendingPathComponent("mn-quelle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: quelle, withIntermediateDirectories: true)
        let url = quelle.appendingPathComponent(name)
        try Data(inhalt.utf8).write(to: url)
        return url
    }

    private func nachricht(_ kind: MessageKind, own: Bool = true, transaction: String? = nil,
                           at zeit: Date = Date(), sendState: SendState = .sent) -> ChatMessage {
        ChatMessage(id: UUID().uuidString, eventID: transaction == nil ? UUID().uuidString : nil,
                    transactionID: transaction, senderID: "@ich:hs.invalid", senderName: "Ich",
                    body: "", kind: kind, timestamp: zeit, isOwn: own, sendState: sendState)
    }

    /// Audit S3: a queued attachment is one bubble from its first moment. Before the echo the outbox row shows the
    /// upload; once the SDK echo stands in the timeline the row stays hidden, because the echo carries progress and
    /// the retry itself. Otherwise the same file stands twice in the chat.
    @Test func auditEingereihterAnhangErscheintNurEinmal() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 7000)
        let eintrag = ausgang.anlegen(url: try datei("urlaub.mov"), roomID: "!r", art: .video, jetzt: start)
        #expect(ausgang.sichtbare("!r", rows: []).count == 1, "vor dem Echo zeigt die Ausgangszeile den Upload")

        ausgang.transaktion(eintrag.id, "txn-1")
        ausgang.zustand(eintrag.id, .eingereiht)
        let echo = nachricht(.video("urlaub.mov"), transaction: "txn-1", at: start.addingTimeInterval(2),
                             sendState: .sending)
        ausgang.abgleichen([.message(echo)], roomID: "!r")

        #expect(ausgang.sichtbare("!r", rows: [.message(echo)]).isEmpty,
                "das Echo trägt den Fortschritt; eine Ausgangszeile daneben wäre die zweite Blase")
        #expect(ausgang.eintrag(eintrag.id) != nil, "der Eintrag bleibt bis zur Bestätigung gemerkt")
    }

    /// The retry path stays: an echo that failed carries „Erneut senden“ in the bubble, a failure without an echo
    /// keeps its outbox row with the button. Either way it is one bubble and never two.
    @Test func auditFehlerfallBehaeltErneutSenden() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 8000)
        let eintrag = ausgang.anlegen(url: try datei("gross.mov"), roomID: "!r", art: .video, jetzt: start)
        ausgang.transaktion(eintrag.id, "txn-2")
        ausgang.zustand(eintrag.id, .eingereiht)
        let echo = nachricht(.video("gross.mov"), transaction: "txn-2", at: start.addingTimeInterval(3),
                             sendState: .failed)
        ausgang.abgleichen([.message(echo)], roomID: "!r")

        #expect(echo.sendState == .failed, "die Blase im Verlauf trägt den Fehler und den Knopf")
        #expect(ausgang.sichtbare("!r", rows: [.message(echo)]).isEmpty)
        #expect(ausgang.eintrag(eintrag.id) != nil, "der Eintrag bleibt für einen erneuten Versuch")

        ausgang.zustand(eintrag.id, .fehler, meldung: "Nicht gesendet")
        #expect(ausgang.sichtbare("!r", rows: []).count == 1, "ohne Echo bleibt die Ausgangszeile mit Erneut senden")
    }

    /// Two sends at once: the echo of the first must never hide the failure row of the second, or its „Erneut
    /// senden“ would be gone. The real build calls `abgleichen` on every update, so the test does the same.
    @Test func dasEchoEinesAnderenVersandsVerbirgtKeineFehlerzeile() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 9000)
        let erste = ausgang.anlegen(url: try datei("eins.jpg"), roomID: "!r", art: .bild, jetzt: start)
        ausgang.transaktion(erste.id, "txn-a")
        ausgang.zustand(erste.id, .eingereiht)
        let zweite = ausgang.anlegen(url: try datei("zwei.jpg"), roomID: "!r", art: .bild,
                                     jetzt: start.addingTimeInterval(0.2))
        ausgang.zustand(zweite.id, .fehler, meldung: "Nicht gesendet")

        let echo = nachricht(.image("eins.jpg"), transaction: "txn-a", at: start.addingTimeInterval(1))
        ausgang.abgleichen([.message(echo)], roomID: "!r")

        #expect(ausgang.eintrag(erste.id) == nil, "der eigene Versand ist mit seinem Echo erledigt")
        #expect(ausgang.eintrag(zweite.id) != nil,
                "das Echo des ersten Versands räumt die Fehlerzeile des zweiten nicht weg")
        let sichtbar = ausgang.sichtbare("!r", rows: [.message(echo)])
        #expect(sichtbar.contains(where: { $0.id == zweite.id }), "die Fehlerzeile des zweiten Versands bleibt sichtbar")
    }

    /// B1: the echo often appears a moment after `join()`, and the transaction id was only bound once, right there.
    /// An upload over the confirmation deadline or a failed echo then shows the file twice. `abgleichen` binds the id
    /// late, and the shared rule hides the row behind the echo.
    @Test func einLangerUploadUndEinGescheitertesEchoZeigenGenauEineBlase() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 9500)
        let eintrag = ausgang.anlegen(url: try datei("riesig.mov"), roomID: "!r", art: .video, jetzt: start)
        ausgang.zustand(eintrag.id, .eingereiht) // no transaction id yet: the echo was not in `rows` at `join()`
        let echo = nachricht(.video("riesig.mov"), transaction: "txn-1", at: start.addingTimeInterval(20),
                             sendState: .sending)

        ausgang.abgleichen([.message(echo)], roomID: "!r")
        #expect(ausgang.eintrag(eintrag.id)?.transactionID == "txn-1", "das Echo bindet die Transaktion spät")

        // After 15 s the deadline reports an unconfirmed send: the echo still runs.
        ausgang.zustand(eintrag.id, .fehler, meldung: "Das Senden wurde nicht bestätigt …")
        #expect(ausgang.sichtbare("!r", rows: [.message(echo)]).isEmpty,
                "Echo und Ausgangszeile dürfen nicht als zwei Blasen stehen")
        #expect(ausgang.eintrag(eintrag.id) != nil, "der Eintrag bleibt für Erneut senden gemerkt")

        // The echo fails (e.g. 413): its bubble carries the retry, the outbox row stays hidden.
        let fehler = nachricht(.video("riesig.mov"), transaction: "txn-1", at: start.addingTimeInterval(21),
                               sendState: .failed)
        ausgang.abgleichen([.message(fehler)], roomID: "!r")
        #expect(ausgang.sichtbare("!r", rows: [.message(fehler)]).isEmpty)
        #expect(ausgang.eintrag(eintrag.id) != nil, "der Fehler bleibt als Eintrag für Erneut senden")

        // Without any echo the failure row stays visible: nothing disappears quietly.
        #expect(ausgang.sichtbare("!r", rows: []).count == 1)
    }

    /// B4: while the second file of a multiple selection is still being prepared it has no echo. A neighbouring send's
    /// echo must never hide it.
    @Test func eineLaufendeDateiBleibtNebenDemEchoSichtbar() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 9600)
        let erste = ausgang.anlegen(url: try datei("eins.jpg"), roomID: "!r", art: .bild, jetzt: start)
        ausgang.transaktion(erste.id, "txn-a")
        ausgang.zustand(erste.id, .eingereiht)
        let zweite = ausgang.anlegen(url: try datei("zwei.jpg"), roomID: "!r", art: .bild,
                                     jetzt: start.addingTimeInterval(0.2))
        ausgang.zustand(zweite.id, .laeuft)

        let echo = nachricht(.image("eins.jpg"), transaction: "txn-a", at: start.addingTimeInterval(1))
        let sichtbar = ausgang.sichtbare("!r", rows: [.message(echo)])
        #expect(!sichtbar.contains(where: { $0.id == erste.id }))
        #expect(sichtbar.contains(where: { $0.id == zweite.id }), "ein laufender Upload ist nie unsichtbar")
    }

    @Test func filmsAndPicturesKeepTheirOwnEventType() {
        #expect(AnhangArt.art(fuer: .jpeg) == .bild)
        #expect(AnhangArt.art(fuer: .gif) == .bild)
        #expect(AnhangArt.art(fuer: .quickTimeMovie) == .video)
        #expect(AnhangArt.art(fuer: .pdf) == .datei)
        #expect(ConversationModel.anhangArt(fuer: URL(fileURLWithPath: "/tmp/kamera.mov")) == .video)
        #expect(ConversationModel.anhangArt(fuer: URL(fileURLWithPath: "/tmp/notizen.pdf")) == .datei)
    }

    /// A voice note goes out as `audio/mp4`; `UTType.preferredMIMEType` would name `audio/x-m4a` (review point 6).
    @Test func voiceNotesKeepTheAudioMp4Mime() {
        #expect(ConversationModel.voiceMimetype == "audio/mp4")
        #expect(UTType(filenameExtension: "m4a")?.preferredMIMEType != ConversationModel.voiceMimetype,
                "sonst wäre die feste Angabe überflüssig")
    }

    /// The row exists before anything is copied; the copy follows when the upload starts.
    @Test func theEntryIsRegisteredBeforeTheCopy() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let url = try datei("rechnung.pdf")
        let eintrag = ausgang.anlegen(url: url, roomID: "!raum", art: .datei)
        #expect(eintrag.zustand == .bereit)
        #expect(eintrag.laeuft)
        #expect(eintrag.dateiName == "rechnung.pdf")
        #expect(ausgang.offene("!raum").count == 1)
        #expect(ausgang.offene("!anderer").isEmpty)
        #expect(ausgang.datei(eintrag.id) != url)
        ausgang.entfernen(eintrag.id)
        #expect(ausgang.eintraege.isEmpty)
    }

    /// The size is checked inside the copy step, where the picker's scope is open (review 2, point 5).
    @Test func theSizeIsCheckedWhileCopying() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: try datei("riesig.mov", inhalt: "12345678"), roomID: "!r", art: .video)
        let zuGross = await ausgang.kopiere(eintrag.id, von: try datei("riesig2.mov", inhalt: "12345678"), server: 4, dienst: nil)
        guard case .zuGross(let groesse, let grenze) = zuGross else {
            Issue.record("über der Grenze muss abgelehnt werden"); return
        }
        #expect(groesse == 8)
        #expect(grenze.bytes == 4)
        #expect(grenze.herkunft == .server)
        #expect(!FileManager.default.fileExists(atPath: ausgang.datei(eintrag.id)?.path ?? ""))
        if case .ok(let kopie, _) = await ausgang.kopiere(eintrag.id, von: try datei("klein.mov", inhalt: "12345678"), server: 100, dienst: nil) {
            #expect(try Data(contentsOf: kopie) == Data("12345678".utf8))
        } else {
            Issue.record("Kopie unter der Grenze muss gelingen")
        }
    }

    @Test func theCopyIsOursAndTheOriginalStaysUntouched() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let url = try datei("bericht.pdf", inhalt: "Inhalt A")
        let eintrag = ausgang.anlegen(url: url, roomID: "!r", art: .datei)
        guard case .ok(let kopie, _) = await ausgang.kopiere(eintrag.id, von: url, server: 500 * 1024 * 1024, dienst: nil) else {
            Issue.record("Kopie muss gelingen"); return
        }
        #expect(kopie != url)
        #expect(try Data(contentsOf: kopie) == Data("Inhalt A".utf8))
        #expect(FileManager.default.fileExists(atPath: url.path))

        ausgang.entfernen(eintrag.id)
        #expect(!FileManager.default.fileExists(atPath: kopie.path), "die Kopie geht mit dem Eintrag")
        #expect(FileManager.default.fileExists(atPath: url.path), "die gewählte Datei bleibt")
    }

    /// Only a queued entry is matched, and only by its transaction id or by a newer echo. An older message with the
    /// same name — a second GIF, a second photo — must not delete a fresh upload (review 2, point 2).
    @Test func anOlderMessageWithTheSameNameKeepsAFreshEntry() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let früh = Date(timeIntervalSince1970: 1000)
        let erste = ausgang.anlegen(url: try datei("lustig.gif"), roomID: "!r", art: .bild, jetzt: früh)
        ausgang.transaktion(erste.id, "t-alt")
        ausgang.zustand(erste.id, .eingereiht)
        let echoAlt = nachricht(.image("lustig.gif"), transaction: "t-alt", at: früh.addingTimeInterval(2))
        ausgang.abgleichen([.message(echoAlt)], roomID: "!r")
        #expect(ausgang.eintrag(erste.id) == nil, "das eigene Echo räumt den Eintrag ab")

        let zweite = ausgang.anlegen(url: try datei("lustig.gif"), roomID: "!r", art: .bild, jetzt: früh.addingTimeInterval(60))
        ausgang.zustand(zweite.id, .eingereiht)
        // Only the old echo is in the timeline: it is older than the second entry and must leave it alone.
        ausgang.abgleichen([.message(echoAlt)], roomID: "!r")
        #expect(ausgang.eintrag(zweite.id) != nil, "die ältere Nachricht löscht den neuen Upload nicht")

        let eigenes = nachricht(.image("lustig.gif"), transaction: "t-neu", at: früh.addingTimeInterval(62))
        ausgang.abgleichen([.message(eigenes)], roomID: "!r")
        #expect(ausgang.eintrag(zweite.id) == nil)
    }

    /// A bridge may store another file name; the newer echo still belongs to the entry and removes it, so no failure
    /// row appears next to a delivered message (review 2, point 3).
    @Test func aRenamedEchoRemovesTheEntry() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 2000)
        let eintrag = ausgang.anlegen(url: try datei("urlaub.mov"), roomID: "!r", art: .video, jetzt: start)
        ausgang.zustand(eintrag.id, .eingereiht)
        ausgang.abgleichen([.message(nachricht(.video("IMG_0042.mov"), at: start.addingTimeInterval(3)))], roomID: "!r")
        #expect(ausgang.eintrag(eintrag.id) == nil)
    }

    /// A running upload is not matched away: there is no echo yet. A failure without an echo also stays.
    @Test func runningAndFailedEntriesSurviveAnEmptyMatch() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 3000)
        let laeuft = ausgang.anlegen(url: try datei("laeuft.jpg"), roomID: "!r", art: .bild, jetzt: start)
        ausgang.zustand(laeuft.id, .laeuft)
        ausgang.abgleichen([], roomID: "!r")
        #expect(ausgang.eintrag(laeuft.id) != nil, "während des Uploads gibt es kein Echo")

        ausgang.zustand(laeuft.id, .fehler, meldung: "laeuft.jpg konnte nicht gesendet werden.")
        ausgang.abgleichen([], roomID: "!r")
        #expect(ausgang.eintrag(laeuft.id) != nil, "ohne Echo bleibt der Fehler bis zum Verwerfen")

        // An older same-name message is no echo of this entry either.
        ausgang.abgleichen([.message(nachricht(.image("laeuft.jpg"), at: start.addingTimeInterval(-30)))], roomID: "!r")
        #expect(ausgang.eintrag(laeuft.id) != nil)
    }

    /// The deadline itself, with a short one: a chat switch during preparation must never turn the send into a
    /// failure (review 3, point 1). Unknown (`nil`) waits on; only an open chat without an echo reports a failure.
    @Test func theDeadlineWaitsWhileTheChatIsUnknown() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: try datei("video.mov"), roomID: "!r", art: .video)
        ausgang.zustand(eintrag.id, .eingereiht)
        ausgang.echoPruefung = { _ in nil } // chat switched away: nothing is known
        for _ in 0..<3 { ausgang.pruefeFrist(eintrag.id) } // several deadlines, no wall clock
        #expect(ausgang.eintrag(eintrag.id)?.zustand == .eingereiht, "ein Wechsel macht keinen Fehler")
        #expect(ausgang.eintrag(eintrag.id)?.meldung == nil)
    }

    /// The open chat shows the echo: the deadline drops the entry instead of standing beside a delivered message.
    @Test func theDeadlineRemovesADeliveredEcho() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: try datei("video.mov"), roomID: "!r", art: .video)
        ausgang.zustand(eintrag.id, .eingereiht)
        ausgang.echoPruefung = { _ in true }
        ausgang.pruefeFrist(eintrag.id)
        #expect(ausgang.eintrag(eintrag.id) == nil)
    }

    /// An open chat without an echo is the one case that may report an unconfirmed send.
    @Test func theDeadlineReportsAnUnconfirmedSend() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: try datei("stumm.m4a"), roomID: "!r", art: .sprache, dauer: 7.5)
        #expect(eintrag.dauer == 7.5)
        ausgang.zustand(eintrag.id, .eingereiht)
        ausgang.echoPruefung = { _ in false }
        ausgang.pruefeFrist(eintrag.id)
        #expect(ausgang.eintrag(eintrag.id)?.istFehler == true)
        #expect(ausgang.eintrag(eintrag.id)?.meldung?.contains("nicht bestätigt") == true)
    }

    /// Scenario from the review: send a video, switch the chat while it is still preparing. The switch leaves it
    /// waiting, and the echo that arrives afterwards clears the entry — no failure row beside the delivered message,
    /// and a resend stays blocked by the delivery check.
    @Test func switchingTheChatDuringPreparationDoesNotFailTheSend() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date()
        let eintrag = ausgang.anlegen(url: try datei("urlaub.mov"), roomID: "!r", art: .video, jetzt: start)
        // Still preparing, then the user leaves the chat.
        ausgang.echoPruefung = { _ in nil }
        ausgang.zustand(eintrag.id, .bereit)
        ausgang.zustand(eintrag.id, .eingereiht) // the queue took it while the other chat is open
        for _ in 0..<3 { ausgang.pruefeFrist(eintrag.id) } // several deadlines, no wall clock
        #expect(ausgang.eintrag(eintrag.id)?.zustand == .eingereiht, "kein Fehler durch den Wechsel")

        // Back in the chat the own echo is there: the entry goes away and a resend is refused as delivered.
        let echo = nachricht(.video("urlaub.mov"), transaction: "t-video", at: start.addingTimeInterval(4))
        #expect(ausgang.istZugestellt(eintrag.id, rows: [.message(echo)]))
        ausgang.abgleichen([.message(echo)], roomID: "!r")
        #expect(ausgang.eintrag(eintrag.id) == nil)
    }

    /// A failure row must also disappear when the echo turns out to exist (slow queue, late echo).
    @Test func aDeliveredEchoClearsAFailureEntry() throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let start = Date(timeIntervalSince1970: 5000)
        let eintrag = ausgang.anlegen(url: try datei("spaet.jpg"), roomID: "!r", art: .bild, jetzt: start)
        ausgang.zustand(eintrag.id, .fehler, meldung: "Das Senden wurde nicht bestätigt.")
        #expect(!ausgang.istZugestellt(eintrag.id, rows: []))
        let echo = nachricht(.image("spaet.jpg"), transaction: "t-spaet", at: start.addingTimeInterval(20))
        ausgang.abgleichen([.message(echo)], roomID: "!r")
        #expect(ausgang.eintrag(eintrag.id) == nil, "keine Fehlerzeile neben der zugestellten Nachricht")
    }

    /// An upload that was running when the app ended must not disappear: it comes back as a visible failure.
    @Test func anUnfinishedEntryComesBackAsAVisibleFailure() throws {
        let ordner = ordner()
        let erste = Sendeausgang(ordner: ordner)
        let eintrag = erste.anlegen(url: try datei("video.mov"), roomID: "!r", art: .video)
        erste.zustand(eintrag.id, .eingereiht)

        let zweite = Sendeausgang(ordner: ordner)
        let geladen = try #require(zweite.eintrag(eintrag.id))
        #expect(geladen.zustand == .fehler)
        #expect(geladen.meldung?.contains("unterbrochen") == true)
        #expect(zweite.offene("!r").count == 1)
    }

    /// A folder no entry refers to is a leftover of a crash; it is removed at start.
    @Test func orphanedCopiesAreRemovedAtStart() throws {
        let ordner = ordner()
        let verwaist = ordner.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: verwaist, withIntermediateDirectories: true)
        try Data("alt".utf8).write(to: verwaist.appendingPathComponent("alt.jpg"))

        let ausgang = Sendeausgang(ordner: ordner)
        #expect(ausgang.eintraege.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: verwaist.path))
    }
}
