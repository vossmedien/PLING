import Foundation

/// Which services and chat types the user wants to hear about. It holds only what is switched off: anything it does
/// not name stays on, so a new service, or an event from a newer app, cannot silence a chat.
///
/// One value for the account, shared by Mac and iPhone as account data. docs/MITTEILUNGEN.md has the decision table.
public struct NotificationPolicy: Equatable, Sendable {
    public enum ChatType: String, CaseIterable, Sendable {
        case direct, group, followed, status

        /// A mention means something where several people talk. The server cannot tell it in an encrypted room.
        var canBeMentioned: Bool { self == .group || self == .followed }
    }

    static let eventType = "org.example.pling.notifications"
    private static let version = 1

    /// Raw values, so that a service this build does not know survives a save.
    var offServices: Set<String> = []
    var offTypes: Set<String> = []
    /// A service's own choice for a type, `service/type`, against what the type switch says.
    var offCells: Set<String> = []
    var onCells: Set<String> = []
    /// Chats that notify whatever the service and type switches say. A mute still goes first.
    public internal(set) var alwaysRooms: Set<String> = []
    public var mentionsBreakThrough = true
    /// „Reaktionen melden“: hints for reactions on the user's own messages. On by default, like the rest of the page.
    public var reactionsEnabled = true
    /// „Nachrichtentext in Mitteilungen“ for every service without its own choice. Text by default.
    public var previewDefault: MitteilungsVorschau = .text
    /// A service's own choice, by `Network` raw value; a service without an entry follows `previewDefault`.
    public internal(set) var previewServices: [String: MitteilungsVorschau] = [:]
    /// A silence with its own end, per service. It stands above every other switch, also a mention and
    /// "Immer melden"; after its end the earlier choice applies again.
    public internal(set) var mutedServices: [String: Mute] = [:]
    /// The same for the whole app: every service, every chat.
    public internal(set) var appMute: Mute?
    /// Milliseconds. The newer value wins between devices, see `advanced(from:)`.
    var updatedAt: Int64 = 0

    /// A silence and its end. `endsAt` nil means until the user switches it on again.
    public struct Mute: Equatable, Sendable {
        public var endsAt: Date?

        public init(endsAt: Date? = nil) { self.endsAt = endsAt }

        public func isActive(at now: Date = Date()) -> Bool {
            guard let endsAt else { return true }
            return endsAt > now
        }

        func milliseconds() -> Int64? { endsAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } }

        init(milliseconds: Int64?) {
            endsAt = milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        }
    }

    public init() {}

    public func isOn(_ network: Network) -> Bool { !offServices.contains(network.rawValue) }
    public func isOn(_ type: ChatType) -> Bool { !offTypes.contains(type.rawValue) }

    public mutating func set(_ network: Network, on: Bool) { Self.set(&offServices, network.rawValue, on: on) }
    public mutating func set(_ type: ChatType, on: Bool) { Self.set(&offTypes, type.rawValue, on: on) }

    /// A type inside one service: its own choice, else what the type switch says.
    public func isOn(_ type: ChatType, in network: Network) -> Bool {
        let cell = Self.cell(network, type)
        if offCells.contains(cell) { return false }
        return onCells.contains(cell) || isOn(type)
    }

    /// Only a choice against the type switch is kept, so a service without one follows it.
    public mutating func set(_ type: ChatType, in network: Network, on: Bool) {
        let cell = Self.cell(network, type)
        offCells.remove(cell)
        onCells.remove(cell)
        guard on != isOn(type) else { return }
        if on { onCells.insert(cell) } else { offCells.insert(cell) }
    }

    public func hasOwnChoices(in network: Network) -> Bool { ChatType.allCases.contains { isOn($0, in: network) != isOn($0) } }

    /// What a notification of this service shows. Nil (a room of no known service) follows the general choice.
    public func preview(for network: Network?) -> MitteilungsVorschau {
        network.flatMap { previewServices[$0.rawValue] } ?? previewDefault
    }

    /// The service's own choice, nil when it follows the general one.
    public func ownPreview(for network: Network) -> MitteilungsVorschau? { previewServices[network.rawValue] }

    /// Nil lets the service follow the general choice again.
    public mutating func setPreview(_ vorschau: MitteilungsVorschau?, for network: Network) {
        previewServices[network.rawValue] = vorschau
    }

    public func alwaysNotifies(_ roomID: String) -> Bool { alwaysRooms.contains(roomID) }
    public mutating func setAlwaysNotifies(_ roomID: String, on: Bool) {
        if on { alwaysRooms.insert(roomID) } else { alwaysRooms.remove(roomID) }
    }

    // MARK: Silence (service and whole app)

    public mutating func mute(_ network: Network, until date: Date?) { mutedServices[network.rawValue] = Mute(endsAt: date) }
    public mutating func unmute(_ network: Network) { mutedServices[network.rawValue] = nil }
    public mutating func muteEverything(until date: Date?) { appMute = Mute(endsAt: date) }
    public mutating func unmuteEverything() { appMute = nil }

    /// The running silence of one service, nil once its end has come.
    public func mute(_ network: Network, at now: Date = Date()) -> Mute? {
        guard let mute = mutedServices[network.rawValue], mute.isActive(at: now) else { return nil }
        return mute
    }

    public func appMute(at now: Date = Date()) -> Mute? {
        guard let appMute, appMute.isActive(at: now) else { return nil }
        return appMute
    }

    public func isMuted(_ network: Network, at now: Date = Date()) -> Bool { mute(network, at: now) != nil }
    public func isEverythingMuted(at now: Date = Date()) -> Bool { appMute(at: now) != nil }

    /// A silence goes before every switch, a mention and "Immer melden".
    public func mutes(_ room: RoomSummary, at now: Date = Date()) -> Bool {
        isEverythingMuted(at: now) || isMuted(room.network, at: now)
    }

    /// The services silenced right now, for the badge and the tiles.
    public var mutedNetworks: Set<Network> {
        Set(mutedServices.keys.compactMap(Network.init(rawValue:)).filter { isMuted($0) })
    }

    /// When the next silence ends; nil for none or only open-ended ones. The app wakes up at this date to restore.
    public func nextMuteEnd(at now: Date = Date()) -> Date? {
        var ends = mutedServices.values.compactMap(\.endsAt)
        if let ende = appMute?.endsAt { ends.append(ende) }
        return ends.filter { $0 > now }.min()
    }

    /// The same setting without silences whose end has come. Nothing else changes: the earlier choice stands.
    public func withoutEndedMutes(at now: Date = Date()) -> NotificationPolicy {
        var next = self
        next.mutedServices = mutedServices.filter { $0.value.isActive(at: now) }
        if let appMute, !appMute.isActive(at: now) { next.appMute = nil }
        return next
    }

    private static func cell(_ network: Network, _ type: ChatType) -> String { "\(network.rawValue)/\(type.rawValue)" }

    private static func set(_ off: inout Set<String>, _ value: String, on: Bool) {
        if on { off.remove(value) } else { off.insert(value) }
    }

    /// True while the policy changes nothing. Then every rule of the app has to go.
    public var isDefault: Bool { isDefault(at: Date()) }

    public func isDefault(at now: Date) -> Bool {
        offServices.isEmpty && offTypes.isEmpty && offCells.isEmpty && onCells.isEmpty && alwaysRooms.isEmpty
            && reactionsEnabled && !isEverythingMuted(at: now) && !mutedServices.values.contains { $0.isActive(at: now) }
            && previewDefault == .text && previewServices.isEmpty
    }

    /// The type a room counts as, the same order as its row shows it. `other` reads as direct, as in `notificationSource`.
    public static func type(of room: RoomSummary) -> ChatType {
        if room.isStatusFeed { return .status }
        if room.isFollowed { return .followed }
        return room.isGroup ? .group : .direct
    }

    /// Whether this device shows a message. Mute, archive and snooze are decided before this.
    public func allowsLocally(_ room: RoomSummary, mentioned: Bool, at now: Date = Date()) -> Bool {
        guard !mutes(room, at: now) else { return false }
        guard !alwaysRooms.contains(room.id) else { return true }
        guard isOn(room.network) else { return false }
        let type = Self.type(of: room)
        return isOn(type, in: room.network) || (mentioned && mentionsBreakThrough && type.canBeMentioned)
    }

    /// The rule that keeps a room's pushes away, nil where they stay. An encrypted room stays loud when mentions are
    /// to break through: the server cannot see them there, and a push too many beats a lost one.
    func pushRule(for room: RoomSummary, at now: Date = Date()) -> PushRuleSync.Kind? {
        guard !mutes(room, at: now) else { return .override }
        guard !alwaysRooms.contains(room.id) else { return nil }
        return rule(for: room, typeIsOn: isOn(Self.type(of: room), in: room.network))
    }

    /// What a build without the finer choices asks for here. Nil once the plain switches are hidden from it, see `encoded()`.
    /// A silence is nil too: it travels in the silence family, which such a build neither reads nor deletes.
    func olderBuildRule(for room: RoomSummary, at now: Date = Date()) -> PushRuleSync.Kind? {
        guard !mutes(room, at: now) else { return nil }
        return hidesSwitches ? nil : rule(for: room, typeIsOn: isOn(Self.type(of: room)))
    }

    private func rule(for room: RoomSummary, typeIsOn: Bool) -> PushRuleSync.Kind? {
        guard isOn(room.network) else { return .override }
        guard !typeIsOn else { return nil }
        guard mentionsBreakThrough, Self.type(of: room).canBeMentioned else { return .override }
        return room.isEncrypted ? nil : .underride
    }

    /// Whether the phone keeps ringing for a room the user switched off, see `pushRule(for:)`.
    public func staysLoudOnPush(_ room: RoomSummary, at now: Date = Date()) -> Bool {
        !mutes(room, at: now) && !alwaysRooms.contains(room.id) && isOn(room.network)
            && !isOn(Self.type(of: room), in: room.network) && pushRule(for: room, at: now) == nil
    }

    /// This value as newer than `previous`, also when the clocks of two devices disagree.
    func advanced(from previous: NotificationPolicy?, now: Date = Date()) -> NotificationPolicy {
        var next = self
        next.updatedAt = max(Int64(now.timeIntervalSince1970 * 1000), (previous?.updatedAt ?? 0) + 1)
        return next
    }

    // MARK: Account data

    private struct Stored: Codable {
        var version: Int
        var updatedAt: Int64
        var offServices: [String]?
        var offTypes: [String]?
        var mentions: Bool?

        enum CodingKeys: String, CodingKey {
            case version, mentions
            case updatedAt = "updated_at"
            case offServices = "off_services"
            case offTypes = "off_kinds"
        }
    }

    /// Mac and iPhone run different builds for a while. A build without the finer choices drops every key it does not
    /// know when it saves, but it keeps every value in `off_services`, and it reads a value it cannot place as nothing.
    /// So the finer choices travel there, version 1 stays, and that build goes on reading and saving the same event.
    private static let markedOff = "~off:", markedOn = "~on:", markedAlways = "~always:", hidden = "~hidden:"
    /// A silence travels as a value in `off_services` too: an older build keeps it, reads it as nothing and stays
    /// loud (the safe side), and its next save cannot lose the silence.
    private static let markedMute = "~mute:", markedAppMute = "~mute-all:"
    /// The reaction hint switch travels as a value in `off_services` too: an older build keeps it and reads it as
    /// nothing, so the newer build's choice survives that build's next save.
    private static let reactionsOff = "~reactions:off"
    /// „Nachrichtentext in Mitteilungen“ in the same way: `~vorschau:<wahl>` for all, `~vorschau-dienst:<dienst>:<wahl>`
    /// for one service. An older build keeps both and shows the text, as it always did.
    private static let markedPreview = "~vorschau:", markedServicePreview = "~vorschau-dienst:"

    /// Such a build would silence a chat that notifies always, or a type that a service keeps on. So the plain switches
    /// are hidden from it then and it stays loud: a message too many on that build, none lost.
    private var hidesSwitches: Bool { !onCells.isEmpty || !alwaysRooms.isEmpty }

    private func plain(_ values: Set<String>) -> [String] {
        values.map { hidesSwitches && !$0.hasPrefix("~") ? Self.hidden + $0 : $0 }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var finer = offCells.map { Self.markedOff + $0 } + onCells.map { Self.markedOn + $0 }
            + alwaysRooms.map { Self.markedAlways + $0 } + (reactionsEnabled ? [] : [Self.reactionsOff])
        if let appMute {
            finer.append(Self.markedAppMute + (appMute.milliseconds().map(String.init) ?? ""))
        }
        for (network, mute) in mutedServices {
            finer.append(Self.markedMute + network + (mute.milliseconds().map { ":\($0)" } ?? ""))
        }
        if previewDefault != .text { finer.append(Self.markedPreview + previewDefault.rawValue) }
        for (network, vorschau) in previewServices {
            finer.append(Self.markedServicePreview + network + ":" + vorschau.rawValue)
        }
        return try encoder.encode(Stored(version: Self.version, updatedAt: updatedAt, offServices: (plain(offServices) + finer).sorted(),
                                         offTypes: plain(offTypes).sorted(), mentions: mentionsBreakThrough))
    }

    /// Nil for anything unreadable or from a newer app: such a value is left alone, not guessed at.
    init?(encoded data: Data) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version else { return nil }
        for value in stored.offServices ?? [] {
            if value == Self.reactionsOff {
                reactionsEnabled = false
            } else if let rest = value.after(Self.markedServicePreview) {
                // A choice this build cannot read is left out: the service follows the general choice.
                let parts = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[0].isEmpty, let vorschau = MitteilungsVorschau(rawValue: String(parts[1])) else { continue }
                previewServices[String(parts[0])] = vorschau
            } else if let rest = value.after(Self.markedPreview) {
                if let vorschau = MitteilungsVorschau(rawValue: rest) { previewDefault = vorschau }
            } else if let rest = value.after(Self.markedAppMute) {
                // No number means "until I switch it on again".
                appMute = Mute(milliseconds: Int64(rest))
            } else if let rest = value.after(Self.markedMute) {
                let parts = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard let network = parts.first, !network.isEmpty else { continue }
                mutedServices[String(network)] = Mute(milliseconds: parts.count > 1 ? Int64(parts[1]) : nil)
            } else if let cell = value.after(Self.markedOff) {
                offCells.insert(cell)
            } else if let cell = value.after(Self.markedOn) {
                onCells.insert(cell)
            } else if let room = value.after(Self.markedAlways) {
                alwaysRooms.insert(room)
            } else {
                offServices.insert(value.after(Self.hidden) ?? value)
            }
        }
        offTypes = Set((stored.offTypes ?? []).map { $0.after(Self.hidden) ?? $0 })
        mentionsBreakThrough = stored.mentions ?? true
        updatedAt = stored.updatedAt
    }
}

extension NotificationPolicy {
    /// The room mode the app's own push rules ask for. `underride` lets mentions through (the server then reports
    /// `notification_count == 0` for ordinary messages), `override` silences everything. Nil keeps the SDK's mode.
    func unreadMode(for room: RoomSummary) -> RoomUnreadMode? {
        guard !isDefault else { return nil }
        switch pushRule(for: room) {
        case .underride?: return .mentions
        case .override?: return .mute
        case nil: return .all
        }
    }
}

private extension String {
    func after(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}
