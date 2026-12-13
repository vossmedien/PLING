import Foundation

/// A chat opened from a notification can start while the client is still paused for the background: the iPhone
/// releases its stores in `Hintergrundpause`, and `Client.resume()` is only through a moment after the tap. Building
/// the timeline in that gap throws, and the chat showed "Chat konnte nicht geladen werden." until it was left and
/// opened again. The build is therefore tried again for a short while; only a failure that lasts is an error.
@MainActor enum Aufbaufrist {
    /// Long enough for the stores to come back, short enough that a real failure still shows within one breath.
    nonisolated static let frist: Duration = .seconds(8)
    nonisolated static let takt: Duration = .milliseconds(250)

    /// Runs `bauen` until it succeeds, `abgebrochen` says the chat was left, or `frist` has passed; then the last
    /// error is thrown.
    static func bauen<T>(frist: Duration = Aufbaufrist.frist, takt: Duration = Aufbaufrist.takt,
                         abgebrochen: () -> Bool = { false },
                         _ bauen: () async throws -> T) async throws -> T {
        let ende = ContinuousClock.now.advanced(by: frist)
        while true {
            do {
                return try await bauen()
            } catch {
                if abgebrochen() || Task.isCancelled || ContinuousClock.now >= ende { throw error }
            }
            try await Task.sleep(for: takt)
        }
    }
}
