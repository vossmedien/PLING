import Foundation
import MNCore
import os
import UserNotifications

/// Where a notification leads when clicked.
public enum NotificationTarget: Equatable, Sendable {
    case webAccount(UUID)
    /// `eventID` is the message to jump to, nil where it is not known.
    case room(String, eventID: String? = nil)

    var userInfo: [String: String] {
        switch self {
        case .webAccount(let id): ["kind": "web", "id": id.uuidString]
        case .room(let id, let eventID): ["kind": "room", "id": id].merging(eventID.map { ["event": $0] } ?? [:]) { first, _ in first }
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let kind = userInfo["kind"] as? String, let id = userInfo["id"] as? String else { return nil }
        switch kind {
        case "web": guard let uuid = UUID(uuidString: id) else { return nil }; self = .webAccount(uuid)
        case "room": self = .room(id, eventID: userInfo["event"] as? String)
        default: return nil
        }
    }
}

/// The writes the service makes to the notification centre, as plain closures so tests can count the requests.
struct Mitteilungszentrale {
    var hinzufuegen: (UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void
    var wartendeEntfernen: ([String]) -> Void
    var zugestellteEntfernen: ([String]) -> Void
}

/// Local notifications for new messages. Groups by conversation/account and supports inline replies for native chats.
@MainActor
public final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    public static let replyCategory = MitteilungsAktionen.antwortKategorie
    public static let plainCategory = MitteilungsAktionen.einfachKategorie
    /// The app's notification sound (`App/Shared/Sounds/pling.caf` in the app bundle); without the file the system
    /// plays its default sound. The daily digest stays silent.
    public static let pling = UNNotificationSound(named: UNNotificationSoundName("pling.caf"))

    public var onOpen: ((NotificationTarget) -> Void)?
    public var onReply: ((NotificationTarget, String) -> Void)?

    /// Nil only in tests, which hand in their own `Mitteilungszentrale`.
    private let center: UNUserNotificationCenter?
    private let zentrale: Mitteilungszentrale
    /// The memory of reported events (`MitteilungsMerker`), shared with the extension through the keychain.
    private let ablage: (any MitteilungsMerkerAblage)?
    private let uhr: () -> Date
    private let protokoll: (String) -> Void
    /// The shown reports of the last seconds, for the twin from the service's other way (`Doppelweg`).
    private var doppelweg = Doppelweg()
    /// A page's notice that stayed silent behind a room list report the system has not answered yet, by that
    /// report's number: posted after all if the system refuses the report. Held until the answer, milliseconds.
    private var nachholen: [Int: () -> Void] = [:]
    /// The daily overview as it was last handed to the system.
    private var tagesplan: Tagesplan?
    /// A page's notices that wait `webAufschub` before they show, by system identifier (the page's tag).
    private var gehalten: [String: Gehalten] = [:]
    private var gehaltenNummer = 0
    /// A page's notice the room list's report took the place of (`vorweg`), until when a repeat of it stays silent:
    /// the page may report one notice twice, and the repeat can come after the room list.
    private var verdraengt: [String: (inhalt: Inhalt, bis: Date)] = [:]
    /// Runs the closure after `webAufschub`; nil shows a page's notice at once (tests of other behaviour).
    private let aufschieben: ((@escaping @MainActor () -> Void) -> Void)?

    /// How long a page's notice waits for the room list's report of the same message. The device log shows the
    /// room list 0.1 to 0.4 s behind the page (16 Nov 2026); shown at once, the page's notice and the room list's
    /// replacement were two banners for one message, and a page that reports one notice twice in a millisecond
    /// played two sounds. A notice of a chat the bridge does not carry shows this much later.
    public static let webAufschub: Duration = .seconds(webAufschubSekunden)
    static let webAufschubSekunden: Double = 2

    /// What a post shows, kept while a page's notice waits.
    private struct Inhalt: Equatable {
        let target: NotificationTarget
        let source, title, body, thread: String
        let canReply: Bool
    }

    private struct Gehalten {
        let nummer: Int
        /// Its number in `Doppelweg`, nil without a second way.
        let lauf: Int?
        let inhalt: Inhalt
        let kennung: String?
    }

    public init(center: UNUserNotificationCenter = .current(), ablage: (any MitteilungsMerkerAblage)? = nil) {
        self.center = center
        zentrale = Mitteilungszentrale(
            hinzufuegen: { center.add($0, withCompletionHandler: $1) },
            wartendeEntfernen: { center.removePendingNotificationRequests(withIdentifiers: $0) },
            zugestellteEntfernen: { center.removeDeliveredNotifications(withIdentifiers: $0) })
        self.ablage = ablage
        uhr = Date.init
        protokoll = Self.systemprotokoll
        aufschieben = { aktion in
            Task { @MainActor in
                try? await Task.sleep(for: Self.webAufschub)
                aktion()
            }
        }
        super.init()
        center.delegate = self
        center.setNotificationCategories(MitteilungsAktionen.kategorien())
    }

    /// For tests: every request lands in `zentrale`, every log line in `protokoll`, and `uhr` is the time.
    /// `aufschieben` stands in for the wait of a page's notice (`webAufschub`); nil shows it at once.
    init(zentrale: Mitteilungszentrale, ablage: (any MitteilungsMerkerAblage)? = nil,
         uhr: @escaping () -> Date = Date.init, protokoll: @escaping (String) -> Void = { _ in },
         aufschieben: ((@escaping @MainActor () -> Void) -> Void)? = nil) {
        center = nil
        self.zentrale = zentrale
        self.ablage = ablage
        self.uhr = uhr
        self.protokoll = protokoll
        self.aufschieben = aufschieben
        super.init()
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static let tagesKennung = "messingno.digest"

    private struct Tagesplan: Equatable {
        let title: String
        let body: String
        let hour: Int
    }

    /// Daily overview at 18:00 (local): unread chats and mentions across all services. The host calls this with every
    /// tick (30 s); the system is asked only when text or hour differ from what it already holds, not to remove and
    /// add the same pending request each time (#34, 12 Nov 2026).
    public func scheduleDailyDigest(title: String, body: String, hour: Int = 18) {
        let plan = Tagesplan(title: title, body: body, hour: hour)
        guard plan != tagesplan else { return }
        tagesplan = plan
        zentrale.wartendeEntfernen([Self.tagesKennung])
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        content.categoryIdentifier = Self.plainCategory
        var comps = DateComponents()
        comps.hour = hour
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        zentrale.hinzufuegen(UNNotificationRequest(identifier: Self.tagesKennung, content: content, trigger: trigger)) { [weak self] fehler in
            guard fehler != nil else { return }
            // The system does not hold this plan: the next tick must hand it over again.
            Task { @MainActor [weak self] in
                if self?.tagesplan == plan { self?.tagesplan = nil }
            }
        }
    }

    public func cancelDailyDigest() {
        tagesplan = nil
        zentrale.wartendeEntfernen([Self.tagesKennung])
    }

    private nonisolated static let log = Logger(subsystem: "org.example.pling", category: "mitteilung")

    private nonisolated static func systemprotokoll(_ zeile: String) {
        log.notice("\(zeile, privacy: .public)")
    }

    /// What kind of name a post carries, told from the target and the name's form alone: `web-tag` (a page's tag,
    /// the same name for every notice of that chat), `web-ohne` (a page without a tag), `raumzeit` (a message of the
    /// room list: room and server time), `ereignis` (one event: a reaction hint; a message without a server time has
    /// the same form, the room list never reports one) and `ohne` (a snooze reminder).
    public nonisolated static func kennungsart(target: NotificationTarget, kennung: String?) -> String {
        let benannt = kennung?.isEmpty == false
        switch target {
        case .webAccount: return benannt ? "web-tag" : "web-ohne"
        case .room:
            guard let kennung, benannt else { return "ohne" }
            return Mitteilungskennung.raumTeil(von: kennung) == nil ? "ereignis" : "raumzeit"
        }
    }

    /// One log line per post, so a device's doubles can be counted: which way reported (`web`, a page; `raum`, the
    /// room list), the kind of name, the last eight characters of the system identifier (a hash or a random UUID;
    /// equal ends are the same name) and the outcome. Never a title, a text, a room, an account or a person.
    /// - `ergebnis`: `gezeigt`, `wiederholung` (the memory knew the name), `doppelweg` (a page's notice the room list
    ///   already showed: silent), `ersetzt` (the room list's report took the place of the page's notice, no sound),
    ///   `gehalten` (a page's notice waits `webAufschub`; `gezeigt` follows when it shows), `vorweg` (the room list's
    ///   report took the place of a page's notice that was still waiting: one banner, with sound) or
    ///   `zusammengefasst` (the page reported its tag again while the notice waited: one notice, the newest text).
    /// - `abgleich`: `Doppelweg.Ergebnis`, or `ohne` for a post that has no second way.
    public nonisolated static func protokollzeile(target: NotificationTarget, kennung: String?, identifier: String?,
                                                  ergebnis: String, abgleich: Doppelweg.Ergebnis?) -> String {
        let herkunft = if case .webAccount = target { "web" } else { "raum" }
        let kurz = (identifier ?? kennung).map { String($0.suffix(8)) } ?? "-"
        return "mitteilung herkunft=\(herkunft) kennung=\(kennungsart(target: target, kennung: kennung)) kurz=\(kurz) "
            + "ergebnis=\(ergebnis) abgleich=\(abgleich?.rawValue ?? "ohne")"
    }

    /// Which identifier a post uses, or nil when it must stay silent. `kennung` names the event (`Mitteilungskennung`):
    /// it becomes the system identifier, so a repeat replaces instead of adding a banner, and with `merken` it is
    /// claimed in the memory first, so a repeat after a sync restart, a reconnect or a start does not alert again.
    /// The claim comes before the add: two quick posts of one event must not both count as new. Without a name (a
    /// snooze reminder, a web notice without tag) every post is shown under a fresh identifier.
    public nonisolated static func zustellung(kennung: String?, merken: Bool,
                                              ablage: (any MitteilungsMerkerAblage)?) -> String? {
        guard let kennung, !kennung.isEmpty else { return UUID().uuidString }
        if merken, let ablage, !MitteilungsMerkerZugriff.beanspruche(kennung, ablage: ablage) { return nil }
        return kennung
    }

    /// Posts one local notification; `false` when it was a repeat and stayed silent. `merken: false` keeps a name out
    /// of the memory (a web page's tag: the page may reuse it for a new message, which must still show).
    ///
    /// `abgleich` names the message for the service's other way (`Doppelweg`): a tile with a web page and a bridge
    /// reports every message on both. The room list's report is the one that stays, it has the reply field, goes
    /// when its chat is read and follows the preview setting:
    /// - the page's notice second: silent, `false`. Should the system still refuse the room list's report, the
    ///   notice is posted after all (`nachZustellung`);
    /// - the room list's report second: it takes the place of the page's notice, without a second sound. The page's
    ///   notice goes only once the system has accepted the replacement.
    /// Either way one notification and one sound per message. The memory's claim comes first: a repeat on the same
    /// way is no twin and takes nothing from the other way.
    ///
    /// A page's notice with a tag waits `webAufschub` before it shows: the room list's report of the same message
    /// within that time takes its place before any banner is up (`vorweg`), and the page's second report of its tag
    /// in that time joins the waiting notice (`zusammengefasst`), as does a repeat right after the room list took its
    /// place. Another message under the tag in that time replaces the waiting notice, as the tag does on the web.
    /// Only a twin later than that is replaced on screen. A page of a service without bridge waits too: the wait
    /// is what folds its repeated reports into one.
    @discardableResult
    public func post(target: NotificationTarget, source: String, title: String, body: String, thread: String, canReply: Bool,
                     kennung: String? = nil, merken: Bool = true, abgleich: Wegmeldung? = nil) -> Bool {
        guard let identifier = Self.zustellung(kennung: kennung, merken: merken, ablage: ablage) else {
            protokoll(Self.protokollzeile(target: target, kennung: kennung, identifier: nil, ergebnis: "wiederholung", abgleich: nil))
            return false
        }
        let inhalt = Inhalt(target: target, source: source, title: title, body: body, thread: thread, canReply: canReply)
        let haelt = aufschieben != nil && kennung?.isEmpty == false && { if case .webAccount = target { true } else { false } }()
        if haelt {
            let jetzt = uhr()
            verdraengt = verdraengt.filter { $0.value.bis > jetzt }
            // The page reported this notice once more: while it waits, or after the room list took its place.
            if gehalten[identifier]?.inhalt == inhalt || verdraengt[identifier]?.inhalt == inhalt {
                protokoll(Self.protokollzeile(target: target, kennung: kennung, identifier: identifier,
                                              ergebnis: "zusammengefasst", abgleich: nil))
                return false
            }
            // Another message under the waiting notice's tag takes its place, as the tag does on the web. The waiting
            // one is no twin any more: the room list's report of it shows on its own.
            if let alt = gehalten.removeValue(forKey: identifier), let lauf = alt.lauf { doppelweg.vergiss(lauf: lauf) }
        }
        let paar = abgleich.map { doppelweg.pruefe($0, kennung: identifier, jetzt: uhr()) }
        var zwilling = paar?.zwilling
        var ersetzt = zwilling != nil && abgleich?.weg == .nativ
        // The page's notice this report replaces is still waiting: it never shows, this report is the only banner.
        var weggenommen: (kennung: String, gehalten: Gehalten)?
        var verdraengterZwilling: Doppelweg.Zwilling?
        if ersetzt, let lauf = zwilling?.lauf, let stelle = gehalten.firstIndex(where: { $0.value.lauf == lauf }) {
            let (kennung, eintrag) = gehalten.remove(at: stelle)
            weggenommen = (kennung, eintrag)
            verdraengt[kennung] = (eintrag.inhalt, uhr().addingTimeInterval(Self.webAufschubSekunden))
            verdraengterZwilling = zwilling
            zwilling = nil
            ersetzt = false
        }
        let eigen = paar?.lauf
        let wartet = haelt && zwilling == nil
        let ergebnis = weggenommen != nil ? "vorweg" : ersetzt ? "ersetzt" : zwilling != nil ? "doppelweg" : wartet ? "gehalten" : "gezeigt"
        protokoll(Self.protokollzeile(target: target, kennung: kennung, identifier: identifier, ergebnis: ergebnis, abgleich: paar?.ergebnis))
        if let zwilling, !ersetzt {
            // The room list's report is still on its way to the system. Refused, this notice is the one to show.
            if !zwilling.angenommen {
                nachholen[zwilling.lauf] = { [weak self] in
                    _ = self?.post(target: target, source: source, title: title, body: body, thread: thread,
                                   canReply: canReply, kennung: kennung, merken: merken, abgleich: abgleich)
                }
            }
            return false
        }
        if wartet, let aufschieben {
            gehaltenNummer += 1
            let nummer = gehaltenNummer
            gehalten[identifier] = Gehalten(nummer: nummer, lauf: eigen, inhalt: inhalt, kennung: kennung)
            aufschieben { [weak self] in self?.zeigeGehalten(identifier, nummer: nummer) }
            return true
        }
        // Should the system refuse this report, the page's notice it pushed aside shows after all and waits again for
        // a repeat of this report to take its place.
        // A newer notice the page reported under the same tag meanwhile waits and shows on its own.
        let ersatz = weggenommen.map { weggenommen in { @MainActor [weak self] in
            guard let self else { return }
            self.verdraengt[weggenommen.kennung] = nil
            guard self.gehalten[weggenommen.kennung] == nil else { return }
            if let verdraengterZwilling { self.doppelweg.gibFrei(verdraengterZwilling) }
            self.zeige(weggenommen.gehalten.inhalt, identifier: weggenommen.kennung, freigabe: nil, ton: true,
                       eigen: weggenommen.gehalten.lauf, anStelleVon: nil, ersatz: nil)
        } }
        zeige(inhalt, identifier: identifier, freigabe: merken && kennung != nil ? ablage : nil, ton: !ersetzt,
              eigen: eigen, anStelleVon: zwilling, ersatz: ersatz)
        return true
    }

    /// The wait of a page's notice is over and nothing took its place: it shows now, with the newest text its tag
    /// reported meanwhile.
    private func zeigeGehalten(_ identifier: String, nummer: Int) {
        guard gehalten[identifier]?.nummer == nummer, let eintrag = gehalten.removeValue(forKey: identifier) else { return }
        protokoll(Self.protokollzeile(target: eintrag.inhalt.target, kennung: eintrag.kennung, identifier: identifier,
                                      ergebnis: "gezeigt", abgleich: nil))
        zeige(eintrag.inhalt, identifier: identifier, freigabe: nil, ton: true, eigen: eintrag.lauf, anStelleVon: nil, ersatz: nil)
    }

    /// Hands one notification to the system. `freigabe` is the memory a refused add releases its claim in, `ton`
    /// false for a report that takes the place of a page's notice that already sounded.
    private func zeige(_ inhalt: Inhalt, identifier: String, freigabe: (any MitteilungsMerkerAblage)?, ton: Bool,
                       eigen: Int?, anStelleVon zwilling: Doppelweg.Zwilling?, ersatz: (@MainActor () -> Void)?) {
        let content = UNMutableNotificationContent()
        content.title = inhalt.title
        content.subtitle = inhalt.source
        content.body = inhalt.body
        content.sound = ton ? Self.pling : nil
        // A report that takes the place of a page's notice already on screen goes to the list only: shown as a banner,
        // it was the second banner for one message (#70).
        if !ton { content.interruptionLevel = .passive }
        content.threadIdentifier = inhalt.thread
        content.categoryIdentifier = inhalt.canReply ? Self.replyCategory : Self.plainCategory
        content.userInfo = inhalt.target.userInfo
        zentrale.hinzufuegen(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { [weak self] fehler in
            let gescheitert = fehler != nil
            // A failed add must not hide the event's next report.
            if gescheitert, let freigabe { MitteilungsMerkerZugriff.gibFrei(identifier, ablage: freigabe) }
            guard eigen != nil || zwilling != nil || (gescheitert && ersatz != nil) else { return }
            Task { @MainActor [weak self] in
                self?.nachZustellung(eigen, anStelleVon: zwilling, gescheitert: gescheitert)
                if gescheitert { ersatz?() }
            }
        }
    }

    /// The system's answer to an add that concerns the other way.
    /// - Refused: the report is not on screen. It must not silence its twin (a page's notice that stayed silent
    ///   behind it shows now), and the page's notice it was to replace stays and waits for a repeat.
    /// - Accepted in place of a page's notice: that notice goes now, unless the page has meanwhile reported a newer
    ///   message under the same tag.
    private func nachZustellung(_ eigen: Int?, anStelleVon zwilling: Doppelweg.Zwilling?, gescheitert: Bool) {
        let still = eigen.flatMap { nachholen.removeValue(forKey: $0) }
        if gescheitert {
            if let eigen { doppelweg.vergiss(lauf: eigen) }
            if let zwilling { doppelweg.gibFrei(zwilling) }
            still?()
        } else {
            if let eigen { doppelweg.nimmAn(lauf: eigen) }
            if let zwilling, doppelweg.istNeuester(zwilling) { zentrale.zugestellteEntfernen([zwilling.kennung]) }
        }
    }

    /// A reply from a notification that did not go out (`MitteilungsAktionen.fehlschlagTitel`): without it the user
    /// would believe it sent, the reply field is gone. A tap opens the chat.
    public func postReplyFailed(target: NotificationTarget, thread: String) {
        let content = UNMutableNotificationContent()
        content.title = MitteilungsAktionen.fehlschlagTitel
        content.body = MitteilungsAktionen.fehlschlagText
        content.threadIdentifier = thread
        content.categoryIdentifier = Self.plainCategory
        content.userInfo = target.userInfo
        zentrale.hinzufuegen(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in }
    }

    /// Removing delivered notifications by room is `NotificationCleanup.clear(rooms:)`; its room assignment is
    /// decided once in `MitteilungsRaum`. A thread filter here would be the second, divergent rule the read path
    /// had. Only this app's own notifications are removable; Apple offers no API for another app's. The effective
    /// way to clear the provider app's notification is the public `m.read` receipt the bridges forward (see
    /// `docs/MITTEILUNGEN.md`).
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = NotificationTarget(userInfo: response.notification.request.content.userInfo)
        let raum: String? = if case .room(let id, _) = target { id } else { nil }
        let antwort = MitteilungsAktionen.antwort(aktion: response.actionIdentifier,
                                                  text: (response as? UNTextInputNotificationResponse)?.userText,
                                                  raum: raum, reaktion: false)
        // As before: anything but a reply opens the chat (an empty reply too, so the text can be written there).
        let geoeffnet = response.actionIdentifier != UNNotificationDismissActionIdentifier
        await MainActor.run {
            guard let target else { return }
            if let antwort {
                onReply?(target, antwort.text)
            } else if geoeffnet {
                onOpen?(target)
            }
        }
    }
}
