#if PUSH_PROBE
import Foundation
import MNAccess
import MNMatrix
import MNNotify
import UserNotifications

/// Lab only: `simctl push` never starts the notification service extension (docs/GERAETESYNC.md), so the simulator
/// cannot show what the extension makes of a push. This probe hands invented lab messages to the extension's own
/// presentation (`Kommunikationsmitteilung`, `ServiceBadge`, `NotificationRoom`, compiled from NotificationService/)
/// with the room's choice from the same keychain bridge the extension reads, and delivers each at once as a local
/// notification. Fetch and decryption are not part of it: `Scripts/push-vorschau-labor.sh` proves those.
/// Only the phone app's Debug build sets PUSH_PROBE; the lab targets that share iOS/Sources and Release leave it out.
enum LaborPushProbe {
    struct Eintrag: Decodable {
        let roomID: String
        let senderID: String
        let name: String
        let text: String
        let raumName: String?
        let topic: String?
        /// A reaction hint instead of a message (A-37: it must stay without „Antworten“).
        let reaktion: Bool?
    }

    /// Reads `Documents/push-probe.json` (written by `Scripts/push-vorschau-sim.sh`) and writes what it scheduled to
    /// `Documents/push-probe.txt`.
    static func zustellen() async {
        let ordner = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let daten = try? Data(contentsOf: ordner.appendingPathComponent("push-probe.json")),
              let eintraege = try? JSONDecoder().decode([Eintrag].self, from: daten) else { return }
        let bruecke = SharedExtensionSession(keychain: SchluesselSpeicher.erweiterung())
        // Each run shows only its own result in the notification centre.
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        var zeilen: [String] = []
        for (index, eintrag) in eintraege.enumerated() {
            let vorschau = bruecke.vorschau(roomID: eintrag.roomID, senderID: eintrag.senderID).wahl
            let inhalt = UNMutableNotificationContent()
            inhalt.title = eintrag.name
            inhalt.body = eintrag.text
            inhalt.sound = UNNotificationSound(named: UNNotificationSoundName("pling.caf"))
            inhalt.threadIdentifier = eintrag.roomID
            let reaktion = eintrag.reaktion == true
            // Without the extension's `reaction` mark: the probe posts while the app is in front, and there
            // `PushDelegate.willPresent` keeps a reaction hint out of the centre (the toast shows it). The category below
            // is the extension's, which alone decides whether „Antworten“ shows.
            inhalt.userInfo = ["room_id": eintrag.roomID]
            // The extension's category rule: a message can be answered, a reaction hint not.
            inhalt.categoryIdentifier = MitteilungsAktionen.kategorie(raum: eintrag.roomID, reaktion: reaktion,
                                                                    antwortErlaubt: vorschau.erlaubtAntwort)
            // The extension's order: origin line, cut down to the choice, then the communication update.
            let gruppe = NotificationRoom.groupName(roomName: eintrag.raumName, topic: eintrag.topic, sender: eintrag.name)
            let herkunft = Kommunikationsmitteilung.herkunft(source: nil, senderID: eintrag.senderID, gruppe: gruppe)
            if vorschau.zeigtAbsender, let herkunft { inhalt.subtitle = herkunft }
            var fertig = Kommunikationsmitteilung.begrenzt(inhalt, vorschau: vorschau)
            var kommunikation = false
            // A reaction is no message from that person: the extension hands it over plain.
            if vorschau.zeigtAbsender, !reaktion,
               let aufbereitet = try? await Kommunikationsmitteilung.aufbereitet(
                   fertig, name: eintrag.name, senderID: eintrag.senderID, avatar: nil, gruppe: gruppe, herkunft: herkunft,
                   roomID: eintrag.roomID, donate: false) {
                fertig = aufbereitet
                kommunikation = true
            }
            // Delivered at once: the simulator drops time-triggered requests ("local client does not exist").
            let anfrage = UNNotificationRequest(identifier: "probe-\(index)", content: fertig, trigger: nil)
            let fehler: String
            do {
                try await UNUserNotificationCenter.current().add(anfrage)
                fehler = "-"
            } catch {
                fehler = (error as NSError).code.description
            }
            zeilen.append("\(eintrag.senderID) vorschau=\(vorschau.rawValue) kommunikation=\(kommunikation) "
                + "kategorie=\(fertig.categoryIdentifier) fehler=\(fehler)")
        }
        try? zeilen.joined(separator: "\n").write(to: ordner.appendingPathComponent("push-probe.txt"),
                                                  atomically: true, encoding: .utf8)
    }
}
#endif
