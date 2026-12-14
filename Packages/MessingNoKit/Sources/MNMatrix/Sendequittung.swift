import Foundation
import MatrixRustSDK

/// What a send reports: taken by the server, refused, or still under way (no answer in time, or the answer could not
/// be told apart from another echo). Only `gesendet` may be shown as "sent".
public enum Sendestand: Equatable, Sendable {
    case gesendet, fehlgeschlagen, unterwegs
    /// The same text to the same chat went out moments ago, after its caller had heard `unterwegs` (W2-G4c M2).
    case schonGesendet
}

/// Review W2-G2 M1: `timeline.send` only queues a message. In the background the borrowed client is paused right after
/// the request (`Hintergrundpause.geliehen`), and `Client.pause()` stops the send queues, so "sent" must wait for the
/// server's answer from the room's send queue. This decides which update answers this one send.
///
/// The queue names its local echoes only by transaction ID and `SendHandle` does not expose it, so this send's echo
/// is the first new one after the send started. Background sends run one after another (`Sendereihe`), so a second
/// echo in the same window is someone else's: an older unacknowledged one or a replay. Then the answer is `unsicher`
/// and never reported as sent (Review W2-G4b M1). Ceiling: a replay that arrives only after this send's answer is not
/// seen; a `SendHandle` with its transaction ID would remove the guess.
struct Sendequittung {
    enum Ausgang: Equatable, Sendable { case angenommen, abgelehnt, unsicher }

    private var fremde: Set<String> = []
    private var eigene: String?
    private var echos = 0
    private var sendenBegonnen = false

    mutating func sendenBeginnt() { sendenBegonnen = true }

    /// The answer for this send, or `nil` while it is still open.
    mutating func nimm(_ update: RoomSendQueueUpdate) -> Ausgang? {
        switch update {
        case .newLocalEvent(let kennung):
            echos += 1
            if sendenBegonnen, eigene == nil, !fremde.contains(kennung) { eigene = kennung } else { fremde.insert(kennung) }
            return nil
        case .sentEvent(let kennung, _):
            guard kennung == eigene else { return nil }
            return echos > 1 ? .unsicher : .angenommen
        case .sendError(let kennung, _, _), .cancelledLocalEvent(let kennung):
            guard kennung == eigene else { return nil }
            return echos > 1 ? .unsicher : .abgelehnt
        default:
            return nil
        }
    }
}

/// Listens to one room's send queue. Several parties wait for the same answer, each with its own deadline: the caller
/// for its own step, the background send until the server answered or the window ends. The SDK calls `onUpdate` from
/// its own threads, hence the lock.
final class Sendequittungshoerer: SendQueueListener, @unchecked Sendable {
    private let sperre = NSLock()
    private var quittung = Sendequittung()
    private var ausgang: Sendequittung.Ausgang?
    private var wartende: [UUID: CheckedContinuation<Sendequittung.Ausgang?, Never>] = [:]
    private var aufgegeben = false
    private var aufrufer: UUID?
    private var aufruferHoerte = false

    /// The background window ended: no further step may start, no later waiter waits (W2-G4c M1).
    var istAufgegeben: Bool {
        sperre.lock(); defer { sperre.unlock() }
        return aufgegeben
    }

    /// Whether the caller was still waiting when the answer came. If not, it reported `unterwegs`, and a late failure
    /// must stay visible instead of being aborted (W2-G4c M2).
    var aufruferHoerteAusgang: Bool {
        sperre.lock(); defer { sperre.unlock() }
        return aufruferHoerte
    }

    /// Whether the caller's `warte` is registered and still waiting; lets a test send the answer only after that (#53).
    var aufruferWartet: Bool {
        sperre.lock(); defer { sperre.unlock() }
        return aufrufer.map { wartende[$0] != nil } ?? false
    }

    /// The answer so far, if any.
    var endgueltig: Sendequittung.Ausgang? {
        sperre.lock(); defer { sperre.unlock() }
        return ausgang
    }

    func sendenBeginnt() {
        sperre.lock(); defer { sperre.unlock() }
        quittung.sendenBeginnt()
    }

    func onUpdate(update: RoomSendQueueUpdate) {
        sperre.lock()
        guard ausgang == nil, let neu = quittung.nimm(update) else { sperre.unlock(); return }
        sperre.unlock()
        setze(neu)
    }

    /// The send never reached the queue (room unknown, timeline or send threw).
    func scheitert() { setze(.abgelehnt) }

    /// The background window ends: every waiter, now and later, hears "no answer"; a real answer still counts.
    func gibAuf() {
        sperre.lock()
        aufgegeben = true
        let alle = wartende
        wartende = [:]
        sperre.unlock()
        alle.values.forEach { $0.resume(returning: nil) }
    }

    /// The answer, or `nil` once `frist` is over or the window was given up. `alsAufrufer` marks the one waiter
    /// that reports to the user.
    func warte(frist: Duration, alsAufrufer: Bool = false) async -> Sendequittung.Ausgang? {
        let kennung = UUID()
        return await withCheckedContinuation { fortsetzung in
            sperre.lock()
            if ausgang != nil || aufgegeben {
                let jetzt = ausgang
                sperre.unlock()
                fortsetzung.resume(returning: jetzt)
                return
            }
            wartende[kennung] = fortsetzung
            if alsAufrufer { aufrufer = kennung }
            sperre.unlock()
            Task {
                try? await Task.sleep(for: frist)
                self.loese(kennung)
            }
        }
    }

    private func loese(_ kennung: UUID) {
        sperre.lock()
        let fortsetzung = wartende.removeValue(forKey: kennung)
        sperre.unlock()
        fortsetzung?.resume(returning: nil)
    }

    private func setze(_ neu: Sendequittung.Ausgang) {
        sperre.lock()
        guard ausgang == nil else { sperre.unlock(); return }
        ausgang = neu
        aufruferHoerte = aufrufer.map { wartende[$0] != nil } ?? false
        let alle = wartende
        wartende = [:]
        sperre.unlock()
        alle.values.forEach { $0.resume(returning: neu) }
    }
}

/// Background sends one after another (Review W2-G4b M1): the next starts only once the previous one has its answer or
/// its window ended, so two echoes in one window always mean "not sure".
@MainActor
final class Sendereihe {
    private var belegt = false
    private var wartende: [CheckedContinuation<Void, Never>] = []

    /// The place is handed straight to the next waiter, so a later arrival never overtakes it (W2-G4c N1).
    func nacheinander<T>(_ arbeit: () async -> T) async -> T {
        if belegt { await withCheckedContinuation { wartende.append($0) } } else { belegt = true }
        defer {
            if wartende.isEmpty { belegt = false } else { wartende.removeFirst().resume() }
        }
        return await arbeit()
    }

    /// Someone waits for the place (tests).
    var hatWartende: Bool { !wartende.isEmpty }
}

#if os(iOS)
import UIKit

/// One iOS background window for a send, ended exactly once: by the send when it is done, or after the expiration
/// handler paused the client (W2-G4c M1, 0xdead10cc). Ceiling: the handler starts the pause and ends the window right
/// after it; a pause that hangs would still let iOS end the app.
@MainActor
final class Sendefenster {
    private var kennung: UIBackgroundTaskIdentifier = .invalid

    func beginne(beiAblauf: @escaping @MainActor @Sendable () -> Void) {
        kennung = UIApplication.shared.beginBackgroundTask(withName: "Pling: Senden") {
            MainActor.assumeIsolated { beiAblauf() }
        }
    }

    func ende() {
        guard kennung != .invalid else { return }
        UIApplication.shared.endBackgroundTask(kennung)
        kennung = .invalid
    }
}
#endif
