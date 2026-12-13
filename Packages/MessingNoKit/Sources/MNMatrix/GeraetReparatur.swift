import Foundation

/// The legacy Matrix login-token contract. Credentials never become error text or log output.
struct GeraetReparatur: Sendable {
    enum Fehler: Error, Equatable {
        case abgebrochen, antwort, nichtUnterstuetzt, uia, passwort, abgelaufen, begrenzt
        var text: String {
            switch self {
            case .abgebrochen: "Die Reparatur wurde abgebrochen."
            case .antwort: "Der Server konnte die neue Anmeldung nicht vorbereiten. Der alte Stand bleibt erhalten."
            case .nichtUnterstuetzt: "Dieser Server unterstützt die Anmeldung über die bestehende Sitzung nicht."
            case .uia: "Der Server verlangt eine zusätzliche Bestätigung, die Pling hier nicht unterstützt."
            case .passwort: "Der Server hat das Matrix-Konto-Passwort nicht akzeptiert."
            case .abgelaufen: "Die Anmeldefreigabe ist abgelaufen. Starte die Reparatur erneut."
            case .begrenzt: "Der Server begrenzt neue Anmeldungen. Versuche die Reparatur später erneut."
            }
        }
    }
    struct Token: Sendable {
        let wert: String
        let ende: ContinuousClock.Instant
        func pruefen(jetzt: ContinuousClock.Instant = .now) throws {
            guard jetzt < ende else { throw Fehler.abgelaufen }
        }
    }
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    let transport: Transport
    init(transport: @escaping Transport = Self.senden) { self.transport = transport }

    private struct Antwort: Decodable { let login_token: String; let expires_in_ms: Int64 }
    private struct UIA: Decodable {
        struct Flow: Decodable { let stages: [String] }
        let session: String?
        let flows: [Flow]
        let completed: [String]?
        func bietet(_ stage: String) -> Bool {
            flows.contains { $0.stages.filter { !(completed ?? []).contains($0) } == [stage] }
        }
    }
    private struct Anmeldung: Decodable {
        let user_id: String; let device_id: String; let access_token: String; let refresh_token: String?
    }

    func token(fuer alt: StoredSession, passwort: @MainActor () async -> String?) async throws -> Token {
        let pfad = "/_matrix/client/v1/login/get_token"
        var beginn = ContinuousClock.now
        var (data, response) = try await anfrage(alt, pfad, [:], bearer: true)
        if response.statusCode == 401 {
            guard let uia = try? JSONDecoder().decode(UIA.self, from: data) else { throw Fehler.antwort }
            var auth: [String: Any] = [:]
            if let session = uia.session { auth["session"] = session }
            if uia.bietet("m.login.dummy") {
                auth["type"] = "m.login.dummy"
            } else if uia.bietet("m.login.password") {
                guard let password = await passwort(), !password.isEmpty else { throw Fehler.abgebrochen }
                auth["type"] = "m.login.password"
                auth["identifier"] = ["type": "m.id.user", "user": alt.userID]
                auth["password"] = password
            } else { throw Fehler.uia }
            // UIA time precedes token issuance; measure the TTL from the authenticated request.
            beginn = .now
            (data, response) = try await anfrage(alt, pfad, ["auth": auth], bearer: true)
            if response.statusCode == 401 || response.statusCode == 403 {
                throw auth["password"] == nil ? Fehler.uia : Fehler.passwort
            }
        }
        try status(response.statusCode)
        guard let antwort = try? JSONDecoder().decode(Antwort.self, from: data), !antwort.login_token.isEmpty,
              antwort.expires_in_ms > 0, antwort.expires_in_ms <= 86_400_000 else { throw Fehler.antwort }
        // Conservative one-day ceiling rejects nonsensical server TTLs without overflowing the monotonic clock.
        // Count from the request start, so network and UIA time can never extend the server's lifetime.
        let token = Token(wert: antwort.login_token, ende: beginn + .milliseconds(antwort.expires_in_ms))
        try token.pruefen()
        return token
    }

    func anmelden(_ token: Token, fuer alt: StoredSession, geraetename: String) async throws -> StoredSession {
        try token.pruefen()
        let (data, response) = try await anfrage(alt, "/_matrix/client/v3/login", [
            "type": "m.login.token", "token": token.wert, "initial_device_display_name": geraetename,
        ], bearer: false)
        try status(response.statusCode)
        guard let neu = try? JSONDecoder().decode(Anmeldung.self, from: data) else { throw Fehler.antwort }
        guard neu.user_id == alt.userID, !neu.device_id.isEmpty, neu.device_id != alt.deviceID,
              !neu.access_token.isEmpty else {
            // The server already created a session: sign it out instead of leaving an unnoticed device behind.
            // Never with the old device's id, whose logout would end the session being repaired. Ceiling: a login
            // the server processed but whose answer never arrived (timeout) cannot be found here; the device list
            // in Settings shows it.
            if !neu.device_id.isEmpty, neu.device_id != alt.deviceID, !neu.access_token.isEmpty,
               neu.access_token != alt.accessToken {
                _ = try? await anfrage(alt, "/_matrix/client/v3/logout", [:], bearer: true, token: neu.access_token)
            }
            throw Fehler.antwort
        }
        return StoredSession(homeserverURL: alt.homeserverURL, userID: neu.user_id, deviceID: neu.device_id,
                             accessToken: neu.access_token, refreshToken: neu.refresh_token)
    }

    private func status(_ code: Int) throws {
        switch code {
        case 200: break
        case 429: throw Fehler.begrenzt
        case 404, 405: throw Fehler.nichtUnterstuetzt
        default: throw Fehler.antwort
        }
    }
    private func anfrage(_ alt: StoredSession, _ pfad: String, _ body: [String: Any], bearer: Bool,
                         token: String? = nil) async throws
        -> (Data, HTTPURLResponse) {
        guard let url = URL(string: alt.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + pfad),
              ["https", "http"].contains(url.scheme), url.host != nil else { throw Fehler.antwort }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if bearer { request.setValue("Bearer \(token ?? alt.accessToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await transport(request)
    }
    private static func senden(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: .ephemeral, delegate: OhneUmleitung(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Fehler.antwort }
        return (data, http)
    }
    /// A redirect must never forward a password or login token to another endpoint.
    private final class OhneUmleitung: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
