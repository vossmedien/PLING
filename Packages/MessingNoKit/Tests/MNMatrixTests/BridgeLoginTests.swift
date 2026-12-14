import Foundation
import Network
import OSLog
import Testing
import WebKit
@testable import MNMatrix

/// Answers provisioning calls from a script of invented bridge responses and records what the app sent.
private final class FakeBridge: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: String] = [:]
    nonisolated(unsafe) static var bodies: [String: Data] = [:]
    nonisolated(unsafe) static var counts: [String: Int] = [:]
    /// Every request URL, so a test can read the query a call carried.
    nonisolated(unsafe) static var urls: [String] = []
    /// Path suffixes answered with this status instead of 200, and path suffixes that wait for `release`.
    nonisolated(unsafe) static var refused: [String: Int] = [:]
    /// URL fragments (for example a query) answered with this status; checked before `refused`.
    nonisolated(unsafe) static var refusedURLs: [String: Int] = [:]
    nonisolated(unsafe) static var held: Set<String> = []
    nonisolated(unsafe) private static var waiting: [@Sendable () -> Void] = []
    private static let lock = NSLock()

    static func reset(_ new: [String: String]) {
        lock.withLock { answers = new; bodies = [:]; counts = [:]; refused = [:]; refusedURLs = [:]; held = []; waiting = []; urls = [] }
    }
    static func refuse(_ suffix: String, status: Int) { lock.withLock { refused[suffix] = status } }
    static func refuseURL(containing fragment: String, status: Int) { lock.withLock { refusedURLs[fragment] = status } }
    static func hold(_ suffix: String) { lock.withLock { _ = held.insert(suffix) } }
    static func isHolding() -> Bool { lock.withLock { !waiting.isEmpty } }
    static func release() {
        let replies = lock.withLock { let all = waiting; waiting = []; held = []; return all }
        replies.forEach { $0() }
    }
    static func count(of suffix: String) -> Int {
        lock.withLock { counts.filter { $0.key.hasSuffix(suffix) }.values.reduce(0, +) }
    }
    static func sent(to suffix: String) -> [String: String] {
        lock.withLock {
            let body = bodies.first { $0.key.hasSuffix(suffix) }?.value
            return body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        }
    }
    static func called(_ suffix: String) -> Bool { lock.withLock { bodies.keys.contains { $0.hasSuffix(suffix) } } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            body = data
        }
        let (answer, status): (String?, Int?) = Self.lock.withLock {
            Self.bodies[path] = body
            Self.counts[path, default: 0] += 1
            if let url = request.url?.absoluteString { Self.urls.append(url) }
            let url = request.url?.absoluteString ?? ""
            let byURL = Self.refusedURLs.first { url.contains($0.key) }?.value
            return (Self.answers.first { path.hasSuffix($0.key) }?.value,
                    byURL ?? Self.refused.first { path.hasSuffix($0.key) }?.value)
        }
        let reply: @Sendable () -> Void = { [self] in
            let response = HTTPURLResponse(url: request.url!, statusCode: status ?? (answer == nil ? 404 : 200), httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((answer ?? "{}").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        let waits = Self.lock.withLock {
            guard Self.held.contains(where: { path.hasSuffix($0) }) else { return false }
            Self.waiting.append(reply)
            return true
        }
        if !waits { reply() }
    }

    override func stopLoading() {}
}

/// Serialized: all tests share the scripted responses of `FakeBridge`.
@MainActor @Suite(.serialized) struct BridgeLoginTests {
    /// The invented pages below are loopback over HTTP. The window allows that only on request, so the suite asks for
    /// it: a release run of these tests is then as meaningful as a debug run.
    init() { BridgeWebLoginRequest.allowsPlainHTTPTestSites = true }

    private func login(_ id: String, _ network: Network, answers: [String: String], relogin: BridgeLogin? = nil) -> BridgeLoginModel {
        FakeBridge.reset(answers)
        var client = BridgeProvisioningClient(homeserver: URL(string: "https://hs.invalid")!, bridge: id,
                                              userID: "@ich:hs.invalid", accessToken: "erfunden")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeBridge.self]
        client.session = URLSession(configuration: configuration)
        let bridge = BridgeInfo(id: id, network: network, hint: "", isAvailable: true,
                                webDomains: BridgeInfo.all.first { $0.id == id }?.webDomains ?? [])
        return BridgeLoginModel(bridge: bridge, client: client, relogin: relogin)
    }

    private func inputFields(_ model: BridgeLoginModel) -> [BridgeLoginModel.Field] {
        if case .input(_, let fields) = model.phase { return fields }
        return []
    }

    private let slackStep = """
    {"type":"cookies","login_id":"l","step_id":"s1","instructions":null,
     "cookies":{"url":"https://app.slack.com/","fields":[
       {"id":"auth_token","required":true,"sources":[{"type":"special","name":"slack:token"},{"type":"local_storage","name":"localConfig_v2"}]},
       {"id":"cookie_token","required":true,"sources":[{"type":"cookie","name":"d"}]},
       {"id":"team","required":false,"sources":[{"type":"request_body","name":"team_id"}]},
       {"id":"probe","required":false,"sources":[{"type":"special","name":"nur-bridge"}]}]}}
    """

    @Test func slackFieldsSayWhatToCopyAndWhere() async throws {
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"cookies"}]}"#, "login/start/cookies": slackStep])
        await model.begin()
        let fields = inputFields(model)
        let token = try #require(fields.first { $0.id == "auth_token" })
        #expect(token.label == "Token (beginnt mit xoxc-)")
        #expect(token.placeholder == "xox…")
        #expect(token.help?.contains("Local Storage") == true)
        #expect(token.help?.contains("slack:token") == false)
        let cookie = try #require(fields.first { $0.id == "cookie_token" })
        #expect(cookie.label.contains("xoxd-"))
        #expect(cookie.help?.contains("Cookies › app.slack.com") == true)
        let team = try #require(fields.first { $0.id == "team" })
        #expect(team.label == "Wert „team_id“")
        #expect(team.help?.contains("Payload") == true)
        #expect(!team.isRequired)
        let probe = try #require(fields.first { $0.id == "probe" })
        #expect(probe.help?.contains("Cookies ›") == false)
        if case .input(let prompt, _) = model.phase {
            #expect(prompt?.contains("app.slack.com") == true)
            #expect(prompt?.contains("xoxc") == false) // the prompt is shared with other services
        }
    }

    @Test func slackCookieGoesOutDecodedAndTheTokenUntouched() async {
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"cookies"}]}"#, "login/start/cookies": slackStep,
                                                     "login/step/l/s1/cookies": #"{"type":"complete"}"#])
        await model.begin()
        await model.submit(["auth_token": " xoxc-erfunden%2B \n", "cookie_token": "xoxd-erfunden%2Bwert%3D", "team": "T1"])
        let sent = FakeBridge.sent(to: "login/step/l/s1/cookies")
        #expect(sent["cookie_token"] == "xoxd-erfunden+wert=")
        #expect(sent["auth_token"] == "xoxc-erfunden%2B")
        #expect(sent["team"] == "T1")
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    @Test func cookiesOfOtherServicesKeepTheirEncoding() async {
        let step = """
        {"type":"cookies","login_id":"l","step_id":"s1","cookies":{"url":"https://www.instagram.com/","fields":[
         {"id":"sessionid","required":true,"sources":[{"type":"cookie","name":"sessionid"}]}]}}
        """
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"cookies"}]}"#, "login/start/cookies": step,
                                                             "login/step/l/s1/cookies": #"{"type":"complete"}"#])
        await model.begin()
        // A cookie step without a final page opens the window too; the hand form is its fallback.
        #expect(webRequest(model) != nil)
        model.useManualForm()
        #expect(inputFields(model).first?.label == "Cookie „sessionid“")
        await model.submit(["sessionid": "123%3Aabc"])
        #expect(FakeBridge.sent(to: "login/step/l/s1/cookies")["sessionid"] == "123%3Aabc")
    }

    @Test func telegramPhoneNumberLeadsToTheCodeStep() async throws {
        let phone = """
        {"type":"user_input","login_id":"l","step_id":"s1","instructions":"Nummer eingeben",
         "user_input":{"fields":[{"id":"phone_number","type":"phone_number","name":"Phone number","description":"Mit Ländervorwahl"}]}}
        """
        let code = """
        {"type":"user_input","login_id":"l","step_id":"s2","user_input":{"fields":[{"id":"code","type":"2fa_code","name":"Code"}]}}
        """
        let model = login("telegram", .telegram, answers: [
            "login/flows": #"{"flows":[{"id":"phone","name":"Phone Number"},{"id":"qr","name":"QR Code"}]}"#,
            "login/start/phone": phone, "login/step/l/s1/user_input": code,
            "login/step/l/s2/user_input": #"{"type":"complete"}"#])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        await model.choose(try #require(flows.first { $0.id == "phone" }))
        let field = try #require(inputFields(model).first)
        #expect(field.label == "Telefonnummer (mit Ländervorwahl)")
        #expect(field.placeholder == "+49 170 1234567")
        #expect(field.help == "Mit Ländervorwahl")
        #expect(field.isPhoneNumber)
        #expect(!field.isSecret)
        // A plain text field takes the keyboard; options would turn it into a picker and a default would hide it.
        #expect(field.options.isEmpty && field.defaultValue == nil && field.isRequired)
        await model.submit(["phone_number": " +49 170 0000000 ", "stale": "alt"])
        #expect(FakeBridge.sent(to: "login/step/l/s1/user_input") == ["phone_number": "+49 170 0000000"])
        #expect(inputFields(model).first?.id == "code")
        await model.submit(["code": "12345", "phone_number": "+49 170 0000000"])
        #expect(FakeBridge.sent(to: "login/step/l/s2/user_input") == ["code": "12345"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    /// Instagram and Messenger offer several ways in; none of the password flows may fall to `unsupportedFlowIDs`.
    @Test(arguments: [("instagram", Network.instagram, "android"), ("meta", Network.messenger, "messenger-lite")])
    func metaFlowsReachTheInputForm(bridge: String, network: Network, flow: String) async throws {
        let step = """
        {"type":"user_input","login_id":"l","step_id":"s1",
         "user_input":{"fields":[{"id":"username","type":"username","name":"Username"},
                                 {"id":"password","type":"password","name":"Password"}]}}
        """
        let model = login(bridge, network, answers: [
            "login/flows": #"{"flows":[{"id":"\#(flow)","name":"Passwort"},{"id":"cookies","name":"Cookies"}]}"#,
            "login/start/\(flow)": step, "login/step/l/s1/user_input": #"{"type":"complete"}"#])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == [flow, "cookies"])
        await model.choose(try #require(flows.first { $0.id == flow }))
        let fields = inputFields(model)
        #expect(fields.map(\.label) == ["Benutzername", "Passwort"])
        #expect(fields.map(\.isSecret) == [false, true])
        await model.submit(["username": "erfunden", "password": "erfunden"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    @Test func aQRStepNamesTheNativeLogin() async {
        let qr = """
        {"type":"display_and_wait","login_id":"l","step_id":"s1","instructions":"Mit dem Telefon scannen",
         "display_and_wait":{"type":"qr","data":"erfundener-qr-inhalt"}}
        """
        let model = login("signal", .signal, answers: ["login/flows": #"{"flows":[{"id":"qr"}]}"#, "login/start/qr": qr])
        await model.begin()
        guard case .display(let kind, let data, let instructions) = model.phase else {
            Issue.record("no QR step: \(model.phase)"); return
        }
        model.cancel()
        #expect(kind == "qr" && data == "erfundener-qr-inhalt" && instructions == "Mit dem Telefon scannen")
        #expect(model.displayNote(for: kind).contains("native Signal-Anmeldung"))
    }

    /// Telegram's bridge explains the scan in English; the note under the code names the tile and the German way.
    @Test func aTelegramQRStepSaysHowToScanInGerman() async throws {
        let qr = """
        {"type":"display_and_wait","login_id":"l","step_id":"s1","instructions":"Scan the QR code on your Telegram app",
         "display_and_wait":{"type":"qr","data":"erfundener-telegram-qr"}}
        """
        let model = login("telegram", .telegram, answers: [
            "login/flows": #"{"flows":[{"id":"phone","name":"Phone Number"},{"id":"qr","name":"QR Code"}]}"#,
            "login/start/qr": qr])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        await model.choose(try #require(flows.first { $0.id == "qr" }))
        guard case .display(let kind, _, _) = model.phase else { Issue.record("no QR step: \(model.phase)"); return }
        model.cancel()
        let note = model.displayNote(for: kind)
        #expect(note.contains("Die Kachel öffnet die native Telegram-Anmeldung"))
        #expect(note.contains("Einstellungen › Geräte › Desktop-Gerät verbinden"))
        #expect(!model.displayNote(for: "code").contains("scannst"))
    }

    @Test func refusedLoginsReadAsSentences() {
        let error = BridgeProvisioningClient.ProvisioningError(status: 403, code: nil, message: nil)
        #expect(BridgeLoginModel.describe(error) == "Keine Berechtigung für diese Bridge.")
        let forbidden = BridgeProvisioningClient.ProvisioningError(status: 403, code: "M_FORBIDDEN", message: "You don't have the permission")
        #expect(BridgeLoginModel.describe(forbidden) == "Keine Berechtigung für diese Bridge.")
    }

    /// Meta's refusals arrive as 403 too, and only their own text says what happened to the account. The main text
    /// stays a German sentence with the next step; the service's own wording is in the details.
    @Test func aRefusalOfTheAccountKeepsItsReason() {
        let error = BridgeProvisioningClient.ProvisioningError(status: 403, code: "FI.MAU.META_ACCOUNT_SUSPENDED", message: "Account suspended")
        let text = BridgeLoginModel.text(for: error)
        #expect(text.text.contains("Der Dienst hat die Anmeldung abgelehnt"))
        #expect(text.text.contains("Details"))
        #expect(text.detail == "FI.MAU.META_ACCOUNT_SUSPENDED: Account suspended")
        #expect(!text.text.contains("Account suspended"))
    }

    /// The refusal that reached the user ("Internal error in login step") is `M_UNKNOWN`; it now says what to do.
    @Test func unknownBridgeErrorsBecomeANextStep() {
        let unknown = BridgeProvisioningClient.ProvisioningError(status: 500, code: "M_UNKNOWN", message: "Internal error in login step")
        let text = BridgeLoginModel.text(for: unknown)
        #expect(text.text.contains("Erneut versuchen"))
        #expect(text.text.contains("Chats bleiben"))
        #expect(text.detail == "M_UNKNOWN: Internal error in login step")
        let captcha = BridgeProvisioningClient.ProvisioningError(status: 400, code: "FI.MAU.DISCORD.CAPTCHA_REQUIRED", message: "captcha required")
        #expect(BridgeLoginModel.describe(captcha).contains("Prüfung"))
        let expired = BridgeProvisioningClient.ProvisioningError(status: 410, code: "FI.MAU.BRIDGE.LOGIN_TIMED_OUT", message: "Login process timed out")
        #expect(BridgeLoginModel.describe(expired).contains("abgelaufen"))
        #expect(BridgeLoginModel.describe(BridgeProvisioningClient.ProvisioningError(status: 429, code: "M_LIMIT_EXCEEDED", message: "Too many requests")).contains("Warte"))
        #expect(BridgeLoginModel.describe(BridgeProvisioningClient.ProvisioningError(status: 502, code: nil, message: nil)).contains("internen Fehler"))
    }

    /// A re-login names the existing login: the bridge replaces its credentials and never logs it out first.
    @Test func reloginKeepsTheExistingLogin() async throws {
        let qr = """
        {"type":"display_and_wait","login_id":"prozess","step_id":"s1",
         "display_and_wait":{"type":"qr","data":"erfundener-qr-inhalt"}}
        """
        let existing = BridgeLogin(network: .signal, loginID: "vorhanden")
        let model = login("signal", .signal, answers: ["login/flows": #"{"flows":[{"id":"qr"}]}"#, "login/start/qr": qr],
                          relogin: existing)
        await model.begin()
        guard case .display(let kind, _, _) = model.phase else {
            Issue.record("no QR step: \(model.phase)"); return
        }
        model.cancel()
        #expect(kind == "qr")
        #expect(FakeBridge.urls.contains { $0.contains("login/start/qr") && $0.contains("login_id=vorhanden") })
        #expect(!FakeBridge.called("logout"))
        #expect(model.reloginLoginID == "vorhanden")
    }

    /// The login vanished while the sheet was open (logged out on another device): the bridge answers its ID with
    /// 404 "Login not found". The run starts a fresh login once instead of looping on the same ID.
    @Test func aVanishedLoginStartsFresh() async throws {
        let qr = """
        {"type":"display_and_wait","login_id":"prozess","step_id":"s1",
         "display_and_wait":{"type":"qr","data":"erfundener-qr-inhalt"}}
        """
        let model = login("signal", .signal, answers: ["login/flows": #"{"flows":[{"id":"qr"}]}"#, "login/start/qr": qr],
                          relogin: BridgeLogin(network: .signal, loginID: "weg"))
        FakeBridge.refuseURL(containing: "login_id=weg", status: 404)
        await model.begin()
        guard case .display = model.phase else {
            Issue.record("no fresh QR step: \(model.phase)"); return
        }
        model.cancel()
        let starts = FakeBridge.urls.filter { $0.contains("login/start/qr") }
        #expect(starts.count == 2)
        #expect(starts.last?.contains("login_id=") == false)
        #expect(model.reloginLoginID == nil)
        // "Erneut versuchen" after this no longer names the vanished login.
        await model.begin()
        model.cancel()
        #expect(FakeBridge.urls.filter { $0.contains("login_id=weg") }.count == 1)
    }

    @Test func aFreshLoginNamesNoLogin() async throws {
        let model = login("signal", .signal, answers: ["login/flows": #"{"flows":[{"id":"qr"}]}"#,
                                                       "login/start/qr": #"{"type":"complete"}"#])
        await model.begin()
        #expect(!FakeBridge.urls.contains { $0.contains("login/start/qr") && $0.contains("login_id=") })
        #expect(model.reloginLoginID == nil)
    }

    // MARK: Discord (mautrix-discord 786d3209, `pkg/connector/login_browser.go`, `login_machine.go`)

    /// The browser flow is called `token` by this bridge; it opens discord.com and must not be filtered out with the
    /// real token form (which keeps its DEBUG_USERINPUT id).
    private static let discordBrowserStep = """
    {"type":"cookies","login_id":"l","step_id":"fi.mau.discord.cookies","instructions":"Log in with Discord.",
     "cookies":{"url":"https://discord.com/login","extract_js":"new Promise((resolve) => { resolve({ token: '' }) })",
       "fields":[{"id":"token","required":true,"sources":[{"type":"special","name":"fi.mau.discord.token"}]}]}}
    """

    @Test func discordOffersItsBrowserWindowFirst() async {
        let model = login("discord", .discord, answers: ["login/flows": Self.discordFlows,
                                                          "login/start/token": Self.discordBrowserStep])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == ["token", "machine", "qr"])
        await model.choose(flows[0])
        guard case .webLogin(let request) = model.phase else { Issue.record("no sign-in window: \(model.phase)"); return }
        #expect(request.url.absoluteString == "https://discord.com/login")
        #expect(request.script?.needsPerson == true)
        #expect(request.script?.wanted.map(\.fieldID) == ["token"])
        #expect(!FakeBridge.called("DEBUG_USERINPUT_token"))
    }

    /// The bridge's token script polls discord.com; the person signs in and solves the hCaptcha in the window itself.
    @Test func discordScriptRunsOnlyInDiscord() throws {
        let step = try JSONDecoder().decode(BridgeProvisioningClient.Step.self, from: Data(Self.discordBrowserStep.utf8))
        let request = try #require(BridgeWebLoginRequest(step: step, domains: ["discord.com"], service: "Discord", network: .discord))
        #expect(request.mayShow(URL(string: "https://discord.com/channels/@me")!))
        #expect(!request.mayShow(URL(string: "https://example.com/")!))
        #expect(request.mayLoadInFrame(URL(string: "https://newassets.hcaptcha.com/captcha/v1/x")!))
        #expect(request.decide(URL(string: "https://newassets.hcaptcha.com/captcha/v1/x")!, isMainFrame: true) == .cancel)
        #expect(request.decide(URL(string: "https://discord.com/login")!, isMainFrame: true) == .allow)
    }

    /// Discord's machine flow can ask for an hCaptcha in an extraction step.
    @Test func discordCaptchaStepNeedsThePerson() throws {
        let step = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.discord.captcha",
         "cookies":{"url":"https://discord.com/company-information","extract_js":"new Promise(() => {})",
           "fields":[{"id":"captcha_token","required":true,"sources":[{"type":"special","name":"captcha_token"}]}]}}
        """
        let decoded = try JSONDecoder().decode(BridgeProvisioningClient.Step.self, from: Data(step.utf8))
        let request = try #require(BridgeWebLoginRequest(step: decoded, domains: ["discord.com"], service: "Discord", network: .discord))
        #expect(request.script?.needsPerson == true)
    }


    @Test func aStepMayTakeAsLongAsTheBridgeNeedsForIt() {
        #expect(BridgeProvisioningClient.timeout(forPost: "login/step/l/fi.mau.meta.history_pin/user_input") == 300)
        #expect(BridgeProvisioningClient.timeout(forPost: "login/step/l/s1/display_and_wait") == 600)
        #expect(BridgeProvisioningClient.timeout(forPost: "login/start/messenger") == 60)
    }

    /// A dropped long poll is not a failed login: the bridge keeps the process, so the wait asks again.
    @Test func aDroppedLongPollIsRepeated() {
        #expect(BridgeLoginModel.mayRepeatWait(URLError(.timedOut)))
        #expect(BridgeLoginModel.mayRepeatWait(URLError(.networkConnectionLost)))
        #expect(BridgeLoginModel.mayRepeatWait(BridgeProvisioningClient.ProvisioningError(status: 502, code: nil, message: nil)))
        #expect(BridgeLoginModel.mayRepeatWait(BridgeProvisioningClient.ProvisioningError(status: 0, code: nil, message: "Ungültiger Anmeldeschritt.")))
        #expect(!BridgeLoginModel.mayRepeatWait(BridgeProvisioningClient.ProvisioningError(status: 410, code: "FI.MAU.BRIDGE.LOGIN_TIMED_OUT", message: "timed out")))
    }

    /// A bridge that answers every wait at once with an error is asked a bounded number of times, with pauses.
    @Test func aFailingWaitStopsAfterItsRepeats() async throws {
        let qr = """
        {"type":"display_and_wait","login_id":"l","step_id":"s1","display_and_wait":{"type":"qr","data":"erfunden"}}
        """
        let model = login("signal", .signal, answers: ["login/flows": #"{"flows":[{"id":"qr"}]}"#, "login/start/qr": qr])
        model.waitRepeatPause = { _ in .zero }
        FakeBridge.refuse("display_and_wait", status: 502)
        await model.begin()
        func failed() -> Bool { if case .failed = model.phase { true } else { false } }
        for _ in 0..<200 where !failed() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(failed())
        #expect(FakeBridge.count(of: "display_and_wait") == 1 + BridgeLoginModel.waitRepeatLimit)
        #expect(BridgeLoginModel.waitRepeatDelay(1) == .seconds(1))
        #expect(BridgeLoginModel.waitRepeatDelay(4) == .seconds(8))
        #expect(BridgeLoginModel.waitRepeatDelay(5) == .seconds(15))
    }

    /// A repeat that finds the process gone shows the failure that ended it, not "unknown login".
    @Test func aGoneProcessShowsTheEarlierFailure() {
        #expect(BridgeLoginModel.endsProcess(BridgeProvisioningClient.ProvisioningError(status: 404, code: "M_NOT_FOUND", message: "Login not found")))
        #expect(BridgeLoginModel.endsProcess(BridgeProvisioningClient.ProvisioningError(status: 410, code: "FI.MAU.BRIDGE.LOGIN_CANCELLED", message: nil)))
        #expect(!BridgeLoginModel.endsProcess(BridgeProvisioningClient.ProvisioningError(status: 500, code: "M_UNKNOWN", message: nil)))
        #expect(!BridgeLoginModel.endsProcess(URLError(.timedOut)))
    }

    // MARK: Flows of the running bridges (commit 4a7ebd92, `GET login/flows`)

    private static let messengerFlows = """
    {"flows":[{"id":"facebook","name":"facebook.com","description":"Login using cookies from facebook.com"},
              {"id":"messenger","name":"messenger.com","description":"Login using cookies from messenger.com"},
              {"id":"messenger-lite","name":"Messenger iOS","description":"Login with username/password using Messenger iOS API"},
              {"id":"messenger-lite-android","name":"Messenger Android","description":"Login with username/password using Messenger Android API"}]}
    """
    private static let instagramFlows = """
    {"flows":[{"id":"android","name":"Native Android","description":"Log in with your username and password using the Instagram Android API"},
              {"id":"instagram","name":"Cookies","description":"Login using cookies from instagram.com"},
              {"id":"instagram-password","name":"Native Web","description":"Log in with your username and password using the Instagram web API"}]}
    """

    private static func cookieField(_ name: String, _ domain: String, required: Bool = true) -> String {
        #"{"id":"\#(name)","required":\#(required),"sources":[{"type":"cookie","name":"\#(name)","cookie_domain":"\#(domain)"}]}"#
    }

    /// `MetaCookieLogin.Start` for flow `messenger`, with an invented user agent.
    private static let messengerCookies = """
    {"type":"cookies","login_id":"l","step_id":"fi.mau.meta.cookies",
     "instructions":"Enter a JSON object with your cookies, or a cURL command copied from browser devtools.",
     "cookies":{"url":"https://www.messenger.com/?no_redirect=true","user_agent":"Erfundener Browser/1.0",
      "wait_for_url_pattern":"^https://www\\\\.messenger\\\\.com/(?:e2ee/)?(?:t/[0-9]+/?)?(?:\\\\?.*)?$",
      "fields":[\(cookieField("xs", "messenger.com")),\(cookieField("c_user", "messenger.com")),\(cookieField("datr", "messenger.com"))]}}
    """

    /// `MetaCookieLogin.Start` of the Instagram connector: no user agent, and optional cookies after the required ones.
    private static let instagramCookies = """
    {"type":"cookies","login_id":"l","step_id":"fi.mau.meta.cookies",
     "cookies":{"url":"https://www.instagram.com/accounts/login/",
      "wait_for_url_pattern":"^https://www\\\\.instagram\\\\.com/(?:direct/(?:inbox/|t/[0-9]+/)?|accounts/onetap/)?(?:\\\\?.*)?$",
      "fields":[\(cookieField("sessionid", "instagram.com")),\(cookieField("csrftoken", "instagram.com")),\(cookieField("ds_user_id", "instagram.com")),
                \(cookieField("rur", "instagram.com", required: false)),\(cookieField("mid", "instagram.com", required: false))]}}
    """

    private func webRequest(_ model: BridgeLoginModel) -> BridgeWebLoginRequest? {
        if case .webLogin(let request) = model.phase { return request }
        return nil
    }

    private func cookie(_ name: String, _ value: String, domain: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"])!
    }

    @Test func theWindowComesFirstAndPasswordsStayBehindIt() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": Self.messengerFlows])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == ["facebook", "messenger", "messenger-lite", "messenger-lite-android"])
        #expect(model.title(of: flows[1]) == "Im Anmeldefenster von messenger.com")
        #expect(model.title(of: flows[2]) == "Mit Passwort")

        let instagram = login("instagram", .instagram, answers: ["login/flows": Self.instagramFlows])
        await instagram.begin()
        guard case .chooseFlow(let others) = instagram.phase else { Issue.record("no flow choice: \(instagram.phase)"); return }
        #expect(others.map(\.id) == ["instagram", "android", "instagram-password"])
        #expect(instagram.detail(of: others[0])?.contains("Empfohlen") == true)
    }

    @Test func theCookieStepOfMessengerOpensTheWindow() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://www.messenger.com/?no_redirect=true")
        #expect(request.userAgent == "Erfundener Browser/1.0")
        #expect(request.wanted.map(\.cookie) == ["xs", "c_user", "datr"])
        #expect(request.wanted.allSatisfy { $0.domain == "messenger.com" && $0.isRequired })
        // The login page fits the pattern too: only cookies and address together end the login.
        #expect(request.isFinalPage(URL(string: "https://www.messenger.com/?no_redirect=true")))
        #expect(request.isFinalPage(URL(string: "https://www.messenger.com/t/123/")))
        #expect(!request.isFinalPage(URL(string: "https://www.messenger.com/checkpoint/")))
    }

    @Test func theCookieStepOfInstagramSendsTheOptionalCookiesItHas() async throws {
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": Self.instagramCookies,
                                                             "login/step/l/fi.mau.meta.cookies/cookies": #"{"type":"complete"}"#])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.userAgent == nil)
        #expect(request.wanted.filter(\.isRequired).map(\.cookie) == ["sessionid", "csrftoken", "ds_user_id"])
        let values = request.values(from: [cookie("sessionid", "1%3Aab", domain: ".instagram.com"), cookie("csrftoken", "c", domain: ".instagram.com"),
                                           cookie("ds_user_id", "1", domain: ".instagram.com"), cookie("mid", "m", domain: "www.instagram.com")])
        #expect(request.isComplete(values))
        await model.submit(values)
        // Empty optional cookies would reach Instagram as empty values.
        #expect(FakeBridge.sent(to: "fi.mau.meta.cookies/cookies") == ["sessionid": "1%3Aab", "csrftoken": "c", "ds_user_id": "1", "mid": "m"])
    }

    @Test func aCookieOnALookAlikeDomainDoesNotCount() async throws {
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": Self.instagramCookies])
        await model.begin()
        let request = try #require(webRequest(model))
        let foreign = request.values(from: [cookie("sessionid", "x", domain: ".notinstagram.com"), cookie("csrftoken", "x", domain: "instagram.com.example")])
        #expect(foreign.isEmpty)
        let gone = HTTPCookie(properties: [.name: "sessionid", .value: "alt", .domain: ".instagram.com", .path: "/", .expires: Date(timeIntervalSinceNow: -60)])!
        #expect(request.values(from: [gone]).isEmpty)
    }

    /// A password flow can hand over to the window; Instagram's challenge is such a `cookies` step with a new url.
    @Test func aChallengeFromThePasswordFlowOpensTheWindowToo() async throws {
        let password = #"{"type":"user_input","login_id":"l","step_id":"s1","user_input":{"fields":[{"id":"password","type":"password","name":"Password"}]}}"#
        let challenge = Self.instagramCookies.replacingOccurrences(of: "accounts/login/", with: "challenge/erfunden/")
            .replacingOccurrences(of: "fi.mau.meta.cookies", with: "fi.mau.meta.instagram.web_challenge")
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"android"}]}"#, "login/start/android": password,
                                                             "login/step/l/s1/user_input": challenge])
        await model.begin()
        await model.submit(["password": "erfunden"])
        #expect(webRequest(model)?.url.absoluteString == "https://www.instagram.com/challenge/erfunden/")
    }

    @Test(arguments: ["http://www.instagram.com/", "file:///etc/passwd", "fb://login", ""])
    func theWindowOpensOnlyWebPagesOfTheBridge(url: String) async throws {
        let step = Self.instagramCookies.replacingOccurrences(of: "https://www.instagram.com/accounts/login/", with: url)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        #expect(webRequest(model) == nil)
        #expect(inputFields(model).map(\.id).first == "sessionid") // the hand form takes over
    }

    /// A manipulated answer of the bridge must not turn the window into a way to collect the sessions of other sites.
    @Test(arguments: [
        ("https://www.instagram.com/accounts/login/", "https://accounts.google.com/"),
        (#""cookie_domain":"instagram.com""#, #""cookie_domain":"google.com""#),
        (#""cookies":{"#, #""cookies":{"initial_cookies":[{"name":"a","value":"b","domain":".google.com"}],"#),
    ])
    func theWindowStaysWithTheSitesOfItsBridge(from: String, to: String) async throws {
        let step = Self.instagramCookies.replacingOccurrences(of: from, with: to)
        #expect(step != Self.instagramCookies)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        #expect(webRequest(model) == nil)
        // The hand form would ask the user to fetch the same session.
        guard case .unsupported(let message) = model.phase else { Issue.record("no hint: \(model.phase)"); return }
        #expect(message.contains("außerhalb von Instagram"))
    }

    @Test func aCookieDomainWithALeadingDotStillFindsItsCookies() async throws {
        let step = Self.instagramCookies.replacingOccurrences(of: #""cookie_domain":"instagram.com""#, with: #""cookie_domain":".instagram.com""#)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        let request = try #require(webRequest(model))
        let values = request.values(from: [cookie("sessionid", "a", domain: ".instagram.com"), cookie("csrftoken", "b", domain: "www.instagram.com"),
                                           cookie("ds_user_id", "c", domain: "instagram.com")])
        #expect(request.isComplete(values))
    }

    @Test func theSitesOfTheOtherMetaServiceAreNotThoseOfThisBridge() async throws {
        let step = Self.instagramCookies.replacingOccurrences(of: #""cookie_domain":"instagram.com""#, with: #""cookie_domain":"facebook.com""#)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        #expect(webRequest(model) == nil)
    }

    @Test func aStartCookieOfTheBridgesOwnSiteOpensTheWindow() async throws {
        let step = Self.instagramCookies.replacingOccurrences(of: #""cookies":{"#, with: #""cookies":{"initial_cookies":[{"name":"a","value":"b","domain":".instagram.com"}],"#)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        #expect(webRequest(model) != nil)
    }

    @Test func theHandFormStaysAsFallback() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/step/l/fi.mau.meta.cookies/cookies": #"{"type":"complete"}"#])
        await model.begin()
        model.useManualForm()
        #expect(inputFields(model).map(\.label) == ["Cookie „xs“", "Cookie „c_user“", "Cookie „datr“"])
        if case .input(let prompt, _) = model.phase { #expect(prompt?.contains("cURL") == false) }
        await model.submit(["xs": "a", "c_user": "b", "datr": "c"])
        #expect(FakeBridge.sent(to: "fi.mau.meta.cookies/cookies") == ["xs": "a", "c_user": "b", "datr": "c"])
    }

    /// `fi.mau.meta.instagram.web_captcha`: a script fills the field. The window shows the check's page, and the
    /// bridge's script runs once the person continues.
    @Test func aStepOnlyAScriptCanFillOpensTheWindow() async throws {
        let captcha = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.meta.instagram.web_captcha","cookies":{"url":"https://www.instagram.com/accounts/login/",
         "extract_js":"(1)","fields":[{"id":"captcha_token","required":true,"sources":[{"type":"special","name":"captcha_token"}]}]}}
        """
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": captcha])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://www.instagram.com/accounts/login/")
        #expect(request.script?.wanted.map(\.fieldID) == ["captcha_token"])
        model.cancel()
    }

    @Test func aScriptTheBridgeInsistsOnEndsWithAHint() async {
        let step = Self.instagramCookies.replacingOccurrences(of: #""cookies":{"#, with: #""cookies":{"js_required":true,"#)
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": step])
        await model.begin()
        if case .unsupported = model.phase {} else { Issue.record("no hint: \(model.phase)") }
    }

    /// The password fallback of Instagram can ask about an image the bridge attaches (`pkg/messagix/bloks/selenium.go`).
    @Test func aCaptchaImageTheAppCannotShowEndsWithAHint() async {
        let captcha = """
        {"type":"user_input","login_id":"l","step_id":"s1","user_input":{"fields":[{"id":"code","type":"text","name":"Captcha code"}],
         "attachments":[{"type":"m.image","filename":"captcha.png","content":"ZXJmdW5kZW4="}]}}
        """
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"android"}]}"#, "login/start/android": captcha])
        await model.begin()
        guard case .unsupported(let message) = model.phase else { Issue.record("no hint: \(model.phase)"); return }
        #expect(message.contains("Prüfbild"))
    }

    private static let historyPIN = """
    {"type":"user_input","login_id":"l","step_id":"fi.mau.meta.history_pin",
     "instructions":"Enter your Messenger secure storage PIN to restore encrypted chat history. Leave it empty to continue without restoring history.",
     "user_input":{"fields":[{"id":"pin","type":"password","name":"Secure storage PIN","optional":true,"min_length":6,"max_length":6}]}}
    """

    /// The login stands before this step and `Cancel` does nothing there, so only the empty step lets the bridge finish.
    @Test func leavingTheHistoryPINFinishesTheLoginInsteadOfCancellingIt() async {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/step/l/fi.mau.meta.cookies/cookies": Self.historyPIN,
                                                        "login/step/l/fi.mau.meta.history_pin/user_input": #"{"type":"complete"}"#, "login/cancel/l": "{}"])
        await model.begin()
        await model.submit(["xs": "a", "c_user": "b", "datr": "c"])
        model.cancel()
        await spin(until: FakeBridge.called("history_pin/user_input"))
        #expect(FakeBridge.sent(to: "history_pin/user_input").isEmpty)
        #expect(FakeBridge.called("history_pin/user_input"))
        #expect(!FakeBridge.called("login/cancel/l"))
    }

    /// `fi.mau.meta.history_pin`: Messenger's last step, and only an empty field finishes it for most people.
    @Test func theMessengerHistoryPINCanStayEmpty() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/step/l/fi.mau.meta.cookies/cookies": Self.historyPIN,
                                                        "login/step/l/fi.mau.meta.history_pin/user_input": #"{"type":"complete"}"#])
        await model.begin()
        await model.submit(["xs": "a", "c_user": "b", "datr": "c"])
        let field = try #require(inputFields(model).first)
        #expect(!field.isRequired && field.isSecret)
        if case .input(let prompt, _) = model.phase { #expect(prompt?.contains("leer") == true) }
        await model.submit([:])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    @Test func aSelectFieldOffersItsOptionsAndStartsOnTheFirst() async throws {
        let retry = """
        {"type":"user_input","login_id":"l","step_id":"fi.mau.meta.instagram.inbox_retry",
         "user_input":{"fields":[{"id":"retry","type":"select","name":"Finish signing in","options":["Retry loading inbox"]}]}}
        """
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"android"}]}"#, "login/start/android": retry,
                                                             "login/step/l/fi.mau.meta.instagram.inbox_retry/user_input": #"{"type":"complete"}"#])
        await model.begin()
        let field = try #require(inputFields(model).first)
        #expect(field.options == ["Retry loading inbox"] && field.defaultValue == "Retry loading inbox")
        await model.submit([:])
        #expect(FakeBridge.sent(to: "inbox_retry/user_input") == ["retry": "Retry loading inbox"])
    }

    @Test func leavingTheWindowEndsTheLoginAtTheBridge() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/cancel/l": "{}"])
        await model.begin()
        model.cancel()
        await spin(until: FakeBridge.called("login/cancel/l"))
        #expect(FakeBridge.called("login/cancel/l"))
    }

    @Test func leavingBeforeTheBridgeAnswersEndsTheLoginItOpened() async {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/cancel/l": "{}"])
        FakeBridge.hold("login/start/messenger")
        Task { await model.begin() }
        await spin(until: FakeBridge.isHolding())
        model.cancel()
        FakeBridge.release()
        await spin(until: FakeBridge.called("login/cancel/l"))
        #expect(FakeBridge.called("login/cancel/l"))
        #expect(webRequest(model) == nil) // the late answer brings no window back
    }

    /// The cookies are on their way when the user leaves. Only the empty step finishes a login that answers with the
    /// PIN, and a cancel sent meanwhile would leave that step nothing to finish.
    @Test func aLatePINAnswerFinishesTheLoginTheUserLeft() async {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/step/l/fi.mau.meta.cookies/cookies": Self.historyPIN,
                                                        "login/step/l/fi.mau.meta.history_pin/user_input": #"{"type":"complete"}"#, "login/cancel/l": "{}"])
        await model.begin()
        FakeBridge.hold("fi.mau.meta.cookies/cookies")
        Task { await model.submit(["xs": "a", "c_user": "b", "datr": "c"]) }
        await spin(until: FakeBridge.isHolding())
        model.cancel()
        FakeBridge.release()
        await spin(until: FakeBridge.called("history_pin/user_input"))
        #expect(FakeBridge.called("history_pin/user_input"))
        #expect(!FakeBridge.called("login/cancel/l"))
        #expect(inputFields(model).isEmpty)
    }

    @Test func leavingWhileThePINIsSentSendsNothingBesideIt() async {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies,
                                                        "login/step/l/fi.mau.meta.cookies/cookies": Self.historyPIN,
                                                        "login/step/l/fi.mau.meta.history_pin/user_input": #"{"type":"complete"}"#, "login/cancel/l": "{}"])
        await model.begin()
        await model.submit(["xs": "a", "c_user": "b", "datr": "c"])
        FakeBridge.hold("history_pin/user_input")
        Task { await model.submit(["pin": "123456"]) }
        await spin(until: FakeBridge.isHolding())
        model.cancel()
        FakeBridge.release()
        await spin(seconds: 0.3, until: FakeBridge.count(of: "history_pin/user_input") > 1)
        #expect(FakeBridge.count(of: "history_pin/user_input") == 1)
        #expect(FakeBridge.sent(to: "history_pin/user_input") == ["pin": "123456"])
        #expect(!FakeBridge.called("login/cancel/l"))
    }

    @Test func aLateAnswerToASentStepEndsTheLogin() async {
        let code = #"{"type":"user_input","login_id":"l","step_id":"s2","user_input":{"fields":[{"id":"code","type":"2fa_code","name":"Code"}]}}"#
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": Self.instagramCookies,
                                                             "login/step/l/fi.mau.meta.cookies/cookies": code, "login/cancel/l": "{}"])
        await model.begin()
        FakeBridge.hold("fi.mau.meta.cookies/cookies")
        Task { await model.submit(["sessionid": "a", "csrftoken": "b", "ds_user_id": "c"]) }
        await spin(until: FakeBridge.isHolding())
        model.cancel()
        #expect(!FakeBridge.called("login/cancel/l")) // the step on its way decides
        FakeBridge.release()
        await spin(until: FakeBridge.called("login/cancel/l"))
        #expect(FakeBridge.count(of: "login/cancel/l") == 1)
        #expect(inputFields(model).isEmpty)
    }

    @Test func aRetryEndsTheLoginBeforeIt() async {
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": Self.instagramCookies,
                                                             "login/cancel/l": "{}"])
        await model.begin()
        await model.begin()
        await spin(until: FakeBridge.called("login/cancel/l"))
        #expect(FakeBridge.called("login/cancel/l"))
        #expect(webRequest(model) != nil)
    }

    @Test func aSecondSubmitInTheSameCycleSendsNothing() async {
        let model = login("instagram", .instagram, answers: ["login/flows": #"{"flows":[{"id":"instagram"}]}"#, "login/start/instagram": Self.instagramCookies,
                                                             "login/step/l/fi.mau.meta.cookies/cookies": #"{"type":"complete"}"#])
        await model.begin()
        async let first: Void = model.submit(["sessionid": "a", "csrftoken": "b", "ds_user_id": "c"])
        async let second: Void = model.submit(["sessionid": "a", "csrftoken": "b", "ds_user_id": "c"])
        _ = await (first, second)
        #expect(FakeBridge.count(of: "fi.mau.meta.cookies/cookies") == 1)
    }

    /// What the rooms of a new login are told apart by: the ghosts and bots the running bridges are configured with.
    @Test func theGhostsOfTheRunningBridgesNameTheirService() {
        let server = "messingno.invalid"
        #expect(Network.detect(userIDs: ["@facebook_100000000000001:\(server)"], homeserver: server) == .messenger)
        #expect(Network.detect(userIDs: ["@instagram_17800000000000000:\(server)"], homeserver: server) == .instagram)
        #expect(Network.detect(userIDs: ["@facebookbot:\(server)", "@facebook_1:\(server)"], homeserver: server) == .messenger)
        #expect(Network.detect(userIDs: ["@instagrambot:\(server)"], homeserver: server) == .instagram)
    }

    /// A room with only the bridge bot in it, as before the first ghost arrives, already names its service.
    @Test func theMessengerBotAloneNamesItsService() {
        let server = "messingno.invalid"
        #expect(Network.detect(userIDs: ["@facebookbot:\(server)"], homeserver: server) == .messenger)
    }

    // MARK: The window itself: a real web view and its real cookie store against an invented web page

    /// WebKit answers on the main run loop, which the test process does not run by itself. Between two turns the
    /// main actor stays free for the session and the model.
    private func spin(seconds: Double = 15, until done: @autoclosure () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            turnRunLoop()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func turnRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    private func isDone(_ model: BridgeLoginModel) -> Bool {
        if case .done = model.phase { true } else { false }
    }

    private func wait<T>(_ work: @MainActor @escaping () async -> T) async -> T? {
        var result: T?
        Task { @MainActor in result = await work() }
        await spin(until: result != nil)
        return result
    }

    private func fakeLogin(site: FakeWebsite, final: String = "/messages/") -> BridgeLoginModel {
        let pattern = "^http://127\\\\.0\\\\.0\\\\.1:\(site.port)\(final)$"
        let step = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.meta.cookies",
         "cookies":{"url":"http://127.0.0.1:\(site.port)/login","user_agent":"Erfundener Browser/1.0","wait_for_url_pattern":"\(pattern)",
          "fields":[\(Self.cookieField("xs", "127.0.0.1")),\(Self.cookieField("c_user", "127.0.0.1")),\(Self.cookieField("datr", "127.0.0.1"))]}}
        """
        return login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": step,
                                                   "login/step/l/fi.mau.meta.cookies/cookies": #"{"type":"complete"}"#])
    }

    private func beginWindow(_ model: BridgeLoginModel) async throws -> (BridgeWebLoginRequest, BridgeWebLoginSession, FinishedBox) {
        await model.begin()
        let request = try #require(webRequest(model))
        let finished = FinishedBox()
        let session = BridgeWebLoginSession(request: request) { values in
            finished.values = values
            Task { await model.submit(values) }
        }
        session.start()
        return (request, session, finished)
    }

    @Test func httpOnlyCookiesComeFromTheStoreAndGoToTheBridgeAtTheFinalPage() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeLogin(site: site)
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: finished.values != nil && FakeBridge.called("fi.mau.meta.cookies/cookies"))
        #expect(site.userAgents.contains("Erfundener Browser/1.0"))
        #expect(session.webView.configuration.websiteDataStore.isPersistent == false)
        #expect(FakeBridge.sent(to: "fi.mau.meta.cookies/cookies") == ["xs": FakeWebsite.xs, "c_user": FakeWebsite.cUser, "datr": FakeWebsite.datr])
        await spin(until: isDone(model))
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
        #expect(await wait { await session.remainingData() } == 0)
    }

    @Test func aPageOffTheFinalAddressWaitsForTheUserAndTheStoreIsTheOnlyWitness() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeLogin(site: site, final: "/nie/")
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: session.hasAllCookies)
        #expect(session.hasAllCookies)
        await spin(seconds: 1, until: finished.values != nil)
        #expect(finished.values == nil) // cookies alone do not end the login
        // The script of the page sees no HttpOnly cookie; `xs` below can only come from the store.
        let script = await wait { (try? await session.webView.evaluateJavaScript("document.cookie")) as? String ?? "" }
        #expect(script?.contains("c_user") == true)
        #expect(script?.contains("xs=") == false)
        _ = await wait { await session.finishNow(); return true }
        #expect(finished.values?["xs"] == FakeWebsite.xs)
        #expect(await wait { await session.remainingData() } == 0)
    }

    @Test func anAbortSendsNothingAndLeavesTheStoreEmpty() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeLogin(site: site, final: "/nie/")
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: session.hasAllCookies)
        #expect(await wait { await session.remainingData() }.map { $0 > 0 } == true)
        _ = await wait { await session.discard(); return true }
        #expect(await wait { await session.remainingData() } == 0)
        await spin(seconds: 1, until: finished.values != nil)
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.meta.cookies/cookies"))
    }

    @Test func theWindowSaysWhereThePageStands() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let (_, session, _) = try await beginWindow(fakeLogin(site: site, final: "/nie/"))
        await spin(until: session.host != nil)
        #expect(session.host == "127.0.0.1")
        _ = await wait { await session.discard(); return true }
    }

    @Test func appLinksStayOutOfTheWindowAndPopupsInsideIt() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let (_, session, _) = try await beginWindow(fakeLogin(site: site, final: "/nie/"))
        await spin(until: session.hasAllCookies)
        var decisions: [WKNavigationActionPolicy] = []
        // App links and other sites lead out of the window; a page of the bridge stays.
        for url in ["fb://login", "https://www.instagram.com/", "https://www.messenger.com/t/1", "about:blank"] {
            session.webView(session.webView, decidePolicyFor: FakeNavigation(url: URL(string: url)!)) { decisions.append($0) }
        }
        #expect(decisions == [.cancel, .cancel, .allow, .allow])

        _ = await wait { (try? await session.webView.evaluateJavaScript("window.open('/neben/'); 1")) != nil }
        await spin(until: session.webView.url?.path() == "/neben/")
        #expect(session.webView.url?.path() == "/neben/")
        _ = await wait { await session.discard(); return true }
    }

    @Test func aRefusedSessionLeavesNoValueInThePhase() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeLogin(site: site)
        FakeBridge.refuse("fi.mau.meta.cookies/cookies", status: 400)
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: finished.values != nil)
        await spin(seconds: 3, until: { if case .failed = model.phase { true } else { false } }())
        guard case .failed = model.phase else { Issue.record("no failure: \(model.phase)"); return }
        for value in [FakeWebsite.xs, FakeWebsite.cUser, FakeWebsite.datr] { #expect(!"\(model.phase)".contains(value)) }
        #expect(await wait { await session.remainingData() } == 0)
    }

    @Test func cookieValuesReachNoLog() async throws {
        let start = Date()
        let capture = try OutputCapture()
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeLogin(site: site)
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: finished.values != nil && FakeBridge.called("fi.mau.meta.cookies/cookies"))
        _ = session
        await spin(until: isDone(model))
        let written = capture.finish()
        #expect(finished.values != nil)
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let logged = try store.getEntries(at: store.position(date: start)).map(\.composedMessage).joined(separator: "\n")
        for value in [FakeWebsite.xs, FakeWebsite.cUser, FakeWebsite.datr] {
            #expect(!written.contains(value))
            #expect(!logged.contains(value))
            #expect(!"\(model.phase)".contains(value))
        }
    }

    // MARK: X and Reddit (mautrix-twitter / beeper-reddit)

    /// `GET login/flows` of mautrix-twitter at `d4c7abc`: cookies first, then username/password.
    private static let twitterFlows = """
    {"flows":[{"id":"cookies","name":"Cookies","description":"Log in with your X account using your cookies"},
              {"id":"password","name":"Username/password","description":"Log in with your X username, email, or phone number and password"}]}
    """

    /// `TwitterLogin.start` for flow `cookies` (mautrix-twitter `d4c7abc`, `login.go:478-505`): two cookies without a
    /// cookie domain and no wait pattern. The sign-in window serves it; the hand form stays one click away.
    private static let twitterCookies = """
    {"type":"cookies","login_id":"l","step_id":"fi.mau.twitter.login.enter_cookies",
     "instructions":"Open the Login URL in an Incognito/Private browsing mode. Then, extract the cookies as a JSON object/cURL command copied from the Network tab of your browser's DevTools. After that, close the browser **before** pasting the cookies.\\n\\nFor example: `{\\"ct0\\":\\"123466-...\\",\\"auth_token\\":\\"abcde-...\\"}`",
     "cookies":{"url":"https://x.com/i/flow/login","fields":[
       {"id":"ct0","required":true,"sources":[{"type":"cookie","name":"ct0"}]},
       {"id":"auth_token","required":true,"sources":[{"type":"cookie","name":"auth_token"}]}]}}
    """

    @Test func xOpensTheSignInWindowAndKeepsTheHandFormAsFallback() async throws {
        let model = login("twitter", .x, answers: [
            "login/flows": Self.twitterFlows, "login/start/cookies": Self.twitterCookies,
            "login/step/l/fi.mau.twitter.login.enter_cookies/cookies": #"{"type":"complete"}"#])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == ["cookies", "password"])
        #expect(model.title(of: flows[0]) == "Im Anmeldefenster von x.com")
        #expect(model.title(of: flows[1]) == "Mit Benutzername und Passwort")
        await model.choose(try #require(flows.first { $0.id == "cookies" }))
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://x.com/i/flow/login")
        #expect(request.wanted.map(\.cookie) == ["ct0", "auth_token"])
        #expect(request.wanted.allSatisfy { $0.domain == "x.com" })
        #expect(!request.waitsForFinalPage)
        #expect(request.script == nil)

        model.useManualForm()
        let fields = inputFields(model)
        #expect(fields.map(\.label) == ["Cookie „ct0“", "Cookie „auth_token“"])
        #expect(fields.map(\.isSecret) == [true, true])
        #expect(fields.allSatisfy { $0.help?.contains("Cookies › x.com") == true })
        if case .input(let prompt, _) = model.phase {
            // The bridge's English text about pasting JSON with raw Markdown is not what this form asks for.
            #expect(prompt?.contains("x.com") == true)
            #expect(prompt?.contains("**") == false)
            #expect(prompt?.contains("JSON") == false)
        }
        await model.submit(["ct0": " erfundene-ct0 ", "auth_token": "erfundenes-token"])
        #expect(FakeBridge.sent(to: "fi.mau.twitter.login.enter_cookies/cookies")
                == ["ct0": "erfundene-ct0", "auth_token": "erfundenes-token"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    /// The password flow needs a hidden browser script for X's token; the window shows the step's page and runs that
    /// script only once the person continues.
    @Test func xPasswordFlowRunsItsHiddenStepInTheWindow() async throws {
        let hidden = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.twitter.login.castle_token",
         "cookies":{"url":"https://x.com/robots.txt","wait_for_url_pattern":"^https://x\\\\.com/robots\\\\.txt$",
          "hidden":true,"extract_js":"erfunden","fields":[{"id":"token","required":true,"sources":[{"type":"special","name":"castle"}]}]}}
        """
        let model = login("twitter", .x, answers: ["login/flows": Self.twitterFlows, "login/start/password": hidden])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        await model.choose(try #require(flows.first { $0.id == "password" }))
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://x.com/robots.txt")
        #expect(request.script?.wanted.map(\.fieldID) == ["token"])
        #expect(request.script?.needsPerson == false)
        model.cancel()
    }

    /// `GET login/flows` of beeper/reddit at `62e8dec`: username and password, 2FA as the next step.
    private static let redditFlows = """
    {"flows":[{"id":"fi.mau.reddit.password","name":"Username & password",
               "description":"Log in with your Reddit account. Verification runs in the background."}]}
    """

    private static let redditCredentials = """
    {"type":"user_input","login_id":"l","step_id":"fi.mau.reddit.credentials",
     "instructions":"Enter your Reddit username and password.",
     "user_input":{"fields":[{"id":"username","type":"username","name":"Username"},
                             {"id":"password","type":"password","name":"Password"}]}}
    """

    @Test func redditTakesUsernameAndPasswordAndThenTheTwoFactorCode() async throws {
        let otp = """
        {"type":"user_input","login_id":"l","step_id":"fi.mau.reddit.otp",
         "instructions":"Enter the 6-digit code from your authenticator app.",
         "user_input":{"fields":[{"id":"otp","type":"2fa_code","name":"Authenticator code"}]}}
        """
        let model = login("reddit", .reddit, answers: [
            "login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": Self.redditCredentials,
            "login/step/l/fi.mau.reddit.credentials/user_input": otp,
            "login/step/l/fi.mau.reddit.otp/user_input": #"{"type":"complete"}"#])
        await model.begin()
        #expect(model.title(of: BridgeProvisioningClient.Flow(id: "fi.mau.reddit.password", name: "Username & password", description: nil))
                == "Username & password")
        let fields = inputFields(model)
        #expect(fields.map(\.label) == ["Benutzername", "Passwort"])
        #expect(fields.map(\.isSecret) == [false, true])
        await model.submit(["username": "erfunden", "password": "erfunden"])
        #expect(FakeBridge.sent(to: "fi.mau.reddit.credentials/user_input") == ["username": "erfunden", "password": "erfunden"])
        let code = try #require(inputFields(model).first)
        #expect(code.label == "Zwei-Faktor-Code")
        #expect(code.isSecret)
        await model.submit(["otp": "123456"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    /// `buildCaptchaStep` of beeper/reddit at `62e8dec`: when Reddit asks for a check, the bridge answers with a
    /// hidden `cookies` step whose `extract_js` returns the reCAPTCHA token for the login form.
    private static let redditCaptcha = """
    {"type":"cookies","login_id":"l","step_id":"fi.mau.reddit.captcha_password",
     "instructions":"Verifying with Reddit…",
     "cookies":{"url":"https://www.reddit.com/login/",
      "user_agent":"Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36",
      "hidden":true,
      "extract_js":"(async () => { const token = await window.grecaptcha.enterprise.execute('schluessel', { action: 'v1/web/login_with_password' }); return { 'recaptcha_token': token }; })()",
      "fields":[{"id":"recaptcha_token","required":true,"sources":[{"type":"special","name":"recaptcha"}]},
                {"id":"client_version","required":false,"sources":[{"type":"request_header","name":"X-Reddit-Client-Version","request_url_regex":"https://www\\\\.reddit\\\\.com/svc/"}]}]}}
    """

    /// Reddit's captcha step gets the window with Reddit's own login page, and the person solves the check there.
    @Test func redditCaptchaOpensTheWindowWithTheStepsPage() async throws {
        let model = login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": Self.redditCaptcha])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://www.reddit.com/login/")
        #expect(request.userAgent?.contains("Chrome/148") == true)
        #expect(request.wanted.isEmpty) // no cookie is read for this step
        let script = try #require(request.script)
        #expect(script.wanted.map(\.fieldID) == ["recaptcha_token", "client_version"])
        #expect(script.wanted.map(\.isRequired) == [true, false])
        #expect(script.needsPerson)
        #expect(request.prompt.contains("Melde dich im Fenster an"))
        #expect(request.prompt.contains("löse sie dort"))
        #expect(request.prompt.contains("bestätige unten"))
        #expect(request.prompt.contains("sendet nur, was die Seite liefert"))
        #expect(request.prompt.contains("Pling"))
        #expect(request.isComplete(["recaptcha_token": "erfunden"]))
        #expect(!request.isComplete([:]))
        model.cancel()
    }

    /// A manipulated answer must not point the window — and so the bridge's script — at another site.
    @Test func aCaptchaStepOfAForeignSiteGetsNoWindow() async {
        let step = Self.redditCaptcha.replacingOccurrences(of: "https://www.reddit.com/login/", with: "https://reddit-login.example/")
        let model = login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": step])
        await model.begin()
        #expect(webRequest(model) == nil)
        guard case .unsupported(let message) = model.phase else { Issue.record("no hint: \(model.phase)"); return }
        #expect(message.contains("außerhalb von Reddit"))
    }

    /// A step that needs a cookie as well cannot be finished from the page alone; it keeps the honest hint.
    @Test func aScriptStepThatAlsoNeedsACookieStaysWithTheHint() async {
        let mixed = Self.redditCaptcha.replacingOccurrences(
            of: #"{"id":"client_version""#,
            with: #"{"id":"session","required":true,"sources":[{"type":"cookie","name":"session","cookie_domain":"reddit.com"}]},{"id":"client_version""#)
        #expect(mixed != Self.redditCaptcha)
        let model = login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": mixed])
        await model.begin()
        #expect(webRequest(model) == nil)
        guard case .unsupported(let message) = model.phase else { Issue.record("no hint: \(model.phase)"); return }
        #expect(message.contains("Pling"))
    }

    /// The window itself for a script step: invented page, invented check, the bridge's script reads the value.
    private func fakeScriptLogin(site: FakeWebsite, script: String) -> BridgeLoginModel {
        let step = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.reddit.captcha_password","instructions":"Verifying with Reddit…",
         "cookies":{"url":"http://127.0.0.1:\(site.port)/captcha","hidden":true,"extract_js":"\(script)",
          "fields":[{"id":"recaptcha_token","required":true,"sources":[{"type":"special","name":"recaptcha"}]}]}}
        """
        return login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": step,
                                                  "login/step/l/fi.mau.reddit.captcha_password/cookies": #"{"type":"complete"}"#])
    }

    private func openScriptWindow(_ model: BridgeLoginModel) async throws -> (BridgeWebLoginRequest, BridgeWebLoginSession, FinishedBox) {
        await model.begin()
        let request = try #require(webRequest(model))
        let finished = FinishedBox()
        let session = BridgeWebLoginSession(request: request) { values in
            finished.values = values
            Task { await model.submit(values) }
        }
        session.start()
        return (request, session, finished)
    }

    @Test func theScriptResultGoesToExactlyThisStep() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeScriptLogin(site: site, script: "(async () => ({ recaptcha_token: 'token-' + document.title }))()")
        let (_, session, finished) = try await openScriptWindow(model)
        await spin(until: session.pageReady)
        #expect(finished.values == nil) // nothing runs, and nothing is sent, before the person continues
        #expect(!FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))

        // Without the person's confirmation the app runs no script, even though the page already holds the value.
        _ = await wait { await session.runScript(); return true }
        #expect(session.scriptError?.contains("Bestätige zuerst") == true)
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))

        session.confirm()
        _ = await wait { await session.runScript(); return true }
        await spin(until: FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))
        #expect(finished.values == ["recaptcha_token": "token-Erfundene Pruefung"])
        #expect(FakeBridge.sent(to: "fi.mau.reddit.captcha_password/cookies") == ["recaptcha_token": "token-Erfundene Pruefung"])
        await spin(until: isDone(model))
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
        #expect(await wait { await session.remainingData() } == 0)
    }

    @Test func aScriptThatFailsSendsNothingAndSaysWhy() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeScriptLogin(site: site, script: "(async () => { throw new Error('erfunden') })()")
        let (_, session, finished) = try await openScriptWindow(model)
        await spin(until: session.pageReady)
        session.confirm()
        _ = await wait { await session.runScript(); return true }
        #expect(session.scriptError?.contains("Prüfskript") == true)
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))
    }

    @Test func aScriptWithoutAValueSendsNothingAndAsksForTheCheck() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeScriptLogin(site: site, script: "(async () => ({}))()")
        let (_, session, finished) = try await openScriptWindow(model)
        await spin(until: session.pageReady)
        session.confirm()
        _ = await wait { await session.runScript(); return true }
        #expect(session.scriptError?.contains("gültigen Wert") == true)
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))
    }

    /// A check nobody finishes does not hang the login: it ends with a message, and nothing was sent.
    @Test func aCheckNobodyFinishesTimesOutWithoutSending() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        BridgeWebLoginSession.scriptDeadline = .milliseconds(150)
        defer { BridgeWebLoginSession.scriptDeadline = .seconds(600) }
        let model = fakeScriptLogin(site: site, script: "(async () => ({ recaptcha_token: 'x' }))()")
        let (_, session, finished) = try await openScriptWindow(model)
        await spin(until: session.timedOut)
        #expect(session.timedOut)
        _ = await wait { await session.runScript(); return true } // a timed-out step sends nothing
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.reddit.captcha_password/cookies"))
    }

    /// A reload starts the page again, so the person gets the full time again instead of an expired window.
    @Test func aReloadStartsTheChecksDeadlineAgain() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        BridgeWebLoginSession.scriptDeadline = .milliseconds(200)
        defer { BridgeWebLoginSession.scriptDeadline = .seconds(600) }
        let model = fakeScriptLogin(site: site, script: "(async () => ({ recaptcha_token: 'x' }))()")
        let (_, session, _) = try await openScriptWindow(model)
        await spin(until: session.timedOut)
        #expect(session.timedOut)
        session.reload()
        #expect(!session.timedOut)
        _ = await wait { await session.discard(); return true }
    }

    /// A reload shows the page anew: the confirmation of the earlier page does not carry over.
    @Test func aReloadAsksForTheConfirmationAgain() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = fakeScriptLogin(site: site, script: "(async () => ({ recaptcha_token: 'x' }))()")
        let (_, session, _) = try await openScriptWindow(model)
        await spin(until: session.pageReady)
        session.confirm()
        #expect(session.confirmed)
        session.reload()
        #expect(!session.confirmed)
        _ = await wait { await session.discard(); return true }
    }

    /// The window stays on Reddit; only its captcha frame may come from Google.
    @Test func theScriptWindowStaysWithRedditAndItsCaptcha() async throws {
        let model = login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": Self.redditCaptcha])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.mayShow(URL(string: "https://www.reddit.com/login/")!))
        #expect(!request.mayShow(URL(string: "https://accounts.google.com/")!))
        #expect(request.mayLoadInFrame(URL(string: "https://www.google.com/recaptcha/enterprise/anchor?k=erfunden")!))
        #expect(request.mayLoadInFrame(URL(string: "https://www.gstatic.com/recaptcha/releases/x/recaptcha__de.js")!))
        #expect(!request.mayLoadInFrame(URL(string: "https://evil.example/")!))

        // The delegate itself decides, for the main frame and for a real subframe of WebKit.
        let site = try FakeWebsite()
        defer { site.stop() }
        let frame = try await subframeForTests(site)
        let session = BridgeWebLoginSession(request: request) { _ in }
        var decisions: [WKNavigationActionPolicy] = []
        for (url, subframe) in [("https://accounts.google.com/", false), ("https://www.reddit.com/login/", false),
                                ("https://www.google.com/recaptcha/enterprise/anchor?k=1", true),
                                ("https://evil.example/", true), ("about:blank", true)] {
            let navigation = FakeNavigation(url: URL(string: url)!, frame: subframe ? frame : nil)
            session.webView(session.webView, decidePolicyFor: navigation) { decisions.append($0) }
        }
        #expect(decisions == [.cancel, .allow, .allow, .cancel, .allow])
        _ = await wait { await session.discard(); return true }
        model.cancel()
    }

    /// Cookie steps keep the subframes they had before the script step existed; they can set no cookie for the
    /// bridge's domain, and their values still come from the store by name.
    @Test func aCookieStepKeepsItsSubframes() async throws {
        let model = login("meta", .messenger, answers: ["login/flows": #"{"flows":[{"id":"messenger"}]}"#, "login/start/messenger": Self.messengerCookies])
        await model.begin()
        let request = try #require(webRequest(model))
        let site = try FakeWebsite()
        defer { site.stop() }
        let frame = try await subframeForTests(site)
        let session = BridgeWebLoginSession(request: request) { _ in }
        var decisions: [WKNavigationActionPolicy] = []
        for url in ["https://apps.example/rahmen", "https://www.messenger.com/t/1"] {
            session.webView(session.webView, decidePolicyFor: FakeNavigation(url: URL(string: url)!, frame: frame)) { decisions.append($0) }
        }
        #expect(decisions == [.allow, .allow])
        _ = await wait { await session.discard(); return true }
        model.cancel()
    }

    /// A page with an iframe: the sampler below takes the subframe WebKit reports for it.
    private func subframeForTests(_ site: FakeWebsite) async throws -> WKFrameInfo {
        let sampler = FrameSampler()
        let view = WKWebView()
        view.navigationDelegate = sampler
        view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(site.port)/rahmen")!))
        await spin(until: sampler.frame != nil)
        let frame = try #require(sampler.frame)
        view.navigationDelegate = nil
        return frame
    }

    @Test func anAbortEndsTheLoginWithAClearMessage() async throws {
        let model = login("reddit", .reddit, answers: ["login/flows": Self.redditFlows, "login/start/fi.mau.reddit.password": Self.redditCaptcha,
                                                      "login/cancel/l": "{}"])
        await model.begin()
        #expect(webRequest(model) != nil)
        model.abort()
        guard case .failed(let message) = model.phase else { Issue.record("no message: \(model.phase)"); return }
        #expect(message.contains("Abgebrochen"))
        #expect(message.contains("erneut versuchen"))
        await spin(until: FakeBridge.called("login/cancel/l"))
        #expect(FakeBridge.called("login/cancel/l"))
    }

    // MARK: Discord (mautrix-discord, bridgev2 branch 786d320)

    /// `GET login/flows` of the bridgev2 branch: browser (id `token`), QR, debug token, machine.
    private static let discordFlows = """
    {"flows":[{"id":"token","name":"Browser","description":"Log in to your Discord account in a web browser."},
              {"id":"qr","name":"QR Code","description":"Scan a QR code with the Discord mobile app to log in."},
              {"id":"DEBUG_USERINPUT_token","name":"Token","description":"Provide a Discord user token to connect with."},
              {"id":"machine","name":"Email/Phone & Password","description":"Log in with an email or phone number and a password."}]}
    """

    private static let discordQR = """
    {"type":"display_and_wait","login_id":"l","step_id":"fi.mau.discord.qr",
     "instructions":"On your phone, find “Scan QR Code” in Discord’s settings.",
     "display_and_wait":{"type":"qr","data":"erfundener-discord-qr-inhalt"}}
    """

    private static let discordCredentials = """
    {"type":"user_input","login_id":"l","step_id":"fi.mau.discord.creds",
     "instructions":"Log in with Discord.",
     "user_input":{"fields":[{"id":"username_or_phone","type":"username","name":"Email or phone number"},
                             {"id":"password","type":"password","name":"Password"}]}}
    """

    @Test func discordHidesTokenFlowsAndReachesQRAndPassword() async throws {
        let model = login("discord", .discord, answers: [
            "login/flows": Self.discordFlows, "login/start/qr": Self.discordQR,
            "login/start/machine": Self.discordCredentials,
            "login/step/l/fi.mau.discord.creds/user_input": #"{"type":"complete"}"#])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == ["token", "machine", "qr"])
        #expect(model.title(of: flows[0]) == "Im Anmeldefenster von discord.com (empfohlen)")
        #expect(model.title(of: flows[2]) == "QR-Code mit der Discord-App")
        #expect(model.detail(of: flows[2])?.contains("Anmeldefenster") == true)
        #expect(model.title(of: flows[1]) == "Mit E-Mail oder Telefon und Passwort")

        await model.choose(try #require(flows.first { $0.id == "machine" }))
        let fields = inputFields(model)
        #expect(fields.map(\.id) == ["username_or_phone", "password"])
        #expect(fields.map(\.label) == ["E-Mail oder Telefonnummer", "Passwort"])
        #expect(fields.map(\.isSecret) == [false, true])
        await model.submit(["username_or_phone": "erfunden@example.org", "password": "erfunden"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    @Test func discordQRIsTheNativeLogin() async throws {
        let model = login("discord", .discord, answers: ["login/flows": Self.discordFlows, "login/start/qr": Self.discordQR])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        await model.choose(try #require(flows.first { $0.id == "qr" }))
        guard case .display(let kind, let data, _) = model.phase else { Issue.record("no QR step: \(model.phase)"); return }
        model.cancel()
        #expect(kind == "qr" && data == "erfundener-discord-qr-inhalt")
        #expect(model.displayNote(for: kind).contains("native Discord-Anmeldung"))
    }

    /// Discord starts as an inactive tile and only the live provisioning probe enables it. No fixed
    /// `isAvailable: true` may make a missing bridge look ready.
    @Test func discordIsEnabledByTheLiveProbeNotByTheStaticCatalog() async throws {
        let bridge = try #require(BridgeInfo.all.first { $0.id == "discord" })
        #expect(bridge.isAvailable == false)
        let model = login("discord", .discord, answers: ["login/flows": Self.discordFlows])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else {
            Issue.record("live probe did not reach the bridge: \(model.phase)"); return
        }
        #expect(flows.map(\.id) == ["token", "machine", "qr"])
    }

    // MARK: Cookie bridges in the sign-in window: X without a final page, LinkedIn with request headers

    /// Starts the chosen flow and opens the real window on it, as `BridgeWebLoginView` does.
    private func openWindow(_ model: BridgeLoginModel, flow: String) async throws -> (BridgeWebLoginSession, FinishedBox) {
        await model.begin()
        if case .chooseFlow(let flows) = model.phase { await model.choose(try #require(flows.first { $0.id == flow })) }
        let request = try #require(webRequest(model))
        let finished = FinishedBox()
        let session = BridgeWebLoginSession(request: request) { values in
            finished.values = values
            Task { await model.submit(values) }
        }
        session.start()
        await spin(until: session.pageReady)
        return (session, finished)
    }

    /// The person signs in: the invented page sets the session as a real sign-in would.
    private func signIn(_ session: BridgeWebLoginSession, at path: String) async {
        _ = await wait { (try? await session.webView.evaluateJavaScript("location.href = '\(path)'; 1")) != nil }
    }

    /// mautrix-twitter: the window ends once both cookies are there and stay put, then the X-Chat PIN follows as a
    /// German form. The guest `ct0` X sets before the sign-in alone sends nothing.
    @Test func xSignsInThroughTheWindowWithoutAFinalPage() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let step = #"""
        {"type":"cookies","login_id":"l","step_id":"fi.mau.twitter.login.enter_cookies",
         "instructions":"Open the Login URL in an Incognito/Private browsing mode.",
         "cookies":{"url":"http://127.0.0.1:\#(site.port)/x/login","fields":[
           {"id":"ct0","required":true,"sources":[{"type":"cookie","name":"ct0"}]},
           {"id":"auth_token","required":true,"sources":[{"type":"cookie","name":"auth_token"}]}]}}
        """#
        let pin = #"""
        {"type":"user_input","login_id":"l","step_id":"fi.mau.twitter.login.juicebox_pin",
         "instructions":"Invalid passcode. You have 2 guesses remaining.\n\nTo retrieve your encrypted messages, please enter your passcode below. For more information see: https://help.x.com/en/using-x/about-chat",
         "user_input":{"fields":[{"type":"2fa_code","id":"pin","name":"Passcode","pattern":"^[0-9]{4}$","min_length":4,"max_length":4}]}}
        """#
        let model = login("twitter", .x, answers: [
            "login/flows": Self.twitterFlows, "login/start/cookies": step,
            "login/step/l/fi.mau.twitter.login.enter_cookies/cookies": pin,
            "login/step/l/fi.mau.twitter.login.juicebox_pin/user_input": #"{"type":"complete"}"#])
        let (session, finished) = try await openWindow(model, flow: "cookies")
        await spin(seconds: 1, until: finished.values != nil)
        #expect(finished.values == nil) // the guest ct0 alone is no sign-in
        #expect(!session.hasAllCookies)

        await signIn(session, at: "/x/signed-in")
        await spin(until: finished.values != nil && FakeBridge.called("fi.mau.twitter.login.enter_cookies/cookies"))
        #expect(FakeBridge.sent(to: "fi.mau.twitter.login.enter_cookies/cookies")
                == ["ct0": FakeWebsite.ct0, "auth_token": FakeWebsite.authToken])
        #expect(await wait { await session.remainingData() } == 0)

        await spin(until: !inputFields(model).isEmpty)
        guard case .input(let prompt, let fields) = model.phase else { Issue.record("no PIN step: \(model.phase)"); return }
        #expect(prompt?.hasPrefix("Die PIN stimmt nicht. Du hast noch 2 Versuche.\n\nGib deine X-Chat-PIN ein") == true)
        #expect(fields.map(\.label) == ["X-Chat-PIN (4 Ziffern)"])
        #expect(fields.first?.isSecret == true)
        await model.submit(["pin": "1234"])
        #expect(FakeBridge.sent(to: "fi.mau.twitter.login.juicebox_pin/user_input") == ["pin": "1234"])
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
    }

    /// `CookieLogin.Start` of mautrix-linkedin (`ff697e9`, `pkg/connector/login.go:89-160`) with the addresses moved to
    /// the invented site: the Cookie header and two headers LinkedIn's own script sets, plus the browser's headers.
    private static func linkedInCookies(port: UInt16) -> String {
        let base = "http://127.0.0.1:\(port)"
        return #"""
        {"type":"cookies","login_id":"l","step_id":"fi.mau.linkedin.login.enter_cookies",
         "instructions":"Enter a JSON object with your cookies, or a cURL command copied from browser devtools. It is recommended that you use a tab opened in Incognito/Private browsing mode and close the browser **before** pasting the cookies.",
         "cookies":{"url":"\#(base)/li/login",
          "extract_js":"Promise.resolve({\"fi.mau.linkedin.login.header.user-agent\": navigator.userAgent})",
          "wait_for_url_pattern":"^http://127\\.0\\.0\\.1:\#(port)/li/feed.*$",
          "fields":[
           {"id":"fi.mau.linkedin.login.cookie_header","required":true,"pattern":"\\bJSESSIONID=[^;]+",
            "sources":[{"type":"request_header","name":"Cookie","request_url_regex":"\#(base)/li/"}]},
           {"id":"fi.mau.linkedin.login.x_li_track","required":true,"pattern":"clientVersion",
            "sources":[{"type":"request_header","name":"X-LI-Track","request_url_regex":"\#(base)/li/"}]},
           {"id":"fi.mau.linkedin.login.x_li_page_instance","required":true,"pattern":"urn:li:page",
            "sources":[{"type":"request_header","name":"X-LI-Page-Instance","request_url_regex":"\#(base)/li/"}]},
           {"id":"fi.mau.linkedin.login.header.user-agent","required":false,
            "sources":[{"type":"request_header","name":"User-Agent","request_url_regex":"^http://127\\.0\\.0\\.1:\#(port)/li/"},
                       {"type":"special","name":"fi.mau.linkedin.login.header.user-agent"}]},
           {"id":"fi.mau.linkedin.login.header.sec-ch-ua","required":false,
            "sources":[{"type":"request_header","name":"Sec-Ch-Ua","request_url_regex":"^http://127\\.0\\.0\\.1:\#(port)/li/"}]}]}}
        """#
    }

    private static let linkedInFlows = """
    {"flows":[{"id":"cookies","name":"Cookies","description":"Log in using cookies from linkedin.com"},
              {"id":"password","name":"Email and password","description":"Log in using your email/phone and password"}]}
    """

    /// LinkedIn without developer tools: the window derives the Cookie header from its store, notes `X-LI-Track` and
    /// `X-LI-Page-Instance` as the page sends them, and hands exactly the declared values to the bridge. A header to
    /// another address, a value off its pattern and an undeclared header are not taken.
    @Test func linkedInHeadersComeFromTheWindowNotFromThePerson() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let model = login("linkedin", .linkedin, answers: [
            "login/flows": Self.linkedInFlows, "login/start/cookies": Self.linkedInCookies(port: site.port),
            "login/step/l/fi.mau.linkedin.login.enter_cookies/cookies": #"{"type":"complete"}"#])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(model.title(of: flows[0]) == "Im Anmeldefenster von linkedin.com")
        let (session, finished) = try await openWindow(model, flow: "cookies")
        guard case .webLogin(let request) = model.phase else { Issue.record("no window: \(model.phase)"); return }
        #expect(request.script == nil) // the user-agent snippet alone does not make this a script step
        #expect(request.waitsForFinalPage)
        #expect(request.headers.map(\.header) == ["cookie", "x-li-track", "x-li-page-instance", "user-agent", "sec-ch-ua"])

        await spin(seconds: 1, until: finished.values != nil)
        #expect(finished.values == nil)
        await signIn(session, at: "/li/signed-in")
        await spin(until: finished.values != nil && FakeBridge.called("fi.mau.linkedin.login.enter_cookies/cookies"))
        let sent = FakeBridge.sent(to: "fi.mau.linkedin.login.enter_cookies/cookies")
        #expect(Set(sent.keys) == ["fi.mau.linkedin.login.cookie_header", "fi.mau.linkedin.login.x_li_track",
                                   "fi.mau.linkedin.login.x_li_page_instance", "fi.mau.linkedin.login.header.user-agent"])
        let cookieHeader = sent["fi.mau.linkedin.login.cookie_header"] ?? ""
        #expect(cookieHeader.contains("JSESSIONID=\(FakeWebsite.jsessionID)"))
        #expect(cookieHeader.contains("li_at=\(FakeWebsite.liAt)")) // HttpOnly: from the store, not the page
        #expect(sent["fi.mau.linkedin.login.x_li_track"] == FakeWebsite.liTrack)
        #expect(sent["fi.mau.linkedin.login.x_li_page_instance"] == FakeWebsite.liPage)
        #expect(sent["fi.mau.linkedin.login.header.user-agent"] == session.webView.customUserAgent)
        #expect(!sent.values.contains { $0.contains("falsch") || $0.contains("kaputt") || $0.contains("nie-senden") })
        await spin(until: isDone(model))
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
        #expect(await wait { await session.remainingData() } == 0)

        // Nothing of the session stays with the app: no default, no shared cookie, no shared cache entry.
        let secrets = [FakeWebsite.liAt, FakeWebsite.liTrack, FakeWebsite.liPage, "ajax:0000000000000042"]
        let defaults = "\(UserDefaults.standard.dictionaryRepresentation())"
        let shared = (HTTPCookieStorage.shared.cookies ?? []).map(\.value).joined(separator: "\n")
        for secret in secrets {
            #expect(!defaults.contains(secret))
            #expect(!shared.contains(secret))
            #expect(!"\(model.phase)".contains(secret))
        }
    }

    /// A header report is checked against the bridge's names, addresses and patterns, whatever the page claims.
    @Test func onlyDeclaredHeadersAtDeclaredAddressesCount() throws {
        let step = try JSONDecoder().decode(BridgeProvisioningClient.Step.self, from: Data(Self.linkedInCookies(port: 8).utf8))
        let request = try #require(BridgeWebLoginRequest(step: step, domains: ["linkedin.com"], service: "LinkedIn", network: .linkedin))
        let api = try #require(URL(string: "http://127.0.0.1:8/li/voyager/api/me"))
        #expect(request.field(forHeader: "x-li-track", value: FakeWebsite.liTrack, url: api) == "fi.mau.linkedin.login.x_li_track")
        #expect(request.field(forHeader: "X-LI-Track", value: #"{"ohne":"version"}"#, url: api) == nil)
        #expect(request.field(forHeader: "X-LI-Track", value: FakeWebsite.liTrack,
                              url: try #require(URL(string: "http://127.0.0.1:8/fremd/"))) == nil)
        #expect(request.field(forHeader: "Authorization", value: "Bearer erfunden", url: api) == nil)
        // Browser headers never come from a page report: a page could claim any Cookie it likes.
        #expect(request.field(forHeader: "Cookie", value: "JSESSIONID=erfunden", url: api) == nil)
        #expect(request.tappedHeaders == ["x-li-page-instance", "x-li-track"])
    }

    @Test func bridgeTextIsGermanAndItsMarkdownIsFormatting() {
        #expect(BridgeText.german("Invalid passcode. You have 1 guess remaining.") == "Die PIN stimmt nicht. Du hast noch 1 Versuch.")
        #expect(BridgeText.german("Verifying with Reddit…") == "Reddit prüft die Anmeldung …")
        #expect(BridgeText.german("Something new from a bridge.") == "Something new from a bridge.")
        let formatted = BridgeText.formatted("Schließe den Browser, **bevor** du `ct0` einfügst.\nZweite Zeile")
        let plain = String(formatted.characters)
        #expect(plain == "Schließe den Browser, bevor du ct0 einfügst.\nZweite Zeile")
        #expect(formatted.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    // MARK: Slack (mautrix-slack v26.10+dev.6ffd02f1, `pkg/connector/login-cookie.go`)

    /// `ExtractSlackTokenJS` of mautrix-slack at `6ffd02f1`, unchanged: it waits until the signed-in page keeps a
    /// token in `localStorage.localConfig_v2` and answers `{ auth_token }`.
    private static let slackExtractJS = #"""
    new Promise(resolve => {
    	let mautrixSlackTokenCheckInterval
    	let useSlackInBrowserClicked = false
    	function mautrixFindSlackToken() {
    		// Automatically click the "Use Slack in Browser" button
    		if (/\.slack\.com$/.test(window.location.host)) {
    			const link = document?.querySelector?.(".p-ssb_redirect__body")?.querySelector?.(".c-link")
    			if (link && !useSlackInBrowserClicked) {
    				location.href = link.getAttribute("href")
    				useSlackInBrowserClicked = true
    			}
    		}
    		if (!localStorage.localConfig_v2?.includes("xoxc-")) {
    			return
    		}
    		const auth_token = Object.values(JSON.parse(localStorage.localConfig_v2).teams)[0].token
    		window.clearInterval(mautrixSlackTokenCheckInterval)
    		resolve({ auth_token })
    	}
    	mautrixSlackTokenCheckInterval = window.setInterval(mautrixFindSlackToken, 1000)
    })
    """#

    /// `GetLoginFlows` of mautrix-slack at `6ffd02f1`.
    private static let slackFlows = """
    {"flows":[{"id":"email","name":"Email"},{"id":"token","name":"Auth token & cookie"},{"id":"app","name":"Slack app"}]}
    """

    /// `slackTokenCookiesParams` of mautrix-slack at `6ffd02f1`, for `url` and the cookie's domain.
    private static func slackTokenStep(url: String = "https://slack.com/signin", cookieDomain: String = "slack.com") -> String {
        let step: [String: Any] = [
            "type": "cookies", "login_id": "l", "step_id": "fi.mau.slack.login.enter_auth_token",
            "instructions": "Enter a JSON object with your auth token and cookie token, or a cURL command copied from browser devtools.",
            "cookies": [
                "url": url, "extract_js": slackExtractJS,
                "fields": [
                    ["id": "auth_token", "required": true, "pattern": "^xoxc-.+$",
                     "sources": [["type": "special", "name": "fi.mau.slack.auth_token"],
                                 ["type": "request_body", "name": "token",
                                  "request_url_regex": #"^https://.+?\.slack\.com/api/(client|experiments|api|users|teams|conversations)\..+$"#]]],
                    ["id": "cookie_token", "required": true, "pattern": "^xoxd-[a-zA-Z0-9/+=]+$",
                     "sources": [["type": "cookie", "name": "d", "cookie_domain": cookieDomain]]],
                ],
            ] as [String: Any],
        ]
        let data = try! JSONSerialization.data(withJSONObject: step)
        return String(decoding: data, as: UTF8.self)
    }

    /// Slack's window flow comes first; the e-mail flow stays behind it, and the app flow stays out.
    @Test func slackOffersItsSignInWindowFirst() async throws {
        let model = login("slack", .slack, answers: ["login/flows": Self.slackFlows])
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else { Issue.record("no flow choice: \(model.phase)"); return }
        #expect(flows.map(\.id) == ["token", "email"])
        #expect(model.title(of: flows[0]) == "Im Anmeldefenster von slack.com (empfohlen)")
        #expect(model.detail(of: flows[0])?.contains("Empfohlen") == true)
    }

    /// The token step opens the window on slack.com: the bridge's script reads the token, the store the cookie `d`.
    /// The person does nothing but sign in; no hand form, no developer tools.
    @Test func slackTokenStepOpensTheWindowThatReadsByItself() async throws {
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"token"}]}"#, "login/start/token": Self.slackTokenStep()])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.url.absoluteString == "https://slack.com/signin")
        let script = try #require(request.script)
        #expect(script.runsByItself)
        #expect(!script.needsPerson)
        #expect(script.wanted.map(\.fieldID) == ["auth_token"])
        #expect(request.wanted.map(\.cookie) == ["d"])
        #expect(request.wanted.first?.domain == "slack.com")
        #expect(request.prompt.contains("von selbst"))
        // Both values are needed; the cookie comes decoded, as Slack and the bridge's pattern want it.
        let stored = request.values(from: [cookie("d", "xoxd-erfunden%2Bwert%3D", domain: ".slack.com")])
        #expect(stored == ["cookie_token": "xoxd-erfunden+wert="])
        #expect(!request.isComplete(stored))
        #expect(!request.isComplete(["auth_token": "xoxc-1-2-3-abc"]))
        #expect(request.isComplete(stored.merging(["auth_token": "xoxc-1-2-3-abc"]) { a, _ in a }))
        // A `d` of a look-alike domain is not Slack's.
        #expect(request.values(from: [cookie("d", "xoxd-fremd", domain: "slack.com.example")]).isEmpty)
        // The window stays on Slack; the sign-in's check may load in a frame.
        #expect(request.mayShow(URL(string: "https://app.slack.com/client/T1")!))
        #expect(request.mayShow(URL(string: "https://erfunden.slack.com/ssb/redirect")!))
        #expect(!request.mayShow(URL(string: "https://slack.com.example/signin")!))
        #expect(request.mayLoadInFrame(URL(string: "https://www.google.com/recaptcha/api2/anchor")!))
        // A sign-in that leads off Slack (Google, SSO) stays out of the main frame.
        #expect(request.decide(URL(string: "https://accounts.google.com/o/oauth2/auth")!, isMainFrame: true) == .cancel)
        #expect(request.decide(URL(string: "https://evil.example/")!, isMainFrame: true) == .cancel)
        #expect(request.prompt.contains("SSO"))
    }

    /// Slack's e-mail flow asks for a reCAPTCHA (`slackCaptchaStep`): it opens the window too, instead of asking for a
    /// `captcha_token` by hand (user report 16.11.2026). Its script draws the check, so "Weiter" comes before it.
    @Test func slackEmailCaptchaOpensTheWindowNotTheHandForm() async throws {
        let captcha = """
        {"type":"cookies","login_id":"l","step_id":"fi.mau.slack.login.email.captcha",
         "cookies":{"url":"https://slack.com/signin","extract_js":"(config => ({ captcha_token: 'x' }))({})",
          "fields":[{"id":"captcha_token","required":true,"sources":[{"type":"special","name":"captcha_token"}]}]}}
        """
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"email"}]}"#, "login/start/email": captcha])
        await model.begin()
        let request = try #require(webRequest(model))
        #expect(request.script?.needsPerson == false)
        #expect(request.script?.showsCheckItself == true)
        #expect(request.script?.runsByItself == false)
        #expect(request.prompt.contains("Weiter"))
        #expect(inputFields(model).isEmpty)
    }

    /// The real window against an invented Slack: sign-in, redirect with the HttpOnly `d`, then the client page that
    /// keeps the token. The values reach the bridge without a press, and the store is empty afterwards.
    @Test func slackWindowHandsTokenAndCookieToTheBridgeByItself() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let step = Self.slackTokenStep(url: "http://127.0.0.1:\(site.port)/slack/signin", cookieDomain: "127.0.0.1")
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"token"}]}"#, "login/start/token": step,
                                                     "login/step/l/fi.mau.slack.login.enter_auth_token/cookies": #"{"type":"complete"}"#])
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: FakeBridge.called("fi.mau.slack.login.enter_auth_token/cookies"))
        let sent = FakeBridge.sent(to: "fi.mau.slack.login.enter_auth_token/cookies")
        #expect(sent == ["auth_token": FakeWebsite.slackToken, "cookie_token": "xoxd-erfunden+wert="])
        #expect(finished.values?["auth_token"] == FakeWebsite.slackToken)
        await spin(until: isDone(model))
        if case .done = model.phase {} else { Issue.record("login did not finish: \(model.phase)") }
        #expect(await wait { await session.remainingData() } == 0)
    }

    /// The token is there before the store holds `d` (set by the client a moment later, without a new page): the
    /// window asks the store again and sends both once they are there.
    @Test func slackWindowWaitsForTheCookieThatComesLate() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let step = Self.slackTokenStep(url: "http://127.0.0.1:\(site.port)/slack/spaet", cookieDomain: "127.0.0.1")
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"token"}]}"#, "login/start/token": step,
                                                     "login/step/l/fi.mau.slack.login.enter_auth_token/cookies": #"{"type":"complete"}"#])
        let (_, session, _) = try await beginWindow(model)
        await spin(until: FakeBridge.called("fi.mau.slack.login.enter_auth_token/cookies"))
        #expect(FakeBridge.sent(to: "fi.mau.slack.login.enter_auth_token/cookies")
                == ["auth_token": FakeWebsite.slackToken, "cookie_token": "xoxd-spaet"])
        #expect(await wait { await session.remainingData() } == 0)
    }

    /// Without the session cookie the token alone is not a login: nothing goes to the bridge.
    @Test func slackWindowSendsNothingWithoutTheSessionCookie() async throws {
        let site = try FakeWebsite()
        defer { site.stop() }
        let step = Self.slackTokenStep(url: "http://127.0.0.1:\(site.port)/slack/client", cookieDomain: "127.0.0.1")
        let model = login("slack", .slack, answers: ["login/flows": #"{"flows":[{"id":"token"}]}"#, "login/start/token": step])
        let (_, session, finished) = try await beginWindow(model)
        await spin(until: session.scriptError != nil)
        #expect(session.scriptError?.contains("noch nicht vollständig") == true)
        #expect(finished.values == nil)
        #expect(!FakeBridge.called("fi.mau.slack.login.enter_auth_token/cookies"))
        _ = await wait { await session.discard(); return true }
        #expect(await wait { await session.remainingData() } == 0)
    }
}

@MainActor private final class FinishedBox { var values: [String: String]? }

/// A main-frame navigation; WebKit itself gives a page's app link no outcome a test could tell from a blocked one.
private final class FakeNavigation: WKNavigationAction {
    private let target: URLRequest
    private let frame: WKFrameInfo?
    init(url: URL, frame: WKFrameInfo? = nil) {
        target = URLRequest(url: url)
        self.frame = frame
    }
    override var request: URLRequest { target }
    override var targetFrame: WKFrameInfo? { frame }
}

/// A subframe's `WKFrameInfo` is handed out by WebKit only to a delegate. The tests take one from a real page and
/// reuse it, so the window's policy is checked on the delegate path instead of a reimplemented rule.
@MainActor private final class FrameSampler: NSObject, WKNavigationDelegate {
    private(set) var frame: WKFrameInfo?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false { frame = action.targetFrame }
        decisionHandler(.allow)
    }
}

/// Everything written to stdout and stderr of this process until `finish`.
private final class OutputCapture {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let saved: [Int32]

    init() throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        fflush(nil)
        saved = [dup(1), dup(2)]
        let handle = try FileHandle(forWritingTo: file)
        dup2(handle.fileDescriptor, 1)
        dup2(handle.fileDescriptor, 2)
        try handle.close()
    }

    func finish() -> String {
        fflush(nil)
        dup2(saved[0], 1)
        dup2(saved[1], 2)
        saved.forEach { close($0) }
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }
}

/// A login page with invented values. `/login` sets a cookie for visitors and walks on to `/messages/`, as a successful
/// sign-in does, setting the session cookie HttpOnly on the way.
private final class FakeWebsite: @unchecked Sendable {
    static let xs = "erfundenes-xs-5f1c"
    static let cUser = "100000000000042"
    static let datr = "erfundenes-datr-77ab"
    // X (mautrix-twitter): a guest ct0 before the sign-in, a new one and the HttpOnly auth_token with it.
    static let ct0 = "erfundene-ct0-91d2"
    static let authToken = "erfundenes-auth-token-3c7e"
    // LinkedIn: JSESSIONID is quoted as on linkedin.com, li_at is HttpOnly; the headers are what its script sets.
    static let jsessionID = "\"ajax:0000000000000042\""
    static let liAt = "erfundenes-li-at-6a0f"
    static let liTrack = #"{"clientVersion":"1.13.0","mpVersion":"1.13.0","osName":"web"}"#
    static let liPage = "urn:li:page:d_flagship3_feed;erfunden"
    // Slack (mautrix-slack): the HttpOnly `d` arrives URL-encoded, the client page keeps the token in local storage.
    static let slackToken = "xoxc-1-2-3-erfunden"

    private let listener: NWListener
    private let lock = NSLock()
    private var agents: [String] = []
    var userAgents: [String] { lock.withLock { agents } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else { return connection.cancel() }
            let lines = request.components(separatedBy: "\r\n")
            let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            if let agent = lines.first(where: { $0.lowercased().hasPrefix("user-agent:") }) {
                self.lock.withLock { self.agents.append(agent.dropFirst(11).trimmingCharacters(in: .whitespaces)) }
            }
            connection.send(content: Data(Self.answer(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func answer(_ path: String) -> String {
        switch path {
        case "/login":
            return response("302 Found", ["Location: /signed-in", "Set-Cookie: datr=\(datr); Path=/"])
        case "/signed-in":
            return response("302 Found", ["Location: /messages/", "Set-Cookie: xs=\(xs); Path=/; HttpOnly", "Set-Cookie: c_user=\(cUser); Path=/"])
        case "/x/login":
            return response("200 OK", ["Content-Type: text/html", "Set-Cookie: ct0=erfundene-gast-ct0; Path=/"],
                            body: "<html><body>Erfundene X-Anmeldung</body></html>")
        case "/x/signed-in":
            return response("302 Found", ["Location: /x/home", "Set-Cookie: ct0=\(ct0); Path=/",
                                          "Set-Cookie: auth_token=\(authToken); Path=/; HttpOnly"])
        case "/li/login":
            return response("200 OK", ["Content-Type: text/html", "Set-Cookie: JSESSIONID=\(jsessionID); Path=/"],
                            body: "<html><body>Erfundene LinkedIn-Anmeldung</body></html>")
        case "/li/signed-in":
            return response("302 Found", ["Location: /li/feed/", "Set-Cookie: li_at=\(liAt); Path=/; HttpOnly"])
        case "/li/feed/":
            // First a header to another address and one off its pattern, then the real ones by fetch, by `Request`
            // and by XHR, and a header the bridge never asked for.
            let script = """
            fetch('/fremd/api', { headers: { 'X-LI-Track': '{"clientVersion":"falsch"}' } });
            fetch('/li/voyager/api/a', { headers: { 'X-LI-Page-Instance': 'kaputt' } });
            fetch(new Request('/li/voyager/api/me', { headers: new Headers({ 'X-LI-Track': '\(liTrack)' }) }));
            const xhr = new XMLHttpRequest();
            xhr.open('GET', '/li/voyager/api/b');
            xhr.setRequestHeader('x-li-page-instance', '\(liPage)');
            xhr.setRequestHeader('X-Geheim', 'nie-senden');
            xhr.send();
            """
            return response("200 OK", ["Content-Type: text/html"], body: "<html><body>Erfundener Feed<script>\(script)</script></body></html>")
        case "/slack/signin":
            // The invented sign-in finishes on its own, as a person's would, and moves on to the redirect.
            return response("200 OK", ["Content-Type: text/html"],
                            body: "<html><body>Erfundene Slack-Anmeldung<script>setTimeout(() => { location.href = '/slack/signed-in' }, 200)</script></body></html>")
        case "/slack/signed-in":
            return response("302 Found", ["Location: /slack/client", "Set-Cookie: d=xoxd-erfunden%2Bwert%3D; Path=/; HttpOnly"])
        case "/slack/spaet":
            // Token at once, the cookie only after the script found it: as a single-page client sets it.
            let config = #"{"teams":{"T1":{"token":"\#(slackToken)"}}}"#
            return response("200 OK", ["Content-Type: text/html"],
                            body: "<html><body>Erfundener Slack-Client<script>localStorage.localConfig_v2 = '\(config)'; setTimeout(() => { document.cookie = 'd=xoxd-spaet; path=/' }, 2500)</script></body></html>")
        case "/slack/client":
            let config = #"{"teams":{"T1":{"token":"\#(slackToken)"}}}"#
            return response("200 OK", ["Content-Type: text/html"],
                            body: "<html><body>Erfundener Slack-Client<script>setTimeout(() => { localStorage.localConfig_v2 = '\(config)' }, 200)</script></body></html>")
        case "/captcha":
            return response("200 OK", ["Content-Type: text/html"],
                            body: "<html><head><title>Erfundene Pruefung</title></head><body><p>Erfundene Prüfung</p></body></html>")
        case "/rahmen":
            return response("200 OK", ["Content-Type: text/html"],
                            body: "<html><body><iframe src=\"/neben/\"></iframe></body></html>")
        default:
            return response("200 OK", ["Content-Type: text/html"], body: "<html><body>Erfundene Nachrichten</body></html>")
        }
    }

    private static func response(_ status: String, _ headers: [String], body: String = "") -> String {
        (["HTTP/1.1 \(status)"] + headers + ["Content-Length: \(body.utf8.count)", "Connection: close"]).joined(separator: "\r\n") + "\r\n\r\n" + body
    }
}
