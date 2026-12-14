import Foundation
import MNCore
import MNAccess
import Testing
import MNTestSupport
@testable import MNMatrix

/// The durable chat transcript: one rule for Mac and iPhone, sealed like the other local content, gone with sign-out
/// and with a redacted message.
@Suite struct AbschriftTests {
    private func ordner() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-abschrift-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The point of the cache: after scrolling, a chat switch or a restart the line is still there. A second store
    /// instance on the same folder is exactly the restart (only the file and the key survive).
    @Test func abschriftUeberlebtDenNeustart() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let vorher = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await vorher.speichere("Erfundene Abschrift einer Sprachnachricht",
                                       eventID: "$sprache", roomID: "!raum:labor"))
        let nachher = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await nachher.text(fuer: "$sprache") == "Erfundene Abschrift einer Sprachnachricht")
    }

    /// An error line belongs on the row, never in the cache — otherwise a failed attempt would hide the button
    /// forever and read like a transcript.
    @Test func einFehlertextWirdNichtGespeichert() async {
        #expect(Abschrift.speicherbar(.fehler(Abschrift.ladefehler)) == nil)
        #expect(Abschrift.speicherbar(.fehler("Spracherkennung nicht verfügbar.")) == nil)
        #expect(Abschrift.speicherbar(.text("   \n ")) == nil)
        #expect(Abschrift.speicherbar(.text("  Erfundener Text  ")) == "Erfundener Text")

        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = AbschriftAblage(directory: ordner, secrets: MemorySecretStorage())
        #expect(!(await ablage.speichere("   ", eventID: "$leer", roomID: "!raum:labor")))
        #expect(await ablage.text(fuer: "$leer") == nil)
        #expect(Abschrift.speicherbar(.fehler(Abschrift.ladefehler)) == nil)
        #expect(await ablage.text(fuer: "$leer") == nil)
    }

    @Test func abmeldenLoeschtDateiUndSchluessel() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await ablage.speichere("Vor dem Abmelden", eventID: "$sprache", roomID: "!raum:labor"))
        #expect(secrets.read(AbschriftAblage.keyAccount) != nil)

        await ablage.reset()

        #expect(await ablage.text(fuer: "$sprache") == nil)
        #expect(secrets.read(AbschriftAblage.keyAccount) == nil)
        #expect(!FileManager.default.fileExists(atPath: ordner.appendingPathComponent(AbschriftAblage.dateiname).path))
        // A store that starts afterwards sees nothing either.
        let neu = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await neu.text(fuer: "$sprache") == nil)
    }

    /// A redacted message must not keep its transcript, not even on disk.
    @Test func redaktionLoeschtDieAbschrift() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await ablage.speichere("Wird gleich gelöscht", eventID: "$sprache", roomID: "!raum:labor"))
        #expect(await ablage.speichere("Bleibt", eventID: "$andere", roomID: "!raum:labor"))

        await ablage.entferne(eventID: "$sprache")

        #expect(await ablage.text(fuer: "$sprache") == nil)
        #expect(await ablage.text(fuer: "$andere") == "Bleibt")
        let neu = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await neu.text(fuer: "$sprache") == nil)
    }

    @Test func dieErsteAbschriftBleibtBestehen() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ablage = AbschriftAblage(directory: ordner, secrets: MemorySecretStorage())
        #expect(await ablage.speichere("Erster Lauf", eventID: "$sprache", roomID: "!raum:labor"))
        #expect(!(await ablage.speichere("Zweiter Lauf", eventID: "$sprache", roomID: "!raum:labor")))
        #expect(await ablage.text(fuer: "$sprache") == "Erster Lauf")
    }

    /// The key of a message is its event ID; an own message without one uses its local ID.
    @Test func derSchluesselIstDieEventID() {
        let mitEvent = ChatMessage(id: "lokal", eventID: "$echt", senderID: "@a:hs", senderName: "A",
                                   body: "", kind: .audio("a.m4a"), timestamp: Date(), isOwn: false)
        let ohneEvent = ChatMessage(id: "lokal-2", eventID: nil, senderID: "@me:hs", senderName: "Du",
                                    body: "", kind: .audio("b.m4a"), timestamp: Date(), isOwn: true)
        #expect(Abschrift.schluessel(mitEvent) == "$echt")
        #expect(Abschrift.schluessel(ohneEvent) == "lokal-2")
    }

    // MARK: - B1: Abmelden über den echten Weg

    /// The real sign-out path clears the very store the rows wrote to: no line stays in memory, and a write after it
    /// cannot recreate file and key with the old lines (B1).
    @Test @MainActor func abmeldenLeertDenAbschriftSpeicherUeberDenEchtenWeg() async {
        let ordner = ordner()
        let daten = ordner.appendingPathComponent("daten", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await ablage.speichere("Vor dem Abmelden", eventID: "$sprache", roomID: "!raum:labor"))

        let suite = Testsuite.name("abschrift-abmelden")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: daten, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        inbox.abschriftAblage = ablage
        // Its own media cache folder: the test must not clear the real cache of this machine (review F5).
        inbox.medienCache = MedienCache(ordner: ordner.appendingPathComponent("medien", isDirectory: true))
        await inbox.logout()

        #expect(await ablage.text(fuer: "$sprache") == nil)
        #expect(secrets.read(AbschriftAblage.keyAccount) == nil)
        #expect(!FileManager.default.fileExists(atPath: ordner.appendingPathComponent(AbschriftAblage.dateiname).path))

        // The old failure: the cached line was sealed again by the next write.
        #expect(await ablage.speichere("Neu nach dem Abmelden", eventID: "$neu", roomID: "!raum:labor"))
        let neu = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await neu.text(fuer: "$sprache") == nil)
        #expect(await neu.text(fuer: "$neu") == "Neu nach dem Abmelden")
    }

    // MARK: - B2: Epoche gegen späte Schreibvorgänge

    /// A write prepared under an earlier epoch (a recognition started before the sign-out) is rejected instead of
    /// recreating file and key (B2).
    @Test func eineSpaeteAbschriftNachDemAbmeldenWirdAbgewiesen() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await ablage.speichere("Alt", eventID: "$alt", roomID: "!raum:labor"))
        let lauf = await Abschrift.lauf(in: ablage)
        let nachricht = ChatMessage(id: "lokal-spaet", eventID: "$spaet", senderID: "@a:hs", senderName: "A",
                                    body: "", kind: .audio("a.m4a"), timestamp: Date(), isOwn: false)

        await ablage.reset()

        #expect(!(await Abschrift.speichere("Spaet", fuer: nachricht, roomID: "!raum:labor",
                                            lauf: lauf, in: ablage)))
        #expect(await ablage.text(fuer: "$spaet") == nil)
        #expect(secrets.read(AbschriftAblage.keyAccount) == nil)
        #expect(!FileManager.default.fileExists(atPath: ordner.appendingPathComponent(AbschriftAblage.dateiname).path))
        // A write with the epoch of a new run after the reset works again.
        let frisch = await Abschrift.lauf(in: ablage)
        #expect(await Abschrift.speichere("Frisch", fuer: nachricht, roomID: "!raum:labor",
                                          lauf: frisch, in: ablage))
    }

    /// Review P2: a redaction invalidates a recognition that started before it; the late write must not come back.
    @Test func eineRedaktionWeistEineLaufendeAbschriftAb() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        let nachricht = ChatMessage(id: "lokal-redigiert", eventID: "$redigiert", senderID: "@a:hs",
                                    senderName: "A", body: "", kind: .audio("a.m4a"), timestamp: Date(),
                                    isOwn: false)
        let lauf = await Abschrift.lauf(in: ablage)

        await ablage.entferne(eventID: "$redigiert")

        #expect(!(await Abschrift.speichere("Nach der Redaktion erkannt", fuer: nachricht,
                                            roomID: "!raum:labor", lauf: lauf, in: ablage)))
        #expect(await ablage.text(fuer: "$redigiert") == nil)
    }

    // MARK: - H4: verlassene Räume verlieren ihre Abschriften

    /// Leaving a room drops its lines through the same store `logout()` uses; other rooms keep theirs (H4).
    @Test @MainActor func einVerlassenerRaumVerliertSeineAbschriften() async {
        let ordner = ordner()
        let daten = ordner.appendingPathComponent("daten", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        #expect(await ablage.speichere("Raum eins", eventID: "$eins", roomID: "!verlassen:labor"))
        #expect(await ablage.speichere("Raum zwei", eventID: "$zwei", roomID: "!bleibt:labor"))

        let suite = Testsuite.name("abschrift-verlassen")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: daten, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        inbox.abschriftAblage = ablage
        // The client no longer knows the room: the removal path drops its lines as well.
        await inbox.removeRooms(["!verlassen:labor"], key: "matrix/")

        #expect(await ablage.text(fuer: "$eins") == nil)
        #expect(await ablage.text(fuer: "$zwei") == "Raum zwei")
    }

    // MARK: - H5: Redaktion mit eigenem Speicher

    /// A redaction goes to the model's injected store, never to the shared one that points at the real account folder
    /// (H5).
    @Test @MainActor func dieRedaktionNutztDenEigenenSpeicher() async {
        let ordner = ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let secrets = MemorySecretStorage()
        let ablage = AbschriftAblage(directory: ordner, secrets: secrets)
        let fremd = AbschriftAblage(directory: ordner.appendingPathComponent("fremd", isDirectory: true),
                                    secrets: MemorySecretStorage())
        #expect(await ablage.speichere("Wird gelöscht", eventID: "$geloescht", roomID: "!labor:labor"))
        #expect(await fremd.speichere("Bleibt", eventID: "$geloescht", roomID: "!labor:labor"))

        let summary = RoomSummary(id: "!labor:labor", name: "Labor", network: .matrix, preview: "")
        let modell = ConversationModel(labRoomID: "!labor:labor", summary: summary, rows: [])
        modell.abschriftAblage = ablage
        await modell.abschriftEntfernen(["$geloescht"])

        #expect(await ablage.text(fuer: "$geloescht") == nil)
        #expect(await fremd.text(fuer: "$geloescht") == "Bleibt")
    }
}
