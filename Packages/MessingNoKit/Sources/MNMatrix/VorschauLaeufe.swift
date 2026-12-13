import Foundation

/// One still load per event, shared by every row that shows that event (chat bubble and album tile), and stopped as
/// soon as the last row that waited has left the screen.
///
/// The sender's row and the album tile can be on screen at the same time; without a join both would fetch the same
/// film. A single waiter keeps the old behaviour: the download belongs to its row and ends when the row scrolls away.
actor VorschauLaeufe {
    private struct Lauf {
        let aufgabe: Task<Data?, Never>
        var wartende: [UUID: CheckedContinuation<Data?, Never>] = [:]
    }

    private var laeufe: [String: Lauf] = [:]

    /// Runs `arbeit` once per key and hands its result to every waiter that is still there.
    ///
    /// A cancelled waiter leaves the group; the last one to leave cancels the run itself, so a row that scrolled away
    /// never keeps a 25 MB download alive for nobody. The ceiling is the key: the same event id in two accounts would
    /// share a run, which cannot happen because an event id belongs to one room.
    func laden(fuer schluessel: String, _ arbeit: @Sendable @escaping () async -> Data?) async -> Data? {
        let kennung = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { fortsetzung in
                aufnehmen(schluessel, kennung: kennung, fortsetzung: fortsetzung, arbeit: arbeit)
            }
        } onCancel: {
            Task { await self.abmelden(schluessel, kennung: kennung) }
        }
    }

    private func aufnehmen(_ schluessel: String, kennung: UUID,
                           fortsetzung: CheckedContinuation<Data?, Never>,
                           arbeit: @Sendable @escaping () async -> Data?) {
        // The caller was already cancelled before it could register: no run for nobody.
        guard !Task.isCancelled else {
            fortsetzung.resume(returning: nil)
            return
        }
        if var lauf = laeufe[schluessel] {
            lauf.wartende[kennung] = fortsetzung
            laeufe[schluessel] = lauf
            return
        }
        let aufgabe = Task { await arbeit() }
        laeufe[schluessel] = Lauf(aufgabe: aufgabe, wartende: [kennung: fortsetzung])
        Task { [weak self] in
            let wert = await aufgabe.value
            await self?.beenden(schluessel, wert: wert)
        }
    }

    private func beenden(_ schluessel: String, wert: Data?) {
        guard let lauf = laeufe.removeValue(forKey: schluessel) else { return }
        for fortsetzung in lauf.wartende.values { fortsetzung.resume(returning: wert) }
    }

    private func abmelden(_ schluessel: String, kennung: UUID) {
        guard var lauf = laeufe[schluessel], let fortsetzung = lauf.wartende.removeValue(forKey: kennung) else { return }
        fortsetzung.resume(returning: nil)
        if lauf.wartende.isEmpty {
            laeufe[schluessel] = nil
            lauf.aufgabe.cancel()
        } else {
            laeufe[schluessel] = lauf
        }
    }

    /// Diagnosis and tests: how many callers currently wait for this key. Zero before and after a run.
    func wartende(fuer schluessel: String) -> Int {
        laeufe[schluessel]?.wartende.count ?? 0
    }
}
