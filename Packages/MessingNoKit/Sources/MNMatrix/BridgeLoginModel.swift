import Foundation
import Observation
/// A bridge MessingNo can connect through the homeserver.
public struct BridgeInfo: Identifiable, Hashable, Sendable {
    public let id: String          // provisioning path component, e.g. "whatsapp"
    public let network: Network
    public let hint: String
    public let isAvailable: Bool
    public static let all: [BridgeInfo] = [
        .init(id: "whatsapp", network: .whatsapp, hint: "QR-Code der eigenen Bridge", isAvailable: true),
        .init(id: "signal", network: .signal, hint: "QR-Code der eigenen Bridge", isAvailable: true),
        .init(id: "slack", network: .slack, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "telegram", network: .telegram, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "instagram", network: .instagram, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "meta", network: .messenger, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "twitter", network: .x, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "reddit", network: .reddit, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "linkedin", network: .linkedin, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "nextcloudtalk", network: .nextcloudtalk, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
        .init(id: "discord", network: .discord, hint: "Verbindung auf dem eigenen Server einrichten", isAvailable: false),
    ]
}

/// Drives one login through a bridge's provisioning API: QR pairing only.
@MainActor @Observable
public final class BridgeLoginModel {
    public enum Phase: Equatable {
        case loading
        case display(kind: String, data: String, instructions: String?)
        case unsupported(String)
        case done(String)
        case failed(String)
    }
    public private(set) var phase: Phase = .loading
    public let bridge: BridgeInfo


    /// Cleared when the login vanished while the sheet was open (logged out on another device): there is nothing
    /// left to replace, so the run becomes a fresh login instead of a loop of "Login not found".
    public private(set) var reloginLoginID: String?
    public private(set) var errorDetail: String?
    @ObservationIgnored private let client: BridgeProvisioningClient
    @ObservationIgnored private var step: BridgeProvisioningClient.Step?
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    /// Raised by `cancel`: an answer of an earlier attempt finds the user gone and must not bring the login back.
    @ObservationIgnored private var attempt = 0

    public init(bridge: BridgeInfo, client: BridgeProvisioningClient, relogin: BridgeLogin? = nil) {
        self.bridge = bridge
        self.client = client
        self.reloginLoginID = relogin?.loginID
    }

    public func begin() async {
        cancel() // a retry must not leave the previous login waiting at the bridge
        guard bridge.isAvailable else {
            phase = .unsupported("Richte diese Verbindung auf deinem Matrix-Server ein.")
            return
        }
        phase = .loading
        errorDetail = nil
        let current = attempt
        do {
            let flows = try await client.flows().filter { $0.id == "qr" }
            guard current == attempt else { return }
            guard let flow = flows.first else {
                phase = .unsupported("Diese Bridge bietet keine QR-Anmeldung an.")
                return
            }
            await choose(flow)
        } catch {
            if current == attempt { fail(error) }
        }
    }

    private func choose(_ flow: BridgeProvisioningClient.Flow) async {
        phase = .loading
        errorDetail = nil
        let loginID = reloginLoginID
        await advance { [client] in
            do {
                return try await client.start(flow: flow.id, loginID: loginID)
            } catch let error as BridgeProvisioningClient.ProvisioningError where loginID != nil && error.status == 404 {
                // mautrix answers an unknown `login_id` with 404 "Login not found" (provisioning.go). Retrying the
                // same ID can never succeed, so this attempt and every later one start a fresh login.
                reloginLoginID = nil
                return try await client.start(flow: flow.id, loginID: nil)
            }
        }
    }

    private func advance(_ request: () async throws -> BridgeProvisioningClient.Step) async {
        let current = attempt
        do {
            let next = try await request()
            guard current == attempt else {
                if !next.isComplete { close(next) }
                return
            }
            show(next)
        } catch {
            if current == attempt { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        errorDetail = (error as? BridgeProvisioningClient.ProvisioningError).map { "HTTP \($0.status)" }
        phase = .failed("Die Verbindung zur Bridge ist fehlgeschlagen.")
    }

    public func cancel() {
        attempt += 1
        waitTask?.cancel()
        waitTask = nil
        guard let open = step, !open.isComplete else { return }
        step = nil
        // A step is on its way: its answer decides in `advance`, and a cancel now would take the login from under it.
        if case .loading = phase { return }
        close(open)
    }

    private func close(_ open: BridgeProvisioningClient.Step) {
        if let id = open.login_id {
            Task { [client] in try? await client.cancel(loginID: id) }
        }
    }

    private func show(_ next: BridgeProvisioningClient.Step) {
        step = next
        switch next.type {
        case "complete":
            phase = .done("\(bridge.network.displayName) ist verbunden. Deine Chats erscheinen gleich im Posteingang.")
        case "display_and_wait" where next.display_and_wait?.type == "qr":
            let display = next.display_and_wait
            phase = .display(kind: display?.type ?? "nothing", data: display?.data ?? "", instructions: next.instructions.map(BridgeText.german))
            waitForNextStep(after: next)
        default:
            phase = .unsupported("Dieser Anmeldeschritt (\(next.type)) wird in Pling nicht unterstützt.")
        }
    }
    private func waitForNextStep(after current: BridgeProvisioningClient.Step) {
        waitTask?.cancel()
        waitTask = Task { [weak self, client, waitRepeatPause] in
            var repeats = 0
            var earlier: Error?
            while !Task.isCancelled {
                do {
                    let next = try await client.submit(step: current, kind: "display_and_wait", values: [:])
                    guard !Task.isCancelled else { return }
                    self?.show(next)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if let earlier, Self.endsProcess(error) {
                        self?.fail(earlier)
                        return
                    }
                    if Self.mayRepeatWait(error), repeats < Self.waitRepeatLimit {
                        repeats += 1
                        earlier = error
                        try? await Task.sleep(for: waitRepeatPause(repeats))
                        continue
                    }
                    self?.fail(error)
                    return
                }
            }
        }
    }

    /// Five repeats with 1, 2, 4, 8 and 15 s between them; a long poll that runs into its own timeout repeats as often.
    static let waitRepeatLimit = 5
    /// The pause before a repeat. A test seam: tests repeat without waiting.
    @ObservationIgnored var waitRepeatPause: @Sendable (Int) -> Duration = { BridgeLoginModel.waitRepeatDelay($0) }
    nonisolated static func waitRepeatDelay(_ repeatNumber: Int) -> Duration {
        .seconds(min(15, 1 << max(0, repeatNumber - 1)))
    }

    /// The bridge no longer has this login process: it ended (failed, cancelled or expired) before the repeat.
    nonisolated static func endsProcess(_ error: Error) -> Bool {
        guard let e = error as? BridgeProvisioningClient.ProvisioningError else { return false }
        return e.status == 404 || e.status == 410
    }

    /// A long poll that ended without an answer: the connection timed out or the proxy closed it. The login process
    /// at the bridge survives that, so asking again continues the same step. A definite refusal is not repeated.
    nonisolated static func mayRepeatWait(_ error: Error) -> Bool {
        if let e = error as? BridgeProvisioningClient.ProvisioningError {
            return e.status == 0 || (500...599).contains(e.status) || e.code == "M_UNKNOWN"
        }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
            && [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost,
                NSURLErrorNotConnectedToInternet, NSURLErrorBadServerResponse].contains(ns.code)
    }

    /// Shown below a QR code or login code: pairing starts the native bridge login, not a web account.
    /// The bridges word their scan instructions in English, so a QR code also gets the German way to the scanner.
    public func displayNote(for kind: String) -> String {
        let name = bridge.network.displayName
        if kind == "qr" {
            return "Die Kachel öffnet die native \(name)-Anmeldung über die Bridge, kein Web-Konto. So scannst du den Code: \(scanPath). Nach dem Bestätigen erscheinen die Chats direkt im Posteingang."
        }
        return "Das ist die native \(name)-Anmeldung über die Bridge, kein Web-Konto."
    }

    /// Where the phone app keeps its scanner for linking another device.
    private var scanPath: String {
        switch bridge.network {
        case .telegram: "Telegram auf dem Handy öffnen › Einstellungen › Geräte › Desktop-Gerät verbinden"
        case .whatsapp: "WhatsApp auf dem Handy öffnen › Einstellungen › Verknüpfte Geräte › Gerät hinzufügen"
        case .signal: "Signal auf dem Handy öffnen › Einstellungen › Verknüpfte Geräte › Neues Gerät verknüpfen"
        case .discord: "Discord auf dem Handy öffnen › Einstellungen › QR-Code scannen"
        default: "\(bridge.network.displayName) auf dem Handy öffnen und den Code mit der Kamera der App scannen"
        }
    }
}
