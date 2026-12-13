import QuartzCore

/// The pure part of the "wird entschlüsselt…" build-up (`EntschluesselungsAblauf`): how many bitmaps a run gets and
/// the keyframe animation that plays them. Kept apart from the view so it has a test without an app host.
enum EntschluesselungsBildfolge {
    /// Frame spacing of the build-up; a 0.7 s run is 14 steps, 15 bitmaps.
    nonisolated static let schritt: TimeInterval = 1.0 / 20
    nonisolated static let animationsSchluessel = "entschluesselung"
    /// Ceiling for all bitmaps of one run. A long message gets fewer frames, a very long one none.
    nonisolated static let bildBudget = 24 * 1024 * 1024

    /// How many steps a run of `dauer` gets at this size: the 20 Hz spacing, cut down to the bitmap budget (a run of
    /// n steps is n + 1 bitmaps). 0 means no run at all: the plain text shows at once and nothing is drawn.
    nonisolated static func schritte(dauer: TimeInterval, groesse: CGSize, skala: CGFloat) -> Int {
        let gewuenscht = max(1, Int((dauer / schritt).rounded(.up)))
        let bytes = max(1, Int((groesse.width * skala).rounded(.up) * (groesse.height * skala).rounded(.up)) * 4)
        return max(0, min(gewuenscht, bildBudget / bytes - 1))
    }

    /// Discrete swap: one more key time than values (Core Animation ignores a discrete animation without it), the
    /// last frame (the real text) only at the very end. Removed when done, the layer's own contents show after it.
    nonisolated static func animation(_ bilder: [CGImage], dauer: TimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = bilder
        let schritte = Double(max(1, bilder.count - 1))
        animation.keyTimes = (0..<bilder.count).map { NSNumber(value: min(1, Double($0) / schritte)) } + [1]
        animation.calculationMode = .discrete
        animation.duration = dauer
        animation.isRemovedOnCompletion = true
        return animation
    }
}
