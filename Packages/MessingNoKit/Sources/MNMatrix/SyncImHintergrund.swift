import Foundation

/// The iPhone's store lies in the shared App Group container. iOS ends an app that is suspended while it holds a file
/// or SQLite lock there (exception 0xdead10cc), so the sync — the SDK's busiest writer — stops before the app goes to
/// the background and starts again in front, with `SyncService.stop()` and `start()` (matrix-sdk-ffi 26.10.27).
/// While it is stopped nothing may start it again: no backoff restart, no resume of an earlier stop.
struct SyncImHintergrund: Equatable, Sendable {
    enum Schritt: Equatable, Sendable { case anhalten, fortsetzen, nichts }

    /// The app is in the background; also when it was launched there and has no sync yet.
    private(set) var imHintergrund = false

    /// The step for a change of the app's phase. `syncDa` is false without a session's sync.
    mutating func wechsel(imVordergrund: Bool, syncDa: Bool) -> Schritt {
        guard imHintergrund == imVordergrund else { return .nichts }
        imHintergrund = !imVordergrund
        guard syncDa else { return .nichts }
        return imVordergrund ? .fortsetzen : .anhalten
    }

    /// Any start — the first one, a restart after an error or a backoff, the end of a repair — waits until the app is
    /// in front again.
    var darfStarten: Bool { !imHintergrund }
}

/// Stopping the sync is not enough: the send queues, open timelines and uploads the app started keep their SQLite
/// connections. `Client.pause()` (matrix-sdk-ffi 26.10.27) disables every send queue, waits for operations in flight and
/// releases all store connections and file locks; the SDK names it for exactly this case, after `SyncService.stop()`.
/// `Client.resume()` takes the stores back and enables the send queues again, before the sync starts.
@MainActor
enum Hintergrundpause {
    /// Into the background: the sync first, then the client. True when the client must be resumed later, also after
    /// a failed pause, which may have released part of the stores.
    static func anhalten(stoppeSync: (() async -> Void)?, pausiere: () async throws -> Void,
                         fehler: (Error) -> Void = { _ in }) async -> Bool {
        await stoppeSync?()
        do { try await pausiere() } catch { fehler(error) }
        return true
    }

    /// The client that holds the stores: the running one, else the one waiting at the recovery gate.
    static func ziel<C: AnyObject>(client: C?, wiederherstellung: C?) -> C? { client ?? wiederherstellung }

    /// The paused client is resumed only while it is still the one in use; one replaced meanwhile stays released.
    static func fortzusetzen<C: AnyObject>(pausiert: C?, aktiv: C?) -> C? {
        guard let pausiert, let aktiv, pausiert === aktiv else { return nil }
        return pausiert
    }

    /// A single request while the app stays in the background (a shortcut's send, Review S2): the paused client takes
    /// its stores back for the request only and releases them again, so the suspended process holds no lock. No sync
    /// starts. It pauses again only while it is still the paused one; a move to the front meanwhile keeps it running.
    ///
    /// Review N3: overlapping borrows (a Siri read-out and a send) share one `Leihzaehler`: only the first resumes,
    /// later ones wait for that resume, and only the last one pauses again, so no borrow loses the client mid-request.
    static func geliehen<T>(pausiert: Bool, setzeFort: () async throws -> Void, arbeit: () async -> T,
                            nochPausiert: () -> Bool, pausiere: () async throws -> Void,
                            zaehler: Leihzaehler = Leihzaehler(),
                            fehler: (Error) -> Void = { _ in }) async -> T {
        guard pausiert else { return await arbeit() }
        zaehler.offen += 1
        if zaehler.offen == 1 {
            do { try await setzeFort() } catch { fehler(error) }
            zaehler.fortgesetzt()
        } else {
            await zaehler.warteAufFortsetzung()
        }
        let ergebnis = await arbeit()
        zaehler.offen -= 1
        if zaehler.offen == 0 {
            // Also after a move to the front meanwhile (Review W2-G4b N2): the next borrow must resume again.
            zaehler.angehalten()
            if nochPausiert() {
                do { try await pausiere() } catch { fehler(error) }
            }
        }
        return ergebnis
    }

    /// One `Client.pause()` or `resume()` in the client's line (#81). The SDK keeps no count and does not order the two:
    /// a pause still on its way when a resume runs closes the stores again after it, and in front every timeline then
    /// fails with "The store is closed" until the next background (lab `OeffnenAusPushTests`, 20.11.2026). So each step
    /// waits for the one before, and `nurWenn` is asked when its turn comes: a pause the front overtook is dropped.
    static func nacheinander(_ reihe: Sendereihe, nurWenn: () -> Bool = { true },
                             _ schritt: () async throws -> Void) async throws {
        let fehler: Error? = await reihe.nacheinander {
            guard nurWenn() else { return nil }
            do { try await schritt(); return nil } catch { return error }
        }
        if let fehler { throw fehler }
    }

    /// Back in front: the client first, so the sync finds its stores and send queues; nothing to resume without a pause.
    static func fortsetzen(pausiert: Bool, setzeFort: () async throws -> Void, starteSync: (() async -> Void)?,
                           fehler: (Error) -> Void = { _ in }) async {
        if pausiert {
            do { try await setzeFort() } catch { fehler(error) }
        }
        await starteSync?()
    }
}

/// The borrows of one paused client (Review N3). A borrow that starts while the last one's `pause()` is still running
/// resumes right behind it; the client's line (`nacheinander`, #81) puts that resume after the pause.
@MainActor
final class Leihzaehler {
    var offen = 0
    private var laeuft = false
    private var wartende: [CheckedContinuation<Void, Never>] = []

    func fortgesetzt() {
        laeuft = true
        let alle = wartende
        wartende = []
        alle.forEach { $0.resume() }
    }

    func angehalten() { laeuft = false }

    func warteAufFortsetzung() async {
        guard !laeuft else { return }
        await withCheckedContinuation { wartende.append($0) }
    }
}
