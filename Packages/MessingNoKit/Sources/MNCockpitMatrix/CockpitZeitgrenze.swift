import Foundation

/// A call did not come back within its limit.
public struct CockpitZeitgrenzeUeberschritten: LocalizedError, Equatable, Sendable {
    public let sekunden: Int
    public init(sekunden: Int) { self.sekunden = sekunden }
    public var errorDescription: String? { "Keine Antwort nach \(sekunden) s." }
}

/// A time limit for SDK calls. They ignore cancellation, so a task group would wait for them all the same
/// (review 20.11.): the call runs as an unstructured task, and the caller stops waiting at the limit. The task
/// keeps running; whoever holds it can wait for it again (`warte`) instead of starting the same call twice.
public enum CockpitZeitgrenze {
    public static func mit<T: Sendable>(_ grenze: Duration,
                                        _ aufruf: @escaping @Sendable () async throws -> T) async throws -> T {
        try await warte(auf: Task { try await aufruf() }, grenze: grenze)
    }

    /// The result of `aufgabe` if it comes within `grenze`. A cancelled caller gets `CancellationError`, not a
    /// timeout: it did not wait the limit out.
    public static func warte<T: Sendable>(auf aufgabe: Task<T, any Error>, grenze: Duration) async throws -> T {
        let (strom, eingang) = AsyncStream<Result<T, any Error>>.makeStream()
        let warten = Task {
            do { eingang.yield(.success(try await aufgabe.value)) } catch { eingang.yield(.failure(error)) }
            eingang.finish()
        }
        let uhr = Task {
            do { try await Task.sleep(for: grenze) } catch { return }
            eingang.yield(.failure(CockpitZeitgrenzeUeberschritten(sekunden: Int(grenze.components.seconds))))
            eingang.finish()
        }
        defer {
            uhr.cancel()
            warten.cancel()
        }
        for await ergebnis in strom { return try ergebnis.get() }
        try Task.checkCancellation()
        throw CockpitZeitgrenzeUeberschritten(sekunden: Int(grenze.components.seconds))
    }
}
