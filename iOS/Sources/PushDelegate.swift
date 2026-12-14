import Intents
import MNAccess
import MNIntents
import MNMatrix
import MNNotify
import os
import UIKit
import UserNotifications

/// SwiftUI's scene delegate path: a cold launch from a notification arrives here, not in the app delegate.
final class PushSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let response = connectionOptions.notificationResponse else { return }
        #if DEBUG
        pushLaborLog("scene willConnect")
        #endif
        PushDelegate.aktuell?.uebernimm(response)
    }
}

/// Requests notification permission, obtains the APNs token and hands it to the inbox for pusher registration.
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The adaptor's one instance; the scene delegate reaches it for the response that launched the scene.
    static weak var aktuell: PushDelegate?
    private static let log = Logger(subsystem: "org.example.pling", category: "push")
    weak var inbox: InboxModel? { didSet { handOverOpening() } }
    /// The inbox for a push that launched the app in the background without a scene: the scene's task, which hands the
    /// inbox over, never runs then. Set in the app's init; it starts the session in background mode like a shortcut.
    @MainActor static var ohneSzene: (() -> InboxModel)?
    private var pendingToken: Data?
    /// A tap at a cold start comes before the app has its inbox.
    private var pendingOpening: NotificationOpening?

    /// P2: SiriKit asks the app delegate instead of an Intents extension. iOS only calls this because the app
    /// declares multiple scenes (`UIApplicationSceneManifest` in project.yml).
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        SiriGrundlage.handler(fuer: intent)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Self.aktuell = self
        UNUserNotificationCenter.current().delegate = self
        // Before any notification can arrive, also in the lab: a message offers „Antworten“, a reaction hint nothing.
        UNUserNotificationCenter.current().setNotificationCategories(MitteilungsAktionen.kategorien())
        #if DEBUG
        // Lab only: the invented intent runs through the same delegate hook SiriKit uses on a device.
        if ProcessInfo.processInfo.environment["MN_DEBUG_SIRI_PROBE"] == "1" {
            SiriGrundlage.laborProbe(application: application, delegate: self)
        }
        // Lab only (A-35/A-38): Siri's steps for "send" or "read out", in order, against the invented lab chats.
        if let ablauf = ProcessInfo.processInfo.environment["MN_DEBUG_SIRI_ABLAUF"] {
            SiriGrundlage.laborAblauf(ablauf, application: application, delegate: self)
        }
        // Lab only: the invented account must not put a system prompt in front of the visual check.
        if LaborAnmeldung.laborAktiv { return true }
        #endif
        Task {
            #if DEBUG
            // Provisional needs no tap, so a simulator run can prove a push end to end. Release builds ask as before.
            let options: UNAuthorizationOptions = [.alert, .sound, .badge, .provisional]
            #else
            let options: UNAuthorizationOptions = [.alert, .sound, .badge]
            #endif
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: options)) ?? false
            if granted { await MainActor.run { application.registerForRemoteNotifications() } }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        pendingToken = deviceToken
        registerIfPossible()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNs registration failed: \(error.localizedDescription)")
    }

    /// Called again once the inbox is signed in (token may arrive before the session is restored).
    @MainActor func registerIfPossible() {
        guard let token = pendingToken, let inbox, inbox.state == .ready else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        Task { await inbox.registerPusher(deviceToken: token, sandbox: sandbox, deviceName: UIDevice.current.name) }
    }

    /// A count-only push arrives as a background push (no alert). It only cleans up: remove the notifications of chats
    /// that are read by now and set the badged rule. iOS may throttle background pushes; that only delays this cleanup,
    /// never the delivery of a message.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard NotificationCleanup.isBadgeOnly(userInfo) else {
            guard let nachricht = PushAbgleich.nachricht(userInfo) else {
                completionHandler(.noData)
                return
            }
            Task { @MainActor in completionHandler(await abgleichen(nachricht)) }
            return
        }
        Task { @MainActor in
            let unread = NotificationCleanup.unreadCount(userInfo) ?? 0
            completionHandler(await zaehlerPushAufraeumen(unread: unread))
        }
    }

    /// Cleans up delivered notifications on a count-only push against fresh per-room server counts via lightweight
    /// REST, without waking `InboxModel` or opening the shared SQLite store. Falls back to the in-memory inbox or
    /// stored badge when offline or when no shared session is present.
    @MainActor private func zaehlerPushAufraeumen(unread: Int) async -> UIBackgroundFetchResult {
        let bridge = SharedExtensionSession(keychain: SchluesselSpeicher.erweiterung())
        if let session = bridge.session(),
           let states = await NotificationCleanup.LesestandAbruf(homeserver: session.homeserver,
                                                                 accessToken: session.accessToken).roomStates() {
            let gespeichert = bridge.badge()
            let ergebnis = NotificationCleanup.lesestandAuswerten(
                states: states,
                gesenkt: { MitteilungsPush.gesenkt($0, saved: gespeichert) },
                immerAus: (gespeichert?.muted ?? []).union(gespeichert?.ignored ?? []),
                stummBis: gespeichert?.silencedUntil ?? [:],
                fallbackBadge: unread
            )
            var removed = 0
            if case .rooms(let read) = ergebnis.gelesen {
                removed = await NotificationCleanup.clear(rooms: read)
            }
            await NotificationCleanup.setBadge(ergebnis.badge)
            Self.log.info("badge-only push (REST): unread=\(unread, privacy: .public) removed=\(removed, privacy: .public) badge=\(ergebnis.badge, privacy: .public)")
            return removed > 0 ? .newData : .noData
        }
        guard let inbox, inbox.state == .ready else {
            // Before `.ready` there is no room list, and the server's count in the payload ignores mute,
            // archive, snooze and the active profile: it could show "8" with no matching chat. Use the app's
            // last own number from the extension state; without one the icon stays as it is.
            let stored = inbox?.lastStoredBadgeCount ?? bridge.badge()?.count
            if let gespeichert = NotificationCleanup.badgeBeforeReady(stored: stored) {
                await NotificationCleanup.setBadge(gespeichert)
            }
            return .noData
        }
        let removed = await NotificationCleanup.clear(rooms: inbox.readRoomIDs)
        await NotificationCleanup.setBadge(inbox.totalUnread)
        return removed > 0 ? .newData : .noData
    }

    /// Overlapping message pushes share one sync window.
    @MainActor private static let fenster = PushAbgleichFenster()

    /// #80: a message push wakes the app (content-available). In the background the sync is stopped and the client
    /// paused, so without this the app only had the message once it was opened, seconds after the banner. The sync
    /// runs until the room list has the pushed message, at most `PushAbgleich.frist`, and then stops again exactly as
    /// on the way into the background. In front nothing happens here: the running sync brings the message anyway.
    @MainActor private func abgleichen(_ nachricht: PushAbgleich.Nachricht) async -> UIBackgroundFetchResult {
        // Only in the background: `.inactive` is a visible app (control centre, a call) whose sync must keep running.
        guard UIApplication.shared.applicationState == .background else { return .noData }
        // The pause at the end may wait for uploads; the background task keeps the app awake until it is done.
        let auftrag = PushHintergrundauftrag()
        auftrag.kennung = UIApplication.shared.beginBackgroundTask(withName: "Pling: Push-Abgleich") { auftrag.beenden() }
        defer { auftrag.beenden() }
        if inbox == nil, let ohneSzene = Self.ohneSzene { inbox = ohneSzene() }
        let start = ContinuousClock.now
        // A push that launched the app finds it still restoring its session; the room list comes with `.ready`.
        while inbox?.state != .ready, start.duration(to: .now) < PushAbgleich.frist(fensterOffen: false) {
            try? await Task.sleep(for: PushAbgleich.takt)
        }
        guard let inbox, inbox.state == .ready else { return .noData }
        let vorher = raumstand(nachricht.raum)
        let erster = await Self.fenster.beginne()
        if erster {
            // #80/#86: give the Notification Service Extension a brief head start (up to 1.5 s) to finish decrypting
            // before resuming the main app's Matrix SDK client on the shared SQLite cross-process lock.
            _ = await NotificationCleanup.NSELaufMerker.warteAufNSE(
                ereignis: nachricht.ereignis,
                in: NotificationCleanup.NSELaufMerker.gruppenContainer()
            )
            if UIApplication.shared.applicationState == .background {
                await inbox.appImVordergrund()
            }
        }
        // A later push of an open window may find its message already synced (`vorher` is then current): it waits less.
        let frist = PushAbgleich.frist(fensterOffen: !erster)
        var fertig = false
        while !fertig, start.duration(to: .now) < frist {
            try? await Task.sleep(for: PushAbgleich.takt)
            fertig = PushAbgleich.fertig(nachricht, vorher: vorher, jetzt: raumstand(nachricht.raum))
        }
        if fertig { try? await Task.sleep(for: PushAbgleich.nachlauf) }
        let dauer = start.duration(to: .now)
        Self.log.info("background sync for a push: done=\(fertig, privacy: .public) after \(dauer, privacy: .public)")
        await Self.fenster.beende { [weak self] in
            // Opened meanwhile: the scene owns the sync now, stopping it would leave the front without one.
            guard UIApplication.shared.applicationState == .background, let inbox = self?.inbox else { return }
            await inbox.appImHintergrund()
        }
        return fertig ? .newData : .noData
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // A reaction hint while the app is in front is the toast; a second system banner would show it twice. The app
        // suppresses it here and takes the content from the sync event instead.
        if (notification.request.content.userInfo["reaction"] as? Bool) == true,
           UIApplication.shared.applicationState == .active {
            return []
        }
        // #80: in front the sync is often faster than APNs. A message the open chat already shows, or one the room has
        // already read, gets no banner; anything not proven seen shows as before.
        if let nachricht = PushAbgleich.nachricht(notification.request.content.userInfo) {
            let zeigen = await MainActor.run {
                PushAbgleich.imVordergrundZeigen(nachricht,
                                                 offenerChatSichtbar: inbox?.state == .ready
                                                     && inbox?.istOffenerChatMitAppTon(nachricht.raum) == true,
                                                 raum: raumstand(nachricht.raum))
            }
            if !zeigen {
                Self.log.info("in front: no banner, the message is already on screen or read")
                return []
            }
        }
        // The chat on screen plays the app's „empfangen“ from the sync instead; then the push stays without sound.
        let roomID = notification.request.content.userInfo["room_id"] as? String
        let appSpielt = await MainActor.run {
            (roomID.map { inbox?.istOffenerChatMitAppTon($0) == true } ?? false) && AppSounds.shared.darfJetztSpielen(.empfangen)
        }
        return AppTonRegel.mitteilungsOptionen(appSpieltEmpfangen: appSpielt)
    }

    /// What the room list knows about a pushed room right now; nil while the list does not have it.
    @MainActor private func raumstand(_ raum: String) -> PushAbgleich.Raumstand? {
        guard let inbox, let room = inbox.rooms.first(where: { $0.id == raum }) else { return nil }
        return PushAbgleich.Raumstand(neuestesEreignis: inbox.notificationEventID(for: room), zeit: room.timestamp,
                                      ungelesen: room.unread)
    }

    /// Opening from a notification is the user opening the chat, so the usual receipts apply. A warm tap comes here;
    /// a cold launch from a notification arrives in `configurationForConnecting` first, because the app now has scenes.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        #if DEBUG
        laborPushLog("delegate response")
        #endif
        let inhalt = response.notification.request.content
        if let antwort = MitteilungsAktionen.antwort(aktion: response.actionIdentifier,
                                                     text: (response as? UNTextInputNotificationResponse)?.userText,
                                                     raum: inhalt.userInfo["room_id"] as? String,
                                                     reaktion: (inhalt.userInfo["reaction"] as? Bool) == true) {
            await antworte(antwort.text, raum: antwort.raum)
            return
        }
        verarbeite(response)
    }

    /// A-37: a reply from the notification. The system keeps the app running until this returns, so it returns only
    /// after the server's answer or the send's deadline (20 s, like every background send). A reply launches the app in the background without a scene; the shortcut binding
    /// (`KurzbefehlZentrale`, registered in the app's init) starts the session in background mode first (Review S2),
    /// the same path a Siri send takes. Text and room are never logged.
    @MainActor private func antworte(_ text: String, raum: String) async {
        let stand = await KurzbefehlAblauf.antworten(text, an: raum)
        #if DEBUG
        laborPushLog("antwort gesendet=\(stand == .gesendet) stand=\(stand)")
        #endif
        guard let hinweis = KurzbefehlAblauf.antwortHinweis(stand) else { return }
        let inhalt = UNMutableNotificationContent()
        inhalt.title = hinweis.titel
        inhalt.body = hinweis.text
        inhalt.threadIdentifier = raum
        inhalt.categoryIdentifier = MitteilungsAktionen.einfachKategorie
        // `room_id` lets the tap open the chat like any push (`NotificationOpening(push:)`).
        inhalt.userInfo = ["room_id": raum]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                                                                                content: inhalt, trigger: nil))
    }

    /// Scene-based apps get the response that launched a new scene in the connection options, before the inbox exists.
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let response = options.notificationResponse {
            #if DEBUG
            laborPushLog("scene response")
            #endif
            verarbeite(response)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        // SwiftUI creates and manages this delegate; it hands over the response that launched a cold scene.
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = PushSceneDelegate.self
        }
        return configuration
    }

    func uebernimm(_ response: UNNotificationResponse) { verarbeite(response) }

    private func verarbeite(_ response: UNNotificationResponse) {
        #if DEBUG
        laborPushLog("response default=\(response.actionIdentifier == UNNotificationDefaultActionIdentifier) raum=\(response.notification.request.content.userInfo["room_id"] != nil)")
        #endif
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let opening = NotificationOpening(push: response.notification.request.content.userInfo) else {
            #if DEBUG
            laborPushLog("opening=nein")
            #endif
            return
        }
        oeffne(opening)
    }

    /// The one opening path: a notification response and the lab probe both end here.
    func oeffne(_ opening: NotificationOpening) {
        pendingOpening = opening
        handOverOpening()
    }

    private func handOverOpening() {
        guard let inbox, let opening = pendingOpening else {
            #if DEBUG
            laborPushLog("handover wartet inbox=\(self.inbox != nil) pending=\(pendingOpening != nil)")
            #endif
            return
        }
        pendingOpening = nil
        #if DEBUG
        laborPushLog("handover=ja")
        #endif
        inbox.open(opening)
    }

    #if DEBUG
    private func laborPushLog(_ zeile: String) { pushLaborLog(zeile) }
    #endif
}

#if DEBUG
/// Lab only: booleans about the notification opening path, never a room, event or text. The lab script copies it.
func pushLaborLog(_ zeile: String) {
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("debug-push.log")
    let alt = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    try? (alt + zeile + "\n").write(to: url, atomically: true, encoding: .utf8)
}
#endif

#if DEBUG
// Lives next to its only caller: the iOS lab target compiles the Siri sources but not this delegate.
extension SiriGrundlage {
    /// Lab only: calls the real delegate hook with an invented intent and then its handler. The system's own
    /// delivery (Siri voice, locked device) stays a device gate; this proves the hook and the handler selection.
    @MainActor
    static func laborProbe(application: UIApplication, delegate: PushDelegate) {
        SiriZaehler.zuruecksetzen()
        let intent = INSendMessageIntent(recipients: [], content: "Erfundene Laborfrage",
                                         speakableGroupName: nil, conversationIdentifier: "labor",
                                         serviceName: "Pling", sender: nil)
        // With the switch off the delegate returns nil on purpose; the counter shows that the hook ran and the gate held.
        guard let handler = delegate.application(application, handlerFor: intent) as? INSendMessageIntentHandling
        else { return }
        handler.handle(intent: intent) { _ in }
    }

    /// Lab only (A-35/A-38): the steps Siri runs on a device, in Siri's order, through the real delegate hook and
    /// handler, against the invented lab chats. Siri's voice and its UI stay a device gate; this proves what Pling
    /// answers and what reaches the homeserver. The log holds codes, counts and invented labels, never a real text.
    @MainActor
    static func laborAblauf(_ ablauf: String, application: UIApplication, delegate: PushDelegate) {
        Task { @MainActor in
            // The app is in front here; wait for its chats like Siri would wait for a running app.
            _ = try? await KurzbefehlZentrale.bereit(frist: .seconds(60))
            // Review N2: only the lab account on a loopback server; a DEBUG build on a real account sends, marks and
            // logs nothing, whatever the environment says.
            guard LaborAnmeldungRegel.istLaborkonto(laborAktiv: LaborAnmeldung.laborAktiv,
                                                    gespeicherterServer: delegate.inbox?.storedHomeserver) else {
                siriLaborLog("SIRI kein Laborkonto")
                return
            }
            aktiv = true
            // The room list fills after "ready"; the lab's four invented chats must all be there before Siri asks.
            for _ in 0..<120 where (KurzbefehlZentrale.anbindung?.verzeichnis.kandidaten.count ?? 0) < 4 {
                try? await Task.sleep(for: .milliseconds(500))
            }
            let chats = KurzbefehlZentrale.anbindung?.verzeichnis.kandidaten.map(\.auswahllabel) ?? []
            siriLaborLog("SIRI chats=\(chats.joined(separator: "|"))")
            let probe = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
                                            speakableGroupName: nil, conversationIdentifier: nil, serviceName: nil,
                                            sender: nil, attachments: nil)
            guard let handler = delegate.application(application, handlerFor: probe) as? SiriNachrichtenHandler else {
                siriLaborLog("SIRI kein Handler")
                return
            }
            switch ablauf {
            case "senden": await laborSenden(handler)
            case "lesen": await laborLesen(handler)
            default: siriLaborLog("SIRI unbekannter Ablauf")
            }
            siriLaborLog("SIRI fertig")
        }
    }

    @MainActor
    private static func laborSenden(_ handler: SiriNachrichtenHandler) async {
        func absicht(_ an: INPerson) -> INSendMessageIntent {
            INSendMessageIntent(recipients: [an], outgoingMessageType: .outgoingMessageText,
                                content: "Erfundene Siri-Nachricht", speakableGroupName: nil,
                                conversationIdentifier: nil, serviceName: "Pling", sender: nil, attachments: nil)
        }
        let gesprochen = INPerson(personHandle: INPersonHandle(value: nil, type: .unknown), nameComponents: nil,
                                  displayName: "Anna", image: nil, contactIdentifier: nil, customIdentifier: nil)
        let aufloesung = await SiriNachrichtenHandler.empfaengerAntwort(absicht(gesprochen))
        guard case .auswahl(let optionen) = aufloesung else {
            siriLaborLog("SIRI keine Auswahl: \(aufloesung)")
            return
        }
        siriLaborLog("SIRI auswahl=\(optionen.map(\.displayName).joined(separator: "|"))")
        // The user picks the WhatsApp chat, as on the device; Siri hands that person back.
        guard let gewaehlt = optionen.first(where: { $0.displayName.hasSuffix("WhatsApp") }) else { return }
        // Each step gets its own intent, as SiriKit hands a new one to every call.
        guard case .erfolg(let empfaenger) = await SiriNachrichtenHandler.empfaengerAntwort(absicht(gewaehlt)) else {
            siriLaborLog("SIRI Wahl nicht aufgeloest")
            return
        }
        siriLaborLog("SIRI empfaenger=\(empfaenger.displayName)")
        let bestaetigung = await handler.confirm(intent: absicht(gewaehlt))
        siriLaborLog("SIRI confirm=\(bestaetigung.code.rawValue)")
        guard bestaetigung.code == .ready else { return }
        let antwort = await handler.handle(intent: absicht(gewaehlt))
        siriLaborLog("SIRI handle=\(antwort.code.rawValue) gesendet=\(antwort.sentMessages?.count ?? 0)")
    }

    @MainActor
    private static func laborLesen(_ handler: SiriNachrichtenHandler) async {
        let suche = INSearchForMessagesIntent(recipients: nil, senders: nil, searchTerms: nil, attributes: .unread,
                                              dateTime: nil, identifiers: nil, notificationIdentifiers: nil,
                                              speakableGroupNames: nil, conversationIdentifiers: nil)
        let antwort = await handler.handle(intent: suche)
        let nachrichten = antwort.messages ?? []
        siriLaborLog("SIRI lesen=\(antwort.code.rawValue) anzahl=\(nachrichten.count)")
        for nachricht in nachrichten {
            siriLaborLog("SIRI nachricht von=\(nachricht.sender?.displayName ?? "-") text=\(nachricht.content ?? "-")")
        }
        let ungelesenVorher = KurzbefehlZentrale.anbindung?.ungelesen.count ?? -1
        let markieren = INSetMessageAttributeIntent(identifiers: nachrichten.map(\.identifier), attribute: .read)
        let gesetzt = await handler.handle(intent: markieren)
        let ungelesenNachher = KurzbefehlZentrale.anbindung?.ungelesen.count ?? -1
        siriLaborLog("SIRI gelesen=\(gesetzt.code.rawValue) ungelesen=\(ungelesenVorher)->\(ungelesenNachher)")
    }
}

/// Lab only: what `laborAblauf` saw, for `Scripts/siri-nachrichten-sim.sh`. Invented lab chats only.
func siriLaborLog(_ zeile: String) {
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("debug-siri.log")
    let alt = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    try? (alt + zeile + "\n").write(to: url, atomically: true, encoding: .utf8)
}
#endif

/// One background task for a push's sync window, ended exactly once: by the finished work or by the system's expiry.
@MainActor private final class PushHintergrundauftrag {
    var kennung = UIBackgroundTaskIdentifier.invalid

    func beenden() {
        guard kennung != .invalid else { return }
        UIApplication.shared.endBackgroundTask(kennung)
        kennung = .invalid
    }
}
