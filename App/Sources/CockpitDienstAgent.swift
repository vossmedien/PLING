import Foundation
import MNCockpit
import MNCockpitDienst
import ServiceManagement

/// The cockpit chat's Mac service as LaunchAgent (ARCHITEKTUR §1.2): `Contents/Helpers/PlingCockpitDienst`, kept alive
/// by launchd while Pling is closed. The setup registers it before the first `anmelden` over the socket and removes
/// it after `abmelden` (Paket 2c); a fresh install leaves it off, so nothing runs before the user sets it up.
enum CockpitDienstAgent {
    static let plistName = "org.example.pling.source.cockpit.plist"

    static var service: SMAppService { .agent(plistName: plistName) }

    /// `.requiresApproval` means the user still has to allow it under Login Items in System Settings.
    static var status: SMAppService.Status { service.status }

    static func register() throws {
        guard service.status != .enabled else { return }
        try service.register()
    }

    static func unregister() async throws {
        guard service.status != .notRegistered else { return }
        try await service.unregister()
    }
}

/// The setup's switch for the service (`CockpitEinrichtung`): the LaunchAgent above.
final class CockpitDienstAgentSchalter: CockpitDienstSchalter {
    var isOn: Bool { CockpitDienstAgent.status == .enabled }
    var needsApproval: Bool { CockpitDienstAgent.status == .requiresApproval }
    func turnOn() throws { try CockpitDienstAgent.register() }
    func turnOff() async throws { try await CockpitDienstAgent.unregister() }
}

extension CockpitEinrichtung {
    /// The product setup: the service's socket in the user's Application Support, both ends checked by signature.
    /// `ablage` is the chat's own store (one writer); it keeps the confirmed coupling across restarts (C2).
    static func produkt(konto: any CockpitEinrichtungsKonto, ablage: CockpitStore) -> CockpitEinrichtung {
        let socket = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlingSource/cockpit/dienst.sock")
        let client = CockpitSocketClient(socketURL: socket)
        return CockpitEinrichtung(kanal: { request in try await Task.detached { try client.send(request) }.value },
                                  konto: konto, schalter: CockpitDienstAgentSchalter(), ablage: ablage)
    }
}
