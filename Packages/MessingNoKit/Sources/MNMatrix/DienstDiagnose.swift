import Foundation
import MNCore

/// Counts behind the service tiles, for a diagnosis of a real account without looking at it: only numbers and
/// service types, never a name, an ID, a phone number or a chat. The app copies the text on request; nothing is
/// written to a log or sent anywhere.
@MainActor
public enum DienstDiagnose {
    /// - Parameter webKennung: the account identities the web pages named. Only whether one is known is counted.
    public static func text(inbox: InboxModel, konten: [Account], kacheln: [DienstEintrag],
                            webKennung: [UUID: String] = [:]) -> String {
        var zeilen = ["Pling Dienst-Diagnose (nur Zahlen)",
                      "Bridge-Stand bekannt: \(inbox.bridgeStateKnown ? "ja" : "nein"), Chats gesamt: \(inbox.rooms.count)"]
        let netze = Set(inbox.rooms.map(\.network)).union(inbox.bridgeLogins.keys.compactMap(Network.init(rawValue:)))
            .union(konten.compactMap { Network(serviceID: $0.serviceID, host: $0.startURL?.host) })
            .filter { $0 != .matrix }
            .sorted { $0.rawValue < $1.rawValue }
        for netz in netze {
            let logins = inbox.logins(for: netz)
            let mitChats = logins.filter { inbox.isLoginConnected(ServiceLoginRef(network: netz, loginID: $0.loginID)) }
            let frisch = logins.filter { inbox.istFrischVerbunden(ServiceLoginRef(network: netz, loginID: $0.loginID)) }
            let chats = inbox.rooms.filter { $0.network == netz }
            let web = konten.filter { Network(serviceID: $0.serviceID, host: $0.startURL?.host) == netz }
            let ohneEigenenNamen = web.filter { DienstKacheln.eigenerName($0, network: netz) == nil }
            let eigene = kacheln.filter { $0.network == netz }
            zeilen.append("\(netz.rawValue): Logins \(logins.count) (mit Chats \(mitChats.count), neu verbunden \(frisch.count)), "
                          + "Chats \(chats.count) (ohne Login \(chats.filter { $0.loginID == nil }.count)), "
                          + "Web-Konten \(web.count) (ohne eigenen Namen \(ohneEigenenNamen.count)), "
                          + "Kacheln \(eigene.count) (Chat+Web \(eigene.filter(\.hatBeideSeiten).count), "
                          + "Kopien darin \(eigene.reduce(0) { $0 + $1.weitereKonten.count }))")
            // The cases behind a second tile of one account (8.11.2026), still only counts.
            let loginKennungen = Set(logins.map { "\(netz.rawValue)/\($0.loginID)" })
            let links = web.map { inbox.preferences.verknuepfung(webKonto: $0.id, dienst: netz.rawValue) }
            let eintraege = inbox.serviceEntries.filter { $0.network == netz }
            zeilen.append("\(netz.rawValue) Logins: aktiv \(inbox.aktiveLogins(for: netz).count), "
                          + "abgemeldet \(logins.filter(\.abgemeldet).count), "
                          + "ohne Bridge-Eintrag \(logins.filter { !$0.abgemeldet && inbox.istInaktiv($0) }.count), "
                          + "ersetzt \(logins.filter { inbox.altloginNachfolger($0) != nil }.count), "
                          + "Eintraege \(eintraege.count) (ohne Login \(eintraege.filter { $0.loginID == nil }.count)), "
                          + "eindeutig \(inbox.loginListeEindeutig(netz.rawValue) ? "ja" : "nein"), "
                          + "Kennung bekannt \(logins.filter { DienstKennung.ausLogin(netzwerk: netz.rawValue, loginID: $0.loginID) != nil }.count)")
            zeilen.append("\(netz.rawValue) Web: benannt \(web.count - ohneEigenenNamen.count), "
                          + "verknuepft \(links.filter { $0.map(loginKennungen.contains) == true }.count), "
                          + "verknuepft ohne Login \(links.filter { $0 != nil && $0 != DienstPaarungRegel.getrennt && $0 != DienstPaarungRegel.anderesKonto && $0.map(loginKennungen.contains) == false }.count), "
                          + "anderes Konto \(links.filter { $0 == DienstPaarungRegel.anderesKonto }.count), "
                          + "getrennt \(links.filter { $0 == DienstPaarungRegel.getrennt }.count), "
                          + "Kennung bekannt \(web.filter { webKennung[$0.id] != nil }.count), "
                          + "ohne Kachel \(web.filter { konto in !kacheln.contains { $0.webKontoIDs.contains(konto.id) } }.count)")
        }
        let reinesWeb = kacheln.filter { $0.network == nil }
        if !reinesWeb.isEmpty { zeilen.append("Web ohne Bridge: Kacheln \(reinesWeb.count)") }

        let layout = inbox.railLayout
        let bekannt = Set(kacheln.map(\.id) + [RailSlot.messages.id])
        var arten: [String: (gesamt: Int, ohneKachel: Int)] = [:]
        for id in layout.orderIDs + layout.folders.flatMap(\.slotIDs) where !id.hasPrefix("folder:") {
            let art: String
            switch RailSlot(id: id) {
            case .service?: art = "Dienst"
            case .login?: art = "Login"
            case .account?: art = "Web-Konto"
            case .messages?: art = "Nachrichten"
            case nil: art = "unbekannt"
            }
            var wert = arten[art] ?? (0, 0)
            wert.gesamt += 1
            if !bekannt.contains(id) { wert.ohneKachel += 1 }
            arten[art] = wert
        }
        zeilen.append("Leiste: Ordner \(layout.folders.count), Altbestand bereinigt: \(layout.altbestandErledigt.count) Dienste")
        for (art, wert) in arten.sorted(by: { $0.key < $1.key }) {
            zeilen.append("Leiste \(art): gespeichert \(wert.gesamt), ohne Kachel \(wert.ohneKachel)")
        }
        return zeilen.joined(separator: "\n")
    }
}
