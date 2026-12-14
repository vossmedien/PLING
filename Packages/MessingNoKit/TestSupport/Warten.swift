import Foundation

/// Waiting in tests without a fixed time: a condition that is polled, or an event that arrives.
///
/// The only time involved is `haengeGrenze`, a generous boundary against a hang, never an expected duration: a
/// result that is there returns at once, a missing one returns `nil`/`false` and the caller fails through
/// `#expect`/`#require`. A test that still hangs ends at its suite's `.timeLimit`. Waits that hold the test for a
/// fixed time (`Task.sleep`, wall-clock deadlines) do not belong in a test; `Scripts/check-test-warten.sh` fails on
/// new ones.
///
/// The functions run on the caller's actor (`#isolation`), so a `@MainActor` test polls its models directly.
public enum Warten {
    /// Boundary against a hang. Long enough for a loaded host, short enough to name the missing result before the
    /// suite's time limit cancels everything.
    public static let haengeGrenze: Duration = .seconds(60)

    /// Polls `bedingung` until it holds. `true` when it held, `false` at the boundary or when the task was cancelled.
    @discardableResult
    public static func bis(grenze: Duration = haengeGrenze, takt: Duration = .milliseconds(10),
                           isolation: isolated (any Actor)? = #isolation,
                           _ bedingung: () async throws -> Bool) async rethrows -> Bool {
        try await wert(grenze: grenze, takt: takt, isolation: isolation) { try await bedingung() ? true : nil } != nil
    }

    /// Polls `probe` until it yields a value. `nil` at the boundary or when the task was cancelled.
    public static func wert<T>(grenze: Duration = haengeGrenze, takt: Duration = .milliseconds(10),
                               isolation: isolated (any Actor)? = #isolation,
                               _ probe: () async throws -> T?) async rethrows -> T? {
        let ende = ContinuousClock.now + grenze // warte-ok: die Hängegrenze, keine erwartete Dauer
        while !Task.isCancelled {
            if let wert = try await probe() { return wert }
            guard ContinuousClock.now < ende else { return nil }
            try? await Task.sleep(for: takt) // warte-ok: Takt zwischen zwei Abfragen der Bedingung
        }
        return nil
    }

    /// The first element of `folge` that `passt`. `nil` when the stream finishes first, at the boundary or when the
    /// task was cancelled. The stream is consumed by this call (one reader).
    ///
    /// Only `AsyncStream`: at the boundary the reading task is cancelled, and the group returns only once that task
    /// ended. An `AsyncStream` iterator ends on cancellation; an arbitrary sequence that ignores it would keep the
    /// test waiting past the boundary.
    public static func ereignis<E: Sendable>(
        in folge: AsyncStream<E>, grenze: Duration = haengeGrenze,
        wo passt: @escaping @Sendable (E) -> Bool = { _ in true }
    ) async -> E? {
        await withTaskGroup(of: E?.self) { gruppe in
            gruppe.addTask {
                for await element in folge where passt(element) { return element }
                return nil
            }
            gruppe.addTask {
                try? await Task.sleep(for: grenze) // warte-ok: die Hängegrenze, keine erwartete Dauer
                return nil
            }
            let erstes = await gruppe.next() ?? nil
            gruppe.cancelAll()
            return erstes
        }
    }

    /// Suspends until the task is cancelled: stands for work that runs until it is stopped. `true` when it was
    /// cancelled, `false` at the boundary.
    @discardableResult
    public static func bisAbbruch(grenze: Duration = haengeGrenze) async -> Bool {
        (try? await Task.sleep(for: grenze)) == nil // warte-ok: steht für Arbeit, die bis zum Abbruch läuft
    }
}
