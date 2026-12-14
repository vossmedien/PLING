import CoreFoundation
import Foundation
import Testing
@testable import MNCore

/// Review W3-A S1: work that runs in `beforeWaiting` after order 0 (Core Animation's commit at 2 000 000, AppKit's
/// display cycle) is busy time for `deliver.sh`'s sample and must not count as rest.
@MainActor
@Suite(.serialized) struct HauptthreadRuheTests {
    /// A commit-like load: busy-waits `last` in every `beforeWaiting` behind Core Animation's order, and a repeating
    /// timer keeps the main run loop turning, as display frames do.
    private func mitLast<T>(_ last: TimeInterval, _ arbeit: () async -> T) async -> (T, iterationen: Int) {
        var iterationen = 0
        let commit = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in
            iterationen += 1
            let ende = CFAbsoluteTimeGetCurrent() + last
            while CFAbsoluteTimeGetCurrent() < ende {}
        }
        let takt = Timer(timeInterval: 0.016, repeats: true) { _ in }
        CFRunLoopAddObserver(CFRunLoopGetMain(), commit, .commonModes)
        RunLoop.main.add(takt, forMode: .common)
        defer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), commit, .commonModes)
            takt.invalidate()
        }
        return (await arbeit(), iterationen)
    }

    private func dauer(_ ruhe: HauptthreadRuhe) async -> Duration {
        let start = ContinuousClock.now
        await ruhe.warten(fenster: .milliseconds(300), hoechstens: .seconds(2))
        return start.duration(to: .now)
    }

    @Test func lastNachDemCommitGiltAlsBeschaeftigt() async {
        let ruhe = HauptthreadRuhe()
        let (gewartet, iterationen) = await mitLast(0.05) { await dauer(ruhe) }
        #expect(iterationen > 3, "der Haupt-Run-Loop drehte sich nicht")
        #expect(gewartet >= .seconds(2), "kehrte nach \(gewartet) zurück, obwohl der Hauptthread fast nur arbeitete")
    }

    @Test func ohneLastKehrtNachEinemFensterZurueck() async {
        let ruhe = HauptthreadRuhe()
        let (gewartet, iterationen) = await mitLast(0) { await dauer(ruhe) }
        #expect(iterationen > 3, "der Haupt-Run-Loop drehte sich nicht")
        #expect(gewartet < .seconds(1))
    }
}
