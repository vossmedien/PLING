import Foundation

/// Runs one job at a time, in the order they were queued. The notification extension may hold several pushes at once
/// (a burst in a group, a fetch still running after its push was handed over); only one of them may work on the
/// shared crypto store, or two OlmMachines would write over each other's state.
public actor Reihe {
    private var letzte: Task<Void, Never>?
    /// The most jobs that ever ran at the same moment. Always 1; the lab reads it next to the real SDK.
    public private(set) var hoechstGleichzeitig = 0
    private var gleichzeitig = 0

    public init() {}

    /// The job's task. It starts once every job queued before it has ended, also one whose caller stopped waiting.
    public func anstellen<T: Sendable>(_ arbeit: @escaping @Sendable () async -> T) -> Task<T, Never> {
        let vorher = letzte
        let job = Task {
            await vorher?.value
            await self.beginnt()
            let ergebnis = await arbeit()
            await self.endet()
            return ergebnis
        }
        letzte = Task { _ = await job.value }
        return job
    }

    /// Like `anstellen`, for a job that is worth nothing after `frist`: a push whose deadline passed while it waited
    /// was handed over already, so its job ends at its turn without starting (no client is built for it).
    public func anstellen<T: Sendable>(bis frist: ContinuousClock.Instant,
                                       _ arbeit: @escaping @Sendable () async -> T?) -> Task<T?, Never> {
        anstellen { () async -> T? in
            guard ContinuousClock.now < frist else { return nil }
            return await arbeit()
        }
    }

    private func beginnt() {
        gleichzeitig += 1
        hoechstGleichzeitig = max(hoechstGleichzeitig, gleichzeitig)
    }

    private func endet() { gleichzeitig -= 1 }
}

/// `job`'s result, or nil once `grenze` has passed, whichever comes first. The deadline holds even for work that cannot
/// be cancelled, like an SDK call through uniffi: the caller goes on without it, the job keeps running on its own.
/// A structured task group could not do this, it waits for every child before it returns.
public func mitFrist<T: Sendable>(_ grenze: Duration, _ job: Task<T?, Never>) async -> T? {
    await withCheckedContinuation { (fortsetzung: CheckedContinuation<T?, Never>) in
        let einmal = Einmal(fortsetzung)
        let uhr = Task {
            try? await Task.sleep(for: grenze)
            einmal.fortsetzen(nil)
        }
        Task {
            let ergebnis = await job.value
            uhr.cancel()
            einmal.fortsetzen(ergebnis)
        }
    }
}

/// Resumes a continuation exactly once, whichever side comes first.
private final class Einmal<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var fortsetzung: CheckedContinuation<T?, Never>?

    init(_ fortsetzung: CheckedContinuation<T?, Never>) { self.fortsetzung = fortsetzung }

    func fortsetzen(_ wert: T?) {
        let offen: CheckedContinuation<T?, Never>? = lock.withLock {
            defer { fortsetzung = nil }
            return fortsetzung
        }
        offen?.resume(returning: wert)
    }
}
