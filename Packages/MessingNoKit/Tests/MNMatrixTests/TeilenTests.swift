import Foundation
import Testing
@testable import MNMatrix

/// Standort, Kontakt und Umfrage: the rules the cards and the menu rely on. Pure values, no server, no account.
struct TeilenTests {
    // MARK: Standort

    @Test func geoURIUsesPointNotCommaAndSixDecimals() {
        let punkt = GeoPunkt(breite: 52.516275, laenge: 13.377704)
        #expect(punkt?.geoURI == "geo:52.516275,13.377704")
        // A German locale must not turn the separator into a comma.
        #expect(punkt?.geoURI.filter { $0 == "," }.count == 1)
    }

    @Test func geoURIRoundsToWhatTheMapNeeds() {
        let punkt = GeoPunkt(breite: 52.5, laenge: 13.0)
        #expect(punkt?.geoURI == "geo:52.5,13")
    }

    @Test func geoURIParsesParametersAndSpaces() {
        #expect(GeoPunkt.parse("geo:52.516275,13.377704")?.breite == 52.516275)
        #expect(GeoPunkt.parse("GEO:48.1, 11.5;u=35")?.laenge == 11.5)
        #expect(GeoPunkt.parse("geo:48.1,11.5?z=17")?.breite == 48.1)
        #expect(GeoPunkt.parse("  geo:48.1,11.5  ")?.laenge == 11.5)
    }

    @Test func invalidGeoURIIsNilInsteadOfAGuess() {
        #expect(GeoPunkt.parse("") == nil)
        #expect(GeoPunkt.parse("geo:") == nil)
        #expect(GeoPunkt.parse("geo:abc,11") == nil)
        #expect(GeoPunkt.parse("52.5,13.4") == nil)
        #expect(GeoPunkt.parse("geo:91,13") == nil)
        #expect(GeoPunkt.parse("geo:52,-181") == nil)
    }

    @Test func ambiguousGeoURIIsNilInsteadOfAWrongPlace() {
        // Four comma-separated parts are a comma-decimal pair, not a place: 52 / 5 would look plausible.
        #expect(GeoPunkt.parse("geo:52,516275,13,377704") == nil)
        #expect(GeoPunkt.parse("geo:52,516275") == nil)
        #expect(GeoPunkt.parse("geo:52.5,13.4,100,7") == nil)
        // Two and three parts stay valid; the third is the altitude.
        #expect(GeoPunkt.parse("geo:52.5,13.4")?.breite == 52.5)
        #expect(GeoPunkt.parse("geo:52.5,13.4,100")?.laenge == 13.4)
    }

    @Test func mapsURLCarriesThePoint() {
        let url = GeoPunkt(breite: 52.5, laenge: 13.4)?.kartenURL(titel: "Treffpunkt")
        #expect(url?.absoluteString.contains("ll=52.5,13.4") == true)
        #expect(url?.absoluteString.contains("q=Treffpunkt") == true)
    }

    @Test func mapsLabelCannotAddOrReplaceAQueryItem() {
        let punkt = GeoPunkt(breite: 52.5, laenge: 13.4)
        let url = punkt?.kartenURL(titel: "Café&ll=48.85,2.35")
        #expect(url != nil)
        let teile = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(teile.filter { $0.name == "ll" }.count == 1)
        #expect(teile.first { $0.name == "ll" }?.value == "52.5,13.4")
        #expect(teile.first { $0.name == "q" }?.value == "Café&ll=48.85,2.35")
        #expect(!url!.absoluteString.contains("&ll=48"))
    }

    // MARK: Kontakt

    @Test func vcardRoundTripsNameNumberAndMail() {
        let karte = Kontaktkarte(vorname: "Anna", nachname: "Beispiel",
                                 telefon: ["+49 30 123456"], email: ["anna@example.test"],
                                 organisation: "Beispiel GmbH")
        let text = karte.vcard()
        #expect(text.contains("BEGIN:VCARD\r\n"))
        #expect(text.contains("VERSION:3.0"))
        #expect(text.contains("FN:Anna Beispiel"))
        #expect(text.contains("TEL;TYPE=CELL:+49 30 123456"))

        let gelesen = Kontaktkarte.karte(aus: text)
        #expect(gelesen?.vorname == "Anna")
        #expect(gelesen?.nachname == "Beispiel")
        #expect(gelesen?.telefon == ["+49 30 123456"])
        #expect(gelesen?.email == ["anna@example.test"])
        #expect(gelesen?.organisation == "Beispiel GmbH")
    }

    @Test func vcardEscapesSemicolonCommaAndBackslash() {
        let karte = Kontaktkarte(vorname: "A; B", nachname: "C,D", organisation: #"E\F"#)
        let text = karte.vcard()
        #expect(text.contains(#"N:C\,D;A\; B;;;"#))
        #expect(text.contains(#"ORG:E\\F"#))
        let gelesen = Kontaktkarte.karte(aus: text)
        #expect(gelesen?.nachname == "C,D")
        #expect(gelesen?.vorname == "A; B")
    }

    @Test func vcardReadsFoldedLinesAndFourPointZero() {
        let text = """
        BEGIN:VCARD
        VERSION:4.0
        N:Beispiel;Anna;;;
        FN:Anna
         Beispiel
        TEL;TYPE=cell:+49 30 1
        EMAIL:anna@example.test
        END:VCARD
        """
        let karte = Kontaktkarte.karte(aus: text)
        #expect(karte?.name == "Anna Beispiel")
        #expect(karte?.telefon == ["+49 30 1"])
    }

    @Test func severalCardsInOneTextAreAllRead() {
        let text = """
        BEGIN:VCARD
        VERSION:3.0
        FN:Erste Person
        END:VCARD
        BEGIN:VCARD
        VERSION:3.0
        FN:Zweite Person
        END:VCARD
        """
        #expect(Kontaktkarte.karten(aus: text).map(\.name) == ["Erste Person", "Zweite Person"])
        #expect(Kontaktkarte.karte(aus: "kein vcard") == nil)
    }

    @Test func vcardFileNameIsSafe() {
        #expect(Kontaktkarte(vorname: "Anna", nachname: "Beispiel").dateiName == "Anna Beispiel.vcf")
        #expect(!Kontaktkarte(vorname: "A/B:C").dateiName.contains("/"))
    }

    // MARK: Umfrage

    private let optionen = [Umfrage.Option(id: "a", text: "Ja"),
                            Umfrage.Option(id: "b", text: "Nein"),
                            Umfrage.Option(id: "c", text: "Vielleicht")]

    @Test func undisclosedPollHidesResultsUntilTheVote() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen, verdeckt: true,
                              stimmen: ["a": ["@a:test"]])
        #expect(!umfrage.ergebnisseSichtbar(fuer: "@ich:test"))
        #expect(umfrage.ergebnisseSichtbar(fuer: "@a:test"))
    }

    @Test func endedPollShowsResultsEvenWhenUndisclosed() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen, verdeckt: true,
                              stimmen: ["a": ["@a:test"]], ende: Date(timeIntervalSince1970: 100))
        #expect(umfrage.istBeendet(jetzt: Date(timeIntervalSince1970: 200)))
        #expect(umfrage.ergebnisseSichtbar(fuer: "@ich:test", jetzt: Date(timeIntervalSince1970: 200)))
    }

    @Test func singleChoiceReplacesTheVote() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen, maxAuswahl: 1)
        #expect(umfrage.stimmwechsel("b", eigene: ["a"]) == .auswahl(["b"]))
        // Tapping the chosen answer retracts the vote.
        #expect(umfrage.stimmwechsel("a", eigene: ["a"]) == .auswahl([]))
    }

    @Test func multiChoiceTogglesAndRespectsTheLimit() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen, maxAuswahl: 2)
        #expect(umfrage.stimmwechsel("b", eigene: ["a"]) == .auswahl(["a", "b"]))
        #expect(umfrage.stimmwechsel("b", eigene: ["a", "b"]) == .auswahl(["a"]))
        #expect(umfrage.stimmwechsel("c", eigene: ["a", "b"]) == .zuViele(2))
    }

    @Test func endedPollTakesNoVote() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen,
                              ende: Date(timeIntervalSince1970: 100))
        #expect(umfrage.stimmwechsel("a", eigene: [], jetzt: Date(timeIntervalSince1970: 200)) == .beendet)
    }

    @Test func countsAreDistinctVotersNotRawAnswers() {
        let umfrage = Umfrage(frage: "Kaffee?", optionen: optionen, maxAuswahl: 3,
                              stimmen: ["a": ["@a:test", "@b:test"], "b": ["@a:test"]])
        #expect(umfrage.abstimmende == 2)
        #expect(umfrage.stimmenzahl("a") == 2)
        #expect(umfrage.stimmenzahl("b") == 1)
        #expect(abs(umfrage.anteil("a") - 1.0) < 0.0001)
        #expect(umfrage.anteil("c") == 0)
        #expect(umfrage.eigeneStimmen("@a:test") == ["a", "b"])
        #expect(umfrage.eigeneStimmen("@c:test") == [])
    }

    @Test func newPollNeedsQuestionTwoAnswersAndAValidLimit() {
        #expect(Umfrage.pruefe(frage: "  ", optionen: ["a", "b"], maxAuswahl: 1) == .frageFehlt)
        #expect(Umfrage.pruefe(frage: "F", optionen: ["a"], maxAuswahl: 1) == .zuWenigeOptionen)
        #expect(Umfrage.pruefe(frage: "F", optionen: Array(repeating: "a", count: 13), maxAuswahl: 1)?.rawValue
                == "Mehr als 12 Antworten nimmt der Dienst nicht an.")
        #expect(Umfrage.pruefe(frage: "F", optionen: ["a", "a"], maxAuswahl: 1) == .doppelteOption)
        #expect(Umfrage.pruefe(frage: "F", optionen: ["a", "b"], maxAuswahl: 3) == .falscheAuswahl)
        #expect(Umfrage.pruefe(frage: "F", optionen: ["a", "b"], maxAuswahl: 2) == nil)
    }

    @Test func pollTextsAreBoundedAndIdsUnique() {
        let lang = String(repeating: "x", count: 400)
        var optionen = (0..<20).map { Umfrage.Option(id: "id\($0)", text: lang) }
        optionen.append(Umfrage.Option(id: "id0", text: "noch eins"))
        let umfrage = Umfrage(frage: lang, optionen: optionen, maxAuswahl: 5)
        #expect(umfrage.frage.count == Fremdtext.umfrageGrenze)
        #expect(umfrage.optionen.count == 12)
        #expect(Set(umfrage.optionen.map(\.id)).count == umfrage.optionen.count)
        #expect(umfrage.optionen.allSatisfy { $0.text.count == Fremdtext.umfrageGrenze })
        #expect(umfrage.maxAuswahl <= umfrage.optionen.count)
    }

    @Test func pollTextsLoseControlAndBidiCharacters() {
        let umfrage = Umfrage(frage: "A\u{202E}B\u{0007}C", optionen: [
            .init(id: "a", text: "x\u{202E}y"),
        ])
        #expect(umfrage.frage == "ABC")
        #expect(umfrage.optionen.first?.text == "xy")
    }

    @Test func locationDescriptionDropsLinksAndCoordinateLines() {
        let telegram = ChatMessage(
            id: "1", eventID: "1", senderID: "@a:x", senderName: "A",
            body: "Location: 52.5163° N, 13.3777° O\nhttps://maps.google.com/?q=52.5,13.4",
            kind: .location, timestamp: Date(), isOwn: false)
        #expect(telegram.standortBeschreibung == "")

        let whatsapp = ChatMessage(
            id: "2", eventID: "2", senderID: "@a:x", senderName: "A",
            body: "Café am See\nHauptstraße 1", kind: .location, timestamp: Date(), isOwn: false)
        #expect(whatsapp.standortBeschreibung == "Café am See · Hauptstraße 1")

        let lang = ChatMessage(
            id: "3", eventID: "3", senderID: "@a:x", senderName: "A",
            body: String(repeating: "a", count: 500), kind: .location, timestamp: Date(), isOwn: false)
        #expect(lang.standortBeschreibung.count == Fremdtext.standortGrenze)

        let steuerung = ChatMessage(
            id: "4", eventID: "4", senderID: "@a:x", senderName: "A",
            body: "Treffpunkt\u{202E} am See", kind: .location, timestamp: Date(), isOwn: false)
        #expect(steuerung.standortBeschreibung == "Treffpunkt am See")
    }

    // MARK: Was der Dienst kann

    @Test func locationIsOfferedOnlyWhereTheServiceTakesIt() {
        #expect(TeilenKatalog.faehigkeit(.standort, netzwerk: .whatsapp).senden)
        #expect(TeilenKatalog.faehigkeit(.standort, netzwerk: .telegram).senden)
        #expect(TeilenKatalog.faehigkeit(.standort, netzwerk: .signal).senden)
        #expect(!TeilenKatalog.faehigkeit(.standort, netzwerk: .slack).senden)
        #expect(!TeilenKatalog.faehigkeit(.standort, netzwerk: .x).senden)
        #expect(!TeilenKatalog.faehigkeit(.standort, netzwerk: .discord).senden)
    }

    @Test func roomFeaturesWinOverTheServiceDefault() {
        let ohneStandort = BridgeRoomFeatures(locationMessage: false)
        #expect(!TeilenKatalog.faehigkeit(.standort, netzwerk: .whatsapp, bridge: ohneStandort).senden)
        let mitUmfrage = BridgeRoomFeatures(poll: true)
        #expect(TeilenKatalog.faehigkeit(.umfrage, netzwerk: .slack, bridge: mitUmfrage).senden)
    }

    @Test func pollEndOnlyWhereTheBridgeUnderstandsIt() {
        #expect(TeilenKatalog.kannUmfrageBeenden(.matrix))
        #expect(!TeilenKatalog.kannUmfrageBeenden(.whatsapp))
        #expect(!TeilenKatalog.kannUmfrageBeenden(.signal))
        #expect(!TeilenKatalog.faehigkeit(.umfrage, netzwerk: .messenger).senden)
    }

    @Test func pollLimitFollowsTheBridge() {
        #expect(TeilenKatalog.maxOptionen(.whatsapp) == 12)
        #expect(TeilenKatalog.maxOptionen(.signal) == 10)
        let ofen = BridgeRoomFeatures(poll: true, pollMaxOptions: 6)
        #expect(TeilenKatalog.faehigkeit(.umfrage, netzwerk: .telegram, bridge: ofen).empfehlung.contains("6"))
    }

    @Test func zeroPollLimitMeansStandardNotZeroAnswers() {
        let ohneAngabe = BridgeRoomFeatures(poll: true, pollMaxOptions: 0)
        #expect(TeilenKatalog.maxOptionen(.whatsapp, bridge: ohneAngabe) == 12)
        #expect(TeilenKatalog.maxOptionen(.signal, bridge: ohneAngabe) == 10)
        #expect(TeilenKatalog.faehigkeit(.umfrage, netzwerk: .whatsapp, bridge: ohneAngabe)
            .empfehlung.contains("12"))
        // A value below two answers is raised to the smallest poll that makes sense.
        let eines = BridgeRoomFeatures(poll: true, pollMaxOptions: 1)
        #expect(TeilenKatalog.maxOptionen(.whatsapp, bridge: eines) == 2)
    }

    @Test func roomFeaturesDropAZeroPollLimit() {
        let ohne = BridgeRoomFetch.features(in: ["poll_max_options": 0, "poll": "fully_supported"])
        #expect(ohne.pollMaxOptions == nil)
        let sechs = BridgeRoomFetch.features(in: ["poll_max_options": 6])
        #expect(sechs.pollMaxOptions == 6)
    }

    @Test func vcardCapsNumbersAndMailsAndReportsTheRest() {
        var zeilen = ["BEGIN:VCARD", "VERSION:3.0", "FN:Viele Felder"]
        for i in 1...5 { zeilen.append("TEL:+49 30 00000\(i)") }
        for i in 1...3 { zeilen.append("EMAIL:person\(i)@example.test") }
        zeilen.append("END:VCARD")
        let karte = Kontaktkarte.karte(aus: zeilen.joined(separator: "\r\n"))
        #expect(karte?.telefon.count == 3)
        #expect(karte?.email.count == 2)
        #expect(karte?.telefonWeitere == 2)
        #expect(karte?.emailWeitere == 1)
    }

    @Test func contactFieldsAreCleanedAndCapped() {
        let vcard = """
        BEGIN:VCARD
        VERSION:3.0
        FN:\(String(repeating: "Ä", count: 100))\u{202E}
        ORG:\(String(repeating: "o", count: 100))
        TEL:+49 30 1\u{0007}
        TEL:+49 30 2
        TEL:+49 30 3
        TEL:+49 30 4
        EMAIL:a@b.test\u{202E}
        END:VCARD
        """
        let karte = Kontaktkarte.karte(aus: vcard)
        #expect(karte?.name.count == Fremdtext.kontaktGrenze)
        #expect(karte?.name.unicodeScalars.contains { $0.value == 0x202E } == false)
        #expect(karte?.organisation.count == Fremdtext.kontaktGrenze)
        #expect(karte?.telefon.count == 3)
        #expect(karte?.telefonWeitere == 1)
        #expect(karte?.telefon.first == "+49 30 1")
        #expect(karte?.email.first == "a@b.test")
    }

    @Test func contactCardLoadsOnlyWithADeclaredSmallSize() {
        #expect(!KontaktAnhang.darfLaden(deklariert: nil))
        #expect(!KontaktAnhang.darfLaden(deklariert: 0))
        #expect(KontaktAnhang.darfLaden(deklariert: 1000))
        #expect(KontaktAnhang.darfLaden(deklariert: Int64(Kontaktkarte.maxBytes)))
        #expect(!KontaktAnhang.darfLaden(deklariert: Int64(Kontaktkarte.maxBytes) + 1))
    }

    @Test func byteBoundCountsUTF8BytesNotCharacters() {
        let text = String(repeating: "ä", count: 200_000) // 400 000 bytes
        let gekappt = Kontaktkarte.bytePrefix(text, maxBytes: 1000)
        #expect(gekappt.utf8.count <= 1000)
        #expect(gekappt.count == 500)

        // A card at the start survives the byte cut; the multi-byte filler behind it is not parsed.
        let mitKarte = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ä\r\nEND:VCARD\r\n"
            + String(repeating: "ä", count: Kontaktkarte.maxBytes)
        let karten = Kontaktkarte.karten(aus: mitKarte)
        #expect(karten.count == 1)
        #expect(karten.first?.name == "Ä")
    }

    @Test func oversizedVCardIsBoundedBeforeParsing() {
        let fuellung = String(repeating: "X", count: Kontaktkarte.maxBytes)
        let text = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Anfang\r\nEND:VCARD\r\n" + fuellung
        let karten = Kontaktkarte.karten(aus: text)
        #expect(karten.count == 1)
        #expect(karten.first?.name == "Anfang")
        #expect(Kontaktkarte.karten(aus: String(repeating: "X", count: Kontaktkarte.maxBytes * 2)).isEmpty)
    }

    @Test func locationStartsOnlyAfterTheTap() {
        #expect(!StandortRegel.startetOrtung(laeuft: false, freigabe: .erlaubt))
        #expect(StandortRegel.startetOrtung(laeuft: true, freigabe: .erlaubt))
        #expect(!StandortRegel.startetOrtung(laeuft: true, freigabe: .verweigert))
        #expect(!StandortRegel.startetOrtung(laeuft: true, freigabe: .unbekannt))
    }

    @Test func roomPreviewSanitisesTheContactName() {
        let boese = "Anna\u{202E}Beispiel" + String(repeating: "x", count: 200) + ".vcf"
        let name = SDKMapping.kontaktName(boese)
        #expect(name.count <= 80)
        #expect(!name.unicodeScalars.contains { $0.value == 0x202E })
        #expect(SDKMapping.kontaktName(".vcf") == "Kontakt")
    }

    @Test func contactGoesAsVCardEverywhere() {
        for netzwerk in Network.allCases {
            #expect(TeilenKatalog.faehigkeit(.kontakt, netzwerk: netzwerk).senden)
        }
    }

    @Test func disabledEntriesCarryTheirReason() {
        let slack = TeilenKatalog.hinweise(netzwerk: .slack)
        #expect(slack.contains { $0.hasPrefix("Standort:") })
        #expect(slack.contains { $0.hasPrefix("Umfrage:") })
        #expect(!slack.contains { $0.hasPrefix("Kontakt:") })
        #expect(TeilenKatalog.hinweise(netzwerk: .whatsapp).isEmpty)
    }

    // MARK: Vorschau

    @Test func roomPreviewNamesALocationContactAndPoll() {
        #expect(SDKMapping.preview(.location, body: "") == "📍 Standort")
        #expect(SDKMapping.preview(.file("Anna.vcf"), body: "") == "📎 Anna.vcf")
        #expect(SDKMapping.kontaktName("Anna Beispiel.vcf") == "Anna Beispiel")
    }
}
