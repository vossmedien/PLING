#if DEBUG
import MNMatrix
import QuartzCore
import UIKit

/// Lab only: records frame intervals while the room list is actually scrolled and writes them to
/// Documents/listentempo.json. Started only with `MN_FRAMETEMPO=1`; the release build has no such recorder.
@MainActor
final class FrameTempo: NSObject {
    static var shared: FrameTempo?
    private var link: CADisplayLink?
    private var intervals: [Double] = []
    private var start: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var laeuft = false
    private let dauer: CFTimeInterval = 12

    static func startIfRequested() {
        guard ProcessInfo.processInfo.environment["MN_FRAMETEMPO"] == "1", shared == nil else { return }
        let tempo = FrameTempo()
        shared = tempo
        tempo.starten()
    }

    private func starten() {
        last = CACurrentMediaTime()
        link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let jetzt = CACurrentMediaTime()
        if !laeuft {
            // Only a real list scroll counts; launch, login and the first sync are not the reported stall.
            guard ScrollActivity.shared.active else { last = jetzt; return }
            laeuft = true
            start = jetzt
            intervals = []
            last = jetzt
            return
        }
        if last > 0 { intervals.append((jetzt - last) * 1000) }
        last = jetzt
        guard jetzt - start >= dauer else { return }
        self.link?.invalidate()
        self.link = nil
        schreiben()
    }

    private func schreiben() {
        let sortiert = intervals.sorted()
        func anteil(_ p: Double) -> Double {
            guard !sortiert.isEmpty else { return 0 }
            return sortiert[min(sortiert.count - 1, Int(Double(sortiert.count) * p))]
        }
        let bericht: [String: Any] = ["anzahl": intervals.count,
                                      "p50": anteil(0.5), "p95": anteil(0.95),
                                      "max": sortiert.last ?? 0,
                                      "ueber16": intervals.filter { $0 > 16.7 }.count,
                                      "ueber33": intervals.filter { $0 > 33 }.count,
                                      "roh": intervals]
        guard let daten = try? JSONSerialization.data(withJSONObject: bericht, options: [.sortedKeys]) else { return }
        let ordner = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? daten.write(to: ordner.appendingPathComponent("listentempo.json"))
    }
}
#endif
