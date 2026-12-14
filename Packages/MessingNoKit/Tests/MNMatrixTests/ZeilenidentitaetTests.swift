import Foundation
import Testing
@testable import MNMatrix
import MatrixRustSDK

/// Abnahmetests für Chatfeed P4 (Audit S5 und S11): die Zeilen-ID einer Nachricht bleibt über Echo, Bestätigung,
/// Fensterwechsel, Wiederöffnen und Sprung gleich; ein Diff einer abgelösten Timeline-Generation wird verworfen.
///
/// Die Regel selbst liegt in `Zeilenidentitaet` (SDKMapping/Zeitleistenbau) und braucht keinen SDK-Raum: was eine
/// Timeline-Instanz an IDs liefert, ist hier ein Wert (uniqueID, Ereignis-ID, Transaktions-ID). Der Laborlauf
/// `Scripts/zeitleisten-identitaet-labor.sh` belegt, welche IDs die echte Timeline je Ereignis liefert.
@Suite struct ZeilenidentitaetTests {
    /// Zwei Timeline-Instanzen geben derselben Nachricht verschiedene `uniqueId`s (Labor). Die Zeile muss trotzdem
    /// dieselbe bleiben, sonst setzt SwiftUI den Zustand der alten Zeile in eine andere Nachricht.
    @Test func bestaetigteNachrichtHatInJederTimelineDieselbeID() {
        var erste = Zeilenidentitaet()
        var zweite = Zeilenidentitaet()
        let a = erste.id(fuer: "12", eventID: "$p4-ereignis-a", transactionID: nil)
        let b = zweite.id(fuer: "3", eventID: "$p4-ereignis-a", transactionID: nil)
        #expect(a == "$p4-ereignis-a")
        #expect(b == a)
    }

    /// Der lokale Echo ist die erste Zeile der eigenen Nachricht. Wird er bestätigt, wechselt er vom Transaktions-
    /// auf den Ereignis-Namen; die Zeile darf dabei nicht neu anfangen.
    @Test func echoBehaeltSeineIDBeiDerBestaetigung() {
        var identitaet = Zeilenidentitaet()
        let echo = identitaet.id(fuer: "9", eventID: nil, transactionID: "p4-txn-echo")
        let bestaetigt = identitaet.id(fuer: "9", eventID: "$p4-ereignis-echo", transactionID: nil)
        #expect(echo == "txn:p4-txn-echo")
        #expect(bestaetigt == echo)
    }

    /// Nach dem Wiederöffnen ist die Timeline eine neue Instanz mit anderen `uniqueId`s. Sie muss den Echo-Namen
    /// derselben Nachricht wiederfinden, denn das gemerkte Fenster zeigt genau diese Zeile.
    @Test func wiedereroeffneteTimelineFindetDieIDDesEchos() {
        var vorher = Zeilenidentitaet()
        _ = vorher.id(fuer: "9", eventID: nil, transactionID: "p4-txn-wieder")
        _ = vorher.id(fuer: "9", eventID: "$p4-ereignis-wieder", transactionID: nil)

        var nachher = Zeilenidentitaet()
        let erneut = nachher.id(fuer: "1", eventID: "$p4-ereignis-wieder", transactionID: nil)
        #expect(erneut == "txn:p4-txn-wieder")
    }

    /// Derselbe `uniqueId`-Wert zweier Instanzen gehört zu verschiedenen Nachrichten: sie dürfen keine Zeile teilen.
    @Test func gleicherInstanzwertVerschiedenerNachrichtenTeiltKeineZeile() {
        var erste = Zeilenidentitaet()
        var zweite = Zeilenidentitaet()
        let a = erste.id(fuer: "5", eventID: "$p4-ereignis-b", transactionID: nil)
        let b = zweite.id(fuer: "5", eventID: "$p4-ereignis-c", transactionID: nil)
        #expect(a != b)
        #expect(a == "$p4-ereignis-b")
        #expect(b == "$p4-ereignis-c")
    }

    /// Ohne Ereignis und ohne Transaktion bleibt nur die Instanz-ID; sie bekommt einen eigenen Namensraum, damit sie
    /// nie mit einer Ereignis-ID zusammenfällt.
    @Test func ohneEreignisUndTransaktionBleibtDieInstanzID() {
        var identitaet = Zeilenidentitaet()
        let id = identitaet.id(fuer: "77", eventID: nil, transactionID: nil)
        #expect(id == "sdk:77")
    }

    /// Ein Diff der abgelösten Timeline darf die Zeilen der neuen nicht mehr verschieben (Fokus-Fenster, S11).
    @Test func diffEinerAltenGenerationWirdVerworfen() {
        let stufe = Zeitleistenstufe()
        let alt = DiffPaket(diffs: [], ownUserID: "@ich:example.org", generation: stufe.generation)
        let neueGeneration = stufe.weiter()
        let neu = DiffPaket(diffs: [], ownUserID: "@ich:example.org", generation: neueGeneration)
        #expect(stufe.nimmtAn(alt) == false)
        #expect(stufe.nimmtAn(neu))
        // Ein weiterer Wechsel löst auch diese Generation ab.
        stufe.weiter()
        #expect(stufe.nimmtAn(neu) == false)
    }

    /// B1: Der Empfänger trägt die Generation seiner Timeline-Instanz fest. Ruft der SDK nach dem Wechsel noch den
    /// alten Empfänger auf, wird sein Diff verworfen und erreicht die Zeilen der neuen Instanz nicht - sonst löste er
    /// dort den Generationswechsel aus und leerte die Items.
    @Test func spaetesUpdateDerAltenTimelineWirdVerworfen() {
        let stufe = Zeitleistenstufe()
        let empfang = Empfang()
        let alt = TimelineItemsListener(generation: stufe.generation, stufe: stufe,
                                        eigeneKennung: "@ich:example.org") { empfang.merke($0) }
        // Die Fokus-Timeline übernimmt: neue Generation, eigener Empfänger, alter Empfänger bleibt beim SDK hängen.
        let neu = stufe.weiter()
        let aktuell = TimelineItemsListener(generation: neu, stufe: stufe,
                                           eigeneKennung: "@ich:example.org") { empfang.merke($0) }
        aktuell.onUpdate(diff: [])
        #expect(empfang.pakete.map(\.generation) == [neu])
        // Der späte Callback der alten Instanz: verworfen, die Zeilen der neuen bleiben unberührt.
        alt.onUpdate(diff: [])
        #expect(empfang.pakete.map(\.generation) == [neu])
    }

    /// B2: Der prozessweite Ring darf eine bereits benannte Zeile nicht umbenennen. Nach mehr als `Paare.grenze`
    /// fremden Bestätigungen (andere Chats, dieselbe Sitzung) kommt ein weiterer Diff auf dasselbe Item; die ID
    /// bleibt. Der eigene Ring hält parallele Tests aus dem Spiel.
    @Test func zeilenIDBleibtNachRingverdraengungGleich() {
        let ring = Paare()
        var identitaet = Zeilenidentitaet(paare: ring)
        let echo = identitaet.id(fuer: "9", eventID: nil, transactionID: "p4-txn-lang")
        let bestaetigt = identitaet.id(fuer: "9", eventID: "$p4-ereignis-lang", transactionID: nil)
        #expect(echo == "txn:p4-txn-lang")
        #expect(bestaetigt == echo)
        for nummer in 0..<(Paare.grenze + 5) {
            ring.merke(transaktion: "p4-fremd-txn-\(nummer)", ereignis: "$p4-fremd-\(nummer)")
        }
        // Das Paar ist verdrängt: nur die Erinnerung dieser Instanz hält die ID noch.
        #expect(ring.transaktion(fuer: "$p4-ereignis-lang") == nil)
        let spaeter = identitaet.id(fuer: "9", eventID: "$p4-ereignis-lang", transactionID: nil)
        #expect(spaeter == echo)
        // Eine neue Instanz findet das Paar nicht mehr und nennt die Zeile ab dann nach der Ereignis-ID.
        var nachher = Zeilenidentitaet(paare: ring)
        let erneut = nachher.id(fuer: "1", eventID: "$p4-ereignis-lang", transactionID: nil)
        #expect(erneut == "$p4-ereignis-lang")
    }

    /// Der Medienstand steigt genau dann und nur für die Zeile, deren Handle neu ankommt. Nur dann darf eine schon
    /// sichtbare Zeile ihren Ladeversuch wiederholen; ein wiederholter Diff mit demselben Handle löst keine Schleife
    /// aus, und ein fremder Handle-Wechsel startet keinen laufenden Film-Download einer anderen Zeile neu.
    @MainActor
    @Test func medienStandSteigtNurBeiNeuenHandles() {
        let model = ConversationModel(labRoomID: "!p4-medien:example.org", summary: nil, rows: [])
        func ergebnis(videos: [String] = []) -> Zeitleistenbau.Ergebnis {
            Zeitleistenbau.Ergebnis(posten: [], quellen: [:], vorschauen: [:], videos: videos, roh: [:], fehler: [])
        }
        #expect(model.medienStand(fuer: "$p4-bild") == 0)
        model.uebernehme(ergebnis())
        #expect(model.medienStand(fuer: "$p4-bild") == 0)
        model.uebernehme(ergebnis(videos: ["$p4-bild"]))
        #expect(model.medienStand(fuer: "$p4-bild") == 1)
        #expect(model.medienStand(fuer: "$p4-anderes") == 0)
        model.uebernehme(ergebnis(videos: ["$p4-bild"]))
        #expect(model.medienStand(fuer: "$p4-bild") == 1)
        model.uebernehme(ergebnis(videos: ["$p4-bild", "$p4-zweites"]))
        #expect(model.medienStand(fuer: "$p4-bild") == 1)
        #expect(model.medienStand(fuer: "$p4-zweites") == 1)
    }

    /// F2 des 5.11.-Reviews: Eine eigene Videozeile trägt die Zeilen-ID `txn:…` und eine davon abweichende
    /// Ereignis-ID. Kommt der Medien-Handle dieser Zeile an, muss der gemerkte Fehlschlag fallen; sonst bliebe die
    /// Vorschau bis zum nächsten Öffnen des Chats „Keine Vorschau“.
    @MainActor
    @Test func eigenerStandbildFehlschlagFaelltMitNeuemMedienHandle() async {
        // Its own still cache: the shared one is the real cache of the machine, and a still written there by one
        // run made the next run find it.
        let model = ConversationModel(labRoomID: "!p4-eigen:example.org", summary: nil, rows: [])
            .mitEigenenCaches()
        let eigene = ChatMessage(id: "txn:p4-loc-1", eventID: "$p4-own", transactionID: "p4-loc-1",
                                 senderID: "@ich:example.org", senderName: "Ich", body: "eigen.mp4",
                                 kind: .video("eigen.mp4"), timestamp: Date(), isOwn: true)
        // Ohne Client und ohne Medien-Handle scheitert der Versuch und wird für diese Zeile gemerkt.
        #expect(await model.videoStandbild(fuer: eigene) == nil)
        // Vor dem Handle läuft derselbe Aufruf nicht erneut in den Ladevorgang.
        #expect(await model.videoStandbild(fuer: eigene) == nil)
        // Ab jetzt kann der Ladevorgang ein Bild liefern; ohne gelöschten Fehlschlag käme er gar nicht mehr dran.
        model.labStandbild = { _ in Data([0xFF, 0xD8, 0xFF]) }
        // Der neue Medien-Handle genau dieser Zeile kommt an.
        model.uebernehme(Zeitleistenbau.Ergebnis(posten: [], quellen: [:], vorschauen: [:],
                                                 videos: ["txn:p4-loc-1"], roh: [:], fehler: []))
        #expect(model.medienStand(fuer: "txn:p4-loc-1") == 1)
        #expect(await model.videoStandbild(fuer: eigene) == Data([0xFF, 0xD8, 0xFF]))
    }

    /// F1 des 5.11.-Reviews: Ein neuer Medien-Handle muss den gemerkten Standbild-Fehlschlag dieser Zeile löschen.
    /// Sonst startet der wiederholte Lade-Task zwar neu, läuft aber sofort in den gemerkten Fehlschlag und die
    /// Videozeile bliebe bis zum nächsten Öffnen des Chats „Keine Vorschau“.
    @MainActor
    @Test func neuerMedienHandleLoeschtDenStandbildFehlschlag() async {
        // Its own still cache: the shared one is the real cache of the machine, and a still written there by one
        // run made the next run find it.
        let model = ConversationModel(labRoomID: "!p4-video:example.org", summary: nil, rows: [])
            .mitEigenenCaches()
        let film = ChatMessage(id: "$p4-film", eventID: "$p4-film", senderID: "@anna:example.org", senderName: "Anna",
                               body: "film.mp4", kind: .video("film.mp4"), timestamp: Date(), isOwn: false)
        // Ohne Client und ohne Medien-Handle scheitert der Versuch und wird für dieses Ereignis gemerkt.
        #expect(await model.videoStandbild(fuer: film) == nil)
        #expect(model.labStandbildFehlgeschlagen("$p4-film"))
        // Der Handle für genau diese Zeile kommt an: der Fehlschlag fällt, der nächste Task darf es erneut versuchen.
        model.uebernehme(Zeitleistenbau.Ergebnis(posten: [], quellen: [:], vorschauen: [:], videos: ["$p4-film"],
                                                 roh: [:], fehler: []))
        #expect(!model.labStandbildFehlgeschlagen("$p4-film"))
    }
}

/// Sammelt, was ein Empfänger abgeliefert hat; der SDK-Thread und der Test greifen von verschiedenen Seiten zu.
private final class Empfang: @unchecked Sendable {
    private let sperre = NSLock()
    private var gespeichert: [DiffPaket] = []

    var pakete: [DiffPaket] {
        sperre.lock(); defer { sperre.unlock() }
        return gespeichert
    }

    func merke(_ paket: DiffPaket) {
        sperre.lock(); defer { sperre.unlock() }
        gespeichert.append(paket)
    }
}
