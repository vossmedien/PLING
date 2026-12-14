import Foundation
import MNCore

/// Where the rules of the notification setting stand, for the settings page.
public enum PushRuleState: Equatable, Sendable {
    case idle
    case applying(done: Int, total: Int)
    case notSaved
    case unreachable
    case incomplete(notSilenced: Int, notRestored: Int)

    /// What the user has to know. A failure must not look as if the setting had worked.
    public var message: String? {
        switch self {
        case .idle, .applying:
            return nil
        case .notSaved:
            return "Die Einstellung konnte nicht gespeichert werden. Es bleibt bei der bisherigen."
        case .unreachable:
            return "Die Einstellung hat den Server noch nicht erreicht. Bis dahin kommen Mitteilungen wie zuvor."
        case .incomplete(let notSilenced, let notRestored):
            var parts: [String] = []
            if notSilenced > 0 { parts.append(notSilenced == 1 ? "1 Chat meldet weiter, obwohl er still sein soll." : "\(notSilenced) Chats melden weiter, obwohl sie still sein sollen.") }
            if notRestored > 0 { parts.append(notRestored == 1 ? "1 Chat bleibt still, obwohl er melden soll." : "\(notRestored) Chats bleiben still, obwohl sie melden sollen.") }
            return parts.joined(separator: " ")
        }
    }
}

/// The app's own push rules on the homeserver. The iPhone only hears what the server pushes, and the extension may
/// not drop a push, so a quiet room needs a rule. One rule per room with an id of its own: a mistake reaches one room,
/// and a reset can never touch anything else. docs/MITTEILUNGEN.md has the reasons.
enum PushRuleSync {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let prefix = "org.example.pling.quiet."
    /// A build without the finer choices removes every rule under `prefix` it does not ask for. A rule only the finer
    /// choices ask for stands here, out of its sight, see `Family`.
    static let finePrefix = "org.example.pling.fine."
    /// A silence stands in its own family: it is the one rule this build lifts even for a room it has not judged yet,
    /// so a finer choice must never share its prefix.
    static let silencePrefix = "org.example.pling.silence."
    /// Status and broadcast feeds never count as unread. Their rule stands apart from the notification setting:
    /// it is written for every detected feed, without a user decision.
    static let statusPrefix = "org.example.pling.status."
    /// The one global rule for reaction hints on the phone. Not a room rule: it names no chat.
    static let reactionsRuleID = "org.example.pling.reactions"
    /// The run stops here: a server that refuses three times in a row will not take the remaining hundreds.
    static let failuresInARow = 3
    private static let longestWait = Duration.seconds(30)
    private static let pathComponent = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    /// `override` comes before the server's mention rule and silences everything, `underride` comes after it and
    /// before the rules for plain messages, so a mention still gets through.
    enum Kind: String, CaseIterable, Sendable {
        case override, underride
    }

    enum Failure: Error, Equatable {
        case badHomeserver
        case status(Int)
        case malformed
    }

    /// `quiet` holds the rules every build agrees on, `fine` the ones only a build with the finer choices wants,
    /// `status` the feeds that are never unread, `silence` a running mute.
    enum Family: String, CaseIterable, Sendable {
        case quiet, fine, status, silence

        var prefix: String {
            switch self {
            case .quiet: PushRuleSync.prefix
            case .fine: PushRuleSync.finePrefix
            case .status: PushRuleSync.statusPrefix
            case .silence: PushRuleSync.silencePrefix
            }
        }
    }

    struct Rule: Hashable, Sendable {
        var room: String
        var kind: Kind
        var family = Family.quiet
    }

    /// Rules to change. Deletions come first, so a run cut short ends on the loud side.
    struct Plan: Equatable, Sendable {
        var deletions: [Rule] = []
        var additions: [Rule] = []

        var isEmpty: Bool { deletions.isEmpty && additions.isEmpty }
        var count: Int { deletions.count + additions.count }

        /// `decided` are the rooms this device can judge, all of them when nil. A room it has not classified yet
        /// keeps whatever rule it has. `families` limits the run to those rule kinds: a status-only run must not
        /// touch the rules of the notification setting.
        init(actual: Set<Rule>, wanted: [String: Kind], fine: [String: Kind] = [:], status: Set<String> = [],
             silence: Set<String> = [], decided: Set<String>?,
             families: Set<Family> = Set(Family.allCases)) {
            let wantedRules = Set(wanted.map { Rule(room: $0.key, kind: $0.value) }
                                    + fine.map { Rule(room: $0.key, kind: $0.value, family: .fine) }
                                    + status.map { Rule(room: $0, kind: .override, family: .status) }
                                    + silence.map { Rule(room: $0, kind: .override, family: .silence) })
            let sichtbar = actual.filter { families.contains($0.family) }
            // A silence rule stands alone and is the only one this build may lift without judging the room. Every
            // other family keeps the old guard: a room it has not classified keeps whatever rule it has.
            deletions = sichtbar.filter {
                !wantedRules.contains($0) && (decided?.contains($0.room) != false || $0.family == .silence)
            }.sorted(by: Self.order)
            additions = wantedRules.filter { families.contains($0.family) }.subtracting(actual).sorted(by: Self.order)
        }

        init(actual: Set<Rule>, target: Target, families: Set<Family> = Set(Family.allCases)) {
            self.init(actual: actual, wanted: target.wanted, fine: target.fine, status: target.status,
                      silence: target.silence, decided: target.decided, families: families)
        }

        private static func order(_ lhs: Rule, _ rhs: Rule) -> Bool {
            (lhs.room, lhs.kind.rawValue, lhs.family.rawValue) < (rhs.room, rhs.kind.rawValue, rhs.family.rawValue)
        }
    }

    struct Outcome: Equatable, Sendable {
        /// Rooms that should be quiet and keep notifying.
        var notSilenced = 0
        /// Rooms that should notify and stay quiet.
        var notRestored = 0

        var isClean: Bool { notSilenced == 0 && notRestored == 0 }
    }

    struct Target: Equatable, Sendable {
        var wanted: [String: Kind]
        var fine: [String: Kind] = [:]
        /// Status and broadcast feeds, silent on the server whatever the notification setting says.
        var status: Set<String> = []
        /// Rooms under a running silence, in their own family so an ended silence can lift them without judging.
        var silence: Set<String> = []
        /// Nil means every rule of the app goes.
        var decided: Set<String>?
    }

    /// Everything of the app in the account's rule set: the per-room rules and the state of the global reaction rule.
    /// Read in one answer, so a reconcile cannot judge the two against different snapshots. A rule that exists but is
    /// disabled or has older conditions counts as not right and is repaired.
    struct Bestand: Equatable, Sendable {
        var rooms: Set<Rule> = []
        var reactionsVorhanden = false
        var reactionsAktiv = false
        var reactionsPasst = false
        /// The rule that keeps a bridge's invite off the phone (`einladungRule`): there, enabled and as this build
        /// writes it.
        var einladung = false

        /// The rule exists, is enabled and carries exactly the conditions/actions this build writes.
        var reactions: Bool { reactionsVorhanden && reactionsAktiv && reactionsPasst }
    }

    /// Only such a room may be silenced: `m.bridge` has been looked at and agrees with the service, and the server has
    /// said enough for the rest. Until then a guess must not swallow anything, a message too many is the safe side.
    static func isCertain(_ room: RoomSummary, index: BridgeRoomIndex) -> Bool {
        !room.isInvite && room.isKnownWell && index.knows(room.id) && (index.type(of: room.id) == nil) == (room.network == .matrix)
    }

    /// The rules a policy asks for, for the rooms it can judge. Status and broadcast feeds are always silenced:
    /// they are never unread, and their server count must not reach the badge.
    static func target(rooms: [RoomSummary], policy: NotificationPolicy, index: BridgeRoomIndex) -> Target {
        let certain = rooms.filter { isCertain($0, index: index) }
        let status = Set(certain.filter(\.isStatusFeed).map(\.id))
        guard !policy.isDefault else {
            // Without a setting only the status rules are this device's business; a room it cannot judge stays.
            return Target(wanted: [:], status: status, decided: status.isEmpty ? nil : status)
        }
        var wanted: [String: Kind] = [:]
        var fine: [String: Kind] = [:]
        for room in certain where !policy.mutes(room) {
            guard let kind = policy.pushRule(for: room) else { continue }
            if policy.olderBuildRule(for: room) == kind { wanted[room.id] = kind } else { fine[room.id] = kind }
        }
        // A silence is the user's explicit order and needs no classification: every room of a silenced service — or
        // every room, for a silenced app — gets its rule, also one this build has not judged yet. Its own family is
        // what lets an ended silence lift the rule again without disturbing a finer choice.
        let decided = Set(certain.map(\.id)).union(policy.alwaysRooms)
        var silence: Set<String> = []
        for room in rooms where !room.isInvite && policy.mutes(room) {
            // Not in `decided`: a room this device has not judged keeps the rule another device wrote for it.
            // The silence's own family is added and lifted without that judgement.
            silence.insert(room.id)
        }
        // A chat that is to notify always loses its rule also before it is certain: that is the loud side.
        return Target(wanted: wanted, fine: fine, status: status, silence: silence, decided: decided)
    }

    static func ruleID(room: String, family: Family = .quiet) -> String { family.prefix + room }

    /// The server matches `?` against the room's first character. An exact pattern would make the SDK report the room
    /// as muted and delete the rule along with a mute (`notification_settings/rules.rs`).
    static func pattern(room: String) -> String { "?" + room.dropFirst() }

    static func base(_ homeserver: String) -> String {
        homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/_matrix/client/v3/pushrules"
    }

    static func authorized(_ url: URL, method: String, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func request(_ rule: Rule, method: String, homeserver: String, accessToken: String) throws -> URLRequest {
        let id = ruleID(room: rule.room, family: rule.family).addingPercentEncoding(withAllowedCharacters: pathComponent) ?? ""
        guard let url = URL(string: "\(base(homeserver))/global/\(rule.kind.rawValue)/\(id)") else { throw Failure.badHomeserver }
        var request = authorized(url, method: method, accessToken: accessToken)
        if method == "PUT" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let condition = ["kind": "event_match", "key": "room_id", "pattern": pattern(room: rule.room)]
            request.httpBody = try JSONSerialization.data(withJSONObject: ["conditions": [condition], "actions": [String]()] as [String: Any])
        }
        return request
    }

    /// What the server holds, nil when nothing was ever saved.
    static func readPolicy(session: StoredSession, with transport: Transport) async throws -> Data? {
        let root = session.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let user = session.userID.addingPercentEncoding(withAllowedCharacters: pathComponent) ?? ""
        guard let url = URL(string: "\(root)/_matrix/client/v3/user/\(user)/account_data/\(NotificationPolicy.eventType)") else { throw Failure.badHomeserver }
        let (data, response) = try await transport(authorized(url, method: "GET", accessToken: session.accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404, isNotFound(data) { return nil }
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return data
    }

    /// A 404 from something in front of the server says nothing about what is saved.
    private static func isNotFound(_ data: Data) -> Bool {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return answer?["errcode"] as? String == "M_NOT_FOUND"
    }

    /// The app's rules, read by hand: everything else in the answer is dropped right here.
    static func decode(_ data: Data) throws -> Set<Rule> { try bestand(data).rooms }

    static func bestand(_ data: Data, userID: String? = nil) throws -> Bestand {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let global = json["global"] as? [String: Any] else { throw Failure.malformed }
        var bestand = Bestand()
        for kind in Kind.allCases {
            for rule in global[kind.rawValue] as? [[String: Any]] ?? [] {
                if let id = rule["rule_id"] as? String, id == reactionsRuleID, kind == .override {
                    bestand.reactionsVorhanden = true
                    bestand.reactionsAktiv = rule["enabled"] as? Bool ?? true
                    if let userID { bestand.reactionsPasst = rulePasst(rule, userID: userID) }
                    continue
                }
                if let id = rule["rule_id"] as? String, id == einladungRuleID, kind == .override {
                    bestand.einladung = (rule["enabled"] as? Bool ?? true)
                        && userID.map { jsonGleich(rule["conditions"], einladungRule(userID: $0)["conditions"])
                            && jsonGleich(rule["actions"], einladungRule(userID: $0)["actions"]) } == true
                    continue
                }
                guard let id = rule["rule_id"] as? String, let family = Family.allCases.first(where: { id.hasPrefix($0.prefix) }) else { continue }
                bestand.rooms.insert(Rule(room: String(id.dropFirst(family.prefix.count)), kind: kind, family: family))
            }
        }
        return bestand
    }

    /// The server may reorder keys in what it returns; compare the two structures as JSON with sorted keys.
    private static func rulePasst(_ rule: [String: Any], userID: String) -> Bool {
        let expected = reactionRule(userID: userID)
        let frueher: [Any] = ["notify", ["set_tweak": "sound", "value": "default"]]
        return jsonGleich(rule["conditions"], expected["conditions"])
            && (jsonGleich(rule["actions"], expected["actions"]) || jsonGleich(rule["actions"], frueher))
    }

    static func jsonGleich(_ links: Any?, _ rechts: Any?) -> Bool {
        guard let links, let rechts,
              let a = try? JSONSerialization.data(withJSONObject: links, options: [.sortedKeys]),
              let b = try? JSONSerialization.data(withJSONObject: rechts, options: [.sortedKeys]) else { return false }
        return a == b
    }

    static func read(homeserver: String, accessToken: String, with transport: Transport) async throws -> Set<Rule> {
        try await readBestand(homeserver: homeserver, accessToken: accessToken, with: transport).rooms
    }

    static func readBestand(homeserver: String, accessToken: String, with transport: Transport) async throws -> Bestand {
        try await readBestand(homeserver: homeserver, accessToken: accessToken, userID: nil, with: transport)
    }

    static func readBestand(homeserver: String, accessToken: String, userID: String?,
                            with transport: Transport) async throws -> Bestand {
        guard let url = URL(string: base(homeserver) + "/") else { throw Failure.badHomeserver }
        let (data, response) = try await transport(authorized(url, method: "GET", accessToken: accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return try bestand(data, userID: userID)
    }

    /// The global rule that lets a reaction on one of the user's own messages reach APNs. `.m.rule.reaction` suppresses
    /// reactions by default; this `override` stands before it. The related event is matched with MSC3664, because only
    /// the target's sender tells an own message from a foreign one — and the server cannot see that in an encrypted
    /// room. Tuwunel 1.9.4 evaluates it only with `msc3664_related_event_match` on; without support the rule matches
    /// nothing, so the phone stays quiet rather than showing foreign reactions.
    static func reactionRule(userID: String) -> [String: Any] {
        // Ruma and Tuwunel know MSC3664 only under its unstable condition kind; the related event's `sender` is
        // matched against the own user id.
        let related: [String: Any] = ["kind": "im.nheko.msc3664.related_event_match", "rel_type": "m.annotation",
                                      "key": "sender", "pattern": userID]
        let conditions: [[String: Any]] = [["kind": "event_match", "key": "type", "pattern": "m.reaction"], related]
        // The app's own sound for new rules. Sygnal ignores tweaks for `event_id_only` (the extension sets the sound), so a
        // rule with the old `default` still counts as right: no rewrite, and no back and forth with an older build.
        let actions: [Any] = ["notify", ["set_tweak": "sound", "value": "pling.caf"]]
        return ["conditions": conditions, "actions": actions]
    }

    static func reactionRequest(homeserver: String, accessToken: String, userID: String, enabled: Bool) -> URLRequest? {
        guard let url = URL(string: "\(base(homeserver))/global/override/\(reactionsRuleID)") else { return nil }
        var request = authorized(url, method: enabled ? "PUT" : "DELETE", accessToken: accessToken)
        guard enabled else { return request }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: reactionRule(userID: userID))
        return request
    }

    static func reactionEnabledRequest(homeserver: String, accessToken: String, enabled: Bool) -> URLRequest? {
        guard let url = URL(string: "\(base(homeserver))/global/override/\(reactionsRuleID)/enabled") else { return nil }
        var request = authorized(url, method: "PUT", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["enabled": enabled])
        return request
    }

    /// Writes, repairs or removes the global reaction rule. A rule with old conditions or `enabled: false` is not
    /// accepted as done: it would leave the phone quiet without saying why. A failure is reported separately; the room
    /// rules can be fine while the phone misses closed-app hints.
    static func runReaction(enabled: Bool, homeserver: String, accessToken: String, userID: String,
                            bestand: Bestand, with transport: Transport) async -> Bool {
        if !enabled {
            guard bestand.reactionsVorhanden else { return true }
            return await sende(reactionRequest(homeserver: homeserver, accessToken: accessToken, userID: userID,
                                               enabled: false), transport)
        }
        if bestand.reactions { return true }
        if bestand.reactionsVorhanden, bestand.reactionsPasst {
            // Content is right, only the switch is off.
            return await sende(reactionEnabledRequest(homeserver: homeserver, accessToken: accessToken, enabled: true), transport)
        }
        guard await sende(reactionRequest(homeserver: homeserver, accessToken: accessToken, userID: userID,
                                          enabled: true), transport) else { return false }
        // A PUT of the content does not necessarily switch a disabled rule on.
        if bestand.reactionsVorhanden, !bestand.reactionsAktiv {
            return await sende(reactionEnabledRequest(homeserver: homeserver, accessToken: accessToken, enabled: true), transport)
        }
        return true
    }

    static func sende(_ request: URLRequest?, _ transport: Transport) async -> Bool {
        guard let request, let (data, response) = try? await transport(request) else { return false }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return true }
        return request.httpMethod == "DELETE" && status == 404 && isNotFound(data)
    }

    /// The rooms the user muted by hand. They live as override rules whose id is the room id — not as one of the app's
    /// own `org.example.pling.quiet.` rules, which only carry the notification setting. The SDK's stored room
    /// info does not follow a rule written by another device, so the list has to be read here.
    static func readRoomMutes(homeserver: String, accessToken: String, with transport: Transport) async throws -> Set<String> {
        guard let url = URL(string: base(homeserver) + "/") else { throw Failure.badHomeserver }
        let (data, response) = try await transport(authorized(url, method: "GET", accessToken: accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure.malformed }
        // The same rule the notification extension reads, one implementation in MNCore.
        return RoomMuteRules.mutedRoomIDs(pushRules: json)
    }

    /// One at a time: every write rewrites the account's whole rule set on the server.
    @MainActor static func run(_ plan: Plan, homeserver: String, accessToken: String, with transport: Transport,
                    wait: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                    progress: (Int) -> Void = { _ in }) async -> Outcome {
        var outcome = Outcome()
        var inARow = 0
        var done = 0
        let steps = plan.deletions.map { ($0, "DELETE") } + plan.additions.map { ($0, "PUT") }
        for (rule, method) in steps {
            var succeeded = false
            if inARow < failuresInARow, !Task.isCancelled {
                succeeded = await perform(rule, method, homeserver: homeserver, accessToken: accessToken, transport, wait)
            }
            done += 1
            progress(done)
            inARow = succeeded ? 0 : inARow + 1
            guard !succeeded else { continue }
            if method == "PUT" { outcome.notSilenced += 1 } else { outcome.notRestored += 1 }
        }
        return outcome
    }

    @MainActor private static func perform(_ rule: Rule, _ method: String, homeserver: String, accessToken: String, _ transport: Transport,
                                _ wait: @Sendable (Duration) async -> Void) async -> Bool {
        for attempt in 0..<3 {
            guard let request = try? request(rule, method: method, homeserver: homeserver, accessToken: accessToken),
                  let (data, response) = try? await transport(request) else { return false }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) || (method == "DELETE" && status == 404) { return true }
            guard status == 429, attempt < 2 else { return false }
            await wait(min(longestWait, retryAfter(data)))
        }
        return false
    }

    private static func retryAfter(_ data: Data) -> Duration {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return .milliseconds(json?["retry_after_ms"] as? Int ?? 1000)
    }
}
