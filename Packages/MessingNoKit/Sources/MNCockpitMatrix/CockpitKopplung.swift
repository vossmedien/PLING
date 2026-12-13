import Foundation

/// The service's coupling window (ARCHITEKTUR §1.3 Nr. 1): at most one SAS at a time, and every end without success
/// (a cancel or failure from the SDK, wrong emojis, the timer) closes the window and gives a re-coupling its coupled
/// client back at once. The client itself stays with the service; this type only says when to restart it, so the
/// rule is testable without a Matrix client (review 2b N1).
public actor CockpitKopplung {
    /// Restarts the service's client with the given key strategy: `false` = identity-based for a re-coupling's SAS,
    /// `true` = trusted devices only.
    public typealias Restart = @Sendable (_ coupled: Bool) async throws -> Void

    private let restart: Restart
    private var sas: CockpitSAS?
    /// The SAS opened last, kept after its end so the status still shows how far it came.
    private var letzte: CockpitSAS?
    /// A coupling of an already coupled service runs; its client uses the identity-based strategy until it ends.
    private var recoupling = false
    /// The last restart that failed after an abort; the service shows it in its status.
    public private(set) var problem: String?
    /// The restart in flight. Restarts run strictly one after another: an abort's restore and an immediate new
    /// "Neu koppeln" would otherwise overlap across the actor's suspension, and the coupled client could win and
    /// leave the new SAS without keys (lab 09.11.).
    private var laufend: Task<Void, Error>?

    public init(restart: @escaping Restart) { self.restart = restart }

    public var current: CockpitSAS? { sas }
    public var phase: CockpitSAS.Phase { sas?.current ?? .idle }
    /// The open SAS's neutral record, else the last one's (`CockpitKopplungsVerlauf`).
    public var verlauf: [String] { (sas ?? letzte)?.verlauf ?? [] }

    /// A new coupling of a coupled service: its SAS needs the identity-based key strategy. The stored state stays
    /// coupled; a failing restart ends the attempt and restores the coupled client.
    public func beginRecoupling() async throws {
        recoupling = true
        do { try await neustart(false) } catch {
            await abort()
            throw error
        }
    }

    /// A step between `beginRecoupling` and `open` (e.g. fetching the SDK's verification controller): if it throws,
    /// the attempt ends like any other failure and the coupled client comes back before the error goes on (review C1).
    public func vorbereiten<T: Sendable>(_ schritt: @Sendable () async throws -> T) async throws -> T {
        do { return try await schritt() } catch {
            await abort()
            throw error
        }
    }

    /// Opens the window for exactly this user and device. A cancel or failure the SDK reports ends it without
    /// another socket call; the timer ends it after `window`.
    public func open(_ sas: CockpitSAS, user: String, device: String, window: Duration) {
        sas.allow(from: user, device: device)
        sas.onEnd { [weak self, weak sas] phase in
            guard phase == .cancelled || phase == .failed, let sas else { return }
            Task { await self?.ended(sas) }
        }
        self.sas = sas
        letzte = sas
        Task { [weak self, weak sas] in
            try? await Task.sleep(for: window)
            guard let sas else { return }
            await self?.expire(sas)
        }
    }

    private func ended(_ ended: CockpitSAS) async {
        guard sas === ended else { return }
        await abort()
    }

    private func expire(_ expired: CockpitSAS) async {
        guard sas === expired, expired.current != .finished else { return }
        await abort()
    }

    /// Ends an open coupling without success: the window closes at once, and a re-coupling gets its coupled client
    /// (`onlyTrustedDevices`) back. The stored state never left `coupled`.
    public func abort() async {
        let ending = sas
        sas = nil
        ending?.onEnd(nil)
        ending?.allow(from: nil)
        guard recoupling else { return }
        recoupling = false
        do {
            try await neustart(true)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func neustart(_ coupled: Bool) async throws {
        let vorher = laufend
        let restart = restart
        let schritt = Task {
            _ = await vorher?.result
            try await restart(coupled)
        }
        laufend = schritt
        try await schritt.value
    }

    /// The coupling finished and the identity is verified: the caller stores `coupled` and restarts itself.
    public func succeeded() {
        sas?.onEnd(nil)
        sas = nil
        recoupling = false
    }

    /// Sign-out: the window closes, nothing restarts.
    public func reset() {
        sas?.onEnd(nil)
        sas?.allow(from: nil)
        sas = nil
        letzte = nil
        recoupling = false
        problem = nil
    }
}
