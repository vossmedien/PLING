import Foundation

/// Client for the mautrix bridgev2 provisioning API (v3), authenticated with the user's Matrix access token.
/// The homeserver's reverse proxy exposes it as `<homeserver>/_messingno/bridge/<bridge>/…`.
public struct BridgeProvisioningClient: Sendable {
    public struct Flow: Decodable, Equatable, Sendable {
        public let id: String
        public let name: String?
        public let description: String?
    }

    /// One step of a login process.
    public struct Step: Decodable, Sendable {
        public struct CookieField: Decodable, Sendable {
            public struct Source: Decodable, Sendable {
                public let type: String?
                public let name: String?
                public let cookie_domain: String?
                public let request_url_regex: String?
            }
            public let id: String
            public let required: Bool?
            public let sources: [Source]?
            public let pattern: String?
        }
        /// A cookie the bridge wants set before `url` loads, to continue a session started elsewhere.
        public struct InitialCookie: Decodable, Sendable {
            public let name: String
            public let value: String
            public let domain: String
            public let path: String?
            public let secure: Bool?
            public let http_only: Bool?
        }
        public struct Cookies: Decodable, Sendable {
            public let url: String?
            public let fields: [CookieField]
            public let user_agent: String?
            public let wait_for_url_pattern: String?
            public let extract_js: String?
            public let hidden: Bool?
            public let js_required: Bool?
            public let initial_cookies: [InitialCookie]?
        }
        public struct DisplayAndWait: Decodable, Sendable { public let type: String?; public let data: String? }
        public struct UserInput: Decodable, Sendable {
            public struct Field: Decodable, Sendable {
                public let id: String
                public let name: String?
                public let type: String?
                public let description: String?
                public let optional: Bool?
                public let default_value: String?
                public let options: [String]?
            }
            /// An image or audio the fields ask about, such as a captcha. Only their presence matters to the app.
            public struct Attachment: Decodable, Sendable {}
            public let fields: [Field]
            public let attachments: [Attachment]?
        }
        public struct Complete: Decodable, Sendable { public let user_login_id: String? }

        public let type: String
        public let login_id: String?
        public let step_id: String?
        public let instructions: String?
        public let cookies: Cookies?
        public let display_and_wait: DisplayAndWait?
        public let user_input: UserInput?
        public let complete: Complete?

        public var isComplete: Bool { type == "complete" }
    }

    public struct ProvisioningError: Error, LocalizedError, Equatable {
        public let status: Int
        public let code: String?
        public let message: String?
        public var errorDescription: String? { message ?? "Die Bridge hat die Anmeldung abgelehnt (\(status))." }
    }

    public let baseURL: URL
    public let bridge: String
    public let userID: String
    public let accessToken: String
    public var session: URLSession = .shared

    public init(homeserver: URL, bridge: String, userID: String, accessToken: String) {
        self.baseURL = homeserver
        self.bridge = bridge
        self.userID = userID
        self.accessToken = accessToken
    }

    func url(_ path: String, query extra: [String: String] = [:]) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("_messingno/bridge/\(bridge)/v3/\(path)"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "user_id", value: userID)] + extra.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps.url!
    }

    public struct Whoami: Decodable, Sendable {
        public struct Login: Decodable, Sendable {
            public let id: String?
            public let name: String?
            /// Room of the login's personal filtering space (`personal_filtering_spaces`). The space's `m.space.child`
            /// events name the rooms of exactly this login.
            public let spaceRoom: String?
            /// The login's last bridge state (`state.state_event`, older bridges only the flat `state_event`), e.g.
            /// `CONNECTED`, `TRANSIENT_DISCONNECT`, `BAD_CREDENTIALS`, `LOGGED_OUT` (mautrix-go `RespWhoamiLogin`).
            public let stateEvent: String?

            private enum CodingKeys: String, CodingKey { case id, name, spaceRoom = "space_room", state, stateEvent = "state_event" }
            private struct State: Decodable {
                let stateEvent: String?
                private enum CodingKeys: String, CodingKey { case stateEvent = "state_event" }
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decodeIfPresent(String.self, forKey: .id)
                name = try container.decodeIfPresent(String.self, forKey: .name)
                spaceRoom = try container.decodeIfPresent(String.self, forKey: .spaceRoom)
                let state = try? container.decodeIfPresent(State.self, forKey: .state)
                stateEvent = state?.stateEvent ?? (try? container.decodeIfPresent(String.self, forKey: .stateEvent))
            }

            public init(id: String?, name: String?, spaceRoom: String?, stateEvent: String? = nil) {
                self.id = id
                self.name = name
                self.spaceRoom = spaceRoom
                self.stateEvent = stateEvent
            }

            /// The service ended this login: it stays listed until it is deleted or paired again.
            public var istAbgemeldet: Bool { ["BAD_CREDENTIALS", "LOGGED_OUT"].contains(stateEvent ?? "") }
        }
        public let logins: [Login]?
    }

    /// Every login of this bridge for the signed-in user, as the bridge reports it (login ID, remote name, space).
    public func loginInfo() async throws -> [Whoami.Login] {
        try await send("GET", "whoami", body: nil, as: Whoami.self).logins ?? []
    }

    /// True when this bridge has at least one login for the current user.
    public func hasLogin() async -> Bool {
        !((try? await loginInfo()) ?? []).isEmpty
    }

    public func flows() async throws -> [Flow] {
        struct R: Decodable { let flows: [Flow] }
        return try await send("GET", "login/flows", body: nil, as: R.self).flows
    }

    /// Starts a login flow. `loginID` names an existing login that this flow re-authenticates: mautrix-go then hands
    /// the login process an override (`bridgev2/matrix/provisioning.go`, `GetExplicitLoginForRequest`) and the bridge
    /// replaces that login's credentials instead of creating a second account. It never logs the old login out; only
    /// a different remote account does that, and the bridge then says so itself.
    public func start(flow: String, loginID: String? = nil) async throws -> Step {
        try await send("POST", "login/start/\(flow)", query: loginID.map { ["login_id": $0] } ?? [:],
                       body: [String: String](), as: Step.self)
    }

    /// Submits a step. `kind` is the step type: "cookies", "user_input" or "display_and_wait".
    public func submit(step: Step, kind: String, values: [String: String]) async throws -> Step {
        guard let login = step.login_id, let id = step.step_id else {
            throw ProvisioningError(status: 0, code: nil, message: "Ungültiger Anmeldeschritt.")
        }
        return try await send("POST", "login/step/\(login)/\(id)/\(kind)", body: kind == "display_and_wait" ? nil : values, as: Step.self)
    }

    /// One person the bridge can reach. `dmRoomID` is set when a direct chat with this person already exists, so the
    /// app opens that room instead of creating a second one.
    public struct Contact: Decodable, Hashable, Identifiable, Sendable {
        public let id: String
        public let name: String?
        public let avatarURL: String?
        public let identifiers: [String]?
        public let mxid: String?
        public let dmRoomID: String?

        private enum CodingKeys: String, CodingKey {
            case id, name, identifiers, mxid
            case avatarURL = "avatar_url"
            case dmRoomID = "dm_room_mxid"
        }

        public var displayName: String {
            let clean = name.map { Fremdtext.saeubere($0, grenze: 200) } ?? ""
            if !clean.isEmpty { return clean }
            if let identifier = identifiers?.first(where: { !$0.isEmpty }) { return identifier }
            return mxid ?? id
        }

        /// What the bridge needs to create the chat: the network user id, not the Matrix ghost.
        public var identifier: String { id }
    }

    /// Contacts of one login, existing direct chats first. Bridges without a contact list answer 501; the caller
    /// keeps to the rooms it already knows then.
    public func contacts(loginID: String) async throws -> [Contact] {
        struct R: Decodable { let contacts: [Contact]? }
        let values = try await send("GET", "contacts", query: ["login_id": loginID], body: nil, as: R.self).contacts ?? []
        return Self.existingChatsFirst(values)
    }

    /// Searches the service's own directory. The query goes only to the logged-in bridge.
    public func searchUsers(loginID: String, query: String) async throws -> [Contact] {
        struct R: Decodable { let results: [Contact]? }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await send("POST", "search_users", query: ["login_id": loginID],
                              body: ["query": trimmed], as: R.self).results ?? []
    }

    private static let pathSegment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    /// Opens the existing direct chat or creates it. The returned `dm_room_mxid` is the room to select.
    public func createDM(loginID: String, identifier: String) async throws -> Contact {
        let path = "create_dm/\(identifier.addingPercentEncoding(withAllowedCharacters: Self.pathSegment) ?? identifier)"
        return try await send("POST", path, query: ["login_id": loginID], body: [String: String](), as: Contact.self)
    }

    private static func existingChatsFirst(_ contacts: [Contact]) -> [Contact] {
        contacts.enumerated().sorted { lhs, rhs in
            let left = lhs.element.dmRoomID?.isEmpty == false
            let right = rhs.element.dmRoomID?.isEmpty == false
            if left != right { return left }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Ends a login the user walked away from, so the bridge does not hold it until its timeout.
    public func cancel(loginID: String) async throws {
        struct Empty: Decodable {}
        _ = try await send("POST", "login/cancel/\(loginID)", body: [String: String](), as: Empty.self)
    }

    public func logins() async throws -> [String] {
        struct R: Decodable { let login_ids: [String]? }
        return try await send("GET", "logins", body: nil, as: R.self).login_ids ?? []
    }

    public func logout(loginID: String) async throws {
        struct Empty: Decodable {}
        _ = try await send("POST", "logout/\(loginID)", body: [String: String](), as: Empty.self)
    }

    /// A QR step long-polls until the phone confirms, and a bridge may hold the answer while the code is displayed.
    /// The Meta login step waits up to a minute for the connection alone; the bridge's own login process lives 30
    /// minutes (`bridgev2/matrix/provisioninglogin.go`). A short client timeout would cancel the wait at the bridge
    /// (`context canceled`) and look like a failed login.
    static func timeout(forPost path: String) -> TimeInterval {
        if path.hasSuffix("display_and_wait") { return 600 }
        return path.hasPrefix("login/step/") ? 300 : 60
    }

    private func send<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:],
                                    body: [String: String]?, as: T.Type) async throws -> T {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = method == "POST" ? Self.timeout(forPost: path) : 60
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let err = try? JSONDecoder().decode(MatrixErrorBody.self, from: data)
            throw ProvisioningError(status: status, code: err?.errcode, message: err?.error)
        }
        if data.isEmpty, let empty = try? JSONDecoder().decode(T.self, from: Data("{}".utf8)) { return empty }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private struct MatrixErrorBody: Decodable {
    let errcode: String?
    let error: String?
}
