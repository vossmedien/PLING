import Testing
@testable import MNCore

@Suite struct LaborAblageTests {
    private let echt = "/Users/someone"

    @Test func jederLaufBekommtEinFrischesZuhause() {
        let eins = LaborAblage.heim(vorgabe: nil, temp: "/var/folders/x/T/", lauf: "A")
        let zwei = LaborAblage.heim(vorgabe: nil, temp: "/var/folders/x/T/", lauf: "B")
        #expect(eins != zwei)
        #expect(eins == "/var/folders/x/T/messingno-glitchlab-lauf-A")
        #expect(LaborAblage.istFluechtig(vorgabe: nil))
    }

    @Test func eineVorgabeBleibtUndWirdNichtGeloescht() {
        // Scripts that restart the lab on purpose (assistant stage two, folder drag) name their own home.
        let heim = LaborAblage.heim(vorgabe: "/tmp/messingno-glitchlab-ordner.1", temp: "/var/folders/x/T/", lauf: "A")
        #expect(heim == "/tmp/messingno-glitchlab-ordner.1")
        #expect(!LaborAblage.istFluechtig(vorgabe: "/tmp/messingno-glitchlab-ordner.1"))
    }

    @Test func dasLaborDarfNieUnterDerKennungDerAppLaufen() {
        // The app's bundle id is its defaults domain: drafts, settings and states of the real account.
        for app in ["org.example.pling", "org.example.pling.ios"] {
            #expect(LaborAblage.fehler(bundleID: app, heim: "/var/folders/x/T/messingno-glitchlab-lauf-A",
                                       echtesHeim: echt) != nil)
        }
        #expect(LaborAblage.fehler(bundleID: nil, heim: "/var/folders/x/T/messingno-glitchlab-lauf-A",
                                   echtesHeim: echt) != nil)
        #expect(LaborAblage.fehler(bundleID: "org.example.pling.share", heim: "/var/folders/x/T/messingno-glitchlab-lauf-A",
                                   echtesHeim: echt) != nil)
    }

    @Test func dasLaborDarfNieImEchtenZuhauseLaufen() {
        let lab = "org.example.pling.glitchlab"
        #expect(LaborAblage.fehler(bundleID: lab, heim: echt, echtesHeim: echt) != nil)
        #expect(LaborAblage.fehler(bundleID: lab, heim: echt + "/Library/messingno-glitchlab", echtesHeim: echt) != nil)
        #expect(LaborAblage.fehler(bundleID: lab, heim: "/var/folders/x/T/fremd", echtesHeim: echt) != nil)
    }

    @Test func eigenesZuhauseUndLaborkennungSindErlaubt() {
        #expect(LaborAblage.fehler(bundleID: "org.example.pling.glitchlab",
                                   heim: "/var/folders/x/T/messingno-glitchlab-lauf-A", echtesHeim: echt) == nil)
        #expect(LaborAblage.fehler(bundleID: "org.example.pling.glitchlab.ios", heim: nil, echtesHeim: echt) == nil)
    }

    @Test func jederLaufBeginntMitLeererLabordomain() {
        // 3.11.: the lab's defaults stay in ~/Library/Preferences whatever HOME says; an earlier run's draft came back.
        #expect(LaborAblage.frischerStart(vorgabe: nil, markeVorhanden: false))
        #expect(LaborAblage.frischerStart(vorgabe: nil, markeVorhanden: true))
        // A named home: its first run is fresh, its restart keeps the state (assistant stage two).
        #expect(LaborAblage.frischerStart(vorgabe: "/t/messingno-glitchlab-assistent.1", markeVorhanden: false))
        #expect(!LaborAblage.frischerStart(vorgabe: "/t/messingno-glitchlab-assistent.1", markeVorhanden: true))
    }
}
