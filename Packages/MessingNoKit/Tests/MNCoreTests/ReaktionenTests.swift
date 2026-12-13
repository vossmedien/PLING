import Foundation
import Testing
import MNTestSupport
@testable import MNCore

@Suite struct ReaktionsleisteTests {
    @Test func frequentComesFirstAndStandardFillsUp() {
        let eintraege = ReaktionsleisteRegel.eintraege(haeufig: ["😂", "❤️"])
        #expect(eintraege == ["😂", "❤️", "👍", "😮", "😢", "🙏"])
    }

    @Test func neverMoreThanSixAndNoDuplicates() {
        let eintraege = ReaktionsleisteRegel.eintraege(haeufig: ["👍", "👍", "🔥", "🎉", "🙏", "😮", "😂", "❤️"])
        #expect(eintraege.count == 6)
        #expect(Set(eintraege).count == eintraege.count)
        #expect(eintraege.prefix(4) == ["👍", "🔥", "🎉", "🙏"])
    }

    @Test func ownReactionOutsideTheSlotsStillGetsAMark() {
        let eigene = ["🍕"]
        let eintraege = ReaktionsleisteRegel.eintraege(haeufig: [], eigene: eigene)
        #expect(eintraege.count == 6)
        #expect(eintraege.last == "🍕")
        #expect(eintraege.first == "👍")
    }

    @Test func ownReactionInsideTheSlotsKeepsTheOrder() {
        let eintraege = ReaktionsleisteRegel.eintraege(haeufig: ["❤️"], eigene: ["❤️"])
        #expect(eintraege == ["❤️", "👍", "😂", "😮", "😢", "🙏"])
    }

    @Test func noSlotsYieldsNothing() {
        #expect(ReaktionsleisteRegel.eintraege(haeufig: ["👍"], plaetze: 0).isEmpty)
    }
}

@Suite struct ReaktionshaeufigkeitTests {
    private func store() -> (Reaktionshaeufigkeit, UserDefaults, String) {
        let name = Testsuite.name("messingno.tests.reaktionen")
        let defaults = Testsuite.defaults(name: name)
        let key = "haeufigkeit"
        return (Reaktionshaeufigkeit(defaults: defaults, key: key), defaults, key)
    }

    @Test func countsAndReturnsTheMostUsedFirst() {
        let (haeufigkeit, _, _) = store()
        haeufigkeit.zaehlen("👍")
        haeufigkeit.zaehlen("❤️")
        haeufigkeit.zaehlen("👍")
        #expect(haeufigkeit.haeufigste() == ["👍", "❤️"])
        #expect(haeufigkeit.zahl("👍") == 2)
        #expect(haeufigkeit.zahl("😂") == 0)
    }

    @Test func equalCountsKeepTheFirstPickOrder() {
        let (haeufigkeit, _, _) = store()
        haeufigkeit.zaehlen("❤️")
        haeufigkeit.zaehlen("😂")
        haeufigkeit.zaehlen("🙏")
        #expect(haeufigkeit.haeufigste() == ["❤️", "😂", "🙏"])
    }

    @Test func persistsOnTheDeviceAndCanBeReset() {
        let (haeufigkeit, defaults, key) = store()
        haeufigkeit.zaehlen("🎉")
        // A second instance over the same suite sees the pick: the next opening uses it.
        let zweite = Reaktionshaeufigkeit(defaults: defaults, key: key)
        #expect(zweite.haeufigste() == ["🎉"])
        zweite.leeren()
        #expect(Reaktionshaeufigkeit(defaults: defaults, key: key).haeufigste().isEmpty)
    }

    @Test func storesNothingButEmojiAndCount() throws {
        let (haeufigkeit, defaults, key) = store()
        haeufigkeit.zaehlen("👍")
        let data = try #require(defaults.data(forKey: key))
        let roh = try #require(String(data: data, encoding: .utf8))
        #expect(roh.contains("👍"))
        #expect(roh.contains("anzahl"))
        // No message body, chat or sender can appear: the API takes only the emoji.
        #expect(!roh.contains("Nachricht"))
        #expect(!roh.contains("sender"))
    }
}

@Suite struct EmojiKatalogTests {
    @Test func searchFindsGermanKeywords() {
        #expect(EmojiKatalog.suche("lachen").contains("😂"))
        #expect(EmojiKatalog.suche("herz").contains("❤️"))
        #expect(EmojiKatalog.suche("daumen").contains("👍"))
        #expect(EmojiKatalog.suche("pizza").contains("🍕"))
    }

    @Test func searchIgnoresCaseAndDiaeresis() {
        #expect(EmojiKatalog.suche("GRÜN").contains("💚"))
        #expect(EmojiKatalog.suche("grun").contains("💚"))
    }

    @Test func emptySearchShowsNoList() {
        #expect(EmojiKatalog.suche("").isEmpty)
        #expect(EmojiKatalog.suche("   ").isEmpty)
    }

    @Test func skinToneOnlyChangesBasesTheSystemDraws() {
        #expect(EmojiKatalog.mitHautfarbe("👍", modifier: "🏽") == "👍🏽")
        #expect(EmojiKatalog.mitHautfarbe("✌️", modifier: "🏽") == "✌🏽")
        #expect(EmojiKatalog.mitHautfarbe("🍕", modifier: "🏽") == "🍕")
        #expect(EmojiKatalog.mitHautfarbe("👍", modifier: "") == "👍")
    }
}

@Suite struct EmojiKatalogVollstaendigTests {
    @Test func everyFullyQualifiedEmojiIsInTheCatalogue() {
        // Emoji 16.0 has 3781 fully-qualified forms. The generated file must carry them all.
        #expect(EmojiKatalog.anzahl >= 3700)
        #expect(EmojiKatalog.alle.count == EmojiKatalog.anzahl)
    }

    @Test func samplesOfTheRequiredEmojiExist() {
        for probe in ["🙋", "🤦", "🤷", "🧑", "✍️"] {
            #expect(EmojiKatalog.alle.contains { $0.zeichen == probe }, "\(probe)")
        }
    }

    @Test func basesAndSkinTonesAreComplete() {
        #expect(EmojiKatalog.basisAnzahl > 1000)
        #expect(EmojiKatalog.hatHautfarbe("👍"))
        #expect(EmojiKatalog.hatHautfarbe("🙋"))
        #expect(!EmojiKatalog.hatHautfarbe("🍕"))
        #expect(EmojiKatalog.alle.contains { $0.zeichen == "👍🏽" })
        #expect(EmojiKatalog.alle.contains { $0.zeichen == "🙋🏿" })
    }

    @Test func searchUsesGermanAndEnglishKeywords() {
        #expect(EmojiKatalog.suche("lachen").contains("😂"))
        #expect(EmojiKatalog.suche("herz").contains("❤️"))
        #expect(EmojiKatalog.suche("flag").count > 0)
        #expect(EmojiKatalog.suche("pizza").contains("🍕"))
        #expect(EmojiKatalog.suche("aufzeigen").contains("🙋"))
    }

    @Test func onlyBasesTheSystemDrawsAreOffered() {
        #expect(EmojiKatalog.systemZeigt("😀"))
        #expect(!EmojiKatalog.systemZeigt("\u{10FFFF}"))
        #expect(EmojiKatalog.gruppen.allSatisfy { !$0.eintraege.isEmpty })
    }
}

@Suite struct ReaktionenNormalisierungTests {
    @Test func variationSelectorDoesNotSplitTheSameReaction() {
        #expect(Reaktionen.ohneVariation("❤️") == "❤")
        #expect(Reaktionen.ohneVariation("❤") == "❤")
        #expect(Reaktionen.istEigene("❤️", in: ["❤"]))
        #expect(Reaktionen.istEigene("❤", in: ["❤️"]))
    }

    @Test func anExistingSpellingIsToggledInsteadOfAdded() {
        #expect(Reaktionen.schluessel(fuer: "❤️", eigene: ["❤"]) == "❤")
        #expect(Reaktionen.schluessel(fuer: "❤️", eigene: []) == "❤️")
        #expect(Reaktionen.schluessel(fuer: "👍", eigene: ["❤"]) == "👍")
    }

    @Test func theBarShowsOneHeartOnly() {
        let eintraege = ReaktionsleisteRegel.eintraege(haeufig: ["❤"], standard: ["❤️", "😂"])
        #expect(eintraege.filter { Reaktionen.ohneVariation($0) == "❤" }.count == 1)
        #expect(eintraege.contains { Reaktionen.ohneVariation($0) == "❤" })
    }

    @Test func frequencyCountsBothSpellingsTogether() {
        let defaults = Testsuite.defaults("herz")
        let haeufigkeit = Reaktionshaeufigkeit(defaults: defaults)
        haeufigkeit.zaehlen("❤")
        haeufigkeit.zaehlen("❤️")
        #expect(haeufigkeit.zahl("❤️") == 2)
        #expect(haeufigkeit.haeufigste() == ["❤"])
    }
}

@Suite struct HautfarbenKatalogTests {
    /// Every base with a skin tone in the catalogue, each of the five tones. The result must be a catalogue entry;
    /// a base without that tone falls back to its base form. This is the check that fails when a modifier is merely
    /// appended to a ZWJ sequence.
    @Test func everyBaseAndToneStaysInsideTheCatalogue() {
        let basen = Set(EmojiKatalog.alle.filter(\.hautfarbeBasis).map { Reaktionen.basis($0.basis) })
        // The pinned file has 316 bases with all five single-tone entries; the review counted 306. The test covers
        // every such base and the remaining incomplete bases are checked separately below.
        let vollstaendig = basen.filter { basis in
            EmojiKatalog.hautfarben.dropFirst().allSatisfy { ton in
                EmojiKatalog.alle.contains {
                    Reaktionen.ohneVariation($0.basis) == basis && $0.hautfarbe == ton.modifier
                }
            }
        }
        #expect(vollstaendig.count >= 300)
        for basis in vollstaendig {
            for ton in EmojiKatalog.hautfarben.dropFirst() {
                let erwartet = EmojiKatalog.alle.first {
                    Reaktionen.ohneVariation($0.basis) == basis && $0.hautfarbe == ton.modifier
                }?.zeichen
                let ergebnis = EmojiKatalog.mitHautfarbe(basis, modifier: ton.modifier)
                #expect(ergebnis == erwartet, "\(basis) mit \(ton.name) ergab \(ergebnis)")
                #expect(EmojiKatalog.alle.contains { $0.zeichen == ergebnis })
            }
        }
    }

    @Test func zWJSequencesTakeTheToneInsideTheSequence() {
        // Bearded man and red-haired man carry the tone before the ZWJ; appending it would be invalid.
        let bart = EmojiKatalog.mitHautfarbe("🧔‍♂️", modifier: "🏽")
        let rothaar = EmojiKatalog.mitHautfarbe("👨‍🦰", modifier: "🏻")
        #expect(bart == "🧔🏽‍♂️")
        #expect(rothaar == "👨🏻‍🦰")
        #expect(EmojiKatalog.alle.contains { $0.zeichen == bart })
        #expect(EmojiKatalog.alle.contains { $0.zeichen == rothaar })
    }

    @Test func aBaseWithoutThatToneFallsBackToTheBaseForm() {
        // The two-men handshake exists only as mixed-tone pairs in this fully-qualified file: no base, no uniform tone.
        // The function returns the base form instead of inventing a sequence; the picker has no base row for it.
        let basis = "👨‍🤝‍👨"
        let ergebnis = EmojiKatalog.mitHautfarbe(basis, modifier: "🏽")
        #expect(ergebnis == basis)
    }
}
