import Foundation

/// At most two large media fetches at a time, counted until the SDK call really ends. A closed viewer stops
/// waiting, but its slot stays taken until the Rust call returns; only then the next medium starts. A waiting
/// call that is cancelled leaves the queue and never starts.
///
/// Known limit: two fetches that hang inside the SDK hold both slots until the SDK aborts them. The gate cannot
/// interrupt Rust; new callers keep waiting during that time instead of starting a third fetch.
public actor MedienTor {
    public struct Platz: Sendable, Equatable {
        let id: UUID
        init() { id = UUID() }
    }

    public static let shared = MedienTor(grenze: 2)
    private let grenze: Int
    private var belegt = Set<UUID>()
    private var wartend: [(platz: Platz, fortsetzung: CheckedContinuation<Platz?, Never>)] = []

    public init(grenze: Int) { self.grenze = max(1, grenze) }

    /// Waits for a slot; throws `CancellationError` when the waiting task is cancelled. A cancelled waiter
    /// never starts a fetch.
    public func eintreten() async throws -> Platz {
        try Task.checkCancellation()
        if belegt.count < grenze {
            let platz = Platz()
            belegt.insert(platz.id)
            return platz
        }
        let platz = Platz()
        let ergebnis: Platz? = await withTaskCancellationHandler {
            await withCheckedContinuation { fortsetzung in
                if Task.isCancelled {
                    fortsetzung.resume(returning: nil)
                } else {
                    wartend.append((platz, fortsetzung))
                }
            }
        } onCancel: {
            Task { await self.entfernen(platz.id) }
        }
        guard let ergebnis else { throw CancellationError() }
        return ergebnis
    }

    /// Frees a slot only now, when the call is really over. The next waiter starts instead.
    public func freigeben(_ platz: Platz) {
        guard belegt.remove(platz.id) != nil else { return }
        guard !wartend.isEmpty else { return }
        let naechster = wartend.removeFirst()
        belegt.insert(naechster.platz.id)
        naechster.fortsetzung.resume(returning: naechster.platz)
    }

    private func entfernen(_ id: UUID) {
        guard let index = wartend.firstIndex(where: { $0.platz.id == id }) else { return }
        let eintrag = wartend.remove(at: index)
        eintrag.fortsetzung.resume(returning: nil)
    }

    /// For tests and diagnosis only.
    public var laufend: Int { belegt.count }
    public var wartende: Int { wartend.count }
}
