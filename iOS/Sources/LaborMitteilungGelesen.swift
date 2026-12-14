#if PUSH_PROBE
import Foundation
import MNMatrix
import MNNotify
import UserNotifications

/// Lab only: proves that a read chat loses its delivered notifications on the phone's real path
/// (`InboxModel.raumMitteilungen` → `PhoneMitteilungen` → `NotificationCleanup` → `MitteilungsRaum`), for a pushed
/// notification with and without a thread and for "als gelesen markieren". Afterwards the start/foreground sweep
/// (`clear(rooms: readRoomIDs)`, the path a read on the other device takes) runs on a later arrival. Invented rooms
/// from the fake homeserver, invented texts; the result file is checked by `Scripts/mitteilung-gelesen-lab.sh`.
///
/// Two launches, so nothing races: `zustellen` delivers the inventions and lists them, `lesen` opens chat A through
/// the real `MN_DEBUG_ROOM` navigation hook and verifies the removal.
enum LaborMitteilungGelesen {
    private static var laeuft = false

    private static var ordner: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func protokoll(_ zeile: String, an pfad: URL) {
        print(zeile)
        let daten = Data((zeile + "\n").utf8)
        if let griff = FileHandle(forWritingAtPath: pfad.path) {
            griff.seekToEndOfFile()
            griff.write(daten)
            griff.closeFile()
        } else {
            try? daten.write(to: pfad)
        }
    }

    /// `MN_DEBUG_MITTEILUNG_GELESEN` is `zustellen` or `lesen`.
    static func laufen(inbox: InboxModel) async -> Bool {
        guard !laeuft else { return false }
        laeuft = true
        let pfad = ordner.appendingPathComponent("mitteilung-gelesen.txt")
        let schritt = ProcessInfo.processInfo.environment["MN_DEBUG_MITTEILUNG_GELESEN"] ?? ""
        if schritt == "zustellen" { try? FileManager.default.removeItem(at: pfad) }
        // Plain markers only: `notificationSettings()` hangs on this simulator runtime and adds nothing here. The
        // provisional authorization comes from `PushDelegate`, which asks on every launch without a lab account.
        protokoll("labor.mitteilung start schritt=\(schritt)", an: pfad)
        let center = UNUserNotificationCenter.current()
        if schritt == "zustellen" { center.removeAllDeliveredNotifications() }

        let ende = Date().addingTimeInterval(45)
        while Date() < ende, raum(inbox, "Kontakt 7") == nil || raum(inbox, "Kontakt 3") == nil {
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard let a = raum(inbox, "Kontakt 7"), let b = raum(inbox, "Kontakt 3") else {
            protokoll("labor.mitteilung fehler=raeume raeume=\(inbox.rooms.count)", an: pfad)
            return false
        }
        protokoll("labor.mitteilung raum_a=\(a) raum_b=\(b) ungelesen_a=\(ungelesen(inbox, a)) "
                  + "ungelesen_b=\(ungelesen(inbox, b))", an: pfad)

        if schritt == "zustellen" {
            // Three of chat A: two pushed shapes with thread and room id, one shape without a thread (the fixed case).
            // One of chat B: it must survive everything that happens to A. Fixed identifiers replace on a retry, so
            // the count can never rise by four twice: the base is taken once.
            let basis = await anzahl(center)
            var zugestellt = false
            for versuch in 1 ... 4 {
                if versuch > 1 { try? await Task.sleep(for: .seconds(2)) }
                await zustellen(center: center, kennung: "labor-a-1", raum: a, titel: "Labor 1")
                await zustellen(center: center, kennung: "labor-a-2", raum: a, titel: "Labor 2")
                await zustellen(center: center, kennung: "labor-a-3", raum: a, titel: "Labor 3", ohneThread: true)
                await zustellen(center: center, kennung: "labor-b-1", raum: b, titel: "Labor B")
                zugestellt = await warteAufZustellung(center: center, mindestens: basis + 4)
                if zugestellt { break }
                protokoll("labor.mitteilung versuch=\(versuch) zugestellt=\(await anzahl(center))", an: pfad)
            }
            guard zugestellt else {
                protokoll("labor.mitteilung fehler=zustellung zugestellt=\(await anzahl(center))", an: pfad)
                return false
            }
            await liste(center: center, marke: "vorher", a: a, b: b, inbox: inbox, pfad: pfad)
            return true
        }

        // `lesen`: chat A was opened by the real navigation hook (`MN_DEBUG_ROOM`); its view reads it.
        let gelesen = await warteBisGelesen(inbox: inbox, raum: a, center: center)
        await liste(center: center, marke: "nachher", a: a, b: b, inbox: inbox, pfad: pfad)
        let nachherB = await zugeordnet(center, raum: b)
        // Independent of the mapping: what is left at all. A notification the rule does not name would survive here.
        let gesamtNachLesen = await anzahl(center)

        // "Als gelesen markieren" from the list: a fresh push of that chat arrives and must go with it.
        let basisB = await anzahl(center)
        await zustellen(center: center, kennung: "labor-b-2", raum: b, titel: "Labor B2", ohneThread: true)
        let bZugestellt = await warteAufZustellung(center: center, mindestens: basisB + 1)
        let markiert = await inbox.markRead(b)
        var nachMarkierenB = false
        if bZugestellt { nachMarkierenB = await warteBisWeg(center: center, raum: b) }
        await liste(center: center, marke: "markiert", a: a, b: b, inbox: inbox, pfad: pfad)
        let gesamtNachMarkieren = await anzahl(center)

        // A read on the other device leaves the chat read here: the start/foreground sweep removes what came later.
        let basisA = await anzahl(center)
        await zustellen(center: center, kennung: "labor-a-4", raum: a, titel: "Labor 4", ohneThread: true)
        let aZugestellt = await warteAufZustellung(center: center, mindestens: basisA + 1)
        await NotificationCleanup.clear(rooms: inbox.readRoomIDs)
        var nachAbgleichA = false
        if aZugestellt { nachAbgleichA = await warteBisWeg(center: center, raum: a) }
        await liste(center: center, marke: "abgleich", a: a, b: b, inbox: inbox, pfad: pfad)
        let gesamtNachAbgleich = await anzahl(center)

        // The badge follows the list: A and B are read, so it is zero. The extension's mirror needs the signed build
        // with its keychain group; without a stored value the mirror is reported as unavailable instead of as zero.
        let spiegel = inbox.lastStoredBadgeCount
        let spiegelText = spiegel.map(String.init) ?? "nicht_verfuegbar"
        let bestanden = gelesen && nachherB == 1 && gesamtNachLesen == 1 && markiert && nachMarkierenB
            && gesamtNachMarkieren == 0 && nachAbgleichA && gesamtNachAbgleich == 0
            && inbox.badgeCount == 0 && spiegel == 0
        protokoll("labor.ergebnis art=mitteilung-gelesen gelesen=\(gelesen) nach_nachricht_b=\(nachherB) "
                  + "markiert=\(markiert) nach_markieren=\(nachMarkierenB) nach_abgleich=\(nachAbgleichA) "
                  + "rest=\(gesamtNachLesen)/\(gesamtNachMarkieren)/\(gesamtNachAbgleich) "
                  + "badge=\(inbox.badgeCount) badge_spiegel=\(spiegelText) "
                  + "pruefung=\(bestanden ? "bestanden" : "fehler")", an: pfad)
        return bestanden
    }

    private static func raum(_ inbox: InboxModel, _ name: String) -> String? {
        inbox.rooms.first { $0.name == name }?.id
    }

    private static func ungelesen(_ inbox: InboxModel, _ raum: String) -> Int {
        inbox.rooms.first { $0.id == raum }?.unread ?? -1
    }

    /// A pushed shape as the extension hands it over: `room_id` in the user info, with or without the thread.
    private static func zustellen(center: UNUserNotificationCenter, kennung: String, raum: String, titel: String,
                                  ohneThread: Bool = false) async {
        let inhalt = UNMutableNotificationContent()
        inhalt.title = titel
        inhalt.body = "Erfundene Nachricht"
        inhalt.threadIdentifier = ohneThread ? "" : raum
        inhalt.userInfo = ["room_id": raum]
        // The completion is not awaited: on this simulator runtime it can stay unanswered although the system took
        // the request. The delivered list decides, as the product does.
        center.add(UNNotificationRequest(identifier: kennung, content: inhalt, trigger: nil)) { _ in }
    }

    private static func anzahl(_ center: UNUserNotificationCenter) async -> Int {
        await center.deliveredNotifications().count
    }

    private static func zugeordnet(_ center: UNUserNotificationCenter, raum: String) async -> Int {
        await center.deliveredNotifications().filter { NotificationCleanup.roomID(of: $0) == raum }.count
    }

    private static func warteAufZustellung(center: UNUserNotificationCenter, mindestens erwartet: Int) async -> Bool {
        let ende = Date().addingTimeInterval(60)
        while Date() < ende {
            if await anzahl(center) >= erwartet { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// Waits until no delivered notification of the room is left; the read path removes asynchronously.
    private static func warteBisWeg(center: UNUserNotificationCenter, raum: String) async -> Bool {
        let ende = Date().addingTimeInterval(60)
        while Date() < ende {
            if await zugeordnet(center, raum: raum) == 0 { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    private static func warteBisGelesen(inbox: InboxModel, raum: String, center: UNUserNotificationCenter) async -> Bool {
        let ende = Date().addingTimeInterval(60)
        var einmalGelesen = false
        while Date() < ende {
            if ungelesen(inbox, raum) == 0 { einmalGelesen = true }
            if einmalGelesen, await zugeordnet(center, raum: raum) == 0 { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    private static func liste(center: UNUserNotificationCenter, marke: String, a: String, b: String,
                              inbox: InboxModel, pfad: URL) async {
        let geliefert = await center.deliveredNotifications()
        protokoll("labor.mitteilung liste=\(marke) badge=\(inbox.badgeCount) zugestellt=\(geliefert.count) "
                  + "a=\(geliefert.filter { NotificationCleanup.roomID(of: $0) == a }.count) "
                  + "b=\(geliefert.filter { NotificationCleanup.roomID(of: $0) == b }.count)", an: pfad)
        for eintrag in geliefert {
            protokoll("labor.mitteilung eintrag=\(marke) \(eintrag.request.identifier) "
                      + "raum=\(NotificationCleanup.roomID(of: eintrag) ?? "-")", an: pfad)
        }
    }
}
#endif
