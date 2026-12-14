import Foundation
import MatrixRustSDK
import MNCockpitMatrix
import Testing
import MNTestSupport

/// The service's SAS window (review 2b, B3 and B4): only the announced device of Pling-Mac is answered, and a
/// cancelled or failed SAS closes the window at once instead of after the timer.
@Suite struct CockpitSASTests {
    private let user = "@nutzer:labor.invalid"

    private func request(from user: String, device: String) -> SessionVerificationRequestDetails {
        SessionVerificationRequestDetails(
            senderProfile: UserProfile(userId: user, displayName: nil, avatarUrl: nil, status: nil, call: nil),
            flowId: "fluss-\(UUID().uuidString)", deviceId: device, deviceDisplayName: nil, firstSeenTimestamp: 0)
    }

    @Test("Eine Anfrage eines anderen Geräts desselben Kontos wird abgelehnt")
    func otherDeviceIsDeclined() async {
        let controller = FakeVerificationController()
        let sas = CockpitSAS(controller: controller)
        sas.allow(from: user, device: "PLINGMAC")
        sas.didReceiveVerificationRequest(details: request(from: user, device: "UNTERGESCHOBEN"))
        #expect(await controller.settle() == ["decline"])
        sas.didReceiveVerificationRequest(details: request(from: user, device: "PLINGMAC"))
        #expect(await controller.settle() == ["decline", "acknowledge", "accept"])
    }

    @Test("Nach Abbruch oder Fehler ist das Fenster sofort zu")
    func endClosesWindow() async {
        for end in [{ (sas: CockpitSAS) in sas.didCancel() }, { (sas: CockpitSAS) in sas.didFail() }] {
            let controller = FakeVerificationController()
            let sas = CockpitSAS(controller: controller)
            sas.allow(from: user, device: "PLINGMAC")
            #expect(sas.isOpen)
            end(sas)
            #expect(!sas.isOpen)
            sas.didReceiveVerificationRequest(details: request(from: user, device: "PLINGMAC"))
            #expect(await controller.settle() == ["decline"])
        }
    }

    // MARK: N1, review 2b: the coupling hears the SAS end itself

    /// Waits until `condition` holds; the SAS reports its end in a task.
    private func settle(_ condition: () async -> Bool) async -> Bool {
        await Warten.bis(condition)
    }

    @Test("N1: Bricht das SDK die SAS ab, endet ein Neukoppeln sofort und der Client läuft wieder gekoppelt")
    func sdkEndRestoresCoupledClient() async throws {
        for end in [{ (sas: CockpitSAS) in sas.didCancel() }, { (sas: CockpitSAS) in sas.didFail() }] {
            let restarts = RestartLog()
            let coupling = CockpitKopplung { coupled in await restarts.add(coupled) }
            try await coupling.beginRecoupling()
            let sas = CockpitSAS(controller: FakeVerificationController())
            // A window far longer than the test: only the SAS end may close it.
            await coupling.open(sas, user: user, device: "PLINGMAC", window: .seconds(600))
            sas.didReceiveVerificationRequest(details: request(from: user, device: "PLINGMAC"))
            #expect(await coupling.phase == .requested)
            end(sas)
            // No socket call follows: the coupling must react on its own.
            #expect(await settle { await restarts.calls == [false, true] })
            #expect(await coupling.phase == .idle)
            #expect(await coupling.current == nil)
            #expect(!sas.isOpen)
        }
    }

    @Test("Neu koppeln direkt nach einem Abbruch startet erst nach dem Wiederherstellen neu (Labor 09.11.)")
    func recouplingWaitsForRestore() async throws {
        let ablauf = Ablauf()
        let freigabe = AsyncStream<Void>.makeStream()
        let coupling = CockpitKopplung { coupled in
            await ablauf.add(coupled ? "gekoppelt" : "neukoppeln")
            // The restore of the coupled client is slow; the new attempt must not overtake it.
            if coupled {
                for await _ in freigabe.stream { break }
                await ablauf.add("gekoppelt fertig")
            }
        }
        try await coupling.beginRecoupling()
        let sas = CockpitSAS(controller: FakeVerificationController())
        await coupling.open(sas, user: user, device: "PLINGMAC", window: .seconds(600))
        sas.didCancel()
        #expect(await settle { await ablauf.schritte == ["neukoppeln", "gekoppelt"] })
        let neu = Task { try await coupling.beginRecoupling() }
        freigabe.continuation.yield()
        try await neu.value
        #expect(await ablauf.schritte == ["neukoppeln", "gekoppelt", "gekoppelt fertig", "neukoppeln"])
    }

    @Test("C1: Scheitert ein Schritt vor dem Fenster, läuft der Client wieder gekoppelt und der Fehler geht weiter")
    func failureBeforeWindowRestoresCoupledClient() async throws {
        struct NichtBereit: Error {}
        let restarts = RestartLog()
        let coupling = CockpitKopplung { coupled in await restarts.add(coupled) }
        try await coupling.beginRecoupling()
        await #expect(throws: NichtBereit.self) {
            _ = try await coupling.vorbereiten { () async throws -> Int in throw NichtBereit() }
        }
        #expect(await restarts.calls == [false, true])
        #expect(await coupling.current == nil)
        // Without a failure the step's value comes through and nothing restarts.
        #expect(try await coupling.vorbereiten { 7 } == 7)
        #expect(await restarts.calls == [false, true])
    }

    @Test("N1: Abbruch der ersten Kopplung schließt das Fenster ohne Neustart; Erfolg startet nichts neu")
    func firstCouplingAndFinish() async throws {
        let restarts = RestartLog()
        let coupling = CockpitKopplung { coupled in await restarts.add(coupled) }
        let first = CockpitSAS(controller: FakeVerificationController())
        await coupling.open(first, user: user, device: "PLINGMAC", window: .seconds(600))
        first.didCancel()
        #expect(await settle { await coupling.current == nil })
        #expect(await restarts.calls.isEmpty)

        try await coupling.beginRecoupling()
        let second = CockpitSAS(controller: FakeVerificationController())
        await coupling.open(second, user: user, device: "PLINGMAC", window: .seconds(600))
        second.didFinish()
        await coupling.succeeded()
        try? await Task.sleep(for: .milliseconds(200)) // warte-ok: Negativprobe, ein später onEnd-Task darf nicht neu starten
        #expect(await restarts.calls == [false])
    }
}

private actor Ablauf {
    private(set) var schritte: [String] = []
    func add(_ schritt: String) { schritte.append(schritt) }
}

private actor RestartLog {
    private(set) var calls: [Bool] = []
    func add(_ coupled: Bool) { calls.append(coupled) }
}

/// Records what the SAS asks of the SDK; no Rust object behind it.
private final class FakeVerificationController: SessionVerificationController, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []

    init() { super.init(noHandle: NoHandle()) }
    required init(unsafeFromHandle handle: UInt64) { super.init(unsafeFromHandle: handle) }

    private func record(_ call: String) { lock.withLock { calls.append(call) } }

    /// The SAS answers in tasks; waits until they ran. Ceiling: 2 s.
    func settle() async -> [String] {
        var last = lock.withLock { calls }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            let now = lock.withLock { calls }
            if now == last, !now.isEmpty { return now }
            last = now
        }
        return last
    }

    override func setDelegate(delegate: SessionVerificationControllerDelegate?) {}
    override func acknowledgeVerificationRequest(senderId: String, flowId: String) async throws { record("acknowledge") }
    override func acceptVerificationRequest() async throws { record("accept") }
    override func declineVerification() async throws { record("decline") }
}
