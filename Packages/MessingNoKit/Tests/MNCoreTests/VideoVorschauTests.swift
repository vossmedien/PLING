import CoreGraphics
import Foundation
import Testing
@testable import MNCore

@Suite struct VideoVorschauRegelTests {
    /// No declared size still gets a calm landscape frame, so a row never waits with an empty box.
    @Test func missingVideoInfoFallsBackToSixteenByNine() {
        let masse = VideoVorschauRegel.masse(fuer: nil)
        #expect(masse == CGSize(width: 320, height: 180))
        #expect(VideoVorschauRegel.masse(video: 0, hoehe: 0) == masse)
        #expect(VideoVorschauRegel.masse(video: .nan, hoehe: 90) == masse)
    }

    /// The surface keeps the event's aspect ratio and never grows past the box.
    @Test func surfaceFollowsTheDeclaredAspectRatio() {
        #expect(VideoVorschauRegel.masse(video: 1920, hoehe: 1080) == CGSize(width: 320, height: 180))
        #expect(VideoVorschauRegel.masse(video: 1080, hoehe: 1920) == CGSize(width: 180, height: 320))
        #expect(VideoVorschauRegel.masse(video: 640, hoehe: 480) == CGSize(width: 320, height: 240))
        // A film smaller than the box is not blown up.
        #expect(VideoVorschauRegel.masse(video: 160, hoehe: 90) == CGSize(width: 160, height: 90))
    }

    /// The box is the same before and after the picture arrives: both derive from the same event info.
    @Test func loadingErrorAndPictureShareTheSameBox() {
        let info = CGSize(width: 1280, height: 720)
        let einmal = VideoVorschauRegel.masse(fuer: info)
        let nochmal = VideoVorschauRegel.masse(video: info.width, hoehe: info.height)
        #expect(einmal == nochmal)
        #expect(einmal.width > 0 && einmal.height > 0)
    }
}

@Suite struct VideoStandbildTests {
    /// The existing limit is the rule behind "no still for a big film"; the boundary is exact.
    @Test func onlyFilmsUpToTheLimitMayGetAStill() {
        #expect(VideoBild.standbildErlaubt(mediaSize: nil), "an undeclared size is allowed; the download checks again")
        #expect(VideoBild.standbildErlaubt(mediaSize: VideoBild.maxVorschauBytes))
        #expect(!VideoBild.standbildErlaubt(mediaSize: VideoBild.maxVorschauBytes + 1))
        #expect(!VideoBild.standbildErlaubt(mediaSize: 100 * 1024 * 1024))
    }

    /// A row that scrolls away before the visibility window cancels the wait; the loader never runs.
    @Test func fastScrollNeverLoads() async {
        let zaehler = Lader()
        let aufgabe = Task {
            await VideoVorschauRegel.nachSichtbarkeit(.milliseconds(400)) {
                await zaehler.lade()
            }
        }
        aufgabe.cancel()
        _ = await aufgabe.value
        #expect(await zaehler.aufrufe == 0)
    }

    /// A row that stays visible runs the loader after the window.
    @Test func visibleRowLoads() async {
        let wert = await VideoVorschauRegel.nachSichtbarkeit(.milliseconds(10)) { 42 }
        #expect(wert == 42)
    }

    private actor Lader {
        private(set) var aufrufe = 0
        func lade() -> Int? {
            aufrufe += 1
            return 1
        }
    }
}

@Suite struct MedienCacheStandbildTests {
    private func ordner() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-standbild-\(UUID().uuidString)")
    }

    /// A still is written once per event and read back from the same protected cache, never from a second store.
    @Test func oneStillPerEventInTheSharedCache() async throws {
        let cache = MedienCache(ordner: ordner())
        let daten = Data([1, 2, 3, 4])
        let datei = try await cache.speichereStandbild(daten, fuer: "event-a")
        #expect(try Data(contentsOf: datei) == daten)
        #expect(await cache.standbild(fuer: "event-a") == daten)
        #expect(await cache.standbild(fuer: "event-b") == nil)

        // A second extraction for the same event must not replace the first file.
        let zweite = try await cache.speichereStandbild(Data([9, 9, 9]), fuer: "event-a")
        #expect(zweite == datei)
        #expect(await cache.standbild(fuer: "event-a") == daten)
    }

    /// Signing out takes the stills with the rest of the cache.
    @Test func signOutRemovesEveryStill() async throws {
        let cache = MedienCache(ordner: ordner())
        _ = try await cache.speichereStandbild(Data([7]), fuer: "event-a")
        await cache.loescheAlle()
        #expect(await cache.standbild(fuer: "event-a") == nil)
    }

    /// A still and a film of the same event never share a key.
    @Test func stillKeyIsSeparateFromTheFilmKey() {
        #expect(MedienCache.standbildSchluessel("mxc://lab.local/a") != "mxc://lab.local/a")
        #expect(MedienCache.standbildSchluessel("event-a") == "standbild:event-a")
    }
}
