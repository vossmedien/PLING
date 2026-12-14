import Foundation

/// A login ID is local to its service. Selecting one workspace alongside an entire second service
/// must neither narrow the second service nor select a namesake account there (#92).
struct DienstAuswahl: Equatable {
    private(set) var eintraege: Set<ServiceLoginRef> = []
    // A caller can also restrict the list by login alone, without selecting a service.
    private var nurLogins: Set<String> = []

    var netze: Set<Network> {
        get { Set(eintraege.map(\.network)) }
        set {
            eintraege = Set(newValue.map { ServiceLoginRef(network: $0) })
            nurLogins = []
        }
    }

    /// The rail, folder and deep link set login IDs directly after selecting a single service.
    var logins: Set<String> {
        get { nurLogins.union(eintraege.compactMap(\.loginID)) }
        set {
            let dienste = netze
            nurLogins = dienste.isEmpty ? newValue : []
            if newValue.isEmpty {
                netze = dienste
            } else if dienste.count == 1, let dienst = dienste.first {
                eintraege = Set(newValue.map { ServiceLoginRef(network: dienst, loginID: $0) })
            }
            // With several services a bare ID is ambiguous. Only waehle can add such a filter.
        }
    }

    func zeigt(_ room: RoomSummary) -> Bool {
        if eintraege.isEmpty { return nurLogins.isEmpty || room.loginID.map(nurLogins.contains) == true }
        return eintraege.contains { $0.matches(room) }
    }

    func treffer(_ hits: [SearchHit], in rooms: [RoomSummary]) -> [SearchHit] {
        guard !eintraege.isEmpty || !nurLogins.isEmpty else { return hits }
        let ids = Set(rooms.filter(zeigt).map(\.id))
        return hits.filter { ids.contains($0.roomID) }
    }

    mutating func waehle(_ entry: ServiceLoginRef, erweitern: Bool) {
        nurLogins = []
        if !erweitern {
            eintraege = eintraege == [entry] ? [] : [entry]
        } else if eintraege.remove(entry) == nil {
            // A whole service replaces its individual accounts, and vice versa.
            eintraege = eintraege.filter { $0.network != entry.network || (!entry.isWholeService && !$0.isWholeService) }
            eintraege.insert(entry)
        }
    }

    /// A single remaining login is represented by the service itself. Compare full references even on logout.
    mutating func bereinige(sichtbar: Set<Network>, konten: Set<ServiceLoginRef>, einzelkonto: (Network) -> Bool) {
        nurLogins.formIntersection(konten.compactMap(\.loginID))
        let behalten = eintraege.filter { sichtbar.contains($0.network) }
        eintraege = behalten.filter { $0.isWholeService || konten.contains($0) }
        for dienst in Set(behalten.map(\.network)).subtracting(netze) where einzelkonto(dienst) {
            eintraege.insert(ServiceLoginRef(network: dienst))
        }
    }

    mutating func entferne(_ dienst: Network, logins: Set<String>, einzelkonto: Bool) {
        let vorher = netze
        eintraege = eintraege.filter { $0.network != dienst || $0.loginID.map(logins.contains) != true }
        if einzelkonto, vorher.contains(dienst), !netze.contains(dienst) { eintraege.insert(ServiceLoginRef(network: dienst)) }
        nurLogins.subtract(logins)
    }
}

public extension InboxModel {
    var networkFilter: Set<Network> {
        get { dienstwahl.netze }
        set { dienstwahl.netze = newValue }
    }

    var loginFilter: Set<String> {
        get { dienstwahl.logins }
        set { dienstwahl.logins = newValue }
    }

    func isServiceFiltered(_ entry: ServiceLoginRef) -> Bool {
        dienstwahl.eintraege.contains(auswahlEintrag(entry))
    }

    func filterService(_ entry: ServiceLoginRef, extending: Bool = false) {
        let ziel = auswahlEintrag(entry)
        dienstwahl.waehle(ziel, erweitern: extending)
    }

    // At startup a selected service can turn into its single account chip. Keep the original
    // selection for both the checkmark and the next tap. Never merge separate account buttons.
    private func auswahlEintrag(_ entry: ServiceLoginRef) -> ServiceLoginRef {
        let dienst = ServiceLoginRef(network: entry.network)
        guard !entry.isWholeService, dienstwahl.eintraege.contains(dienst),
              loginListeEindeutig(entry.network.rawValue),
              filterableServiceEntries.filter({ $0.network == entry.network }) == [entry] else { return entry }
        return dienst
    }

    func filterNetwork(_ network: Network, extending: Bool = false) {
        filterService(ServiceLoginRef(network: network), extending: extending)
    }
}
