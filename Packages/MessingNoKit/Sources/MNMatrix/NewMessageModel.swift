import Foundation
import os

/// One person in the "Neue Nachricht" list. `roomID` is set as soon as a direct chat exists, so the same row opens it
/// instead of creating a second chat beside it.
public struct NewMessageContact: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let roomID: String?
    public let identifiers: [String]
    /// A chat this device already knows. These stand before the bridge's contact list.
    public let isExistingChat: Bool

    public init(id: String, name: String, roomID: String? = nil, identifiers: [String] = [],
                isExistingChat: Bool = false) {
        self.id = id
        self.name = name
        self.roomID = roomID
        self.identifiers = identifiers
        self.isExistingChat = isExistingChat
    }
}

/// The service and login a new chat is started in. The bridge is the same for every login of a service.
public struct NewMessageService: Identifiable, Hashable, Sendable {
    public let network: Network
    public let loginID: String?
    public let bridgeID: String
    public let title: String

    public var id: String { "\(network.rawValue)/\(loginID ?? "")" }
}

/// Drives "Neue Nachricht": service choice, contact autocomplete from the bridge, and opening the existing or a new
/// direct chat. No message is sent here; the chat itself is the result.
@MainActor @Observable
public final class NewMessageModel {
    private static let log = Logger(subsystem: "org.example.pling.source", category: "newmessage")

    public private(set) var services: [NewMessageService] = []
    public private(set) var service: NewMessageService?
    public private(set) var results: [NewMessageContact] = []
    public private(set) var loading = false
    public private(set) var opening = false
    public var errorMessage: String?
    /// False when the bridge has no contact list or user search: the list then offers the chats this device knows.
    public private(set) var contactSearch = true

    /// The query lives in the field; the view commits it here after its debounce.
    public var query = ""
    private var loadedContacts: [NewMessageContact] = []
    private var contactsLoaded = false
    private var labMode = false
    private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let inbox: InboxModel
    /// Test seam: the provisioning client of a bridge. Production asks the inbox for the signed-in session.
    @ObservationIgnored private let clientForBridge: ((String) -> BridgeProvisioningClient?)?

    public init(inbox: InboxModel, clientForBridge: ((String) -> BridgeProvisioningClient?)? = nil) {
        self.inbox = inbox
        self.clientForBridge = clientForBridge
    }

    private func client(bridge: String) -> BridgeProvisioningClient? {
        if let clientForBridge { return clientForBridge(bridge) }
        return inbox.provisioning(bridge: bridge)
    }

    #if DEBUG
    /// Tests only: a fixed service, so a stubbed bridge runs without a signed-in session.
    func useForTesting(_ service: NewMessageService) {
        services = [service]
        self.service = service
    }
    #endif

    /// Called when the sheet opens. The current service filter pre-selects the service, as the brief asks.
    public func begin() async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_NEWMESSAGE"] == "1" {
            beginLab()
            return
        }
        #endif
        guard services.isEmpty else { await reload() ; return }
        services = Self.services(from: inbox)
        let filtered = inbox.filterableServiceEntries.filter { inbox.isServiceFiltered($0) }
        if filtered.count == 1, let first = filtered.first {
            service = services.first { $0.network == first.network && (first.loginID == nil || $0.loginID == first.loginID) }
                ?? services.first { $0.network == first.network }
        }
        service = service ?? services.first
        guard service != nil else {
            errorMessage = "Verbinde zuerst einen Dienst."
            return
        }
        await reload()
    }

    public func select(_ next: NewMessageService) async {
        guard next != service else { return }
        service = next
        query = ""
        loadedContacts = []
        contactsLoaded = false
        contactSearch = true
        results = []
        await reload()
    }

    /// Loads the current service's chats and contacts. A bridge without a contact list is not an error: the known
    /// direct chats stay selectable.
    public func reload() async {
        guard let service else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        let known = knownChats(for: service)
        var contacts: [NewMessageContact] = []
        if let loginID = service.loginID, let client = client(bridge: service.bridgeID) {
            do {
                let list = try await client.contacts(loginID: loginID)
                contactSearch = true
                contacts = list.map(Self.contact)
            } catch {
                if Self.isUnsupported(error) {
                    contactSearch = false
                } else {
                    Self.log.error("contacts failed: \(String(describing: error), privacy: .public)")
                    errorMessage = "Kontakte konnten nicht geladen werden."
                }
            }
        } else {
            contactSearch = false
        }
        contactsLoaded = true
        loadedContacts = Self.merge(contacts: contacts, known: known)
        results = loadedContacts
    }

    /// The debounced search of the view. Existing chats always come first; the bridge's directory follows.
    public func search() async {
        #if DEBUG
        if labMode {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            results = term.isEmpty ? loadedContacts : loadedContacts.filter { Self.matches($0, term) }
            return
        }
        #endif
        guard let service else { return }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = knownChats(for: service).filter { Self.matches($0, term) }
        if term.isEmpty {
            results = loadedContacts
            return
        }
        var found: [NewMessageContact] = []
        if contactSearch, let loginID = service.loginID, let client = client(bridge: service.bridgeID) {
            do {
                found = try await client.searchUsers(loginID: loginID, query: term).map(Self.contact)
            } catch {
                if Self.isUnsupported(error) {
                    contactSearch = false
                } else {
                    Self.log.error("user search failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        let local = loadedContacts.filter { Self.matches($0, term) }
        results = Self.merge(contacts: local + found, known: known)
    }

    public var emptyText: String {
        guard let service else { return "Verbinde zuerst einen Dienst." }
        if loading { return "Lade Kontakte …" }
        if !contactSearch { return "\(service.network.displayName) liefert keine Kontaktliste. Wähle einen Chat aus dieser Liste." }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Noch keine Kontakte von \(service.network.displayName)."
            : "Kein Kontakt gefunden."
    }

    /// Opens the existing chat or creates the direct one. Returns the room id on success.
    @discardableResult
    public func open(_ contact: NewMessageContact) async -> String? {
        if let roomID = contact.roomID, !roomID.isEmpty {
            inbox.selectRoom(id: roomID)
            return roomID
        }
        guard let service, let loginID = service.loginID,
              let client = client(bridge: service.bridgeID) else {
            errorMessage = "Dieser Dienst ist gerade nicht verbunden."
            return nil
        }
        opening = true
        defer { opening = false }
        do {
            let created = try await client.createDM(loginID: loginID, identifier: contact.id)
            guard let roomID = created.dmRoomID, !roomID.isEmpty else {
                errorMessage = "Der Chat wurde angelegt, aber der Raum ist noch nicht da."
                return nil
            }
            // The empty chat asks for the first message; it must not claim that the bridge lost a history it never had.
            inbox.markRoomCreated(roomID)
            inbox.selectRoom(id: roomID)
            return roomID
        } catch {
            Self.log.error("create dm failed: \(String(describing: error), privacy: .public)")
            errorMessage = Self.describe(error)
            return nil
        }
    }

    // MARK: - Rows

    #if DEBUG
    /// Invented services and people for the lab. No bridge, no account, no network.
    private func beginLab() {
        labMode = true
        services = [
            NewMessageService(network: .whatsapp, loginID: "lab-wa", bridgeID: "whatsapp", title: "WhatsApp"),
            NewMessageService(network: .signal, loginID: "lab-sig", bridgeID: "signal", title: "Signal"),
            NewMessageService(network: .messenger, loginID: "lab-meta", bridgeID: "meta", title: "Messenger"),
        ]
        service = services.first
        loadedContacts = [
            NewMessageContact(id: "lab-anna", name: "Anna Beispiel", roomID: "!lab-anna", isExistingChat: true),
            NewMessageContact(id: "lab-bernd", name: "Bernd Muster", roomID: "!lab-bernd", isExistingChat: true),
            NewMessageContact(id: "lab-clara", name: "Clara Test", identifiers: ["+00 000 000"]),
            NewMessageContact(id: "lab-david", name: "David Probe", identifiers: ["beispiel@example.invalid"]),
            NewMessageContact(id: "lab-elif", name: "Elif Erfindung"),
        ]
        contactSearch = true
        contactsLoaded = true
        results = loadedContacts
    }
    #endif

    private func knownChats(for service: NewMessageService) -> [NewMessageContact] {
        inbox.rooms
            .filter { $0.network == service.network }
            .filter { service.loginID == nil || $0.loginID == service.loginID }
            .filter { $0.isDirect }
            // `appKennung` is the bridge's peer identifier when it is unambiguous; it proves a contact is the same
            // person even when the bridge reports no `dm_room_mxid`.
            .map { NewMessageContact(id: $0.id, name: $0.displayName, roomID: $0.id,
                                     identifiers: [$0.appKennung].compactMap { $0 }, isExistingChat: true) }
    }

    private static func contact(_ contact: BridgeProvisioningClient.Contact) -> NewMessageContact {
        NewMessageContact(id: contact.id, name: contact.displayName,
                          roomID: contact.dmRoomID.flatMap { $0.isEmpty ? nil : $0 },
                          identifiers: contact.identifiers ?? [])
    }

    /// One row per person: a known chat beats the bridge's copy, and an existing DM beats a contact without one.
    /// A bridge that does not report `dm_room_mxid` sends the same person again; the peer identifier (the known
    /// chat's `appKennung`) proves that. Equal names alone are not enough: two people can share a name. When the
    /// contact is the same person, its name and identifiers stay searchable on the kept row.
    nonisolated static func merge(contacts: [NewMessageContact], known: [NewMessageContact]) -> [NewMessageContact] {
        var seen = Set<String>()
        var knownIdentities: [(value: String, row: Int)] = []
        var rows: [NewMessageContact] = []
        for row in known.sorted(by: byName) {
            let key = row.roomID ?? row.id.lowercased()
            guard seen.insert(key).inserted else { continue }
            let index = rows.count
            rows.append(row)
            for identity in row.identifiers {
                knownIdentities.append((identity, index))
                // Slack's `team|user` names the person by its last part; the bridge's contact carries only the user id.
                if let suffix = identity.split(separator: "|").last {
                    knownIdentities.append((String(suffix), index))
                }
            }
        }
        for row in contacts.sorted(by: byName) {
            let key = row.roomID ?? row.id.lowercased()
            guard !seen.contains(key) else { continue }
            // Without a room the bridge cannot say which chat this person opens; a matching peer identifier can.
            if row.roomID == nil, let index = knownRow(for: row, in: knownIdentities) {
                // Same person: keep the room row, but carry the contact's searchable aliases.
                let kept = rows[index]
                var aliases = kept.identifiers
                for alias in [row.name] + row.identifiers
                where !alias.isEmpty && !aliases.contains(where: { sameIdentity(alias, $0) }) {
                    aliases.append(alias)
                }
                rows[index] = NewMessageContact(id: kept.id, name: kept.name, roomID: kept.roomID,
                                                identifiers: aliases, isExistingChat: kept.isExistingChat)
                continue
            }
            seen.insert(key)
            rows.append(row)
        }
        // Existing chats first, then the rest by name.
        return rows.sorted { lhs, rhs in
            if lhs.isExistingChat != rhs.isExistingChat { return lhs.isExistingChat }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// The known row this contact is the same person as, by any peer identifier it carries.
    nonisolated private static func knownRow(for contact: NewMessageContact,
                                             in identities: [(value: String, row: Int)]) -> Int? {
        for candidate in [contact.id] + contact.identifiers {
            if let hit = identities.first(where: { sameIdentity(candidate, $0.value) }) { return hit.row }
        }
        return nil
    }

    /// Two identifiers name the same person when they are equal. Only a validated phone-like value also compares by
    /// its digits: opaque service ids may share digits (`U123456A` and `U123456B`), and a bare name never counts.
    nonisolated private static func sameIdentity(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        guard isPhoneLike(left), isPhoneLike(right) else { return false }
        let leftDigits = left.filter(\.isNumber)
        let rightDigits = right.filter(\.isNumber)
        return leftDigits.count >= 6 && leftDigits == rightDigits
    }

    nonisolated private static func isPhoneLike(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isNumber || "+-() .".contains($0) }
    }

    nonisolated private static func byName(_ lhs: NewMessageContact, _ rhs: NewMessageContact) -> Bool {
        lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    nonisolated static func matches(_ contact: NewMessageContact, _ term: String) -> Bool {
        guard !term.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return contact.name.range(of: term, options: options) != nil
            || contact.identifiers.contains { $0.range(of: term, options: options) != nil }
    }

    private static func services(from inbox: InboxModel) -> [NewMessageService] {
        var rows: [NewMessageService] = []
        for entry in inbox.serviceEntries {
            let bridge = BridgeInfo.all.first { $0.network == entry.network }
            guard let bridge, inbox.isServiceAvailable(entry.network) || inbox.isBridgeLoggedIn(entry.network) else { continue }
            if let loginID = entry.loginID ?? inbox.sichtbareLogins(for: entry.network).first?.loginID {
                let title = entry.loginID == nil ? entry.network.displayName : inbox.displayName(for: entry)
                rows.append(NewMessageService(network: entry.network, loginID: loginID, bridgeID: bridge.id, title: title))
            }
        }
        return rows.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private static func isUnsupported(_ error: Error) -> Bool {
        if let error = error as? BridgeProvisioningClient.ProvisioningError {
            return error.status == 501 || error.code == "M_UNRECOGNIZED"
        }
        return false
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? BridgeProvisioningClient.ProvisioningError else {
            return "Der Chat konnte nicht angelegt werden."
        }
        switch error.status {
        case 501: return "Dieser Dienst kann keinen Chat anlegen."
        case 404: return "Der Kontakt wurde beim Dienst nicht gefunden."
        case 401, 403: return "Die Anmeldung bei diesem Dienst ist abgelaufen."
        default: return error.message ?? "Der Chat konnte nicht angelegt werden."
        }
    }
}
