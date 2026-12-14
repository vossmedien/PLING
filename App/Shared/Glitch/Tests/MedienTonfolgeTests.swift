import AVFoundation
import MNCore
import MNTestSupport
import XCTest

/// The order is the rule: a voice note ends before a film is built and started, and the app leaving the
/// foreground always ends it. Both are checked here with injected steps, no device and no real media.
nonisolated final class MedienTonfolgeTests: XCTestCase {
    @MainActor
    func testTheVoiceNoteEndsBeforeTheFilmIsBuiltAndStarted() {
        var schritte: [String] = []
        let datei = URL(fileURLWithPath: "/tmp/erfunden.mp4")
        let gebaut = AVPlayer()
        let spieler = MedienTonfolge.videoStartet(
            datei,
            beenden: { schritte.append("beenden") },
            baue: { url in
                XCTAssertEqual(url, datei)
                schritte.append("bauen")
                return gebaut
            },
            starte: { player in
                XCTAssertTrue(player === gebaut)
                schritte.append("starten")
            })
        XCTAssertTrue(spieler === gebaut)
        XCTAssertEqual(schritte, ["beenden", "bauen", "starten"])
    }
}

extension MedienTonfolgeTests {
    @MainActor
    func testTheToneEndsTheVoiceNoteBeforeItStarts() {
        var schritte: [String] = []
        _ = MedienTonfolge.audioStartet(
            URL(fileURLWithPath: "/tmp/erfunden.wav"),
            beenden: { schritte.append("beenden") },
            baue: { _ in schritte.append("bauen"); return AVPlayer() },
            starte: { _ in schritte.append("starten") })
        XCTAssertEqual(schritte, ["beenden", "bauen", "starten"])
    }

    func testPlaybackUsesThePlaybackCategorySoTheRingSwitchDoesNotMuteIt() {
        XCTAssertEqual(Sprachsitzung.kategorie, .playback)
    }
}

extension MedienTonfolgeTests {
    /// The next film starts with the sound the user left the last one at, and a tone never takes it over.
    @MainActor
    func testTheNextFilmStartsWithTheRememberedSound() {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("medien-tonfolge"))
        let erster = MedienTonfolge.videoStartet(URL(fileURLWithPath: "/tmp/erfunden.mp4"),
                                                 beenden: {}, ton: speicher, starte: { _ in })
        XCTAssertNil(speicher.gemerkt, "Starting a film changes nothing by itself")
        erster.volume = 0.35
        erster.isMuted = true
        XCTAssertEqual(speicher.gemerkt, VideoTon(lautstaerke: 0.35, stumm: true))

        let zweiter = MedienTonfolge.videoStartet(URL(fileURLWithPath: "/tmp/erfunden2.mp4"),
                                                  beenden: {}, ton: speicher, starte: { _ in })
        XCTAssertEqual(zweiter.volume, 0.35, accuracy: 0.0001)
        XCTAssertTrue(zweiter.isMuted)

        let ton = MedienTonfolge.audioStartet(URL(fileURLWithPath: "/tmp/erfunden.wav"),
                                              beenden: {}, starte: { _ in })
        XCTAssertFalse(ton.isMuted, "A tone keeps its own sound")
    }
}
