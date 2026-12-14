import Foundation

/// Compares two measurements taken in the same run instead of checking a wall clock: the host's speed cancels
/// out, what remains is the growth per element. A single scheduling hiccup is smoothed by taking the fastest run.
/// Real budgets (for example `Zeilenaufbau.blockGrenze`) stay in the product and are checked by an explicit
/// performance run on a measured quiet host, not by the normal suite.
public enum Zeitverhaeltnis {
    /// Fastest of `läufe` runs of `arbeit`; the number of runs is the only thing this waits for.
    public static func beste(_ läufe: Int = 3, _ arbeit: () -> Void) -> Duration {
        var beste = Duration.seconds(3600)
        for _ in 0..<max(läufe, 1) {
            let start = ContinuousClock.now
            arbeit()
            beste = min(beste, ContinuousClock.now - start)
        }
        return beste
    }

    /// Growth factor from the small to the large quantity. Linear work stays near the quantity ratio (ten for
    /// ten times the rows), a rescan per element squares it (about a hundred).
    public static func faktor(klein: Duration, gross: Duration) -> Double {
        gross / max(klein, .microseconds(1))
    }
}
