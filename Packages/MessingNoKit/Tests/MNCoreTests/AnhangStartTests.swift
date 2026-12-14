import Foundation
import Testing
@testable import MNCore

@Suite struct AnhangStartTests {
    private func datei(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("erfunden-\(name)")
    }

    /// Every way into the draft goes through `AnhangEntwurf.vorbereiten(urls, text:)`: the typed text comes along
    /// instead of being cleared, and the batch keeps its files.
    @Test func textWirdZurUnterschriftDesEntwurfs() {
        let eins = datei("eins.jpg")
        let start = AnhangEntwurf.vorbereiten([eins], text: "Schon getippt")
        #expect(start.unterschrift == "Schon getippt")
        #expect(start.entwurf.urls == [eins])
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, start.unterschrift) == "Schon getippt")
    }

    @Test func leeresFeldErgibtKeineUnterschrift() {
        let start = AnhangEntwurf.vorbereiten([datei("leer.jpg")], text: "   \n ")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, start.unterschrift) == nil)
    }

    @Test func unterschriftHaengtGenauEinmalAnDerLetztenDatei() {
        let text = "Abend"
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 3, text) == nil)
        #expect(AnhangSenden.unterschrift(fuer: 1, von: 3, text) == nil)
        #expect(AnhangSenden.unterschrift(fuer: 2, von: 3, text) == "Abend")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, text) == "Abend")
    }

    @Test func abbruchBehaeltDenTextImEingabefeld() {
        // No send happened: nothing may leave the composer.
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [], unterschrift: "Abend"))
    }

    @Test func fehlerBehaeltDenTextImEingabefeld() {
        // A failed file of the batch keeps the text, even when the caption-bearing last one went out.
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [false, true], unterschrift: "Abend"))
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [true, false], unterschrift: "Abend"))
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [false], unterschrift: "Abend"))
    }

    @Test func erfolgreichesSendenLeertDasEingabefeld() {
        #expect(AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: "Abend"))
        #expect(AnhangSenden.eingabefeldLeeren(nach: [true, true], unterschrift: "Abend"))
    }

    /// H2: a signature the user deleted in the sheet never went out with the message, so the typed text stays in the
    /// composer instead of disappearing unsent.
    @Test func geloeschteUnterschriftBehaeltDenTextImEingabefeld() {
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: ""))
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: nil))
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: "   \n "))
        // A caption that really went out (last file of a batch) still clears the field.
        let mitgesendet = AnhangSenden.unterschrift(fuer: 1, von: 2, "Abend")
        #expect(mitgesendet == "Abend")
        #expect(AnhangSenden.eingabefeldLeeren(nach: [true, true], unterschrift: mitgesendet))
    }

    /// Review P1: text typed while the upload runs is newer than the send and must survive it.
    @Test func neuerTextWaehrendDesSendensBleibtStehen() {
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: "Abend",
                                                gesendet: "Abend", aktuell: "Abend, neuer Satz"))
        #expect(AnhangSenden.eingabefeldLeeren(nach: [true], unterschrift: "Abend",
                                               gesendet: "Abend", aktuell: "Abend"))
        // A failed send keeps it anyway.
        #expect(!AnhangSenden.eingabefeldLeeren(nach: [false], unterschrift: "Abend",
                                                gesendet: "Abend", aktuell: "Abend"))
    }

    /// The old rule stayed in MNMatrix; the new one in MNCore must give the same answers.
    @Test func eineRegelFuerAnhangUndUnterschrift() {
        let text: String? = "Hallo"
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, text) == "Hallo")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 2, text) == nil)
        #expect(AnhangSenden.unterschrift(fuer: 1, von: 2, text) == "Hallo")
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, "   ") == nil)
        #expect(AnhangSenden.unterschrift(fuer: 0, von: 1, nil) == nil)
    }
}
