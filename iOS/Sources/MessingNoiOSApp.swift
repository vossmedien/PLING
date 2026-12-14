import MNAsk
import MNCockpit
import MNCore
import MNAccess
import MNIntents
import MNMatrix
import MNNotify
import MNWeb
import SwiftUI
import UIKit
import UserNotifications

/// iOS companion: the same native inbox as on the Mac (bridged chats via the MessingNo homeserver).
@main
struct MessingNoiOSApp: App {
    private let homeserver = "https://messingno.46.225.219.193.sslip.io"
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var push
    // The shared container, so the notification extension can decrypt a push (docs/MITTEILUNGEN.md, „Text in Mitteilungen“).
    @State private var inbox: InboxModel
    @State private var cockpit = CockpitModel(
        store: CockpitStore(paths: .standard,
                            secrets: SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.cockpit")),
        mirror: nil, sender: nil)
    @State private var restoreFertig = false
    @State private var vordergrundAufraeumen: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Decrypted files of a crashed or force-quit earlier run must not outlive it.
        SignOutCleanup.removeMedia(in: FileManager.default.temporaryDirectory)
        let inbox = InboxModel(dataDirectory: InboxModel.phoneDatenverzeichnis())
        _inbox = State(initialValue: inbox)
        // A-40: Shortcuts and Siri reach the inbox only through this binding. An intent may launch the app without a
        // scene, so the binding lives here and starts the session itself, through the same single restore.
        let kurzbefehle = InboxKurzbefehle(
            inbox: inbox,
            start: {
                // Review S2: launched by an intent in the background there is no scene and no phase change; mark the
                // background first, so `restore` starts no sync and releases the shared store at its end (0xdead10cc,
                // the NSE). A send borrows the client for its request (`InboxModel.send(_:toRoom:)`).
                if UIApplication.shared.applicationState != .active { await inbox.appImHintergrund() }
                await PhoneStart.restoreEinmal(inbox)
            },
            oeffnen: { roomID in inbox.open(NotificationOpening(roomID: roomID, eventID: nil)) })
        kurzbefehle.nachDemSenden = { SiriSpende.ausgehend($0) }
        KurzbefehlZentrale.registriere(kurzbefehle)
        // #80: a message push may launch the app in the background without a scene; it starts the session the same way.
        PushDelegate.ohneSzene = {
            Task { @MainActor in
                if UIApplication.shared.applicationState != .active { await inbox.appImHintergrund() }
                await PhoneStart.restoreEinmal(inbox)
            }
            return inbox
        }
        // A-42: an iPhone Focus switches the inbox profile like on the Mac. Observed here, not in a view, because the
        // system may run the focus filter while no scene is connected.
        NotificationCenter.default.addObserver(forName: .messingNoFocusChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PlingFokus.anwenden(auf: inbox) }
        }
        #if DEBUG
        // Lab only: the visual check states its theme instead of relying on the stored choice.
        if let id = ProcessInfo.processInfo.environment["MN_DEBUG_THEME"] {
            ThemeStand.shared.waehlen(ThemeKatalog.theme(id: id))
        }
        // Lab only: a status feed with a seen head and an unseen tail, e.g. "900:1-110". Set before any room opens,
        // because the inbox view may push the debug room as soon as the room list arrives.
        if let saat = ProcessInfo.processInfo.environment["MN_LABOR_STATUS_SEEN"] {
            let teile = saat.split(separator: ":")
            let spanne = teile.count == 2 ? teile[1].split(separator: "-") : []
            if teile.count == 2, spanne.count == 2, let von = Int(spanne[0]), let bis = Int(spanne[1]), von <= bis {
                inbox.labResetStatusSeen()
                inbox.labSeedStatusSeen(eventIDs: (von...bis).map { "$e\(teile[0])-\($0)" })
            }
        }
        #endif
    }

    @ViewBuilder
    private var regularRoot: some View {
        if inbox.recoveryRequired {
            PhoneRecoveryGateView()
        } else {
            switch inbox.state {
            case .signedOut:
                PhoneLoginView()
            case .connecting where inbox.rooms.isEmpty:
                VStack(spacing: 12) { PlingMark(breite: 82); ProgressView() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bgBase)
            default:
                PhoneInboxView()
            }
        }
    }

    /// Ready for the boot animation to end: `restore()` is done and the inbox is not on its connecting spinner.
    private var startBereit: Bool {
        var verbindet = false
        if case .connecting = inbox.state { verbindet = true }
        return PlingBootStart.bereit(restoreFertig: restoreFertig, verbindet: verbindet, hatRaeume: !inbox.rooms.isEmpty)
    }

    /// Once per cold start the boot animation lies over the app; it never holds the start back.
    private var startRoot: some View {
        PlingBootGate(bereit: startBereit) { regularRoot }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if PhoneSummaryLab.isEnabled {
                    PhoneSummaryLab()
                } else {
                    startRoot
                }
                #else
                startRoot
                #endif
            }
            .environment(inbox)
            .environment(cockpit)
            .modifier(CockpitWechsel(candidate: inbox.cockpitProblem == CockpitTransportCheck.changed
                                     ? inbox.cockpitRegistration : nil) { registration in
                await inbox.confirmCockpitChange(registration)
            })
            .environment(\.openURL, OpenURLAction { url in UIApplication.shared.open(url); return .handled })
            .glitchWurzel()
            .themeWurzel()
            .task {
                #if DEBUG
                if PhoneSummaryLab.isEnabled { return }
                #endif
                push.inbox = inbox
                CockpitAnbindung.verbinde(cockpit, mit: inbox)
                #if DEBUG
                FrameTempo.startIfRequested()
                #endif
                // A chat read here or on the Mac: its delivered notification goes. The badge has one writer,
                // `onUnreadChange`, which fires after the row was updated and uses the app's `BadgeRule`.
                inbox.onRoomRead = { [weak inbox] roomID in
                    guard let inbox else { return }
                    Task { await NotificationCleanup.clear(rooms: [roomID]) }
                }
                inbox.onUnreadChange = { [weak inbox] in
                    guard let inbox else { return }
                    Task { await NotificationCleanup.setBadge(inbox.badgeCount) }
                }
                // The in-app sounds; the push for the open chat stays silent (`PushDelegate`), never both.
                inbox.onNachrichtImOffenenChat = { _ in AppSounds.shared.spiele(.empfangen) }
                inbox.onSendeergebnis = { [weak inbox] ergebnis in
                    AppSounds.shared.spiele(AppTonRegel.ton(fuer: ergebnis))
                    // A-36: a sent message in the open chat is donated without its text.
                    guard ergebnis == .gesendet, let inbox, let raum = inbox.selectedRoomID,
                          let ziel = SiriVerzeichnis(rooms: inbox.rooms).kandidaten.first(where: { $0.roomID == raum })
                    else { return }
                    SiriSpende.ausgehend(ziel)
                }
                inbox.onSignOut = { AssistantController.shared.cancel() }
                inbox.onSignOutFinished = {
                    await AssistantController.shared.finishSignOut()
                    // A-43: the Shortcuts app drops the signed-out account's chats from its suggestions.
                    PlingAppShortcuts.updateAppShortcutParameters()
                }
                inbox.raumMitteilungen = PhoneMitteilungen()
                // One engine probe so the bridge login window names the WebKit that is actually running.
                await WebUserAgent.prepare()
                // Launched in the background by a push: the sync must not start before the app is in front.
                if scenePhase == .background { await inbox.appImHintergrund() }
                await PhoneStart.restoreEinmal(inbox)
                restoreFertig = true
                // The chats a phrase may name come from the inbox; the system asks the query again (A-41).
                PlingAppShortcuts.updateAppShortcutParameters()
                // A-36: Siri learns the chat names once per start. Ceiling: chats added later wait for the next start.
                SiriSpende.vokabularAktualisieren(SiriVerzeichnis(rooms: inbox.rooms))
                #if DEBUG
                // Lab only: the same opening a notification tap hands over, with an invented room.
                if let raum = ProcessInfo.processInfo.environment["MN_DEBUG_PUSH_ROOM"] {
                    push.oeffne(NotificationOpening(roomID: raum, eventID: nil))
                }
                #endif
                // The service row needs the bridge state on the phone too, not only on the Mac.
                await inbox.refreshBridgeStatusIfNeeded()
                #if DEBUG
                if ProcessInfo.processInfo.environment["MN_DEBUG_SHARE_SESSION"] == "1" {
                    inbox.labCopySessionForExtension()
                }
                #if PUSH_PROBE
                // The choice it reads is the one an earlier run mirrored for the extension.
                if ProcessInfo.processInfo.environment["MN_DEBUG_PUSH_PROBE"] == "1" {
                    await LaborPushProbe.zustellen()
                }
                #endif
                if ProcessInfo.processInfo.environment["MN_DEBUG_NOTIFICATIONS"] == "1" {
                    let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                    let lines = delivered.map { notification in
                        let content = notification.request.content
                        return "\(notification.request.identifier) thread=\(content.threadIdentifier) room=\(content.userInfo["room_id"] as? String ?? "-")"
                    }
                    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("debug-notifications.txt")
                    try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                }
                #endif
                await configureAssistant()
                // After a cold start (restore already finished above): clear notifications of chats read elsewhere
                // against fresh server state rather than a blind timer over stale cache data.
                Task { await vordergrundMitteilungenAufraeumen() }
                #if DEBUG
                // Lab only: an invented account, never replacing the real session (see LaborAnmeldung).
                await LaborAnmeldung.anmelden(wennNoetig: inbox, standardServer: homeserver)
                // Lab only: the read path removes this chat's delivered notifications (Scripts/mitteilung-gelesen-lab.sh).
                // Own task: the start animation opens and the chat must become visible before it is read.
                if let labor = ProcessInfo.processInfo.environment["MN_DEBUG_MITTEILUNG_GELESEN"], !labor.isEmpty {
                    Task { _ = await LaborMitteilungGelesen.laufen(inbox: inbox) }
                }
                // Lab only: an open, visible chat is read at once (Scripts/offen-gelesen-lab.sh ios, issue #26).
                if ProcessInfo.processInfo.environment["MN_DEBUG_OFFEN_GELESEN"] == "1",
                   let server = ProcessInfo.processInfo.environment["MN_DEBUG_SERVER"] {
                    Task { await LaborOffenGelesen.laufen(inbox: inbox, server: server) }
                }
                // Lab only: an invented tone leaves through `sendVoice` (handoffs/2026-11-12-sprachnachricht-format, #64).
                if LaborSprachnachricht.aktiv { Task { await LaborSprachnachricht.laufen(inbox: inbox) } }
                // Lab only: open one invented chat for the visual check, also on a launch that restored its session.
                if let name = ProcessInfo.processInfo.environment["MN_DEBUG_ROOM"] {
                    let ende = Date().addingTimeInterval(45)
                    while Date() < ende {
                        if let raum = inbox.rooms.first(where: { $0.name == name }) {
                            // The inbox opens the same chat with `MN_DEBUG_FOKUS_EREIGNIS`: a plain open arriving
                            // after it replaced the notification's chat with one at the end (3.11.2026).
                            if inbox.conversation?.roomID != raum.id {
                                let fokus = ProcessInfo.processInfo.environment["MN_DEBUG_FOKUS_EREIGNIS"]
                                inbox.selectRoom(id: raum.id, focusEventID: fokus, fromNotification: fokus != nil)
                            }
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                }
                #endif
            }
            .onChange(of: inbox.state) { push.registerIfPossible() }
            .onChange(of: scenePhase) { _, neu in
                if neu == .background {
                    vordergrundAufraeumen?.cancel()
                    vordergrundAufraeumen = nil
                    InboxModel.wasserzeichenAbwarten()
                    syncAnhalten()
                }
                if neu == .active {
                    vordergrundAufraeumen?.cancel()
                    vordergrundAufraeumen = Task {
                        await inbox.appImVordergrund()
                        guard !Task.isCancelled else { return }
                        await vordergrundMitteilungenAufraeumen()
                    }
                }
                if neu == .active, inbox.state == .ready {
                    Task { await inbox.refreshBridgeStatusIfNeeded() }
                }
                // A silence that ended while the phone slept is cleaned up now, so its server rule goes.
                if neu == .active {
                    Task { await inbox.expireSilencesIfNeeded() }
                }
            }
        }
    }

    /// Clears delivered notifications of chats read elsewhere only against fresh server counts (REST) or, when
    /// offline / without a shared session, after the resumed inbox has reached `.ready` and caught up briefly —
    /// never against the stale pre-background room list.
    private func vordergrundMitteilungenAufraeumen() async {
        guard !Task.isCancelled, scenePhase == .active else { return }
        let bridge = SharedExtensionSession(keychain: SchluesselSpeicher.erweiterung())
        if let session = bridge.session(),
           let states = await NotificationCleanup.LesestandAbruf(homeserver: session.homeserver,
                                                                 accessToken: session.accessToken).roomStates() {
            guard !Task.isCancelled, scenePhase == .active else { return }
            let gespeichert = bridge.badge()
            let ergebnis = NotificationCleanup.lesestandAuswerten(
                states: states,
                gesenkt: { MitteilungsPush.gesenkt($0, saved: gespeichert) },
                immerAus: (gespeichert?.muted ?? []).union(gespeichert?.ignored ?? []),
                stummBis: gespeichert?.silencedUntil ?? [:],
                fallbackBadge: inbox.totalUnread
            )
            if case .rooms(let read) = ergebnis.gelesen {
                await NotificationCleanup.clear(rooms: read)
            }
            await NotificationCleanup.setBadge(ergebnis.badge)
            return
        }
        let start = ContinuousClock.now
        while inbox.state != .ready, start.duration(to: .now) < .seconds(6) {
            guard !Task.isCancelled, scenePhase == .active else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !Task.isCancelled, scenePhase == .active, inbox.state == .ready else { return }
        try? await Task.sleep(for: .milliseconds(1500))
        guard !Task.isCancelled, scenePhase == .active, inbox.state == .ready else { return }
        await NotificationCleanup.clear(rooms: inbox.readRoomIDs)
        await NotificationCleanup.setBadge(inbox.totalUnread)
    }

    /// The store lies in the shared container: iOS ends an app that holds a SQLite lock there when it is suspended
    /// (0xdead10cc). A background task keeps the app awake until the sync has stopped.
    private func syncAnhalten() {
        let auftrag = Hintergrundauftrag()
        auftrag.kennung = UIApplication.shared.beginBackgroundTask(withName: "Pling: Sync anhalten") { auftrag.beenden() }
        Task {
            await inbox.appImHintergrund()
            auftrag.beenden()
        }
    }

    /// Same assistant as on the Mac, with the phone's own encrypted history and its own N11 key.
    private func configureAssistant() async {
        let grants = GrantStore(directory: Self.grantDirectory)
        let bedrockKeyStore = AssistantBedrockWiring.keyStore()
        let bedrockModel = AssistantBedrockWiring.model(bedrockKeyStore)
        await AssistantController.shared.configure(
            port: SilentReadAdapter(source: inbox.mcpReadSource()),
            grants: grants,
            ownUserID: { [weak inbox] in await inbox?.userID },
            transcriber: AssistantTranscriberAdapter(
                file: { [weak inbox] roomID, eventID in
                    guard let inbox else { return nil }
                    let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                        ?? FileManager.default.temporaryDirectory
                    return await inbox.assistantMediaFile(roomID: roomID, eventID: eventID, tempDir: directory)
                },
                speech: { url in
                    let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                        ?? FileManager.default.temporaryDirectory
                    return try? await OnDeviceTranscribe.textLocally(fileURL: url, tempDirectory: directory)
                }),
            speech: { url in
                let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                    ?? FileManager.default.temporaryDirectory
                return try? await OnDeviceTranscribe.textLocally(fileURL: url, tempDirectory: directory)
            },
            screenLocked: { UIApplication.shared.applicationState != .active },
            putAccountData: { [weak inbox] payload in await inbox?.putRoomSettings(payload) ?? false },
            getAccountData: { [weak inbox] in await inbox?.roomSettings() },
            externalModel: bedrockModel,
            keyStore: bedrockKeyStore,
            jump: { roomID, eventID in
                NotificationCenter.default.post(name: .assistantJump, object: ["roomID": roomID, "eventID": eventID])
            })
        if AssistantController.shared.syncConfigured { await AssistantController.shared.syncNow() }
        // The inbox's voice preview: same local recognizer, same N16 exclusion list as the assistant.
        await inbox.configureSprachvorschau(
            transcribe: { url in
                let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                    ?? FileManager.default.temporaryDirectory
                return try? await OnDeviceTranscribe.textLocally(fileURL: url, tempDirectory: directory)
            },
            isExcluded: { roomID in
                guard let document = try? await grants.document() else { return nil }
                // The old "never" list counts as excluded too: it was the same promise before N16.
                return document.assistantExcludedRoomIDs.contains(roomID) || document.neverRoomIDs.contains(roomID)
            })
        AssistantController.shared.onExclusionsChanged = { [weak inbox] in
            inbox?.sprachvorschauAusnahmeGeaendert()
        }
    }

    /// The phone keeps its signed room document in the same place as the Mac; MCP itself does not run here.
    private static var grantDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MessingNo/mcp", isDirectory: true)
    }
}

/// After a login on a new device: nothing is read until the key is entered or the user skips on purpose.
struct PhoneRecoveryGateView: View {
    @Environment(InboxModel.self) private var inbox
    @State private var eingabe = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            PlingMark(breite: 112)
            GlitchTitel("Raumschlüssel wiederherstellen").font(.system(size: 22, weight: .bold, design: .monospaced))
            Text("Dieses Konto hat schon eine Schlüsselsicherung. Gib den Wiederherstellungsschlüssel ein, damit dieses Gerät deine Chats lesen kann.")
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            SecureField("Wiederherstellungsschlüssel", text: $eingabe)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 14).frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                .accessibilityIdentifier("recovery.input")
            if let fehler = inbox.keySetupError {
                Text(fehler).font(.footnote).foregroundStyle(Theme.error)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("recovery.error")
                Button("Erneut prüfen") { Task { await inbox.retryRecoveryCheck() } }
                    .font(.footnote)
                    .accessibilityIdentifier("recovery.retry")
            }
            Button {
                busy = true
                Task {
                    await inbox.finishLoginRecovery(withKey: eingabe)
                    eingabe = ""
                    busy = false
                }
            } label: {
                Group { if busy { ProgressView() } else { Text("Wiederherstellen").bold() } }
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || eingabe.isEmpty)
            .accessibilityIdentifier("recovery.submit")
            Button("Ohne Wiederherstellung fortfahren") {
                Task { await inbox.finishLoginRecovery(withKey: nil) }
            }
            .font(.footnote)
            .accessibilityIdentifier("recovery.skip")
            Text("Ohne Schlüssel bleiben ältere Nachrichten gesperrt. Neue Nachrichten kommen an.")
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
        .background(Theme.bgBase.ignoresSafeArea())
    }
}

struct PhoneLoginView: View {
    @Environment(InboxModel.self) private var inbox
    @State private var homeserver = "https://messingno.46.225.219.193.sslip.io"
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @FocusState private var focus: LoginField?

    private enum LoginField { case server, user, password }

    private var blocked: Bool { busy || username.isEmpty || password.isEmpty }
    private var form: GlitchForm { GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv, rundung: 12) }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            PlingMark(breite: 112)
            GlitchTitel("Pling").font(.system(size: 28, weight: .bold, design: .monospaced))
            Text("Melde dich bei deinem Pling-Server an.").font(.subheadline).foregroundStyle(Theme.textSecondary)
            VStack(spacing: 10) {
                field(TextField("Server", text: $homeserver, prompt: hinweis("Server")), .server, text: homeserver)
                field(TextField("Benutzer", text: $username, prompt: hinweis("Benutzer")), .user, text: username)
                field(SecureField("Passwort", text: $password, prompt: hinweis("Passwort")), .password, text: password)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            if let error = inbox.errorMessage {
                Text(error).font(.footnote).foregroundStyle(Theme.error)
            }
            Button {
                busy = true
                Task { await inbox.login(homeserver: homeserver, username: username, password: password); password = ""; busy = false }
            } label: {
                Group { if busy { ProgressView().tint(Theme.textSecondary) } else { Text("Anmelden").bold() } }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(blocked ? Theme.textSecondary : Theme.onAccent)
                    .background(form.fill(blocked ? Theme.bgElevated : Theme.cyan))
            }
            .buttonStyle(GlitchDruckStil())
            .disabled(blocked)
            .accessibilityIdentifier("login.submit")
            Spacer()
        }
        .padding(24)
        .background(Theme.bgBase.ignoresSafeArea())
    }

    /// The system placeholder stays below 4.5:1 on these surfaces.
    private func hinweis(_ titel: String) -> Text { Text(titel).foregroundStyle(Theme.textSecondary) }

    private func field<V: View>(_ view: V, _ feld: LoginField, text: String) -> some View {
        view.focused($focus, equals: feld)
            .padding(.horizontal, 14).frame(height: 48)
            .background(form.fill(Theme.bgSurface))
            .overlay(form.stroke(focus == feld ? Theme.cyan : Theme.line))
            .glitchEingabefeld(fokus: focus == feld, text: text)
    }
}

/// One background task, ended exactly once: by the finished work or by the system's expiry.
@MainActor private final class Hintergrundauftrag {
    var kennung = UIBackgroundTaskIdentifier.invalid

    func beenden() {
        guard kennung != .invalid else { return }
        UIApplication.shared.endBackgroundTask(kennung)
        kennung = .invalid
    }
}
