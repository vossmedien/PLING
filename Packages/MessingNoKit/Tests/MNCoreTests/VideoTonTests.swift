import Foundation
import MNCore
import MNTestSupport
import Testing

/// Der gemerkte Videoton: übersteht einen Neustart (neue Instanz auf denselben Defaults) und nimmt von einer Seite
/// nur gültige Werte an.
@Suite struct VideoTonTests {
    @Test func gemerkterTonGiltFuerJedeNeueInstanz() {
        let defaults = Testsuite.defaults("video-ton")
        #expect(VideoTonSpeicher(defaults: defaults).gemerkt == nil, "Ohne Änderung behält jeder Player seinen Start")
        #expect(VideoTonSpeicher(defaults: defaults).merken(VideoTon(lautstaerke: 0.3, stumm: true)))
        #expect(VideoTonSpeicher(defaults: defaults).gemerkt == VideoTon(lautstaerke: 0.3, stumm: true))
        #expect(!VideoTonSpeicher(defaults: defaults).merken(VideoTon(lautstaerke: 0.3, stumm: true)), "Gleicher Wert ist keine Änderung")
    }

    @Test func seiteLiefertNurGueltigeWerte() {
        #expect(VideoTon(seite: ["volume": 0.5, "muted": false]) == VideoTon(lautstaerke: 0.5, stumm: false))
        #expect(VideoTon(seite: ["volume": 7, "muted": true])?.lautstaerke == 1, "Über 1 wird begrenzt")
        #expect(VideoTon(seite: ["volume": -2, "muted": true])?.lautstaerke == 0)
        #expect(VideoTon(seite: ["volume": Double.nan, "muted": true]) == nil)
        #expect(VideoTon(seite: ["volume": true, "muted": true]) == nil, "Ein Wahrheitswert ist keine Lautstärke")
        #expect(VideoTon(seite: ["volume": "0.5", "muted": true]) == nil)
        #expect(VideoTon(seite: ["volume": 0.5]) == nil)
        #expect(VideoTon(seite: "laut") == nil)
    }
}
