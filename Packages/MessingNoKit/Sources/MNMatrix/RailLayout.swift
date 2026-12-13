import Foundation
import Observation

/// One entry of the rail's single ordered list, persisted by `id`. Both platforms use the same names, so an order
/// written on one device reads back unchanged wherever the same store is used.
public enum RailSlot: Hashable, Sendable {
    case service(Network)
    /// One login of a service: `service:<network>:<loginID>`. The network slot stays the old, login-less entry.
    case login(Network, String)
    case account(UUID)
    case messages

    public var id: String {
        switch self {
        case .service(let network): "service:\(network.rawValue)"
        case .login(let network, let loginID): "service:\(network.rawValue):\(loginID)"
        case .account(let id): "account:\(id.uuidString)"
        case .messages: "messages"
        }
    }

    public init?(id: String) {
        if id == "messages" {
            self = .messages
        } else if id.hasPrefix("service:") {
            let rest = String(id.dropFirst("service:".count))
            let parts = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, let network = Network(rawValue: String(first)) else { return nil }
            if parts.count == 2, !parts[1].isEmpty {
                self = .login(network, String(parts[1]))
            } else {
                self = .service(network)
            }
        } else if id.hasPrefix("account:"), let uuid = UUID(uuidString: String(id.dropFirst("account:".count))) {
            self = .account(uuid)
        } else {
            return nil
        }
    }

    /// The plain name a folder can derive from a slot without the views' account and login labels.
    var basisName: String? {
        switch self {
        case .service(let network), .login(let network, _): network.displayName
        case .messages: "Nachrichten"
        case .account: nil
        }
    }
}

/// A named collection of rail slots, persisted as JSON. The folder takes its own place in the order list.
public struct RailFolder: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var slotIDs: [String]
    /// `true` while the name is derived from the members and follows them. A rename by the user clears it, so
    /// only an automatic name is rewritten when a service joins or leaves.
    public var istAutomatisch: Bool
    /// Runtime only, never written: an older document carried no flag, so the first pass with the views' labels
    /// decides whether the stored name was automatic. Until then the name is left untouched.
    var nameUngeprueft: Bool

    public init(id: UUID = UUID(), name: String, slotIDs: [String], istAutomatisch: Bool = true) {
        self.id = id
        self.name = name
        self.slotIDs = slotIDs
        self.istAutomatisch = istAutomatisch
        nameUngeprueft = false
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, slotIDs, istAutomatisch
    }

    public init(from decoder: Decoder) throws {
        let werte = try decoder.container(keyedBy: CodingKeys.self)
        id = try werte.decode(UUID.self, forKey: .id)
        name = try werte.decode(String.self, forKey: .name)
        slotIDs = try werte.decode([String].self, forKey: .slotIDs)
        if let gespeichert = try werte.decodeIfPresent(Bool.self, forKey: .istAutomatisch) {
            istAutomatisch = gespeichert
            nameUngeprueft = false
        } else {
            // Tentative: treated as automatic until a labelled pass compares the name with its members.
            istAutomatisch = true
            nameUngeprueft = true
        }
    }

    /// A folder that is still waiting for its first labelled classification writes no flag: otherwise a cleanup
    /// save would freeze the tentative `true` and the next start would treat a user's name as automatic.
    public func encode(to encoder: Encoder) throws {
        var werte = encoder.container(keyedBy: CodingKeys.self)
        try werte.encode(id, forKey: .id)
        try werte.encode(name, forKey: .name)
        try werte.encode(slotIDs, forKey: .slotIDs)
        if !nameUngeprueft {
            try werte.encode(istAutomatisch, forKey: .istAutomatisch)
        }
    }

    /// Marker for the folder's own place in the order list.
    public static func orderID(for id: UUID) -> String { "folder:\(id.uuidString)" }
}

/// The rail's order and its service folders, for the Mac rail and the iPhone service row. Everything lives in the
/// same two defaults keys the Mac rail already used, so an existing order survives the change. Styles and geometry
/// stay in the views.
///
/// This type is the one place that owns the rail's invariants: a slot appears at most once, a folder holds at most
/// two or more services (a one-service folder dissolves into that service's row), and an automatic folder name
/// follows its members while a user-set name stays. Every load and every mutation passes through
/// `normalisiere(displayName:)`, so Mac, iPhone, context menu and sync cannot drift apart.
@MainActor @Observable
public final class RailLayout {
    public static let orderKey = "messingno.railOrder"
    public static let foldersKey = "messingno.railFolders"
    public static let collapsedKey = "messingno.railCollapsedFolders"
    /// Set once the user dissolved the automatic Slack folder: it is their rail, not the app's.
    public static let slackFolderDismissedKey = "messingno.railSlackFolderDismissed"
    /// The folder the app created for a service, by its stable ID. A renamed folder is still recognised as this
    /// folder; a folder the user made themselves is not.
    public static let serviceFolderIDsKey = "messingno.railServiceFolderIDs"
    /// The services whose slots from an older build were cleaned (`bereinigeAltbestand`), each once.
    public static let altbestandErledigtKey = "messingno.railAltbestand.erledigt.v1"
    /// Set once the default order of the Singlebox list was applied to the stored order — or deliberately not,
    /// because the user had arranged the rail themselves.
    public static let standardReihenfolgeKey = "messingno.railStandardReihenfolge.v1"
    /// The service of web account slots in `bereinigeAltbestand`: the stored accounts are always known.
    public static let webDienst = "web"
    /// The service of a slot this build cannot read (a network it no longer has).
    public static let unbekannterDienst = "?"
    public static let slackFolderName = "Slack"

    // A write that changes nothing must not count as a change: the rail reads these on every pass, and
    // `normalisiere` runs after every input change. Observation would otherwise redraw the rail for each
    // repair pass that found nothing to repair (build 1086 start hang).
    public private(set) var orderIDs: [String] {
        get { access(keyPath: \.orderIDs); return gespeicherteOrdnung }
        set { guard newValue != gespeicherteOrdnung else { return }
              withMutation(keyPath: \.orderIDs) { gespeicherteOrdnung = newValue } }
    }
    public private(set) var folders: [RailFolder] {
        get { access(keyPath: \.folders); return gespeicherteOrdner }
        set { guard newValue != gespeicherteOrdner else { return }
              withMutation(keyPath: \.folders) { gespeicherteOrdner = newValue } }
    }
    public private(set) var collapsed: Set<UUID> {
        get { access(keyPath: \.collapsed); return gespeicherteKlappen }
        set { guard newValue != gespeicherteKlappen else { return }
              withMutation(keyPath: \.collapsed) { gespeicherteKlappen = newValue } }
    }
    @ObservationIgnored private var gespeicherteOrdnung: [String] = []
    @ObservationIgnored private var gespeicherteOrdner: [RailFolder] = []
    @ObservationIgnored private var gespeicherteKlappen: Set<UUID> = []

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: Storage

    public func load() {
        orderIDs = (defaults.string(forKey: Self.orderKey) ?? "").split(separator: ",").map(String.init)
        if let data = defaults.string(forKey: Self.foldersKey)?.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([RailFolder].self, from: data) {
            folders = decoded
        } else {
            folders = []
        }
        collapsed = Set((defaults.stringArray(forKey: Self.collapsedKey) ?? []).compactMap(UUID.init(uuidString:)))
        normalisiere()
    }

    public func setOrder(_ ids: [String]) {
        var seen = Set<String>()
        let sauber = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard sauber != orderIDs else { return }
        orderIDs = sauber
        defaults.set(orderIDs.joined(separator: ","), forKey: Self.orderKey)
    }

    private func saveFolders() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(folders), let text = String(data: data, encoding: .utf8) else { return }
        defaults.set(text, forKey: Self.foldersKey)
    }

    public func saveCollapsed() {
        defaults.set(collapsed.map(\.uuidString).sorted(), forKey: Self.collapsedKey)
    }

    // MARK: Normalising

    /// The one place the rail's document is repaired: first position wins for a duplicated slot, a folder with a
    /// single service dissolves into that service's row, every live folder keeps its order marker, and an
    /// automatic name follows the members. Idempotent: a second call writes nothing.
    @discardableResult
    public func normalisiere(displayName: ((String) -> String?)? = nil) -> Bool {
        let alterAuftrag = orderIDs
        let alteOrdner = folders
        let alteKlappen = collapsed

        // A slot appears at most once in the order; the first place wins.
        var gesehen = Set<String>()
        orderIDs = orderIDs.filter { !$0.isEmpty && gesehen.insert($0).inserted }

        // A slot belongs to one folder at most; the first folder keeps it, a later duplicate entry goes.
        var besetzt = Set<String>()
        var lebende: [RailFolder] = []
        for var folder in folders {
            folder.slotIDs = folder.slotIDs.filter { besetzt.insert($0).inserted }
            if folder.slotIDs.count < 2 {
                // No one-service folder stays behind: the service takes the folder's row. Nothing else is lost.
                vergissAutomatischenOrdner(folder.id)
                let marker = RailFolder.orderID(for: folder.id)
                let single = folder.slotIDs.first
                // The marker is the folder's row. The place counts only entries that are no member, so a member
                // stored before the marker cannot push the rest one row too far. A document from before markers
                // keeps the service's own position.
                let stelle = ordnerstelle(marker, ohne: Set([single].compactMap { $0 }))
                    ?? single.flatMap { singleID in
                        orderIDs.firstIndex(of: singleID).map { index in
                            orderIDs[..<index].filter { $0 != singleID }.count
                        }
                    }
                orderIDs.removeAll { $0 == marker || $0 == single }
                if let single {
                    if let stelle {
                        orderIDs.insert(single, at: min(stelle, orderIDs.count))
                    } else {
                        orderIDs.append(single)
                    }
                }
                continue
            }
            lebende.append(folder)
        }
        folders = lebende

        // Only now, with the final members, can an old name be told apart: a duplicate member removed above must
        // not make an automatic name look hand-set. The comparison needs the views' labels; without them the
        // name stays untouched (the iPhone row has no labels of its own).
        if let displayName {
            pruefeAlteNamen(displayName: displayName)
            for index in folders.indices where folders[index].istAutomatisch {
                // Without a label for every member the derived name would be a guess (a login the bridge has not
                // answered yet). Leave the stored name alone until the labels are complete.
                guard folders[index].slotIDs.allSatisfy({ displayName($0) != nil }) else { continue }
                let name = abgeleiteterName(folders[index].slotIDs, displayName: displayName)
                if folders[index].name != name { folders[index].name = name }
            }
        }
        for folder in folders {
            markerEinfuegen(folder.id)
        }
        // A marker whose folder no longer exists is a leftover, not a row: drop it, so the document stays clean.
        let lebendeMarker = Set(folders.map { RailFolder.orderID(for: $0.id) })
        orderIDs.removeAll { $0.hasPrefix("folder:") && !lebendeMarker.contains($0) }
        collapsed = collapsed.intersection(folders.map(\.id))

        guard orderIDs != alterAuftrag || folders != alteOrdner || collapsed != alteKlappen else { return false }
        saveOrderAndFolders()
        saveCollapsed()
        return true
    }

    /// The place the folder's marker occupies among the entries that are no members: a member stored before the
    /// marker must not shift the place when the folder dissolves.
    private func ordnerstelle(_ marker: String, ohne mitglieder: Set<String>) -> Int? {
        guard let index = orderIDs.firstIndex(of: marker) else { return nil }
        return orderIDs[..<index].filter { !mitglieder.contains($0) }.count
    }

    /// Classifies a document written before the automatic-name flag existed, once the caller can name its slots:
    /// a name that equals the name derived from its members (or the plain default) was automatic; anything else
    /// was set by the user and stays. Until a labelled pass runs, the name is left alone.
    private func pruefeAlteNamen(displayName: @escaping (String) -> String?) {
        for index in folders.indices where folders[index].nameUngeprueft {
            let folder = folders[index]
            // The comparison is only meaningful once every member can be named; a login the bridge has not
            // answered yet must not turn its old automatic name into a user's name.
            guard folder.slotIDs.allSatisfy({ displayName($0) != nil }) else { continue }
            folders[index].istAutomatisch = folder.name == abgeleiteterName(folder.slotIDs, displayName: displayName)
                || folder.name == "Ordner"
            folders[index].nameUngeprueft = false
        }
    }

    private func gleicherDienstName(_ slotIDs: [String]) -> String? {
        let networks = Set(slotIDs.compactMap { id -> Network? in
            guard let slot = RailSlot(id: id) else { return nil }
            switch slot {
            case .service(let network), .login(let network, _): return network
            case .account, .messages: return nil
            }
        })
        guard networks.count == 1, let network = networks.first,
              slotIDs.allSatisfy({ id in
                  guard let slot = RailSlot(id: id) else { return false }
                  switch slot {
                  case .service, .login: return true
                  case .account, .messages: return false
                  }
              }) else { return nil }
        return network.displayName
    }

    /// The name an automatic folder shows: the plain service name for workspaces of one service, otherwise the
    /// joined member names, or "Ordner" when they would not fit.
    public func abgeleiteterName(_ slotIDs: [String], displayName: ((String) -> String?)? = nil) -> String {
        if let gleich = gleicherDienstName(slotIDs) { return gleich }
        var namen: [String] = []
        for id in slotIDs {
            if let eigen = displayName?(id), !eigen.isEmpty {
                namen.append(eigen)
            } else if let basis = RailSlot(id: id)?.basisName {
                namen.append(basis)
            } else {
                return "Ordner"
            }
        }
        let verbunden = namen.joined(separator: " & ")
        return verbunden.count <= 32 ? verbunden : "Ordner"
    }

    private func markerEinfuegen(_ folderID: UUID) {
        let marker = RailFolder.orderID(for: folderID)
        guard !orderIDs.contains(marker) else { return }
        if let first = folder(folderID)?.slotIDs.first, let anchor = orderIDs.firstIndex(of: first) {
            orderIDs.insert(marker, at: anchor)
        } else {
            orderIDs.append(marker)
        }
    }

    /// A service folder the app created that dissolves (its last companion left) stays dissolved: the automatic
    /// collection must not rebuild itself around the remaining service on the next bridge answer.
    private func vergissAutomatischenOrdner(_ folderID: UUID) {
        guard serviceFolderID(for: .slack) == folderID else { return }
        defaults.set(true, forKey: Self.slackFolderDismissedKey)
    }

    // MARK: Folders

    public func folder(_ id: UUID) -> RailFolder? { folders.first { $0.id == id } }

    public func folderID(containing slotID: String) -> UUID? {
        folders.first { $0.slotIDs.contains(slotID) }?.id
    }

    public func isCollapsed(_ id: UUID) -> Bool { collapsed.contains(id) }

    public func toggleCollapsed(_ id: UUID) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        saveCollapsed()
    }

    /// A name the user typed. It is no longer automatic, so a membership change never rewrites it.
    public func rename(_ id: UUID, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let sauber = name.trimmingCharacters(in: .whitespacesAndNewlines)
        folders[index].name = sauber.isEmpty ? "Ordner" : sauber
        folders[index].istAutomatisch = false
        // A rename is a decision by the user, even before the old name was classified: never re-guess it.
        folders[index].nameUngeprueft = false
        saveFolders()
    }

    /// A new folder around the given slots. They leave an earlier folder first, and the folder takes the place of
    /// the first slot in the order.
    @discardableResult
    public func createFolder(name: String = "Ordner", containing slotIDs: [String]) -> UUID? {
        var ids: [String] = []
        for id in slotIDs where !ids.contains(id) { ids.append(id) }
        guard ids.count >= 2 else { return nil }
        for id in ids {
            if let owner = folderID(containing: id) { removeSlot(id, from: owner) }
        }
        // Even a caller that has not persisted a visible order yet gets concrete positions, so a later dissolve can
        // put the remaining service back exactly where the folder stood.
        for id in ids where !orderIDs.contains(id) { orderIDs.append(id) }
        let folder = RailFolder(name: name, slotIDs: ids)
        folders.append(folder)
        collapsed.remove(folder.id)
        let marker = RailFolder.orderID(for: folder.id)
        if let anchor = orderIDs.firstIndex(of: ids[0]) {
            orderIDs.insert(marker, at: anchor)
        } else {
            orderIDs.append(marker)
        }
        normalisiere()
        saveOrderAndFolders()
        return folder.id
    }

    public func add(_ slotID: String, to folderID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }),
              !folders[index].slotIDs.contains(slotID) else { return }
        if let previous = self.folderID(containing: slotID) {
            removeSlot(slotID, from: previous)
        }
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        folders[index].slotIDs.append(slotID)
        normalisiere()
        saveOrderAndFolders()
    }

    /// Puts a service into a folder before the member at `index`; the member count appends. The index counts the
    /// folder as it is now, so a member moving down passes its own place like a row in the rail does. A member of
    /// another folder leaves that one first (it may dissolve); a top-level service keeps its order entry like `add`.
    public func insert(_ slotID: String, into folderID: UUID, at index: Int) {
        guard let start = folders.firstIndex(where: { $0.id == folderID }) else { return }
        var mitglieder = folders[start].slotIDs
        var ziel = min(max(index, 0), mitglieder.count)
        if let von = mitglieder.firstIndex(of: slotID) {
            if von < ziel { ziel -= 1 }
            guard von != ziel else { return }
            mitglieder.remove(at: von)
            mitglieder.insert(slotID, at: ziel)
            folders[start].slotIDs = mitglieder
        } else {
            // The member the service lands before; leaving another folder cannot move it, but it names the place.
            let anker = ziel < mitglieder.count ? mitglieder[ziel] : nil
            if let vorher = self.folderID(containing: slotID) {
                removeSlot(slotID, from: vorher)
            }
            guard let neu = folders.firstIndex(where: { $0.id == folderID }) else { return }
            mitglieder = folders[neu].slotIDs
            mitglieder.insert(slotID, at: anker.flatMap { mitglieder.firstIndex(of: $0) } ?? mitglieder.count)
            folders[neu].slotIDs = mitglieder
        }
        normalisiere()
        saveOrderAndFolders()
    }

    /// Removes one member. An empty folder disappears; a folder with one remaining service dissolves and that
    /// service takes the folder's place. Both run through `normalisiere`, so no path can leave a one-service folder.
    public func removeSlot(_ slotID: String, from folderID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        folders[index].slotIDs.removeAll { $0 == slotID }
        if folders[index].slotIDs.isEmpty {
            deleteFolder(folderID)
            return
        }
        normalisiere()
        saveOrderAndFolders()
    }

    /// Folder gone; its services stay in the rail at their stored place (or at the end for "delete").
    public func deleteFolder(_ folderID: UUID, atEnd: Bool = false) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        let members = folders[index].slotIDs
        let mitglieder = Set(members)
        let marker = RailFolder.orderID(for: folderID)
        // Count the non-member rows before the marker first: a member stored before the marker (a service dragged
        // downward keeps its old place until the folder is dissolved) must not shift the row it lands on.
        let stelle = ordnerstelle(marker, ohne: mitglieder)
        // Only the folder the app created counts as "the automatic one"; a renamed folder keeps its ID, a folder the
        // user made themselves was never remembered and dissolving it leaves the automation untouched.
        if serviceFolderID(for: .slack) == folderID {
            defaults.set(true, forKey: Self.slackFolderDismissedKey)
        }
        folders.removeAll { $0.id == folderID }
        orderIDs.removeAll { $0 == marker || mitglieder.contains($0) }
        if atEnd {
            orderIDs.append(contentsOf: members)
        } else if let stelle {
            orderIDs.insert(contentsOf: members, at: min(stelle, orderIDs.count))
        } else {
            orderIDs.append(contentsOf: members)
        }
        normalisiere()
        saveOrderAndFolders()
    }

    /// A service that is definitively gone leaves every folder and the order. A folder it leaves with one
    /// remaining service dissolves into that service's row.
    public func removeSlots(_ slotIDs: [String]) {
        guard !slotIDs.isEmpty else { return }
        for id in slotIDs {
            if let owner = folderID(containing: id) {
                removeSlot(id, from: owner)
            }
        }
        orderIDs.removeAll { slotIDs.contains($0) }
        normalisiere()
        saveOrderAndFolders()
    }

    /// Moves a slot out of its folder to a place of the caller: the slot keeps its identity and lands before the
    /// given top-level anchor (or at the end). The folder it left dissolves if one service remains.
    ///
    /// The own folder's marker as anchor means a drop on the folder's own rows: the service lands after the folder.
    /// With `vorEigenemOrdner` it means the place the rail showed above the folder, and the service lands before it.
    public func detachFromFolder(_ slotID: String, before anchor: String? = nil, vorEigenemOrdner: Bool = false) {
        guard let owner = folderID(containing: slotID) else { return }
        let marker = RailFolder.orderID(for: owner)
        let reihe = folder(owner)?.slotIDs ?? []
        let mitglieder = Set(reihe)
        let ziel: String?
        if anchor != marker {
            ziel = anchor
        } else if vorEigenemOrdner {
            // A folder that keeps two services keeps its marker; one that dissolves leaves its last service on the
            // folder's row, and that service is then the row to land before.
            let rest = reihe.filter { $0 != slotID }
            ziel = rest.count >= 2 ? marker : rest.first
        } else {
            // A drop on the folder's own row uses its marker as anchor; that marker disappears when the folder
            // dissolves below. The next non-member row is the stable place the service then lands before.
            ziel = naechsterEintrag(nach: marker, ohne: mitglieder)
        }
        removeSlot(slotID, from: owner)
        orderIDs.removeAll { $0 == slotID }
        if let ziel, let place = orderIDs.firstIndex(of: ziel) {
            orderIDs.insert(slotID, at: place)
        } else {
            orderIDs.append(slotID)
        }
        normalisiere()
        saveOrderAndFolders()
    }

    /// The first order entry after the marker that is no member: it keeps its place when the folder dissolves.
    private func naechsterEintrag(nach marker: String, ohne mitglieder: Set<String>) -> String? {
        guard let index = orderIDs.firstIndex(of: marker) else { return nil }
        return orderIDs[(index + 1)...].first { !mitglieder.contains($0) }
    }

    /// The automatic Slack folder: every workspace slot in one folder, created once. A slot the user pulled out
    /// stays out (it has its place in the order); a newly arrived workspace joins the folder. A renamed folder is
    /// recognised by its saved ID; a dissolved one is never created again.
    public func ensureServiceFolder(for network: Network, name: String, slotIDs: [String]) {
        // The layout is one shared instance; reading it fresh also picks up a change another device synced. Every
        // mutation writes through, so nothing unsaved is lost.
        load()
        let ids = slotIDs.filter { slot in
            guard let slot = RailSlot(id: slot), case .login(let n, _) = slot else { return false }
            return n == network
        }
        guard ids.count >= 2 else { return }
        if let remembered = serviceFolderID(for: network),
           let index = folders.firstIndex(where: { $0.id == remembered }) {
            addUnplacedSlots(ids, to: index)
            return
        }
        // A folder from before the ID was stored (or made by hand around these workspaces) is adopted, never doubled.
        if let existing = folder(containingNetwork: network), let index = folders.firstIndex(where: { $0.id == existing.id }) {
            rememberServiceFolder(existing.id, for: network)
            addUnplacedSlots(ids, to: index)
            return
        }
        guard !defaults.bool(forKey: Self.slackFolderDismissedKey) else { return }
        guard folders.allSatisfy({ folder in !folder.slotIDs.contains(where: ids.contains) }) else { return }
        if let id = createFolder(name: name, containing: ids) {
            rememberServiceFolder(id, for: network)
        }
    }

    /// A slot nobody has placed yet joins the folder; a removed one keeps its place in the order.
    private func addUnplacedSlots(_ ids: [String], to index: Int) {
        let placed = Set(orderIDs).union(folders.flatMap(\.slotIDs))
        let neue = ids.filter { !placed.contains($0) }
        guard !neue.isEmpty else { return }
        folders[index].slotIDs.append(contentsOf: neue)
        normalisiere()
        saveOrderAndFolders()
    }

    /// Rewrites stored slot IDs. A service that used to have one login-less entry (`service:<network>`) is now its
    /// login (`service:<network>:<login>`); without this, a saved order and its folders would point at nothing.
    ///
    /// The map may also merge two entries into one (a web account into its service): the first occurrence keeps the
    /// place, later duplicates disappear, and a folder membership moves to the surviving ID. Calling it twice with
    /// the same map changes nothing. One ID lives in at most one folder, the rail's standing invariant.
    /// Once per service: drops the slots an older build left in the stored order and folders that belong to no
    /// service, login or web account any more (user report 4.11.2026). Surviving tiles keep their places and folders;
    /// a folder left with one member gives that member its row, as everywhere. The caller passes the services whose
    /// answer is complete in this run (`fertig`); a slot of any other service stays, and so does every folder that
    /// holds one, unchanged: dropping a member there could dissolve the folder before the late service is back. Old
    /// IDs are mapped onto today's first (`migrateSlots`). Later removals take their own paths (logout, account
    /// removal).
    public var altbestandErledigt: Set<String> {
        Set(defaults.stringArray(forKey: Self.altbestandErledigtKey) ?? [])
    }

    /// The service a stored slot belongs to for `bereinigeAltbestand`; nil for a slot that is never cleaned.
    static func altbestandDienst(_ id: String) -> String? {
        if id == RailSlot.messages.id || id.hasPrefix("folder:") { return nil }
        switch RailSlot(id: id) {
        case .service(let network), .login(let network, _): return network.rawValue
        case .account: return webDienst
        case .messages: return nil
        case nil: return unbekannterDienst
        }
    }

    /// What a folder shows while none of its members is visible.
    public enum OrdnerAnzeige: Equatable, Sendable {
        /// The visible members; the folder head shows their number.
        case mitglieder(Int)
        /// Every member is hidden and the first answer pass of this run is still out: "lädt …" instead of a bare 0.
        case laedt
        /// Every member is hidden and the first answer pass came back without them: the folder stays out of the rail
        /// until a later pass brings a member back. Its slots stay stored, so it returns in the same place.
        case verborgen
    }

    /// `antwortpassFertig` is the inbox's first complete pass: the room list is in and the bridges answered once.
    /// A service that is silent in that pass does not get a folder of empty slots; this only decides the display and
    /// never changes the stored folder.
    public static func ordnerAnzeige(_ ordner: RailFolder, sichtbar: (String) -> Bool,
                                     antwortpassFertig: Bool) -> OrdnerAnzeige {
        let anzahl = ordner.slotIDs.filter(sichtbar).count
        if anzahl > 0 { return .mitglieder(anzahl) }
        return antwortpassFertig ? .verborgen : .laedt
    }

    @discardableResult
    public func bereinigeAltbestand(fertig: Set<String>, behalte: (String) -> Bool) -> Bool {
        let erledigt = altbestandErledigt
        let offen = fertig.subtracting(erledigt)
        guard !offen.isEmpty else { return false }
        func ausstehend(_ id: String) -> Bool {
            guard let dienst = Self.altbestandDienst(id) else { return false }
            return !fertig.contains(dienst) && !erledigt.contains(dienst)
        }
        func faellt(_ id: String) -> Bool {
            guard let dienst = Self.altbestandDienst(id) else { return false }
            return offen.contains(dienst) && !behalte(id)
        }
        var aufgeschoben = Set<String>()
        let neueOrdner = folders.map { ordner -> RailFolder in
            guard !ordner.slotIDs.contains(where: ausstehend) else {
                // A late service lives here: the folder waits whole, and so do the services of its dead slots.
                aufgeschoben.formUnion(ordner.slotIDs.filter(faellt).compactMap(Self.altbestandDienst))
                return ordner
            }
            var kopie = ordner
            kopie.slotIDs = ordner.slotIDs.filter { !faellt($0) }
            return kopie
        }
        // A dead slot outside such a folder goes now; its service stays open for the slots the folder still holds.
        let neuerAuftrag = orderIDs.filter { !faellt($0) }
        defaults.set(Array(erledigt.union(offen.subtracting(aufgeschoben))).sorted(), forKey: Self.altbestandErledigtKey)
        guard neuerAuftrag != orderIDs || neueOrdner != folders else { return false }
        orderIDs = neuerAuftrag
        folders = neueOrdner
        normalisiere()
        saveOrderAndFolders()
        return true
    }

    /// Moves the stored order into the default order of the Singlebox list once: only a document the app wrote
    /// itself is touched, an arrangement the user dragged is left as it is. `basis` is the tile order the rail
    /// would show without a stored order; a stored row that jumps back against it is the user's own move.
    /// `dienst` names the stable service ID of a slot; a slot it cannot name keeps its place after the named
    /// services, in the order it has today.
    @discardableResult
    public func standardisiere(basis: [String], dienst: (String) -> String?) -> Bool {
        guard !defaults.bool(forKey: Self.standardReihenfolgeKey) else { return false }
        // Once, whatever the outcome: a rail the user arranged must not be rearranged by a later start.
        defaults.set(true, forKey: Self.standardReihenfolgeKey)
        guard istUnberuehrt(basis: basis) else { return false }
        let mitglieder = Set(folders.flatMap(\.slotIDs))
        // One row per top-level entry: a folder with its members, every other slot on its own.
        var zeilen: [[String]] = []
        for folder in folders {
            let enthalten = folder.slotIDs.filter { basis.contains($0) }
            guard !enthalten.isEmpty else { continue }
            zeilen.append([RailFolder.orderID(for: folder.id)] + enthalten)
        }
        let inOrdner = Set(zeilen.flatMap { $0.dropFirst() })
        for id in basis where !inOrdner.contains(id) && !mitglieder.contains(id) {
            zeilen.append([id])
        }
        // Equal ranks keep the order they have today: two accounts of one service must not swap places.
        func platz(_ zeile: [String]) -> (Int, Int) {
            let heute = zeile.compactMap { basis.firstIndex(of: $0) }.min() ?? Int.max
            return (zeilenRang(zeile, dienst: dienst) ?? 10_000, heute)
        }
        var neu = zeilen.enumerated().sorted { links, rechts in
            platz(links.element) < platz(rechts.element)
        }.flatMap(\.element)
        // Slots and folder rows the rail holds but does not show right now keep their place for when they return. A
        // folder whose members are all hidden has no row of its own above; its marker must not fall behind the last
        // row, or the folder would return at the wrong end (review F5).
        let sichtbar = Set(neu)
        for (index, id) in orderIDs.enumerated()
            where !sichtbar.contains(id) && !mitglieder.contains(id) {
            neu.insert(id, at: min(index, neu.count))
        }
        guard neu != orderIDs else { return false }
        orderIDs = neu
        normalisiere()
        saveOrderAndFolders()
        return true
    }

    /// Whether the stored order is still the one the app wrote itself: an empty order says nothing, and every stored
    /// row must follow the tile order. A row that jumps back is an arrangement the user dragged. Ceiling: a drag
    /// that keeps the rows in tile order (a whole block moved) is not seen; the review of the diff knows this.
    public func istUnberuehrt(basis: [String]) -> Bool {
        guard !orderIDs.isEmpty else { return true }
        var letzte = -1
        for zeile in orderRows() {
            guard let index = zeile.compactMap({ basis.firstIndex(of: $0) }).min() else { continue }
            guard index > letzte else { return false }
            letzte = index
        }
        return true
    }

    /// The stored order as top-level rows: a folder as its marker plus its members, everything else on its own.
    private func orderRows() -> [[String]] {
        let mitglieder = Set(folders.flatMap(\.slotIDs))
        var rows: [[String]] = []
        var gesehen = Set<String>()
        for id in orderIDs where !gesehen.contains(id) {
            if let folder = folders.first(where: { RailFolder.orderID(for: $0.id) == id }) {
                gesehen.insert(id)
                gesehen.formUnion(folder.slotIDs)
                rows.append([id] + folder.slotIDs)
            } else if mitglieder.contains(id) {
                // A member stored before its marker belongs to that row; the folder places it.
                gesehen.insert(id)
            } else {
                gesehen.insert(id)
                rows.append([id])
            }
        }
        return rows
    }

    /// Whether the app created this folder for one service (the automatic Slack folder); a folder the user made is
    /// not one, even when it happens to hold the same services.
    public func istDienstOrdner(_ id: UUID) -> Bool {
        serviceFolderIDs.values.contains(id.uuidString)
    }

    /// The place a folder shows. A folder the app created follows the default order of its service — also when the
    /// service arrived after the rail was written, which would otherwise leave it behind the last row. A rail the
    /// user arranged themselves, and every folder they made, keep their stored place.
    public func ordnerRang(_ folder: RailFolder, gespeichert: Int?, standard: Int?, basis: [String]) -> Int? {
        if istDienstOrdner(folder.id), istUnberuehrt(basis: basis), let standard { return standard }
        return gespeichert ?? standard
    }

    /// The place of one rail slot in the default order of the Singlebox list. Nil for a slot the list does not name
    /// (an unknown service, "Eigene Webseite", a folder marker, `messages`): those follow the named ones.
    public static func standardRang(_ slotID: String, dienst: (String) -> String?) -> Int? {
        guard !slotID.hasPrefix("folder:") else { return nil }
        return RailStandardordnung.rang(fuer: dienst(slotID))
    }

    /// The best place of a row: a folder counts as its first named member, so the group moves as one.
    private func zeilenRang(_ zeile: [String], dienst: (String) -> String?) -> Int? {
        zeile.compactMap { id in
            id.hasPrefix("folder:") ? nil : RailStandardordnung.rang(fuer: dienst(id))
        }.min()
    }

    public func migrateSlots(_ mapping: (String) -> String) {
        var seenOrder = Set<String>()
        let neuerAuftrag = orderIDs.map(mapping).filter { seenOrder.insert($0).inserted }
        var gesehen = Set<String>()
        var neueOrdner: [RailFolder] = []
        for folder in folders {
            var kopie = folder
            kopie.slotIDs = folder.slotIDs.map(mapping).filter { gesehen.insert($0).inserted }
            if !kopie.slotIDs.isEmpty { neueOrdner.append(kopie) }
        }
        guard neuerAuftrag != orderIDs || neueOrdner != folders else { return }
        orderIDs = neuerAuftrag
        folders = neueOrdner
        normalisiere()
        saveOrderAndFolders()
    }

    // MARK: - The app's own service folders

    private var serviceFolderIDs: [String: String] {
        get { defaults.dictionary(forKey: Self.serviceFolderIDsKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.serviceFolderIDsKey) }
    }

    private func serviceFolderID(for network: Network) -> UUID? {
        serviceFolderIDs[network.rawValue].flatMap(UUID.init(uuidString:))
    }

    private func rememberServiceFolder(_ id: UUID, for network: Network) {
        var map = serviceFolderIDs
        map[network.rawValue] = id.uuidString
        serviceFolderIDs = map
    }

    private func folder(containingNetwork network: Network) -> RailFolder? {
        folders.first { folder in
            folder.slotIDs.contains { id in
                guard let slot = RailSlot(id: id), case .login(let n, _) = slot else { return false }
                return n == network
            }
        }
    }

    /// Takes over what one platform computed: order, folders and folded state go out as one document. The invariants
    /// are applied before it is written, so an inconsistent working copy cannot reach the store.
    public func adopt(orderIDs: [String], folders: [RailFolder], collapsed: Set<UUID>) {
        let remembered = serviceFolderIDs
        self.orderIDs = orderIDs
        self.folders = folders
        self.collapsed = collapsed
        if let slackID = remembered[Network.slack.rawValue].flatMap(UUID.init(uuidString:)),
           !folders.contains(where: { $0.id == slackID }) {
            defaults.set(true, forKey: Self.slackFolderDismissedKey)
        }
        normalisiere()
        saveOrderAndFolders()
        saveCollapsed()
    }

    private func saveOrderAndFolders() {
        defaults.set(orderIDs.joined(separator: ","), forKey: Self.orderKey)
        saveFolders()
    }
}
