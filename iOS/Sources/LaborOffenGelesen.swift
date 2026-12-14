#if PUSH_PROBE
import MNMatrix
import UIKit

/// Lab only: an open, visible chat counts as read at once on the phone (issue #26), the iPhone side of the Mac's
/// `GlitchLabOffenGelesen`. Invented rooms from the fake homeserver; the real `PhoneInboxView` and `InboxModel` read
/// path. Writes `offen-gelesen.txt` and pictures into the app's documents; `Scripts/offen-gelesen-lab.sh ios` checks it.
///
/// 1. Chat A is open and read; a message arrives in A. Its row must be read again within 1 s.
/// 2. Chat B has 3 new messages; the user switches to it. B is read at once and the total falls.
/// 3. The script sends the app to the background and checks on the server that B's next message is not read.
@MainActor
enum LaborOffenGelesen {
    private static var ordner: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static var pfad: URL { ordner.appendingPathComponent("offen-gelesen.txt") }

    private static func protokoll(_ zeile: String) {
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

    static func laufen(inbox: InboxModel, server: String) async {
        try? FileManager.default.removeItem(at: pfad)
        let ende = Date().addingTimeInterval(45)
        while Date() < ende, raum(inbox, "Kontakt 7") == nil || raum(inbox, "Kontakt 3") == nil {
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard let a = raum(inbox, "Kontakt 7"), let b = raum(inbox, "Kontakt 3") else {
            protokoll("labor.offen fehler=raeume raeume=\(inbox.rooms.count)")
            return
        }
        protokoll("labor.offen start a=\(zustand(inbox, a)) b=\(zustand(inbox, b)) badge=\(inbox.badgeCount)")

        // 1) A open and read, then a message arrives in A. The chat is pushed the way a tap on a notification opens it
        //    (the navigation path, without a focus event): on the phone the path, not `selectRoom`, shows a chat.
        inbox.open(NotificationOpening(roomID: a, eventID: nil))
        let aGelesen = await warte(sekunden: 20) { ungelesen(inbox, a) == 0 }
        try? await Task.sleep(for: .seconds(2))
        bild("1-vorher")
        protokoll("labor.offen schritt=1 vorher a=\(zustand(inbox, a)) gelesen=\(aGelesen) badge=\(inbox.badgeCount)")
        let zeilenVorher = inbox.conversation?.rows.count ?? 0
        await steuern(server, "/_perf/neu?raum=7&anzahl=1&jetzt=1&ungelesen=1")
        let start = Date()
        var angekommen: Date?
        var zuletztUngelesen: Date?
        var spur: [String] = []
        while Date().timeIntervalSince(start) < 8 {
            let jetzt = Date()
            if angekommen == nil, (inbox.conversation?.rows.count ?? 0) > zeilenVorher { angekommen = jetzt }
            let u = ungelesen(inbox, a)
            if u != 0 { zuletztUngelesen = jetzt }
            let wert = "\(u)"
            if spur.last?.split(separator: ":").last.map(String.init) != wert {
                spur.append("\(Int(jetzt.timeIntervalSince(start) * 1000))ms:\(wert)")
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let ankunft = angekommen.map { Int($0.timeIntervalSince(start) * 1000) } ?? -1
        let nachAnkunft = zuletztUngelesen.map { z in angekommen.map { Int(z.timeIntervalSince($0) * 1000) } ?? -1 } ?? 0
        let schritt1 = angekommen != nil && ungelesen(inbox, a) == 0 && nachAnkunft <= 1000
        bild("1-nachher")
        protokoll("labor.offen schritt=1 nachher a=\(zustand(inbox, a)) ankunft_ms=\(ankunft) "
                  + "ungelesen_nach_ankunft_ms=\(nachAnkunft) spur=\(spur.joined(separator: ",")) "
                  + "badge=\(inbox.badgeCount) ok=\(schritt1)")

        // 2) B has 3 new messages; the user switches to it.
        await steuern(server, "/_perf/neu?raum=3&anzahl=3&jetzt=1&ungelesen=1")
        _ = await warte(sekunden: 10) { ungelesen(inbox, b) >= 3 }
        try? await Task.sleep(for: .seconds(1))
        let badgeVorher = inbox.badgeCount
        bild("2-vorher")
        protokoll("labor.offen schritt=2 vorher b=\(zustand(inbox, b)) badge=\(badgeVorher)")
        let wechsel = Date()
        inbox.open(NotificationOpening(roomID: b, eventID: nil))
        let bGelesen = await warte(sekunden: 8) { ungelesen(inbox, b) == 0 }
        let dauer = Int(Date().timeIntervalSince(wechsel) * 1000)
        try? await Task.sleep(for: .seconds(3))
        let bleibt = ungelesen(inbox, b) == 0
        let badgeNachher = inbox.badgeCount
        let schritt2 = bGelesen && bleibt && badgeNachher < badgeVorher
        bild("2-nachher")
        protokoll("labor.offen schritt=2 nachher b=\(zustand(inbox, b)) gelesen_ms=\(bGelesen ? dauer : -1) "
                  + "bleibt=\(bleibt) badge=\(badgeVorher)->\(badgeNachher) ok=\(schritt2)")
        // Step 3 is the script's: it sends the app away and watches the server's receipts.
        // The script needs to know the app really left the screen before it sends the message.
        Task {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                protokoll("labor.offen hintergrund zustand=\(UIApplication.shared.applicationState.rawValue)")
            }
        }
        protokoll("labor.offen schritt=3 bereit schritt1=\(schritt1) schritt2=\(schritt2)")
    }

    private static func raum(_ inbox: InboxModel, _ name: String) -> String? {
        inbox.rooms.first { $0.name == name }?.id
    }

    private static func ungelesen(_ inbox: InboxModel, _ raum: String) -> Int {
        guard let zeile = inbox.rooms.first(where: { $0.id == raum }) else { return -1 }
        return zeile.hasUnread ? max(zeile.unread, 1) : 0
    }

    private static func zustand(_ inbox: InboxModel, _ raum: String) -> String {
        guard let z = inbox.rooms.first(where: { $0.id == raum }) else { return "-" }
        return "unread=\(z.unread)/server=\(z.unreadOnServer)/neu=\(z.hasUnread)"
    }

    private static func warte(sekunden: Double, _ bedingung: () -> Bool) async -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if bedingung() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return bedingung()
    }

    private static func steuern(_ server: String, _ weg: String) async {
        guard let url = URL(string: server + weg) else { return }
        _ = try? await URLSession.shared.data(from: url)
    }

    /// The key window draws itself into a picture: the chat as the user sees it, without a host screenshot.
    private static func bild(_ name: String) {
        let fenster = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        guard let fenster else { return }
        let bild = UIGraphicsImageRenderer(bounds: fenster.bounds).image { _ in
            fenster.drawHierarchy(in: fenster.bounds, afterScreenUpdates: false)
        }
        try? bild.pngData()?.write(to: ordner.appendingPathComponent("offen-\(name).png"))
    }
}
#endif
