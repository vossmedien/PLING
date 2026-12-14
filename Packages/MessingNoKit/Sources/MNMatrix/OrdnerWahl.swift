import Foundation

/// What a folder of the rail or the service row does to the list, and which kind chips the one filter row adds (#72).
///
/// User report 16.11.2026: the open Slack folder kept showing Nextcloud Talk, because opening a folder only folded it
/// out while the earlier service stayed selected; and a second row "Direkt / Gruppen" doubled the filter row.
public extension InboxModel {
    /// The one service every native member of a folder belongs to. `nil` for a folder of several services or of web
    /// accounts only: such a folder is a collection, not a service, and opening it selects nothing.
    static func ordnerDienst(_ slotIDs: [String]) -> Network? {
        let dienste = Set(slotIDs.compactMap(RailSlot.init(id:)).compactMap { slot -> Network? in
            switch slot {
            case .service(let network), .login(let network, _): network
            case .account, .messages: nil
            }
        })
        return dienste.count == 1 ? dienste.first : nil
    }

    /// The logins a folder of one service shows: empty means the whole service, either because the folder holds the
    /// service's own entry or every login the service has. Otherwise exactly the folder's logins.
    func ordnerLogins(_ slotIDs: [String], dienst: Network) -> Set<String> {
        var logins: Set<String> = []
        for slot in slotIDs.compactMap(RailSlot.init(id:)) {
            switch slot {
            case .service(let network) where network == dienst: return []
            case .login(let network, let loginID) where network == dienst: logins.insert(loginID)
            default: continue
            }
        }
        let alle = Set(sichtbareLogins(for: dienst).map(\.loginID))
        return alle.isSubset(of: logins) ? [] : logins
    }

    /// Opening a folder of one service shows what the folder holds. A choice already inside it (one workspace of the
    /// folder) stays; a choice outside it, of another service or of a workspace in another folder, gives way.
    func oeffneOrdner(_ slotIDs: [String]) {
        guard let dienst = Self.ordnerDienst(slotIDs) else { return }
        let logins = ordnerLogins(slotIDs, dienst: dienst)
        imOnly = false
        let innen = networkFilter == [dienst]
            && (logins.isEmpty || (!loginFilter.isEmpty && loginFilter.isSubset(of: logins)))
        guard !innen else { return }
        networkFilter = [dienst]
        loginFilter = logins
        kindFilter = []
    }

    /// The kind chips the filter row adds: only those its "Direkt" and "Gruppen" do not already cover, which is
    /// Slack's "Kanäle" while one Slack workspace or Slack as a whole is selected. A kind still switched on stays as a
    /// chip too, so no filter can act without being seen (after a change of service that did not reset it).
    var zusatzRaumarten: [RoomKind] {
        guard !imOnly else { return [] }
        var angeboten: Set<RoomKind> = []
        if let entry = kindSwitchEntry {
            let arten = availableRoomKinds(for: entry)
            if arten.count >= 2, arten.contains(.channel) { angeboten.insert(.channel) }
        }
        return RoomKind.allCases.filter { angeboten.contains($0) || kindFilter.contains($0) }
    }
}
