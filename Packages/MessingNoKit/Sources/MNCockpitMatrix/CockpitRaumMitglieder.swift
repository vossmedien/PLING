import Foundation

/// One user's membership in the service's room, as the SDK's store or the server names it.
public enum CockpitMitgliedschaft: String, Sendable, Equatable {
    case join, invite, leave, ban, knock, sonst
}

/// The members of the service's room from two sources (§1.4): the SDK's store, which holds what the sync
/// delivered, and the server's own list (`GET …/rooms/{id}/members`). On 21.11. the server counted two joined
/// members in a new room while the service, judging by its store alone, sent nothing into it.
/// The two are merged to the stricter reading: a stranger, a leave or a ban in either source locks the room; a
/// join in either source counts. A source that lags behind can therefore lock a room for a while, never open one
/// to a member the other source does not know.
public enum CockpitRaumMitglieder {
    public struct Zaehlung: Equatable, Sendable {
        public var beigetreten: Int
        public var ehemalige: Bool
        public var fremde: Bool

        public init(beigetreten: Int, ehemalige: Bool, fremde: Bool) {
            self.beigetreten = beigetreten
            self.ehemalige = ehemalige
            self.fremde = fremde
        }
    }

    public static func zaehle(lokal: [String: CockpitMitgliedschaft], server: [String: CockpitMitgliedschaft]?,
                              userID: String, serviceUserID: String) -> Zaehlung {
        var zaehlung = Zaehlung(beigetreten: 0, ehemalige: false, fremde: false)
        for nutzer in Set(lokal.keys).union(server?.keys.map { $0 } ?? []) {
            let staende = [lokal[nutzer], server?[nutzer]].compactMap { $0 }
            if nutzer != userID, nutzer != serviceUserID { zaehlung.fremde = true }
            if staende.contains(where: { $0 == .knock || $0 == .sonst }) { zaehlung.fremde = true }
            if staende.contains(where: { $0 == .leave || $0 == .ban }) {
                zaehlung.ehemalige = true
            } else if staende.contains(.join) {
                zaehlung.beigetreten += 1
            }
        }
        return zaehlung
    }

    /// `GET /_matrix/client/v3/rooms/{id}/members` with the session token. Ceiling: 15 s.
    public static func anfrage(homeserver: String, raum: String, token: String) -> URLRequest? {
        let basis = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let kennung = raum.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "\(basis)/_matrix/client/v3/rooms/\(kennung)/members") else { return nil }
        var anfrage = URLRequest(url: url)
        anfrage.timeoutInterval = 15
        anfrage.cachePolicy = .reloadIgnoringLocalCacheData
        anfrage.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return anfrage
    }

    /// The memberships of the response. nil for anything but a 200 with a member list: a failed read says nothing.
    public static func lies(antwort: Data, status: Int) -> [String: CockpitMitgliedschaft]? {
        guard status == 200, let wurzel = (try? JSONSerialization.jsonObject(with: antwort)) as? [String: Any],
              let ereignisse = wurzel["chunk"] as? [[String: Any]] else { return nil }
        var mitglieder: [String: CockpitMitgliedschaft] = [:]
        for ereignis in ereignisse where ereignis["type"] as? String == "m.room.member" {
            guard let nutzer = ereignis["state_key"] as? String else { continue }
            let stand = (ereignis["content"] as? [String: Any])?["membership"] as? String
            mitglieder[nutzer] = stand.flatMap(CockpitMitgliedschaft.init(rawValue:)) ?? .sonst
        }
        return mitglieder
    }
}

/// When the service reads its room's members from the server: once for every transport (start, sign-in and
/// coupling each build a new one), every minute while the room looks locked, every five minutes while it is usable.
public enum CockpitMitgliederFrische {
    public static let gesperrt: TimeInterval = 60
    public static let nutzbar: TimeInterval = 300

    public static func faellig(nutzbar: Bool, geladen: Date?, jetzt: Date) -> Bool {
        guard let geladen else { return true }
        return jetzt.timeIntervalSince(geladen) >= (nutzbar ? Self.nutzbar : gesperrt)
    }
}
