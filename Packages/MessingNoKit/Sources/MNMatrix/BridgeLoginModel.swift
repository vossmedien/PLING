import Foundation
import MNWeb
import Observation
import WebKit

/// A bridge MessingNo can connect through the homeserver.
public struct BridgeInfo: Identifiable, Hashable, Sendable {
    public let id: String          // provisioning path component, e.g. "whatsapp"
    public let network: Network
    public let hint: String
    /// Fallback before the live probe. The connect sheet asks every bridge's provisioning API and overrides this,
    /// so a prepared bridge that is not running yet shows as inactive and a running one becomes selectable.
    public let isAvailable: Bool
    /// The sites a login of this bridge may start on and read cookies from: it gets their session and no other.
    public var webDomains: [String] = []
    public static let all: [BridgeInfo] = [
        .init(id: "whatsapp", network: .whatsapp, hint: "QR-Code mit WhatsApp scannen (Verknüpfte Geräte) – das startet die native Bridge-Anmeldung, kein Web-Konto.", isAvailable: true),
        .init(id: "signal", network: .signal, hint: "QR-Code mit Signal scannen (Verknüpfte Geräte) – das startet die native Bridge-Anmeldung, kein Web-Konto.", isAvailable: true),
        .init(id: "slack", network: .slack, hint: "Anmeldung im Fenster von slack.com; Pling liest die Anmeldung dort und gibt sie nur an die Bridge.", isAvailable: true,
              webDomains: ["slack.com"]),
        .init(id: "telegram", network: .telegram, hint: "Anmeldung mit Telefonnummer oder QR-Code über die Bridge.", isAvailable: false),
        .init(id: "instagram", network: .instagram, hint: "Anmeldung im Fenster von instagram.com, Passwort als Rückfall.", isAvailable: true,
              webDomains: ["instagram.com"]),
        .init(id: "meta", network: .messenger, hint: "Anmeldung im Fenster von facebook.com oder messenger.com, Passwort als Rückfall.", isAvailable: true,
              webDomains: ["facebook.com", "messenger.com"]),
        .init(id: "twitter", network: .x, hint: "Anmeldung im Fenster von x.com; Pling liest die Anmeldung dort und gibt sie nur an die Bridge. Passwort als Rückfall.", isAvailable: true,
              webDomains: ["x.com", "twitter.com"]),
        .init(id: "reddit", network: .reddit, hint: "Anmeldung mit Reddit-Benutzername und Passwort, ein 2FA-Code folgt als eigener Schritt.", isAvailable: true,
              webDomains: ["reddit.com"]),
        .init(id: "linkedin", network: .linkedin, hint: "Anmeldung im Fenster von linkedin.com; Pling liest die Anmeldung dort und gibt sie nur an die Bridge. Passwort als Rückfall.", isAvailable: true,
              webDomains: ["linkedin.com", "www.linkedin.com"]),
        .init(id: "nextcloudtalk", network: .nextcloudtalk, hint: "Anmeldung über den Browser mit Login Flow v2; Nextcloud gibt der Bridge ein eigenes App-Passwort, nie dein Hauptpasswort.", isAvailable: true),
        .init(id: "discord", network: .discord, hint: "Anmeldung per QR-Code mit der Discord-App; E-Mail oder Telefon und Passwort als zweiter Weg.", isAvailable: false,
              webDomains: ["discord.com"]),
    ]
}

/// Drives one login through a bridge's provisioning API: flow choice, QR/code display, form input, completion.
@MainActor @Observable
public final class BridgeLoginModel {
    public enum Phase: Equatable {
        case loading
        case chooseFlow([BridgeProvisioningClient.Flow])
        case input(prompt: String?, fields: [Field])
        case webLogin(BridgeWebLoginRequest)
        case display(kind: String, data: String, instructions: String?)
        case unsupported(String)
        case done(String)
        case failed(String)
    }

    public struct Field: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let placeholder: String?
        public let help: String?
        public let isRequired: Bool
        public let isSecret: Bool
        public let isPhoneNumber: Bool
        /// Sent when the user leaves the field alone. A select field starts on its first option.
        public let defaultValue: String?
        /// Non-empty for a select field: the only values the bridge accepts.
        public let options: [String]
    }

    public private(set) var phase: Phase = .loading
    public let bridge: BridgeInfo
    /// The login this run re-authenticates. The bridge replaces its credentials in place; nothing is logged out and
    /// no room is left, so the chats of that account stay where they are (docs/MEHRFACHKONTEN.md).
    /// Cleared when the login vanished while the sheet was open (logged out on another device): there is nothing
    /// left to replace, so the run becomes a fresh login instead of a loop of "Login not found".
    public private(set) var reloginLoginID: String?
    /// The bridge's own wording for the last failure, for the details view only. Never shown as the main text.
    public private(set) var errorDetail: String?
    @ObservationIgnored private let client: BridgeProvisioningClient
    @ObservationIgnored private var step: BridgeProvisioningClient.Step?
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    /// Raised by `cancel`: an answer of an earlier attempt finds the user gone and must not bring the login back.
    @ObservationIgnored private var attempt = 0

    /// Flows that hand over a full browser session or need the native app are still not offered.
    /// Cookie flows are supported (see `showCookies`): in the sign-in window, the hand form as the fallback.
    /// Discord's bridge calls its browser flow `token` too (`LoginFlowIDBrowser`), and so does Slack's cookie flow
    /// (`LoginFlowIDAuthToken`, a `cookies` step on slack.com): those two are served. The real token form keeps its
    /// `DEBUG_USERINPUT_token` id and stays unsupported.
    static let unsupportedFlowIDs: Set<String> = ["token", "app", "DEBUG_USERINPUT_token"]

    /// Flows the sign-in window serves, best first. Password flows stay behind them as the fallback.
    /// Discord's browser flow comes before its QR code, which fails on the hCaptcha the app cannot answer itself.
    /// Slack's window flow comes before its e-mail flow, which asks for a code from the mailbox on top.
    private var webFlowOrder: [String] {
        switch bridge.network {
        case .discord: ["token", "machine", "qr"]
        case .slack: ["token", "email"]
        default: ["facebook", "messenger", "instagram"]
        }
    }

    /// Whether this bridge's answer may be offered. See `unsupportedFlowIDs`.
    private func isSupported(_ flow: BridgeProvisioningClient.Flow) -> Bool {
        guard Self.unsupportedFlowIDs.contains(flow.id) else { return true }
        return (bridge.network == .discord || bridge.network == .slack) && flow.id == "token"
    }

    /// mautrix-twitter asks for the four-digit PIN of X Chat here (`LoginStepJuiceboxPIN`); the generic `pin` label is
    /// Messenger's optional one.
    private static let xChatPINStep = "fi.mau.twitter.login.juicebox_pin"

    /// Messenger's login stands before this step, so the bridge's cancel leaves it running.
    private static let historyPINStep = "fi.mau.meta.history_pin"

    public init(bridge: BridgeInfo, client: BridgeProvisioningClient, relogin: BridgeLogin? = nil) {
        self.bridge = bridge
        self.client = client
        self.reloginLoginID = relogin?.loginID
    }

    public func begin() async {
        cancel() // a retry must not leave the previous login waiting at the bridge
        phase = .loading
        errorDetail = nil
        let current = attempt
        do {
            let flows = try await client.flows().filter(isSupported)
            guard current == attempt else { return }
            let order = webFlowOrder
            let rank = { (flow: BridgeProvisioningClient.Flow) in order.firstIndex(of: flow.id) ?? order.count }
            switch flows.count {
            case 0: phase = .unsupported("Für \(bridge.network.displayName) gibt es keine Anmeldung, die Pling unterstützt.")
            case 1: await choose(flows[0])
            default: phase = .chooseFlow(flows.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element))
            }
        } catch {
            if current == attempt { fail(error) }
        }
    }

    public func choose(_ flow: BridgeProvisioningClient.Flow) async {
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

    public func submit(_ values: [String: String]) async {
        // Return and the default button can fire in the same cycle: only the visible step submits once.
        guard let step else { return }
        switch phase {
        case .input, .webLogin: break
        default: return
        }
        phase = .loading
        let kind = step.type == "cookies" ? "cookies" : "user_input"
        // Only the ids of the current step are sent: a later step (phone → code → 2FA) must not
        // receive leftovers from the earlier form, and pasted values keep no stray whitespace.
        let expected = step.type == "cookies"
            ? (step.cookies?.fields ?? []).map { (id: $0.id, isOptional: $0.required == false, fallback: nil as String?) }
            : (step.user_input?.fields ?? []).map { (id: $0.id, isOptional: $0.optional == true, fallback: Self.defaultValue(of: $0)) }
        var payload = expected.isEmpty ? values : [:]
        for field in expected {
            let value = cleaned(values[field.id] ?? "", field: field.id, in: step)
            let sent = value.isEmpty ? field.fallback ?? "" : value
            if !sent.isEmpty || !field.isOptional { payload[field.id] = sent }
        }
        await advance { [client] in try await client.submit(step: step, kind: kind, values: payload) }
    }

    /// Shows the bridge's answer, unless the user left while it was on its way: then the login it opened ends here.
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

    /// One failure in the person's words, with the bridge's own wording kept for the details view.
    private func fail(_ error: Error) {
        let failure = Self.text(for: error)
        errorDetail = failure.detail
        phase = .failed(failure.text)
    }

    #if DEBUG
    /// Lab only: shows a prepared state, so the sheet can be photographed without a bridge or an account. Never
    /// called by the app.
    public func labShow(_ phase: Phase, detail: String? = nil) {
        attempt += 1
        waitTask?.cancel()
        waitTask = nil
        errorDetail = detail
        self.phase = phase
    }

    /// Lab only: the sign-in window of an invented `cookies` step, exactly as a bridge would describe it.
    public static func labRequest(stepJSON: String, domains: [String], service: String,
                                  network: Network) -> BridgeWebLoginRequest? {
        guard let step = try? JSONDecoder().decode(BridgeProvisioningClient.Step.self, from: Data(stepJSON.utf8)) else { return nil }
        return BridgeWebLoginRequest(step: step, domains: domains, service: service, network: network)
    }
    #endif

    /// Leaves the sign-in window for the hand form of the same step.
    public func useManualForm() {
        guard case .webLogin = phase, let step else { return }
        showCookieForm(step)
    }

    /// Slack answers `invalid_auth` to the URL-encoded form the browser shows for its cookies (docs/SPIKE_RESULTS.md, T-04).
    private func cleaned(_ value: String, field id: String, in step: BridgeProvisioningClient.Step) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCookie = step.cookies?.fields.first { $0.id == id }?.sources?.contains { $0.type == "cookie" } == true
        guard bridge.network == .slack, isCookie else { return trimmed }
        return trimmed.removingPercentEncoding ?? trimmed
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
        if open.step_id == Self.historyPINStep {
            Task { [client] in _ = try? await client.submit(step: open, kind: "user_input", values: [:]) }
        } else if let id = open.login_id {
            Task { [client] in try? await client.cancel(loginID: id) }
        }
    }

    private func show(_ next: BridgeProvisioningClient.Step) {
        step = next
        switch next.type {
        case "complete":
            phase = .done("\(bridge.network.displayName) ist verbunden. Deine Chats erscheinen gleich im Posteingang.")
        case "user_input" where next.user_input?.attachments?.isEmpty == false:
            phase = .unsupported("\(bridge.network.displayName) verlangt hier ein Prüfbild, das Pling nicht anzeigen kann. Nimm das Anmeldefenster oder einen anderen Anmeldeweg.")
        case "user_input":
            let fields = (next.user_input?.fields ?? []).map {
                Field(id: $0.id,
                      label: next.step_id == Self.xChatPINStep ? "X-Chat-PIN (4 Ziffern)" : Self.userInputLabel($0),
                      placeholder: Self.userInputPlaceholder($0),
                      help: $0.description,
                      isRequired: $0.optional != true,
                      isSecret: $0.type == "password" || $0.type == "2fa_code",
                      isPhoneNumber: Self.isPhoneNumber($0),
                      defaultValue: Self.defaultValue(of: $0),
                      options: $0.options ?? [])
            }
            phase = .input(prompt: Self.userInputPrompt(next), fields: fields)
        case "cookies":
            showCookies(next)
        case "display_and_wait":
            let display = next.display_and_wait
            phase = .display(kind: display?.type ?? "nothing", data: display?.data ?? "", instructions: next.instructions.map(BridgeText.german))
            waitForNextStep(after: next)
        default:
            phase = .unsupported("Dieser Anmeldeschritt (\(next.type)) wird in Pling nicht unterstützt.")
        }
    }

    /// Cookies from the bridge's own web page go through the sign-in window, and so does a step whose values only the
    /// bridge's script produces (Reddit's reCAPTCHA): the window shows the step's page, the person acts there, and the
    /// script runs once they continue. Steps a person can fill in stay with the hand form. Steps whose script would not
    /// be enough end with a hint, as the protocol asks of a client that cannot serve them.
    private func showCookies(_ next: BridgeProvisioningClient.Step) {
        if let request = BridgeWebLoginRequest(step: next, domains: bridge.webDomains,
                                               service: bridge.network.displayName, network: bridge.network) {
            phase = .webLogin(request)
        } else if !bridge.webDomains.isEmpty, let cookies = next.cookies,
                  BridgeWebLoginRequest.namesForeignSite(cookies, domains: bridge.webDomains) {
            phase = .unsupported("Die Bridge verlangt hier die Sitzung einer Seite außerhalb von \(bridge.network.displayName). Pling übernimmt sie nicht.")
        } else if bridge.network != .slack, Self.needsBrowserScript(next) {
            phase = .unsupported("\(bridge.network.displayName) verlangt hier einen Browser-Schritt, den Pling nicht ausführen kann. Versuche einen anderen Anmeldeweg.")
        } else {
            showCookieForm(next)
        }
    }

    /// The person stops the step in the window: the bridge ends the login, and the sheet offers a new attempt.
    public func abort() {
        guard case .webLogin = phase else { return }
        cancel()
        errorDetail = nil
        phase = .failed("Abgebrochen. Du kannst es erneut versuchen.")
    }

    private func showCookieForm(_ next: BridgeProvisioningClient.Step) {
        let url = next.cookies?.url ?? ""
        let host = URL(string: url)?.host() ?? "der Web-App"
        let fields = (next.cookies?.fields ?? []).map { field in
            Field(id: field.id,
                  label: Self.cookieLabel(field, network: bridge.network),
                  placeholder: Self.cookiePlaceholder(field, network: bridge.network),
                  help: Self.cookieHelp(field, host: host),
                  isRequired: field.required ?? true,
                  isSecret: Self.isSecretCookie(field),
                  isPhoneNumber: false,
                  defaultValue: nil,
                  options: [])
        }
        // The mautrix cookie steps describe their chat command (paste JSON or a cURL command from the developer tools),
        // not this form with one field per value; the German steps below replace that text.
        let instructions = next.instructions.flatMap { text in
            text.contains("JSON") || text.contains("cURL") ? nil : BridgeText.german(text)
        }
        phase = .input(prompt: Self.cookiePrompt(instructions: instructions, url: url, host: host), fields: fields)
    }

    private static func needsBrowserScript(_ step: BridgeProvisioningClient.Step) -> Bool {
        guard let cookies = step.cookies else { return false }
        return cookies.js_required == true || cookies.hidden == true
            || cookies.fields.contains { $0.required != false && readableSource(of: $0) == nil }
    }

    /// The bridge long-polls until the phone confirms (QR scanned) or the code expires and a new one is issued.
    /// A client timeout or a dropped long poll is not a failed login: the bridge keeps the login process alive, so the
    /// wait is repeated instead of cancelling it at the bridge (`context canceled`). Only an answer that says the
    /// process is over ends it. The repeats wait longer each time and stop after `waitRepeatLimit`, so a bridge that
    /// answers every request at once with an error is not asked in a tight loop. When a repeat finds the process gone
    /// (404/410), the bridge ended it with the earlier failure, and that failure is the one the person reads.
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

    // MARK: - Flow wording

    /// The bridges name their flows after the API behind them; a person chooses by what happens next.
    public func title(of flow: BridgeProvisioningClient.Flow) -> String {
        switch flow.id {
        case "facebook": "Im Anmeldefenster von facebook.com"
        case "messenger": "Im Anmeldefenster von messenger.com"
        case "instagram": "Im Anmeldefenster von instagram.com"
        case "token" where bridge.network == .discord: "Im Anmeldefenster von discord.com (empfohlen)"
        case "token" where bridge.network == .slack: "Im Anmeldefenster von slack.com (empfohlen)"
        case "email" where bridge.network == .slack: "Mit E-Mail und Code von Slack"
        case "cookies" where cookieWindowDomain != nil: "Im Anmeldefenster von \(cookieWindowDomain ?? "")"
        case "cookies": "Mit Cookies aus deinem Browser"
        case "password": "Mit Benutzername und Passwort"
        case "qr" where bridge.network == .discord: "QR-Code mit der Discord-App"
        case "machine": "Mit E-Mail oder Telefon und Passwort"
        case "android", "messenger-lite": "Mit Passwort"
        case "instagram-password", "messenger-lite-android": "Mit Passwort, zweiter Weg"
        default: flow.name ?? flow.id
        }
    }

    /// The site whose sign-in window serves this bridge's `cookies` flow.
    private var cookieWindowDomain: String? {
        bridge.webDomains.first
    }

    public func detail(of flow: BridgeProvisioningClient.Flow) -> String? {
        switch flow.id {
        case "facebook", "instagram":
            "Empfohlen. Du meldest dich wie im Browser an, die Sitzung geht nur an die Bridge."
        case "cookies" where cookieWindowDomain != nil:
            "Empfohlen. Du meldest dich wie im Browser an; Pling liest die Anmeldung im Fenster und gibt sie nur an die Bridge."
        case "messenger":
            "Für Konten ohne Facebook-Profil. Die Sitzung geht nur an die Bridge."
        case "token" where bridge.network == .discord:
            "Empfohlen. Du meldest dich in einem echten discord.com-Fenster an und löst eine Prüfung dort selbst; das Ergebnis geht nur an die Bridge."
        case "token" where bridge.network == .slack:
            "Empfohlen. Du meldest dich in einem echten slack.com-Fenster mit E-Mail an und löst eine Prüfung dort selbst; Pling liest danach nur Token und Sitzungs-Cookie und gibt sie nur an die Bridge. Anmeldung über Google, Apple oder SSO geht im Fenster nicht."
        case "email" where bridge.network == .slack:
            "Falls das Fenster nicht klappt. Slack schickt dir einen Code per E-Mail; eine Prüfung löst du im Fenster."
        case "android", "instagram-password", "messenger-lite", "messenger-lite-android":
            "Falls das Fenster nicht klappt. Die Bridge meldet sich mit deinen Daten an."
        case "qr" where bridge.network == .discord:
            "Nur wenn die Discord-App bereitsteht. Discord kann hier eine Prüfung verlangen, die die App nicht löst; dann nimm das Anmeldefenster."
        case "machine":
            "Für Konten ohne Discord-App. Verlangt Discord ein Captcha, öffnet sich dafür das Anmeldefenster."
        default:
            flow.description
        }
    }

    // MARK: - Field wording

    /// German labels for the input ids the bridges use; unknown ids fall back to the bridge's name, then the id.
    private static let knownInputLabels: [String: String] = [
        "phone_number": "Telefonnummer (mit Ländervorwahl)",
        "phone": "Telefonnummer (mit Ländervorwahl)",
        "code": "Code",
        "email": "E-Mail",
        "username": "Benutzername",
        "username_or_phone": "E-Mail oder Telefonnummer",
        "identifier": "Benutzername, E-Mail oder Telefon",
        "password": "Passwort",
        "2fa_code": "Zwei-Faktor-Code",
        "pin": "PIN des sicheren Speichers (optional)",
    ]

    /// Readable labels for the ids Slack's web client values go by. Only Slack uses them: `auth_token` is a plain
    /// cookie name at X, and a token hint would send the user to the wrong place.
    private static let knownCookieLabels: [String: String] = [
        "d": "Cookie „d“ (Sitzungs-Cookie, beginnt mit xoxd-)",
        "xoxd": "Cookie „d“ (Sitzungs-Cookie, beginnt mit xoxd-)",
        "cookie_token": "Cookie „d“ (Sitzungs-Cookie, beginnt mit xoxd-)",
        "xoxc": "Token (beginnt mit xoxc-)",
        "auth_token": "Token (beginnt mit xoxc-)",
        "xoxp": "Token (beginnt mit xoxp-)",
    ]

    private static func userInputLabel(_ field: BridgeProvisioningClient.Step.UserInput.Field) -> String {
        knownInputLabels[field.id] ?? field.type.flatMap { knownInputLabels[$0] } ?? field.name ?? field.id
    }

    private static func defaultValue(of field: BridgeProvisioningClient.Step.UserInput.Field) -> String? {
        field.default_value ?? field.options?.first
    }

    /// Messenger asks for this after the login itself: an empty field finishes the login, the bridge says so in English.
    private static func userInputPrompt(_ step: BridgeProvisioningClient.Step) -> String? {
        guard step.step_id == historyPINStep, step.instructions?.hasPrefix("Enter your Messenger") == true else {
            return step.instructions.map(BridgeText.german)
        }
        return "Mit der PIN deines sicheren Speichers stellt die Bridge verschlüsselte Chats wieder her. Lässt du das Feld leer, geht es ohne alten Verlauf weiter."
    }

    private static func isPhoneNumber(_ field: BridgeProvisioningClient.Step.UserInput.Field) -> Bool {
        field.type == "phone_number" || field.id == "phone_number" || field.id == "phone"
    }

    private static func userInputPlaceholder(_ field: BridgeProvisioningClient.Step.UserInput.Field) -> String? {
        if isPhoneNumber(field) { return "+49 170 1234567" }
        return field.id == "code" || field.type == "2fa_code" ? "123456" : nil
    }

    private static func cookieLabel(_ field: BridgeProvisioningClient.Step.CookieField, network: Network) -> String {
        if network == .slack, let known = knownCookieLabels[field.id] { return known }
        guard let source = readableSource(of: field), let name = source.name else { return field.id }
        return source.type == "cookie" ? "Cookie „\(name)“" : "Wert „\(name)“"
    }

    private static func cookiePlaceholder(_ field: BridgeProvisioningClient.Step.CookieField, network: Network) -> String {
        guard network == .slack, field.id == "auth_token" || field.id.hasPrefix("xox") else { return "Wert einfügen" }
        return "xox…"
    }

    /// Session cookies that grant access to the account, not just a preference. They are masked in the form and
    /// stay out of any logging; the value still goes only to the bridge.
    private static let secretCookieNames: Set<String> = ["auth_token", "ct0", "cookie_header"]

    /// A whole `Cookie` request header (LinkedIn) carries every session cookie at once.
    private static func isSecretCookie(_ field: BridgeProvisioningClient.Step.CookieField) -> Bool {
        let names = [field.id] + (field.sources ?? []).compactMap(\.name)
        return names.contains { secretCookieNames.contains($0) }
            || (field.sources ?? []).contains { $0.type == "request_header" && $0.name?.lowercased() == "cookie" }
    }

    /// `special` sources are recipes for the bridge's own browser helper and tell a person nothing.
    private static func readableSource(of field: BridgeProvisioningClient.Step.CookieField) -> BridgeProvisioningClient.Step.CookieField.Source? {
        field.sources?.first { $0.type != "special" && $0.name != nil }
    }

    /// Where the value lives in the browser, derived from the field's declared source.
    private static func cookieHelp(_ field: BridgeProvisioningClient.Step.CookieField, host: String) -> String {
        let tools = "Entwicklerwerkzeuge (am Mac ⌥⌘I)"
        guard let source = readableSource(of: field), let name = source.name else {
            return "Aus \(host): \(tools) › Application oder Network."
        }
        switch source.type {
        case "cookie":
            return "Cookie „\(name)“ von \(host): \(tools) › Application › Cookies › \(host), Spalte „Value“."
        case "local_storage":
            return "Eintrag „\(name)“ von \(host): \(tools) › Application › Local Storage › \(host)."
        case "query":
            return "Token „\(name)“ von \(host): \(tools) › Network › eine Anfrage an \(host) öffnen › Query-Parameter „\(name)“."
        case "header", "request_header":
            return "Wert „\(name)“ aus dem Header einer Anfrage an \(host): \(tools) › Network."
        case "request_body":
            return "Wert „\(name)“ aus dem Inhalt einer Anfrage an \(host): \(tools) › Network › Payload."
        default:
            return "Aus \(host): \(tools) › Application oder Network."
        }
    }

    private static func cookiePrompt(instructions: String?, url: String, host: String) -> String {
        let target = url.isEmpty ? host : url
        let steps = """
        So findest du die Werte: \(target) im Browser öffnen und dort anmelden, dann die Entwicklerwerkzeuge (am Mac ⌥⌘I). Der Fundort steht unter jedem Feld.
        Die Werte gehen direkt an die Bridge auf deinem Server; Pling speichert sie nicht.
        """
        return [instructions, steps].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// What a person reads for a failure, and the bridge's own wording for the details view. One German sentence with
    /// the next step; the raw code and message never stand alone in the main text.
    struct FailureText: Equatable, Sendable {
        let text: String
        let detail: String?
    }

    nonisolated static func describe(_ error: Error) -> String { text(for: error).text }

    nonisolated static func text(for error: Error) -> FailureText {
        if let e = error as? BridgeProvisioningClient.ProvisioningError { return text(for: e) }
        let ns = error as NSError
        let detail = ns.domain == NSURLErrorDomain ? "URLError \(ns.code): \(ns.localizedDescription)" : ns.localizedDescription
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut:
                return FailureText(text: "Die Bridge hat zu lange nicht geantwortet. Versuche es erneut; deine Chats bleiben erhalten.", detail: detail)
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost:
                return FailureText(text: "Keine Verbindung zum Server. Prüfe deine Verbindung und versuche es erneut.", detail: detail)
            default:
                break
            }
        }
        return FailureText(text: "Verbindung zur Bridge fehlgeschlagen. Versuche es erneut.", detail: detail)
    }

    /// The known answers of mautrix-go's provisioning API and of the services behind it, each with what to do next.
    nonisolated static func text(for e: BridgeProvisioningClient.ProvisioningError) -> FailureText {
        let code = (e.code ?? "").uppercased()
        let message = e.message ?? ""
        let lower = message.lowercased()
        let detailOrNil = "\(e.code ?? "HTTP \(e.status)")\(e.message.map { ": \($0)" } ?? "")"
        func answer(_ text: String) -> FailureText { FailureText(text: text, detail: detailOrNil) }

        switch code {
        case "FI.MAU.BRIDGE.TOO_MANY_LOGINS":
            return answer("Für diesen Dienst sind bereits alle erlaubten Konten verbunden. Entferne zuerst ein Konto oder lasse die Grenze auf dem Server erhöhen.")
        case "FI.MAU.BRIDGE.LOGIN_TIMED_OUT", "FI.MAU.BRIDGE.LOGIN_ALREADY_FINISHED":
            return answer("Die Anmeldung ist abgelaufen. Tippe auf „Erneut versuchen“ und melde dich noch einmal an.")
        case "FI.MAU.BRIDGE.LOGIN_CANCELLED":
            return answer("Die Anmeldung wurde beendet. Tippe auf „Erneut versuchen“ und melde dich noch einmal an.")
        default:
            break
        }
        if code.contains("CAPTCHA") || lower.contains("captcha") {
            return answer("Der Dienst verlangt eine Prüfung im Browser. Nutze das Anmeldefenster, löse die Prüfung dort und bestätige danach; Pling löst nichts selbst und sendet nur das Ergebnis an die Bridge.")
        }
        if (lower.contains("qr") || lower.contains("code")) && (lower.contains("expired") || lower.contains("timeout") || lower.contains("abgelaufen")) {
            return answer("Der Code ist abgelaufen. Tippe auf „Erneut versuchen“, um einen neuen zu bekommen; deine Chats bleiben erhalten.")
        }
        // mautrix-go answers 500 `M_UNKNOWN` for a failed login step; that is not a server defect but a login that
        // has to be started again, so the next step wins over the status text.
        if code == "M_UNKNOWN" {
            return answer("Die Bridge konnte die Anmeldung nicht abschließen. Tippe auf „Erneut versuchen“ und melde dich noch einmal an; deine Chats bleiben dabei erhalten.")
        }
        switch e.status {
        case 401:
            return answer("Keine Berechtigung für diese Bridge.")
        case 403:
            if e.code == nil || code == "M_FORBIDDEN" || message.isEmpty {
                return answer("Keine Berechtigung für diese Bridge.")
            }
            // A service's own refusal (a suspended account, say): the German lead stays, the reason is one click away.
            return answer("Der Dienst hat die Anmeldung abgelehnt. Prüfe das Konto beim Dienst; die genaue Begründung steht unter „Details“.")
        case 404:
            return answer("Diese Anmeldung kennt die Bridge nicht mehr. Verbinde den Dienst neu; deine Chats bleiben erhalten.")
        case 410:
            return answer("Die Anmeldung ist abgelaufen. Tippe auf „Erneut versuchen“ und melde dich noch einmal an.")
        case 429:
            return answer("Zu viele Versuche in kurzer Zeit. Warte eine Minute und versuche es dann erneut.")
        case 500...599:
            return answer("Die Bridge hatte einen internen Fehler. Versuche es in einem Moment erneut; deine Chats bleiben erhalten.")
        default:
            break
        }
        if code == "M_UNKNOWN" || message.isEmpty {
            return answer("Die Bridge konnte die Anmeldung nicht abschließen. Tippe auf „Erneut versuchen“ und melde dich noch einmal an; deine Chats bleiben dabei erhalten.")
        }
        return answer("Die Bridge hat die Anmeldung abgelehnt. Versuche es erneut; die genaue Begründung steht unter „Details“.")
    }
}

// MARK: - Sign-in window

/// What the sign-in window needs for one `cookies` step of the bridge. It names the cookies and request headers and
/// never holds one read from the window; `nil` when the step needs more than a web page, its cookie store and the
/// headers the page sends.
///
/// Request headers (mautrix `request_header`) are served two ways. `Cookie` and `User-Agent` are added by the browser
/// itself, so the window derives them for the page it shows: the store's cookies for that address and its own agent.
/// Every other header (LinkedIn's `X-LI-Track` and `X-LI-Page-Instance`, Reddit's `X-Reddit-Client-Version`) is set by
/// the page's own script; the window notes it as the page sends it, only for the declared names and addresses.
///
/// A step whose values come from the bridge's own JavaScript (Reddit's reCAPTCHA token) is served too: `script` is
/// then set, the window shows the step's page so the person can solve the check, and the bridge's snippet runs only
/// when they continue. Nothing here solves a captcha, and nothing runs before the person acts.
public struct BridgeWebLoginRequest: Identifiable, Equatable, Sendable {
    public struct Wanted: Equatable, Sendable {
        public let fieldID: String
        public let cookie: String
        public let domain: String
        public let isRequired: Bool
    }

    /// A request header the bridge wants, as `request_header` names it.
    public struct WantedHeader: Equatable, Sendable {
        public let fieldID: String
        /// Lowercased; HTTP header names do not depend on case.
        public let header: String
        /// The bridge's `request_url_regex`: only a request to a matching address counts.
        public let urlPattern: String?
        public let isRequired: Bool

        /// Headers the browser adds itself; no page script sees or sets them. `Sec-` headers (client hints such as
        /// LinkedIn's optional `Sec-Ch-Ua`) are forbidden to scripts, and WebKit does not send client hints at all.
        var isAddedByBrowser: Bool { header == "cookie" || header == "user-agent" || header.hasPrefix("sec-") }
    }

    /// A field the bridge's script must return, such as `recaptcha_token`.
    public struct ScriptValue: Equatable, Sendable {
        public let fieldID: String
        public let isRequired: Bool
    }

    /// The bridge's `extract_js` for this step: an expression that resolves to an object of field values.
    public struct Script: Equatable, Sendable {
        public let javascript: String
        public let wanted: [ScriptValue]
        /// The step's field is Reddit's reCAPTCHA: the person has to solve a check in the window first.
        public let needsPerson: Bool
        /// The script waits on its own until the signed-in page holds the value (Slack's `localConfig_v2`), and the
        /// step's other values are cookies of the store. It runs on every page the window finishes loading, without
        /// a confirmation: it reads, it answers nothing, and the person signs in and solves any check first.
        public var runsByItself = false
        /// The script shows the check itself (Slack's reCAPTCHA): "Weiter" comes first, the check after it.
        public var showsCheckItself = false

        init(javascript: String, wanted: [ScriptValue], needsPerson: Bool, showsCheckItself: Bool = false) {
            self.javascript = javascript
            self.wanted = wanted
            self.needsPerson = needsPerson
            self.showsCheckItself = showsCheckItself
        }

        func prompt(service: String) -> String {
            if showsCheckItself {
                return """
                \(service) prüft diese Anmeldung. Tippe auf „Weiter“: Das Fenster zeigt dann die Prüfung von \(service), löse sie dort, danach geht es von selbst weiter. Pling löst nichts selbst; das Ergebnis geht nur an die Bridge auf deinem Server.
                """
            }
            if runsByItself {
                return """
                Melde dich im Fenster bei \(service) mit E-Mail und Passwort oder Code an und löse eine Prüfung dort selbst, danach geht es von selbst weiter. Eine Anmeldung über Google, Apple oder die Firmen-Anmeldung (SSO) führt aus dem Fenster und geht hier nicht. Pling liest nur, was die Bridge verlangt; die Anmeldung geht nur an die Bridge auf deinem Server, Pling speichert sie nicht.
                """
            }
            if needsPerson {
                return """
                \(service) prüft diese Anmeldung. Melde dich im Fenster an; falls die Seite eine Prüfung zeigt, löse sie dort, bestätige unten und tippe dann auf „Weiter“. Pling führt nur das Prüfskript der Bridge aus, löst nichts selbst und sendet nur, was die Seite liefert. Das Ergebnis geht nur an die Bridge auf deinem Server.
                """
            }
            return """
            Die Bridge liest für diesen Schritt einen Wert aus der Seite. Tippe auf „Weiter“, sobald die Seite bereit ist. Pling führt dafür nur das Skript der Bridge aus; das Ergebnis geht nur an die Bridge auf deinem Server.
            """
        }
    }

    public let id: String
    public let url: URL
    public let userAgent: String?
    public let prompt: String
    public let wanted: [Wanted]
    /// Fields that come from request headers. A field with a cookie source is read from the store instead.
    public let headers: [WantedHeader]
    /// The fields' `pattern`s by field id: a value that does not match is not taken, as the protocol asks of a client.
    private let valuePatterns: [String: String]
    /// Set for a step whose values the bridge's script extracts from its own page.
    public let script: Script?
    private let urlPattern: String
    /// The sites of this bridge: the window stays on them, whatever the page links to.
    private let domains: [String]
    /// Slack's browser stores its `d` cookie URL-encoded; the bridge's pattern and Slack want it decoded
    /// (docs/SPIKE_RESULTS.md, T-04). Every other bridge takes its cookies exactly as stored.
    private let decodesCookies: Bool
    fileprivate let startCookies: [HTTPCookieBox]

    /// `domains` are the sites of the bridge: a step that names anything else gets no window, because the bridge would
    /// receive that site's session. `network` decides the one step whose bridge calls its extra values `special`: at
    /// Discord the person has to sign in — and may face an hCaptcha — before the token can be read from the page.
    init?(step: BridgeProvisioningClient.Step, domains: [String], service: String,
          network: Network? = nil) {
        guard let cookies = step.cookies,
              let url = cookies.url.flatMap(URL.init(string:)), Self.mayOpen(url), url.host() != nil,
              !Self.namesForeignSite(cookies, domains: domains)
        else { return nil }
        self.id = "\(step.login_id ?? "")/\(step.step_id ?? "")"
        self.url = url
        self.userAgent = cookies.user_agent.flatMap { $0.isEmpty ? nil : $0 }
        self.startCookies = (cookies.initial_cookies ?? []).map(HTTPCookieBox.init)
        self.domains = domains
        self.decodesCookies = network == .slack
        // A header whose address pattern does not compile here could never be recognised: it counts as not served.
        let headers = cookies.fields.compactMap(Self.header(of:)).filter { header in
            header.urlPattern.map { (try? NSRegularExpression(pattern: $0)) != nil } ?? true
        }
        self.headers = headers
        // A value pattern written for Go's regexp that does not compile here checks nothing, as without a pattern.
        self.valuePatterns = Dictionary(cookies.fields.compactMap { field in
            field.pattern.flatMap { $0.isEmpty || (try? NSRegularExpression(pattern: $0)) == nil ? nil : (field.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        if let script = Self.script(of: cookies, network: network) {
            // A script that runs by itself shares the step with cookies of the store (Slack's `d`).
            var wanted: [Wanted] = []
            if script.runsByItself, let host = url.host()?.lowercased() {
                for field in cookies.fields {
                    guard let source = field.sources?.first(where: { $0.type == "cookie" }), let name = source.name else { continue }
                    let domain = String((source.cookie_domain ?? host).lowercased().drop { $0 == "." })
                    wanted.append(Wanted(fieldID: field.id, cookie: name, domain: domain, isRequired: field.required ?? true))
                }
            }
            self.script = script
            self.wanted = wanted
            self.urlPattern = ""
            self.prompt = script.prompt(service: service)
            return
        }
        // Without `wait_for_url_pattern` (X's cookie step) the window ends once every value is there and stays the
        // same for one more look; with it, only on the bridge's final page (mautrix-go, `LoginCookiesParams`).
        let pattern = cookies.wait_for_url_pattern ?? ""
        guard cookies.js_required != true, cookies.hidden != true,
              pattern.isEmpty || (try? NSRegularExpression(pattern: pattern)) != nil, let host = url.host()?.lowercased()
        else { return nil }
        var wanted: [Wanted] = []
        for field in cookies.fields {
            if let source = field.sources?.first(where: { $0.type == "cookie" }), let name = source.name {
                let domain = String((source.cookie_domain ?? host).lowercased().drop { $0 == "." })
                wanted.append(Wanted(fieldID: field.id, cookie: name, domain: domain, isRequired: field.required ?? true))
            } else if !headers.contains(where: { $0.fieldID == field.id }), field.required ?? true {
                return nil // a required value only the bridge's own helper knows how to get
            }
        }
        guard !wanted.isEmpty || headers.contains(where: \.isRequired) else { return nil }
        self.script = nil
        self.urlPattern = pattern
        self.wanted = wanted
        self.prompt = """
        Melde dich im Fenster bei \(host) an und schließe Bestätigungen dort ab, danach geht es von selbst weiter.
        Die Sitzung geht nur an die Bridge auf deinem Server, Pling speichert sie nicht.
        """
    }

    /// A step the bridge's script can fill on its own page, or `nil` when a cookie or local-storage value is also
    /// needed: those come from the store, and a step that needs both is not served by this window. Slack's token step
    /// is the one exception (`slackTokenScript`): its script reads the token, the store holds its cookie.
    private static func script(of cookies: BridgeProvisioningClient.Step.Cookies, network: Network?) -> Script? {
        if let slack = slackTokenScript(of: cookies, network: network) { return slack }
        guard let js = cookies.extract_js, !js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !cookies.fields.isEmpty,
              cookies.fields.allSatisfy({ field in
                  !(field.sources ?? []).contains { $0.type == "cookie" || $0.type == "local_storage" }
              }),
              // LinkedIn sends a snippet for its user agent alone; its required values all come from request headers,
              // so its step is a window that reads headers, not one that waits for a script.
              cookies.fields.contains(where: { field in
                  (field.required ?? true) && header(of: field) == nil
              })
        else { return nil }
        // A `special` source is a recipe for the bridge's own helper. A captcha is the one that needs the person.
        // Slack's own check (`login-email-captcha.js`) appears only once its script runs: the person continues first
        // and solves the check the script shows; a confirmation before it would ask for something not yet visible.
        let showsCheckItself = network == .slack
        let needsCaptcha = !showsCheckItself && cookies.fields.contains { field in
            (field.sources ?? []).contains { $0.type == "special" && $0.name?.lowercased().contains("captcha") == true }
        }
        // Discord's own flow reads the token out of a signed-in discord.com page: the person signs in there and may
        // have to solve an hCaptcha, so nothing runs before they say they are done.
        let needsSignIn = network == .discord && cookies.fields.contains { field in
            (field.sources ?? []).contains { $0.type == "special" }
        }
        return Script(javascript: js,
                      wanted: cookies.fields.map { ScriptValue(fieldID: $0.id, isRequired: $0.required ?? true) },
                      needsPerson: needsCaptcha || needsSignIn, showsCheckItself: showsCheckItself)
    }

    /// mautrix-slack's `token` step (`login-cookie.go`, `slackTokenCookiesParams`): `auth_token` comes from the bridge's
    /// script, which waits until the signed-in page keeps a token in `localStorage.localConfig_v2`, and `cookie_token`
    /// is the cookie `d` of slack.com. Every other field must be a cookie; anything else is not this step.
    private static func slackTokenScript(of cookies: BridgeProvisioningClient.Step.Cookies, network: Network?) -> Script? {
        guard network == .slack, let js = cookies.extract_js, !js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let fromStore = { (field: BridgeProvisioningClient.Step.CookieField) in
            (field.sources ?? []).contains { $0.type == "cookie" && $0.name?.isEmpty == false }
        }
        let byScript = cookies.fields.filter { !fromStore($0) }
        guard byScript.count == 1, let token = byScript.first, token.id == "auth_token",
              (token.sources ?? []).contains(where: { $0.type == "special" }),
              cookies.fields.contains(where: fromStore)
        else { return nil }
        var script = Script(javascript: js, wanted: [ScriptValue(fieldID: token.id, isRequired: token.required ?? true)],
                            needsPerson: false)
        script.runsByItself = true
        return script
    }

    /// The field's first `request_header` source, unless a cookie source serves it from the store.
    private static func header(of field: BridgeProvisioningClient.Step.CookieField) -> WantedHeader? {
        let sources = field.sources ?? []
        guard !sources.contains(where: { $0.type == "cookie" }),
              let source = sources.first(where: { $0.type == "request_header" && $0.name?.isEmpty == false }),
              let name = source.name
        else { return nil }
        let urlPattern = source.request_url_regex.flatMap { $0.isEmpty ? nil : $0 }
        return WantedHeader(fieldID: field.id, header: name.lowercased(), urlPattern: urlPattern, isRequired: field.required ?? true)
    }

    /// Whether the window finishes on a page the bridge named. Without one it finishes once the values stay put.
    public var waitsForFinalPage: Bool { !urlPattern.isEmpty }

    /// The page script that notes the declared headers needs to run only for headers a page sets itself.
    var tappedHeaders: [String] {
        Array(Set(headers.filter { !$0.isAddedByBrowser }.map(\.header))).sorted()
    }

    /// The field a header the page sent fills, or `nil` when the name, address or value is not what the bridge asked
    /// for. Only declared names count, so nothing else the page sends is kept.
    func field(forHeader name: String, value: String, url: URL) -> String? {
        let name = name.lowercased()
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return headers.first { item in
            item.header == name && !item.isAddedByBrowser && Self.matches(item.urlPattern, url.absoluteString)
                && accepts(trimmed, field: item.fieldID)
        }?.fieldID
    }

    private func accepts(_ value: String, field id: String) -> Bool {
        Self.matches(valuePatterns[id], value)
    }

    /// Go's `regexp.MatchString`, the bridges' own check: a match anywhere, and no pattern accepts everything.
    private static func matches(_ pattern: String?, _ text: String) -> Bool {
        guard let pattern, !pattern.isEmpty else { return true }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The window opens the bridge's page and follows that page's redirects, over https only.
    static func mayOpen(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http" && isTestSite(url.host() ?? "")
    }

    /// Whether the window may show this address in its own frame: the bridge's sites only, whatever the page links to.
    func mayShow(_ url: URL) -> Bool {
        guard Self.mayOpen(url), let host = url.host()?.lowercased() else { return false }
        return Self.isTestSite(host) || domains.contains { Self.domain(host, isCoveredBy: $0) }
    }

    /// Whether a subframe may load this address. A script step needs Reddit's captcha, which runs in an iframe of
    /// Google's reCAPTCHA service; every other frame stays on the bridge's sites. A cookie step keeps its subframes
    /// as before: they can set no cookie for the bridge's domain, and the values still come from the store by name.
    /// Slack's step that reads by itself counts as a cookie step here: its script runs in the main frame alone, which
    /// stays on slack.com, and no subframe reaches that page's local storage or its HttpOnly `d`.
    func mayLoadInFrame(_ url: URL) -> Bool {
        if mayShow(url) { return true }
        guard Self.mayOpen(url), let host = url.host()?.lowercased() else { return false }
        guard let script, !script.runsByItself else { return true }
        return Self.captchaHosts.contains { Self.domain(host, isCoveredBy: $0) }
    }

    /// The window's policy for one navigation, whichever frame asks: `about:`, the bridge's own sites in the main
    /// frame, and — in a subframe of a script step — the captcha's hosts. The delegate only forwards this decision,
    /// so the rule holds for redirects, links and popups alike.
    func decide(_ url: URL?, isMainFrame: Bool) -> WKNavigationActionPolicy {
        guard let url else { return .cancel }
        if url.scheme == "about" { return .allow }
        let allowed = isMainFrame ? mayShow(url) : mayLoadInFrame(url)
        return allowed ? .allow : .cancel
    }

    /// The hosts a captcha loads its check from: Reddit's reCAPTCHA (`www.google.com/recaptcha/enterprise.js`, its
    /// anchor iframe and the assets of `www.gstatic.com`) and Discord's hCaptcha (`js.hcaptcha.com`, its challenge
    /// iframe and assets). This list is for frames only: no cookie of these sites is ever read or sent, so it stays
    /// out of `BridgeInfo.webDomains`.
    static let captchaHosts = ["google.com", "gstatic.com", "recaptcha.net", "hcaptcha.com", "hcaptcha.net"]

    /// Whether the step names a page or cookies outside `domains`. Neither the window nor the hand form serve such a step.
    static func namesForeignSite(_ cookies: BridgeProvisioningClient.Step.Cookies, domains: [String]) -> Bool {
        let page = cookies.url.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0.host() : nil }
        let named = [page].compactMap { $0 } + cookies.fields.flatMap { ($0.sources ?? []).compactMap(\.cookie_domain) }
            + (cookies.initial_cookies ?? []).map(\.domain)
        return !named.allSatisfy { name in isTestSite(name) || domains.contains { domain(name, isCoveredBy: $0) } }
    }

    /// Whether a plain-HTTP page on this machine counts as a test site. Only the test suite switches this on: it drives
    /// the real window against an invented page on loopback. A released app keeps it off, so a bridge answer can never
    /// point the window at a plain-HTTP address — in a debug build either, unless the tests asked for it.
    public nonisolated(unsafe) static var allowsPlainHTTPTestSites: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    /// The invented login page of the tests: loopback over HTTP, and only with the switch above.
    private static func isTestSite(_ host: String) -> Bool {
        allowsPlainHTTPTestSites && ["127.0.0.1", "localhost", "::1"].contains(host.lowercased())
    }

    /// The values of all wanted cookies the store holds. HttpOnly cookies count: this is the store, not `document.cookie`.
    public func values(from stored: [HTTPCookie], now: Date = Date()) -> [String: String] {
        values(from: stored, captured: [:], page: nil, userAgent: nil, now: now)
    }

    /// Every wanted value the window holds: cookies from the store, headers the page sent (`captured`, by field id),
    /// and the two the browser adds, derived for the page the window shows: `Cookie` from the store for that address,
    /// `User-Agent` from the window's own agent. A value that misses its field's pattern is left out.
    func values(from stored: [HTTPCookie], captured: [String: String], page: URL?, userAgent: String?,
                now: Date = Date()) -> [String: String] {
        var values: [String: String] = [:]
        for item in wanted {
            let hit = stored.first {
                $0.name == item.cookie && !$0.value.isEmpty && ($0.expiresDate ?? now) >= now && Self.domain($0.domain, isCoveredBy: item.domain)
            }
            if let hit { values[item.fieldID] = decodesCookies ? hit.value.removingPercentEncoding ?? hit.value : hit.value }
        }
        for item in headers where values[item.fieldID] == nil {
            let value: String?
            switch item.header {
            case "cookie":
                value = page.flatMap { Self.matches(item.urlPattern, $0.absoluteString) ? cookieHeader(stored, for: $0, now: now) : nil }
            case "user-agent":
                value = page.flatMap { Self.matches(item.urlPattern, $0.absoluteString) ? userAgent : nil }
            default:
                value = captured[item.fieldID]
            }
            if let value, !value.isEmpty { values[item.fieldID] = value }
        }
        return values.filter { accepts($0.value, field: $0.key) }
    }

    /// The `Cookie` header the browser sends with a request to `url`: the store's cookies for that host and path,
    /// HttpOnly ones included, secure ones only over https (or to the test site).
    private func cookieHeader(_ stored: [HTTPCookie], for url: URL, now: Date) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        let path = url.path().isEmpty ? "/" : url.path()
        let secure = url.scheme?.lowercased() == "https" || Self.isTestSite(host)
        let sent = stored.filter { cookie in
            let domain = cookie.domain.lowercased()
            let hostMatches = domain.hasPrefix(".") ? Self.domain(host, isCoveredBy: String(domain.dropFirst())) : host == domain
            return hostMatches && !cookie.value.isEmpty && (cookie.expiresDate ?? now) >= now
                && (!cookie.isSecure || secure) && path.hasPrefix(cookie.path)
        }
        guard !sent.isEmpty else { return nil }
        return HTTPCookie.requestHeaderFields(with: sent)["Cookie"]
    }

    public func isComplete(_ values: [String: String]) -> Bool {
        let cookiesDone = wanted.allSatisfy { !$0.isRequired || values[$0.fieldID] != nil }
            && headers.allSatisfy { !$0.isRequired || values[$0.fieldID] != nil }
        let scriptDone = (script?.wanted ?? []).allSatisfy { !$0.isRequired || values[$0.fieldID] != nil }
        return cookiesDone && scriptDone
    }

    /// Messenger's login page matches the pattern too, so this alone never ends the login.
    public func isFinalPage(_ url: URL?) -> Bool {
        guard !urlPattern.isEmpty, let text = url?.absoluteString,
              let pattern = try? NSRegularExpression(pattern: urlPattern) else { return false }
        return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func domain(_ domain: String, isCoveredBy wanted: String) -> Bool {
        let bare = domain.lowercased().drop { $0 == "." }
        return bare == wanted || bare.hasSuffix("." + wanted)
    }
}

/// An `initial_cookies` entry in a form that is `Sendable` and equatable; `Phase` carries it to the window.
fileprivate struct HTTPCookieBox: Equatable, Sendable {
    let name, value, domain, path: String
    let isSecure: Bool

    init(_ cookie: BridgeProvisioningClient.Step.InitialCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path ?? "/"
        isSecure = cookie.secure ?? false
    }

    var cookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if isSecure { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
}

/// One visit to the bridge's sign-in page: a web view with a store that exists only in memory and only for this visit.
/// It reads the cookies from that store, because `xs` and `sessionid` are HttpOnly and no script sees them, and hands
/// them over once as the login stands. A step whose values only the bridge's script produces (Reddit's reCAPTCHA) is
/// served the same way, but the script runs once the person continues. Nothing here logs and nothing stores: the values
/// leave through `onFinished` alone.
@MainActor @Observable
public final class BridgeWebLoginSession: NSObject {
    public let webView: WKWebView
    /// All required cookies are there, the page just has not reached its final address.
    public private(set) var hasAllCookies = false
    public private(set) var failedToLoad = false
    /// Where the page stands now. The window has no address bar, and a person signing in should see this.
    public private(set) var host: String?
    /// The page has done loading; a script step waits for the person from here.
    public private(set) var pageReady = false
    /// The person confirmed they finished the check in the page. A script step sends nothing without it.
    public private(set) var confirmed = false
    /// The script step's last refusal, in a sentence. It never holds a value the script returned.
    public private(set) var scriptError: String?
    /// Nobody finished the script step in time. Nothing was sent.
    public private(set) var timedOut = false
    /// The site a link of the page tried to open in the window although it is no site of this bridge (a sign-in with
    /// Google or a company's SSO). The window stays where it is; this only lets it say why nothing happened.
    public private(set) var blockedHost: String?

    @ObservationIgnored private let request: BridgeWebLoginRequest
    @ObservationIgnored private let store: WKWebsiteDataStore
    @ObservationIgnored private let onFinished: ([String: String]) -> Void
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var isOver = false
    /// Headers the page sent, by field id. Memory only, emptied with the store.
    @ObservationIgnored private var captured: [String: String] = [:]
    /// The values of the previous look, for a step without a final page: it ends when they stay the same once.
    @ObservationIgnored private var previous: [String: String]?
    @ObservationIgnored private var headerTap: HeaderTap?
    /// Counts the read-outs of a script that runs by itself: only the newest page's answer counts.
    @ObservationIgnored private var readOut = 0

    /// How long a person may take for a check in the window before the step counts as abandoned. The tests shorten it.
    nonisolated(unsafe) static var scriptDeadline: Duration = .seconds(600)

    /// Instagram names no user agent, and the bare web view looks like an embedded browser to it.
    /// The system's Safari string (version derived from the running OS) replaces the old pinned suffix.
    private static var systemUserAgent: String { WebUserAgent.current }

    public init(request: BridgeWebLoginRequest, onFinished: @escaping ([String: String]) -> Void) {
        self.request = request
        self.onFinished = onFinished
        let store = WKWebsiteDataStore.nonPersistent()
        self.store = store
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.customUserAgent = request.userAgent ?? Self.systemUserAgent
        webView.allowsBackForwardNavigationGestures = true // the only way back from a link that replaced the login page
        webView.navigationDelegate = self
        webView.uiDelegate = self
        installHeaderTap()
    }

    /// The page's own script sets headers such as `X-LI-Track` on its requests; WebKit shows a client no outgoing
    /// header. A script at document start in the main frame wraps `fetch` and `XMLHttpRequest` and reports only the
    /// declared names. The report is checked again here: main frame, a page of this bridge, a declared name, an address
    /// and a value the bridge's patterns accept.
    private func installHeaderTap() {
        let names = request.tappedHeaders
        guard !names.isEmpty, let list = try? JSONEncoder().encode(names), let json = String(data: list, encoding: .utf8) else { return }
        let tap = HeaderTap(session: self)
        headerTap = tap
        let controller = webView.configuration.userContentController
        controller.add(tap, contentWorld: .page, name: HeaderTap.name)
        controller.addUserScript(WKUserScript(source: HeaderTap.source(names: json), injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: .page))
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard !isOver, message.frameInfo.isMainFrame else { return }
        let origin = message.frameInfo.securityOrigin
        var page = URLComponents()
        page.scheme = origin.protocol
        page.host = origin.host
        page.port = origin.port == 0 ? nil : origin.port
        guard let pageURL = page.url, request.mayShow(pageURL),
              let body = message.body as? [String: Any],
              let name = body["name"] as? String, let value = body["value"] as? String, value.utf8.count <= 16_384,
              let address = body["url"] as? String, let url = URL(string: address),
              let field = request.field(forHeader: name, value: value, url: url)
        else { return }
        captured[field] = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything the window holds right now, for the page it shows.
    private func currentValues() async -> [String: String] {
        let stored = await store.httpCookieStore.allCookies()
        return request.values(from: stored, captured: captured, page: webView.url, userAgent: webView.customUserAgent)
    }

    public func start() {
        guard watcher == nil, !isOver else { return }
        watcher = Task { [weak self, request, store] in
            // The sign-in page carries no ads itself; the lists still apply to embeds it opens. Attach before
            // the page loads, and never at the cost of a login: a failed compile just leaves the page unfiltered.
            if let self { await self.attachAdBlock() }
            for cookie in request.startCookies.compactMap(\.cookie) {
                guard !Task.isCancelled else { return }
                await store.httpCookieStore.setCookie(cookie)
            }
            guard !Task.isCancelled else { return }
            self?.webView.load(URLRequest(url: request.url))
            guard let script = request.script, !script.runsByItself else {
                // A script that runs by itself starts with each loaded page (`didFinish`), never on a timer.
                guard request.script == nil else { return }
                while let session = self, !session.isOver {
                    await session.check()
                    try? await Task.sleep(for: .milliseconds(400))
                }
                return
            }
            // A script step waits for the person: no polling, and no script before they continue.
            self?.armDeadline()
        }
    }

    /// The person has `scriptDeadline` for the check. A reload starts the window again, so the deadline restarts too.
    private func armDeadline() {
        deadline?.cancel()
        timedOut = false
        deadline = Task { [weak self] in
            try? await Task.sleep(for: Self.scriptDeadline)
            guard !Task.isCancelled, let session = self, !session.isOver else { return }
            session.timedOut = true
        }
    }

    public func reload() {
        failedToLoad = false
        scriptError = nil
        pageReady = false
        // A reload shows the page anew: the person confirms again, so nothing runs on an old confirmation.
        confirmed = false
        webView.load(URLRequest(url: request.url))
        if let script = request.script, !script.runsByItself { armDeadline() }
    }

    /// Same rule lists as every other web view; no service id, because a bridge login is not a web account.
    private func attachAdBlock() async {
        await WebAdBlocker.attach(to: webView.configuration.userContentController, serviceID: nil)
    }

    /// The user is done although the page stayed on an address the bridge did not name.
    public func finishNow() async {
        let values = await currentValues()
        guard !isOver, request.isComplete(values) else { return }
        await finish(values)
    }

    /// The person states that they finished the check in the page. Only with this does a check's script run.
    public func confirm() {
        guard request.script?.needsPerson == true, !isOver else { return }
        confirmed = true
    }

    /// The person takes the confirmation back: the step waits again and sends nothing.
    public func withdrawConfirmation() {
        confirmed = false
    }

    /// Runs the bridge's own read-out script in the page and sends the values it returns to exactly this step.
    /// The person's action (solving the check) happens before this, in the window; nothing here answers a captcha,
    /// and nothing is sent that the page did not return or that the person did not confirm.
    public func runScript() async {
        await runScript(readOut: nil)
    }

    /// A page of the bridge finished loading: a script that runs by itself reads it now. The bridge's script waits in
    /// the page until the value is there; a page that is left meanwhile ends that run, and the next page starts anew.
    private func readPageByItself() {
        guard let script = request.script, script.runsByItself, !isOver,
              let page = webView.url, request.mayShow(page) else { return }
        readOut += 1
        let run = readOut
        Task { [weak self] in await self?.runScript(readOut: run) }
    }

    private func runScript(readOut run: Int?) async {
        guard let script = request.script, !isOver, !timedOut else { return }
        // Only the page's newest read-out may send; a stale one ended with its page.
        let isCurrent = { [weak self] in run == nil || run == self?.readOut }
        guard !script.needsPerson || confirmed else {
            scriptError = "Bestätige zuerst, dass du die Prüfung im Fenster abgeschlossen hast."
            return
        }
        scriptError = nil
        // Defense in depth: the script runs only in the main frame of a page of this bridge.
        guard let page = webView.url, request.mayShow(page) else {
            scriptError = "Die Seite gehört nicht zu dieser Anmeldung. Lade das Fenster neu und versuche es erneut."
            return
        }
        let value: Any?
        do {
            // `callAsyncJavaScript` awaits the promise the bridge returns. The snippet is an expression, so it must
            // be the value the wrapper returns. It runs in the page's world, because a captcha's `grecaptcha` lives
            // there; page scripts share that world, which is why only declared fields leave.
            value = try await webView.callAsyncJavaScript("return await (\(script.javascript));",
                                                          arguments: [:], in: nil, contentWorld: .page)
        } catch {
            // A script that runs by itself loses its page whenever the sign-in moves on; the next page reads again.
            if !script.runsByItself {
                scriptError = "Das Prüfskript der Bridge ließ sich auf dieser Seite nicht ausführen. Lade die Seite neu und versuche es erneut."
            }
            return
        }
        guard !isOver, isCurrent() else { return }
        // Headers the page sent on the way (Reddit's client version) and cookies of the store (Slack's `d`) go
        // along; the script's own answer wins.
        let values = await currentValues().merging(Self.strings(from: value, script: script)) { _, fromScript in fromScript }
        guard !isOver, isCurrent() else { return }
        guard request.isComplete(values) else {
            if script.runsByItself {
                scriptError = "Die Anmeldung ist noch nicht vollständig. Melde dich im Fenster fertig an."
                await lookAgain(after: values, script: script, isCurrent: isCurrent)
                return
            }
            scriptError = script.needsPerson
                ? "Die Seite hat noch keinen gültigen Wert geliefert. Löse die Prüfung im Fenster und versuche es erneut."
                : "Die Seite hat noch keinen gültigen Wert geliefert. Warte, bis die Seite bereit ist, und versuche es erneut."
            return
        }
        await finish(values)
    }

    /// The script answered, but the store does not hold the rest yet (Slack's `d` set a moment later). A single-page
    /// client loads no further page that would read again, so the store is asked a few more times for this answer.
    private func lookAgain(after found: [String: String], script: BridgeWebLoginRequest.Script,
                           isCurrent: () -> Bool) async {
        let fromScript = found.filter { value in script.wanted.contains { $0.fieldID == value.key } }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(500))
            guard !isOver, isCurrent() else { return }
            let values = await currentValues().merging(fromScript) { _, fromScript in fromScript }
            guard !isOver, isCurrent() else { return }
            if request.isComplete(values) {
                scriptError = nil
                await finish(values)
                return
            }
        }
    }

    /// Ends the visit and empties the store. Runs on every way out; a second call changes nothing.
    public func discard() async {
        isOver = true
        watcher?.cancel()
        watcher = nil
        deadline?.cancel()
        deadline = nil
        captured = [:]
        previous = nil
        if headerTap != nil {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: HeaderTap.name, contentWorld: .page)
            webView.configuration.userContentController.removeAllUserScripts()
            headerTap = nil
        }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// What is left of the visit: cookies, website records and headers the page sent.
    func remainingData() async -> Int {
        let cookies = await store.httpCookieStore.allCookies().count
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).count
        return cookies + records + captured.count + (previous?.count ?? 0)
    }

    private func check() async {
        let values = await currentValues()
        guard !isOver else { return }
        hasAllCookies = request.isComplete(values)
        let settled = hasAllCookies && !request.waitsForFinalPage && values == previous
        previous = hasAllCookies ? values : nil
        if hasAllCookies, request.isFinalPage(webView.url) || settled { await finish(values) }
    }

    /// Only the declared fields, only text: whatever else the page's script returns goes nowhere.
    private static func strings(from value: Any?, script: BridgeWebLoginRequest.Script) -> [String: String] {
        guard let object = value as? [String: Any] else { return [:] }
        var values: [String: String] = [:]
        for field in script.wanted {
            let text: String?
            switch object[field.fieldID] {
            case let string as String: text = string
            case let number as NSNumber: text = number.stringValue
            default: text = nil
            }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { values[field.fieldID] = trimmed }
        }
        return values
    }

    private func finish(_ values: [String: String]) async {
        guard !isOver else { return }
        await discard()
        onFinished(values)
    }
}

extension BridgeWebLoginSession: WKNavigationDelegate, WKUIDelegate {
    /// App links such as `fb://` lead out of the window. The page itself stays on the bridge's sites; a subframe of a
    /// script step may also load Reddit's captcha from Google. Nothing else points this window anywhere.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        let policy = request.decide(action.request.url, isMainFrame: isMainFrame)
        if isMainFrame, policy == .cancel, let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            blockedHost = url.host()
        } else if isMainFrame, policy == .allow, action.request.url?.scheme != "about" {
            blockedHost = nil
        }
        decisionHandler(policy)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        failedToLoad = false
        pageReady = false
        host = webView.url?.host()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failedToLoad = false
        pageReady = true
        readPageByItself()
    }

    /// iOS reclaims the web process in the background; the page it held may be a step into the two-factor code.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView.reload() == nil { reload() }
    }

    /// Links and sign-in helpers that ask for a new window stay in this one, and so in this store.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }

    private func noteFailure(_ error: Error) {
        let code = (error as NSError).code
        // A new page replacing the one that loads, or a link the policy above turned away.
        guard code != NSURLErrorCancelled, code != 102 else { return }
        failedToLoad = true
    }
}

/// Receives the header reports of the page script. It holds the session weakly: the content controller keeps its
/// handlers alive, and the session must not outlive its view through it.
@MainActor
private final class HeaderTap: NSObject, WKScriptMessageHandler {
    static let name = "plingBridgeHeader"
    weak var session: BridgeWebLoginSession?

    init(session: BridgeWebLoginSession) {
        self.session = session
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        session?.receive(message)
    }

    /// Wraps `fetch` and `XMLHttpRequest` of the page and reports the declared header names with the request's full
    /// address. It changes no request and reports nothing else.
    static func source(names json: String) -> String {
        """
        (() => {
          const wanted = new Set(\(json));
          const post = (url, name, value) => {
            try {
              window.webkit.messageHandlers.\(Self.name).postMessage(
                { url: String(new URL(String(url), location.href)), name: String(name), value: String(value) });
            } catch (e) {}
          };
          const report = (url, headers) => {
            if (!headers) return;
            const each = (key, value) => { if (wanted.has(String(key).toLowerCase())) post(url, key, value); };
            if (typeof Headers !== 'undefined' && headers instanceof Headers) headers.forEach((value, key) => each(key, value));
            else if (Array.isArray(headers)) headers.forEach((pair) => { if (pair) each(pair[0], pair[1]); });
            else if (typeof headers === 'object') Object.keys(headers).forEach((key) => each(key, headers[key]));
          };
          const fetchBefore = window.fetch;
          if (fetchBefore) {
            window.fetch = function (input, init) {
              try {
                const url = (input && input.url) || input;
                if (typeof Request !== 'undefined' && input instanceof Request) report(url, input.headers);
                if (init && init.headers) report(url, init.headers);
              } catch (e) {}
              return fetchBefore.apply(this, arguments);
            };
          }
          const openBefore = XMLHttpRequest.prototype.open;
          const setBefore = XMLHttpRequest.prototype.setRequestHeader;
          const where = new WeakMap();
          XMLHttpRequest.prototype.open = function (method, url) {
            try { where.set(this, url); } catch (e) {}
            return openBefore.apply(this, arguments);
          };
          XMLHttpRequest.prototype.setRequestHeader = function (key, value) {
            try { if (wanted.has(String(key).toLowerCase())) post(where.get(this) || location.href, key, value); } catch (e) {}
            return setBefore.apply(this, arguments);
          };
        })();
        """
    }
}
