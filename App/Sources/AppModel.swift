import AppKit
import MNAsk
import MNCockpit
import MNCore
import MNMatrix
import MNNotify
import MNWeb
import MNAccess
import Observation
import WebKit

enum Selection: Hashable {
    case inbox
    case account(UUID)
    case nativeMessages
}

/// The Mac's notification store for the inbox; the model only knows the `RaumMitteilungen` seam.
@MainActor private struct AppMitteilungen: RaumMitteilungen {
    func entfernen(raum: String) {
        // One mapping for both devices (`MitteilungsRaum`): the thread, the pushed room id and the target are all read.
        Task { await NotificationCleanup.clear(rooms: [raum]) }
    }
}

/// App state: the ordered accounts, their web runtimes, selection and notifications.
@MainActor @Observable
final class AppModel {
    let nativeMessages = NativeMessagesModel()
    private(set) var accounts: [Account] = []
    private(set) var sessions: [UUID: WebAccountSession] = [:]
    /// Service filter to restore when the user switches back from a service web view.
    var webReturnFilter: Network?
    /// iMessage chat shown in the inbox detail pane (nil = Matrix conversation).
    var selectedIMChatID: Int64?
    /// The assistant's chat is open in the detail pane. It is not a room and never sets `selectedRoomID`.
    var showingAssistant = false
    /// The cockpit chat is open in the detail pane; it is the same kind of chat, a different channel.
    var showingCockpit = false
    var cockpitConversation: CockpitConversationID?
    @ObservationIgnored let cockpit: CockpitModel
    /// The cockpit chat's setup on this Mac (package 2c); the lab swaps in a fake service.
    @ObservationIgnored var cockpitEinrichtung: CockpitEinrichtung?
    let assistant = AssistantController.shared
    var selection: Selection?
    var showingAddAccount = false
    var showingConnectService = false
    /// "Neue Nachricht": service and contact, then the existing or a new chat.
    var showingNewMessage = false
    /// A service the user picked in the rail's menu ("Weiteres Konto hinzufügen"): the connect sheet starts its
    /// login right away instead of showing the service list.
    var pendingBridgeLogin: String?
    /// The login to re-authenticate instead of adding a second account: the bridge replaces its credentials in place
    /// and its chats stay. Set together with `pendingBridgeLogin`.
    var pendingBridgeReloginID: String?
    var showingPalette = false
    var showingSearch = false
    var showingPerson: Person?
    var sharingRequest: ShareRequest?

    struct ShareRequest: Identifiable {
        let id = UUID()
        let text: String
    }

    /// One entry for the custom scheme: the share extension's `share` and Raycast's `ask`.
    func handle(_ url: URL) {
        guard url.scheme == "messingno", !isRepeated(url) else { return }
        switch url.host {
        case "share": handleShareURL(url)
        case "ask": handleAskURL(url)
        default: break
        }
    }

    /// Handles `messingno://share?text=…` from the share extension.
    func handleShareURL(_ url: URL) {
        guard url.scheme == "messingno", url.host == "share",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let text = comps.queryItems?.first(where: { $0.name == "text" })?.value, !text.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        sharingRequest = ShareRequest(text: text)
    }

    /// Handles `messingno://ask?text=…&token=…` from Raycast and other local callers. Any web page may fire a link
    /// too, so the question is only sent with the local secret; without it, or with „Fragen an die KI“ off, the text
    /// lands in the assistant's input field and the user decides whether to send it.
    func handleAskURL(_ url: URL) {
        guard url.scheme == "messingno", url.host == "ask",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let text = comps.queryItems?.first(where: { $0.name == "text" })?.value,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // A fresh installation and a deleted file both get their secret here; the path never appears in a log.
        AskToken.ensure()
        openAssistant()
        let token = comps.queryItems?.first(where: { $0.name == "token" })?.value ?? ""
        if AskToken.matches(token) {
            askAssistant(text)
        } else {
            AssistantComposer.fill(text)
        }
    }

    /// The last handled link and when: a cold start can deliver the same URL twice (delegate queue and scene
    /// notification), and the same link within three seconds is one request.
    @ObservationIgnored private var lastURL: (url: String, date: Date)?

    private func isRepeated(_ url: URL) -> Bool {
        let now = Date()
        let key = url.absoluteString
        if let lastURL, lastURL.url == key, now.timeIntervalSince(lastURL.date) < 3 { return true }
        lastURL = (key, now)
        return false
    }

    /// Puts the assistant's chat in the detail pane, in front. The one chat N15 describes, no extra surface.
    private func openAssistant() {
        NSApp.activate(ignoringOtherApps: true)
        // Signed out there is no inbox and no assistant: nothing to ask, nothing to fill.
        guard inbox.isConfigured else { return }
        selectedIMChatID = nil
        showingCockpit = false
        selection = .inbox
        showingAssistant = true
    }

    /// Asks in the assistant's chat as if the user had typed it. On a cold start the assistant is still being
    /// configured, so this waits for it (bounded); the switch and the limits of the assistant stay in charge.
    private func askAssistant(_ text: String) {
        Task { @MainActor [weak self] in
            for _ in 0..<100 {
                guard let self, !assistant.configured else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, assistant.configured else { return }
            guard assistant.settings.enabled else {
                AssistantComposer.fill(text)
                return
            }
            await assistant.ask(text)
        }
    }
    var editingAccount: Account?
    var errorMessage: String?

    let inbox: InboxModel
    /// The toast for live reactions on the user's own messages; a system notification replaces it while the app is
    /// not in front.
    let reactionHinweise = ReaktionshinweisAnzeige()
    @ObservationIgnored let notifications: NotificationService
    /// The optional read-only MCP endpoint. Its socket exists only while the switch in the settings is on.
    @ObservationIgnored let mcp: MCPHost
    @ObservationIgnored private let repository: AccountRepository
    @ObservationIgnored private var sleepTimer: Timer?
    /// The staggered wake-up of the web accounts after the start (`kontenWecken`).
    @ObservationIgnored private var weckAufgabe: Task<Void, Never>?
    /// Removes delivered notifications of chats read elsewhere after launch or Mac wake.
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var aufraeumAufgabe: Task<Void, Never>?
    @ObservationIgnored private let popups = PopupWindows()
    @ObservationIgnored private var started = false
    /// True once `inbox.restore()` has finished: the boot animation may end.
    private(set) var startBereit = false

    init(repository: AccountRepository = FileAccountRepository.standard(), inbox: InboxModel = InboxModel()) {
        self.repository = repository
        self.inbox = inbox
        // The Mac's only channel for messages is this local notification (no APNs pusher on the Mac); its memory of
        // reported events is the inbox's keychain entry, cleared with the session on sign-out.
        notifications = NotificationService(ablage: inbox.mitteilungsMerker)
        let cockpitStore = CockpitStore(paths: .standard,
                                        secrets: SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.cockpit"))
        cockpit = CockpitModel(store: cockpitStore, mirror: nil, sender: nil)
        self.mcp = MCPHost(inbox: inbox)
        CockpitAnbindung.verbinde(cockpit, mit: inbox)
        cockpitEinrichtung = CockpitEinrichtung.produkt(konto: inbox, ablage: cockpitStore)
        notifications.onOpen = { [weak self] target in self?.open(target) }
        notifications.onReply = { [weak self] target, text in self?.reply(target, text: text) }
        reactionHinweise.onOpen = { [weak self] hinweis in
            self?.open(.room(hinweis.roomID, eventID: hinweis.zielEventID))
        }
        inbox.onReactionHint = { [weak self] hinweis in
            guard let self else { return }
            // Without a visible window there is no place for a toast, even while the app is technically active.
            let hatFenster = NSApp.windows.contains { $0.isVisible && $0.canBecomeKey }
            if NSApp.isActive, hatFenster {
                self.reactionHinweise.zeige(hinweis)
            } else {
                // Window closed or another app in front: the same content as a system notification. The Mac has no
                // push while it is quit, so this needs the running process.
                // „Nachrichtentext in Mitteilungen“ of the chat's service, the same cut as on the iPhone.
                let sichtbar = MitteilungsPush.sichtbar(title: "\(hinweis.person) \(hinweis.emoji)",
                                                        subtitle: "\(hinweis.network.displayName) · \(hinweis.roomName)",
                                                        body: "auf \(hinweis.bezug)",
                                                        vorschau: self.inbox.notificationPolicy.preview(for: hinweis.network),
                                                        reaktion: true)
                self.notifications.post(target: .room(hinweis.roomID, eventID: hinweis.zielEventID),
                                        source: sichtbar.subtitle, title: sichtbar.title,
                                        body: sichtbar.body, thread: hinweis.roomID, canReply: false,
                                        kennung: Mitteilungskennung.fuer(raum: hinweis.roomID, ereignis: hinweis.id),
                                        abgleich: .nativ(dienst: hinweis.network.rawValue, absender: hinweis.person,
                                                         raum: hinweis.roomName, text: ""))
            }
        }
        inbox.onNotify = { [weak self] roomID, room, sender, body, isMessage in
            // A message that arrives while the app is in front gets one short glitch near the change.
            if isMessage {
                let vorne = Self.appVorne
                GlitchSystem.shared.nachrichtEingegangen(fensterLebendig: vorne)
                // In front: the sidebar mark plings once (at most every 3 s). Behind: the Dock plays it once.
                if vorne { PlingSignal.shared.neueNachricht() } else { PlingDock.pling() }
            }
            // Only a message the app can name by event: the room's look-up carries the id of exactly this text. A
            // guessed "newest" id would open a different message than the notification names.
            let zeile = isMessage ? self?.inbox.rooms.first { $0.id == roomID } : nil
            let eventID = zeile?.lastEventID
            // The service's web page reports the same message on its own way (`Doppelweg`): compared by the row's
            // own text, before the preview setting cuts it.
            let abgleich = zeile.map { Wegmeldung.nativ(dienst: $0.network.rawValue, absender: sender, raum: $0.name, text: body) }
            // One name per message, taken now while the rows still show it: the same room state reported again (row
            // back in the list, list rebuilt) gets the same name and stays silent. A snooze reminder has none.
            let kennung = isMessage ? self?.inbox.mitteilungsKennung(roomID: roomID) : nil
            Task { [weak self] in
                guard let self, self.inbox.hasStoredSession else { return } // signed out meanwhile, the text must not show up
                // „Nachrichtentext in Mitteilungen“: the same cut as the iPhone's push for this chat.
                let vorschau = self.inbox.vorschau(forRoom: roomID)
                let sichtbar = MitteilungsPush.sichtbar(title: sender, subtitle: room, body: body, vorschau: vorschau)
                // A hidden sender or text means no „Antworten“: nobody writes blind into a chat the banner does not name.
                self.notifications.post(target: .room(roomID, eventID: eventID), source: sichtbar.subtitle,
                                        title: sichtbar.title, body: sichtbar.body, thread: roomID,
                                        canReply: vorschau.erlaubtAntwort,
                                        kennung: kennung, abgleich: abgleich)
            }
        }
        inbox.onUnreadChange = { [weak self] in self?.updateDockBadge() }
        // The in-app sounds. The open chat posts no notification (`notifyAboutNewMessages`), so never both.
        inbox.onNachrichtImOffenenChat = { _ in AppSounds.shared.spiele(.empfangen) }
        inbox.onSendeergebnis = { AppSounds.shared.spiele(AppTonRegel.ton(fuer: $0)) }
        inbox.raumMitteilungen = AppMitteilungen()
        // A chat read here or on the phone: its delivered notification goes. The badge has one writer,
        // `updateDockBadge`, which `onUnreadChange` calls after the row was updated.
        inbox.onRoomRead = { roomID in
            Task { await NotificationCleanup.clear(rooms: [roomID]) }
        }
        inbox.isRoomVisible = { [weak self] roomID in
            // An open iMessage chat covers the room in the same column.
            NSApp.isActive && self?.selection == .inbox && self?.selectedIMChatID == nil && self?.inbox.selectedRoomID == roomID
        }
        menuBarUnreadVerfolgen()
    }

    func start() async {
        guard !started else { return } // the window's task can run again after reopening
        started = true
        // Raycast asks through `messingno://ask`; the secret is created once, readable only by the user (0600).
        AskToken.ensure()
        // One engine probe before the first page: the user agent names the WebKit that is actually running.
        await WebUserAgent.prepare()
        do {
            accounts = try repository.load()
        } catch {
            errorMessage = "Konten konnten nicht geladen werden: \(error.localizedDescription)"
        }
        selection = inbox.hasStoredSession ? .inbox : accounts.first.map { .account($0.id) }
        leseCookieKennungen()
        // Not every page at once (Build 1376): the selected account now, the rest staggered once the window rests.
        // Ceiling 15 s per wait, upgrade path in `kontenWecken`.
        kontenWecken()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sleepIdleAccounts()
                Task {
                    await self?.inbox.tick() // due snoozes and scheduled messages
                    self?.refreshDailyDigest()
                }
            }
        }
        Task { await notifications.requestAuthorization() }
        Task { [weak self] in
            guard let self else { return }
            await self.inbox.restore()
            self.startBereit = true // connected, really signed out or failed: the boot animation may end
            // Notifications that arrived while this Mac was closed may belong to chats read on the phone since.
            self.planeMitteilungsAbgleich(warteAufSync: .seconds(2))
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.planeMitteilungsAbgleich(warteAufSync: .seconds(3)) }
        }
        Task { await mcp.startIfEnabled() }
        Task {
            await configureAssistant()
            await configureSprachvorschau()
        }
        inbox.onSignOut = { [weak self] in
            self?.showingAssistant = false
            self?.assistant.cancel()
            await self?.mcp.stopForSignOut()
            // ARCHITEKTUR §1.2 "Abmelden": the main account's sign-out takes the cockpit service with it, over its
            // own socket, so the service removes its session, keys and store together and the LaunchAgent goes. The
            // clean-up after this never touches the service's state (`SignOutCleanup.removeCockpitAppData`): a
            // service that did not answer keeps all of it instead of half (16.11.). Awaited to its end: a step that
            // ran on after the clean-up would write Pling's cockpit state back under a new key (review 20.11.). The
            // socket's own limit bounds the wait, and the service's server logout gets 15 s of it.
            await self?.cockpitEinrichtung?.abmelden()
        }
        // Runs after `SignOutCleanup`: the assistant's files and keys are already gone, so its reset cannot
        // write an old history back.
        inbox.onSignOutFinished = { [weak self] in
            await self?.mcp.finishSignOut()
            await self?.assistant.reset()
            // A-43: the Shortcuts app drops the signed-out account's chats from its suggestions.
            PlingAppShortcuts.updateAppShortcutParameters()
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            // Not forced: the session's own start already asked, unless it is still held (recovery, offline).
            await inbox.refreshBridgeStatusIfNeeded()
        }
        Task { await nativeMessages.loadChats() }
    }

    /// One assistant for the app: same read path, same signed room document as MCP. Its own history and key.
    private func configureAssistant() async {
        let bedrockKeyStore = AssistantBedrockWiring.keyStore()
        let bedrockModel = AssistantBedrockWiring.model(bedrockKeyStore)
        await assistant.configure(
            port: SilentReadAdapter(source: inbox.mcpReadSource()),
            grants: mcp.grantStore,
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
                    return try? await OnDeviceAI.transcribeLocally(fileURL: url, tempDirectory: directory)
                }),
            speech: { url in
                let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                    ?? FileManager.default.temporaryDirectory
                return try? await OnDeviceAI.transcribeLocally(fileURL: url, tempDirectory: directory)
            },
            screenLocked: {
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
            },
            putAccountData: { [weak inbox] payload in await inbox?.putRoomSettings(payload) ?? false },
            getAccountData: { [weak inbox] in await inbox?.roomSettings() },
            externalModel: bedrockModel,
            keyStore: bedrockKeyStore,
            jump: { [weak self] roomID, eventID in
                self?.showingAssistant = false
                self?.selectedIMChatID = nil
                self?.inbox.selectRoom(id: roomID, focusEventID: eventID, silentOpen: true)
            })
        if assistant.syncConfigured { await assistant.syncNow() }
    }

    /// The inbox's voice preview uses the same strictly local speech path as the assistant. The N16 exclusion list is
    /// read from the signed document; while it is unreadable no short version is shown.
    private func configureSprachvorschau() async {
        // A changed N16 switch drops the shown line at once, without waiting for the next room refresh.
        assistant.onExclusionsChanged = { [weak self] in self?.inbox.sprachvorschauAusnahmeGeaendert() }
        let grants = mcp.grantStore
        await inbox.configureSprachvorschau(
            transcribe: { url in
                let directory = (try? AssistantPaths.standard.prepareTemporaryFolder())
                    ?? FileManager.default.temporaryDirectory
                return try? await OnDeviceAI.transcribeLocally(fileURL: url, tempDirectory: directory)
            },
            isExcluded: { roomID in
                guard let document = try? await grants.document() else { return nil }
                // The old "never" list counts as excluded too: it was the same promise before N16.
                return document.assistantExcludedRoomIDs.contains(roomID) || document.neverRoomIDs.contains(roomID)
            })
    }

    // MARK: Accounts

    #if LABOR
    /// Lab only: one web account for the local test service. The product requires https and stores the list;
    /// this keeps the invented account out of the repository and out of any real account file.
    func labAddWebAccount(_ account: Account) {
        accounts.append(account)
        let session = makeSession(for: account)
        session.wake()
        selection = .account(account.id)
    }

    /// Lab only: invented web accounts woken the way `start()` wakes them, without the repository.
    func laborWebKontenStarten(_ konten: [Account]) {
        accounts = konten
        kontenWecken()
    }

    /// Lab only: invented web accounts without a session or a page load. The lab never calls `start()`, so these are
    /// the only accounts it ever has; no network, no real home.
    func laborKonten(_ konten: [Account]) {
        accounts = konten
    }

    /// Lab only: a sleeping session per account, so the real web header (with its Chat|Web switch) renders without
    /// loading a page.
    func laborSitzungen() {
        for konto in accounts where sessions[konto.id] == nil {
            sessions[konto.id] = WebAccountSession(account: konto)
        }
    }

    /// Lab only: a click selects the account but never loads a page; the lab has no network and no real site.
    var laborOhneSeite = false
    #endif

    /// The web accounts after the start: the selected one at once, the others one after another, each once the
    /// window rests again (`WebKontenWecken`). Every awake page draws even at alpha 0, and all of them loading together
    /// kept the main thread busy past the start check (Build 1376). A click on an account still wakes it at once
    /// (`select`); the others' notifications arrive a few seconds later. Ceiling: each wait ends after 15 s even while
    /// the window stays busy, so accounts with pages that never settle still all wake, at most 15 s apart (six of
    /// them within 90 s); the upgrade path is to wait for the previous page's load state instead of a fixed bound.
    private func kontenWecken() {
        let gewaehlt: UUID? = if case .account(let id) = selection { id } else { nil }
        for account in accounts { _ = makeSession(for: account) }
        #if DEBUG
        // Lab only: the old start, every page at once, as the red baseline of Scripts/startruhe-labor.sh.
        if ProcessInfo.processInfo.environment["MN_DEBUG_WECKEN_SOFORT"] == "1" {
            for account in accounts { sessions[account.id]?.wake() }
            return
        }
        #endif
        let ruhe = HauptthreadRuhe()
        weckAufgabe = Task { [weak self] in
            guard let ids = self?.accounts.map(\.id) else { return }
            await WebKontenWecken.wecken(ids, gewaehlt: gewaehlt, warteAufRuhe: { await ruhe.warten() }) { id in
                self?.sessions[id]?.wake()
            }
        }
    }

    func add(_ account: Account) {
        do {
            let valid = try account.validated()
            let session = makeSession(for: valid)
            accounts.append(valid)
            try persist()
            session.wake()
            selection = .account(valid.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func update(_ account: Account) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        do {
            let valid = try account.validated()
            let urlChanged = accounts[index].startURL != valid.startURL
            let serviceChanged = accounts[index].serviceID != valid.serviceID
            accounts[index] = valid
            try persist()
            if urlChanged || serviceChanged { ServiceIconStore.shared.remove(for: valid.id) }
            sessions[valid.id]?.update(account: valid)
            if urlChanged { sessions[valid.id]?.sleep(); sessions[valid.id]?.wake() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Applies a changed ad-block switch to every open account, reloading what is already loaded.
    func applyPrivacySettings() {
        for session in sessions.values {
            Task { await session.applyPrivacySettings() }
        }
    }

    /// Removes the account and deletes its website data (logout on this Mac).
    func remove(_ id: UUID) {
        inbox.preferences.entferneVerknuepfungen(webKonto: id)
        popups.close(accountID: id)
        sessions[id]?.sleep()
        sessions[id] = nil
        WebAnmeldeMerker.standard.vergiss(id)
        ServiceIconStore.shared.remove(for: id)
        accounts.removeAll { $0.id == id }
        // A removed web account leaves its folder at the one place every removal path shares; a folder with one
        // remaining service dissolves into that service's row.
        inbox.railLayout.removeSlots([RailSlot.account(id).id])
        try? persist()
        if selection == .account(id) { selection = accounts.first.map { .account($0.id) } ?? (inbox.isConfigured ? .inbox : nil) }
        updateDockBadge()
        Task { await deleteWebsiteData(id) }
    }

    /// WebKit refuses to delete a store that is still in use; retry briefly while its processes wind down.
    private func deleteWebsiteData(_ id: UUID) async {
        for attempt in 1...5 {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return
            } catch where attempt < 5 {
                try? await Task.sleep(for: .seconds(1))
            } catch {
                errorMessage = "Die Daten des entfernten Kontos konnten nicht vollständig gelöscht werden: \(error.localizedDescription)"
            }
        }
    }

    func move(_ id: UUID, by offset: Int) {
        guard let from = accounts.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(from + offset, 0), accounts.count - 1)
        guard to != from else { return }
        accounts.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        try? persist()
    }

    var ausstehendeNativVerbindung: NativVormerkung?

    /// "Weiteres Konto hinzufügen" from a service tile: the connect sheet opens on that service's login.
    func connectService(bridgeID: String?, reloginID: String? = nil) {
        ausstehendeNativVerbindung = nil
        pendingBridgeLogin = bridgeID
        pendingBridgeReloginID = reloginID
        showingConnectService = true
    }

    func select(_ selection: Selection) {
        self.selection = selection
        if case .account(let id) = selection {
            let session = sessions[id]
            session?.markActive()
            #if LABOR
            if !laborOhneSeite { session?.wake() }
            #else
            session?.wake()
            #endif
        }
    }

    /// Walks the "Neu" section: opens the first unread chat that is not open yet, else the first one. The list holds
    /// its rows while a chat is open, so the section does not reshuffle under the jump.
    func openNextNewChat() {
        let neu = inbox.visibleRooms.filter(\.isNew)
        guard let next = neu.first(where: { $0.id != inbox.selectedRoomID }) ?? neu.first else { return }
        selection = .inbox
        inbox.imOnly = false
        inbox.selectRoom(id: next.id)
    }

    func showChats(for network: Network, loginID: String? = nil) {
        inbox.networkFilter = [network]
        inbox.loginFilter = loginID.map { [$0] } ?? []
        selection = .inbox
        webReturnFilter = nil
    }

    /// Opens the web side of exactly this tile: its own account when there is one, else the account already linked
    /// to its login, else a new account for this service (never another account of the same service that belongs to
    /// a different login). Reusing the linked one is what keeps "Im Web anmelden" from adding a copy per sign-in.
    func oeffneWeb(_ kachel: DienstEintrag) {
        let verknuepft = kachel.nativ.flatMap { nativ in
            kachel.network.map { inbox.preferences.webKonten(verknuepftMit: $0.rawValue, loginID: nativ.loginID ?? "") }
        } ?? []
        if let konto = kachel.konto ?? accounts.filter({ verknuepft.contains($0.id) }).max(by: { $0.createdAt < $1.createdAt }) {
            webReturnFilter = kachel.network
            select(.account(konto.id))
        } else if let network = kachel.network {
            let konto = Account(serviceID: network.serviceID, displayName: "\(network.displayName) Web")
            add(konto)
            if let nativ = kachel.nativ {
                // Also the login-less entry: otherwise every further "Im Web anmelden" would add another account.
                inbox.preferences.verknuepfe(webKonto: konto.id, dienst: kachel.dienstSchluessel,
                                             netzwerk: network.rawValue, loginID: nativ.loginID ?? "")
            }
            webReturnFilter = network
        }
    }

    /// ⌘1…⌘9: 1 = Posteingang (if configured), then accounts in rail order.
    func selectShortcut(_ number: Int) {
        var targets: [Selection] = inbox.isConfigured ? [.inbox] : []
        targets += accounts.map { .account($0.id) }
        guard number >= 1, number <= targets.count else { return }
        select(targets[number - 1])
    }

    func session(for id: UUID) -> WebAccountSession? { sessions[id] }

    // MARK: Services as one tile

    /// One tile per service account: the shared pairing rule joins a web account with its bridge login. Views ask
    /// this instead of deduplicating by service name themselves.
    ///
    /// Built once per change of its inputs: the rail asks for the tiles several times per row and pass, and building
    /// them each time hung build 1086 at start. Reading the inputs for the key also registers them for Observation.
    var dienstKacheln: [DienstEintrag] {
        let schluessel = KachelSchluessel(stand: inbox.dienstEingabenStand, eintraege: inbox.filterableServiceEntries,
                                          konten: accounts,
                                          verknuepft: inbox.wirksameVerknuepfungen(inbox.preferences.paarungsVerknuepfungen),
                                          webKennung: webKennungen)
        if let fertig = kachelCache, fertig.schluessel == schluessel { return fertig.kacheln }
        #if DEBUG
        RailLaborZaehler.kachelbauten += 1
        #endif
        let kacheln = DienstKacheln.bauen(
            eintraege: schluessel.eintraege,
            konten: schluessel.konten,
            verknuepft: schluessel.verknuepft,
            nativName: { inbox.kontoName(for: $0) },
            eindeutig: { inbox.loginListeEindeutig($0) },
            webKennung: schluessel.webKennung)
        kachelCache = (schluessel, kacheln)
        return kacheln
    }

    /// Everything the tiles are built from; the stand covers the login names behind `nativName`.
    private struct KachelSchluessel: Equatable {
        var stand: Int
        var eintraege: [ServiceLoginRef]
        var konten: [Account]
        var verknuepft: [String: String]
        var webKennung: [UUID: String]
    }

    /// The account identity each web page named (`DienstKennung`): memory only, never stored, logged or shown. It
    /// pairs a web account with the login of the same phone number or user ID; the pairing it found is kept as an
    /// ordinary link (`InboxModel.verknuepfeNachKennung`), so the next start needs no page for it.
    var webKennungen: [UUID: String] = [:]

    /// The identities that live in a cookie are read at start from each account's own store, before any page wakes.
    private func leseCookieKennungen() {
        #if LABOR
        return
        #else
        for konto in accounts {
            guard let network = Network(serviceID: konto.serviceID, host: konto.startURL?.host),
                  let quelle = DienstKennung.quelle(netzwerk: network.rawValue), case .cookie = quelle else { continue }
            let id = konto.id
            Task { [weak self] in
                guard let kennung = await WebAccountSession.leseKennung(quelle, netzwerk: network.rawValue,
                                                                        accountID: id, webView: nil) else { return }
                self?.merkeKennung(kennung, konto: id, network: network)
            }
        }
        #endif
    }

    /// A page named its account identity: the tiles are rebuilt and a matching login is stored as its pair.
    func merkeKennung(_ kennung: String, konto id: UUID, network: Network) {
        guard webKennungen[id] != kennung else { return }
        webKennungen[id] = kennung
        if inbox.verknuepfeNachKennung(webKonto: id, network: network, kontoKennung: kennung),
           inbox.login(for: network, kontoKennung: kennung) == nil,
           let konto = accounts.first(where: { $0.id == id }) {
            // The pair is split; the user hears why (review R2-1). No number or ID in the text.
            errorMessage = "„\(DienstKacheln.webName(konto))“ steht jetzt als eigenes Konto in der Leiste: In dieser "
                + "Webansicht ist ein anderes \(network.displayName)-Konto angemeldet als beim verknüpften Login."
        }
        vereinheitlicheDienstSlots()
    }

    @ObservationIgnored private var kachelCache: (schluessel: KachelSchluessel, kacheln: [DienstEintrag])?

    /// Copies the service counts (`DienstDiagnose`) to the clipboard: numbers and service types only.
    func kopiereDienstDiagnose() {
        let text = DienstDiagnose.text(inbox: inbox, konten: accounts, kacheln: dienstKacheln, webKennung: webKennungen)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The tile a web account belongs to, with its native side when the rule paired them.
    func kachel(fuerKonto id: UUID) -> DienstEintrag? {
        dienstKacheln.first { $0.konto?.id == id }
    }

    /// The view a tile opens: the user's choice, else Chat when the native side exists, else Web.
    func ansicht(fuer kachel: DienstEintrag) -> DienstAnsicht {
        inbox.preferences.gewaehlteDienstAnsicht(netzwerk: kachel.dienstSchluessel,
                                                 loginID: kachel.nativ?.loginID)
            ?? (kachel.hatNativ ? .chat : .web)
    }

    func setzeAnsicht(_ ansicht: DienstAnsicht?, fuer kachel: DienstEintrag) {
        inbox.preferences.setzeDienstAnsicht(ansicht, netzwerk: kachel.dienstSchluessel,
                                            loginID: kachel.nativ?.loginID)
    }

    /// The Chat|Web switch in the head of a tile: it opens that side and remembers it as the tile's view. Without the
    /// remembering, the next tap on the tile (after visiting another service) fell back to the default view.
    func wechsleAnsicht(_ ansicht: DienstAnsicht, fuer kachel: DienstEintrag) {
        setzeAnsicht(ansicht, fuer: kachel)
        switch ansicht {
        case .chat:
            if let network = kachel.network { showChats(for: network, loginID: kachel.nativ?.loginID) }
        case .web:
            guard let konto = kachel.konto else { return }
            webReturnFilter = kachel.network
            select(.account(konto.id))
        }
    }

    /// A web account and a bridge login that are now one tile used to own two rail slots. The web slot moves onto the
    /// service's slot once: the earlier place and the folder stay, the duplicate disappears. Idempotent, so every
    /// start and every new account may call it.
    func vereinheitlicheDienstSlots() {
        uebernimmNeuesLogin()
        inbox.vereinheitlicheSlots(kacheln: dienstKacheln, kontoIDs: accounts.map(\.id))
    }

    /// The unread number a tile shows: its chats, or its web page's own counter when it has none
    /// (`DienstEintrag.ungelesen`). Folder sums use the same rule.
    func ungelesen(fuer kachel: DienstEintrag) -> Int {
        kachel.ungelesen(nativ: { inbox.unread(for: $0) }, web: { session(for: $0)?.unreadCount ?? 0 })
    }

    func ungelesen(inOrdner slotIDs: [String]) -> Int {
        DienstKachelRegeln.ordnerUngelesen(slotIDs: slotIDs, kacheln: dienstKacheln,
                                           nativ: { inbox.unread(for: $0) }, web: { session(for: $0)?.unreadCount ?? 0 })
    }

    /// "Nativ verbinden …" on a web tile: the login that appears next belongs to this web account. Without this the
    /// new login would only pair by name, and a differently named account would split into a second tile.
    func verbindeNativ(_ kachel: DienstEintrag, bridgeID: String) {
        connectService(bridgeID: bridgeID)   // clears an older note first
        if let konto = kachel.konto, let network = kachel.network {
            ausstehendeNativVerbindung = NativVormerkung(
                konto: konto.id, dienst: kachel.dienstSchluessel, network: network,
                bekannteLogins: Set(inbox.logins(for: network).map(\.loginID)))
        }
    }

    /// The connect dialog closed: a cancelled attempt must not leave its note behind.
    func verbindungsDialogGeschlossen(erfolgreich: Bool) {
        ausstehendeNativVerbindung = ausstehendeNativVerbindung?.nachDialog(erfolgreich: erfolgreich)
    }

    private func uebernimmNeuesLogin() {
        guard let wartend = ausstehendeNativVerbindung else { return }
        guard accounts.contains(where: { $0.id == wartend.konto }) else { ausstehendeNativVerbindung = nil; return }
        guard let login = DienstKachelRegeln.neuesLogin(vorher: wartend.bekannteLogins,
                                                        jetzt: inbox.logins(for: wartend.network)) else { return }
        ausstehendeNativVerbindung = nil
        inbox.preferences.verknuepfe(webKonto: wartend.konto, dienst: wartend.dienst,
                                     netzwerk: wartend.network.rawValue, loginID: login.loginID)
    }

    /// Links two tiles of one service by hand: the web account of one with the login of the other.
    func verknuepfe(_ kachel: DienstEintrag, mit andere: DienstEintrag) {
        let web = kachel.konto != nil ? kachel : andere
        let nativ = kachel.konto != nil ? andere : kachel
        guard let konto = web.konto, let eintrag = nativ.nativ, let network = nativ.network else { return }
        inbox.preferences.verknuepfe(webKonto: konto.id, dienst: web.dienstSchluessel,
                                     netzwerk: network.rawValue, loginID: eintrag.loginID ?? "")
        vereinheitlicheDienstSlots()
    }

    /// Splits a pair into its two tiles. The web side gets its own tile again and stays apart until linked anew.
    func trenne(_ kachel: DienstEintrag) {
        guard kachel.hatBeideSeiten, let konto = kachel.konto else { return }
        inbox.preferences.trenne(webKonto: konto.id, dienst: kachel.dienstSchluessel)
    }

    /// Runs one remove choice. Slot moves come first so the side that stays keeps its place and folder.
    func fuehreAus(_ plan: DienstEntfernenPlan, network: Network?) {
        if !plan.slotAbbildung.isEmpty { inbox.railLayout.migrateSlots { plan.slotAbbildung[$0] ?? $0 } }
        if let id = plan.webKonto { remove(id) }
        guard let network else { return }
        if let login = plan.login, let loginID = login.loginID {
            // Only this login. A missing login is not a reason to end every login of the service.
            guard let bridgeLogin = inbox.login(for: network, loginID: loginID) else { return }
            // Logging out only hides the chats; leaving them is the separately named destructive choice.
            if plan.datenLoeschen {
                Task { await inbox.removeAndDelete(bridgeLogin) }
            } else {
                Task { await inbox.logout(bridgeLogin) }
            }
        } else if plan.ganzerDienst {
            // The whole-service entry stands for every login of the service; the dialog says so.
            if plan.datenLoeschen {
                Task { await inbox.removeAndDelete(network) }
            } else {
                Task { await inbox.disconnect(network) }
            }
        }
    }

    /// Keeps the daily 18:00 overview in sync with the current unread numbers.
    func refreshDailyDigest() {
        // The same chats the badge counts: a snoozed, profile-hidden, invite or status room must not appear here
        // while it is missing from every visible number.
        let unread = inbox.badgeChats.count
        let mentions = inbox.mentionCount
        let body = unread == 0 ? "Alles gelesen. Nichts offen." : "\(unread) Chats ungelesen" + (mentions > 0 ? ", \(mentions) Erwähnungen." : ".")
        notifications.scheduleDailyDigest(title: "Dein Tagesrückblick", body: body)
    }

    /// macOS Focus integration: a focus filter sets the inbox profile.
    func applyFocusProfile() {
        PlingFokus.anwenden(auf: inbox)
    }

    /// The one number for the menu bar label, the popover head and the Dock. The Matrix rooms come from
    /// `inbox.badgeCount` (the shared `BadgeRule`); web accounts add their own parsed unread counter at this single
    /// place, so the Dock cannot show a different sum than the menu bar. A web account on a tile with a native side
    /// adds nothing, as on the tile itself (`DienstKachelRegeln.webOhneZaehler`).
    var totalUnread: Int {
        // A silenced app shows no number at all, also for its web accounts.
        guard !inbox.isEverythingSilenced() else { return 0 }
        let ohneZaehler = DienstKachelRegeln.webOhneZaehler(dienstKacheln)
        let web = sessions.values.filter { session in
            guard !ohneZaehler.contains(session.account.id) else { return false }
            guard let network = network(for: session.account) else { return true }
            return !inbox.isSilenced(network)
        }.map(\.unreadCount)
        return MNCore.BadgeRule.total(matrix: inbox.badgeCount, web: web)
    }

    /// Whether the app is in front for the incoming-message effects. `MN_LABOR_VORNE=1` (lab build only) counts the
    /// lab app as in front without taking the focus from the desktop (`Scripts/sync-layouts-labor.sh`).
    private static var appVorne: Bool {
        #if LABOR
        if ProcessInfo.processInfo.environment["MN_LABOR_VORNE"] == "1" { return true }
        #endif
        return NSApp.isActive
    }

    /// Avoid AppKit status item snapshots for intermediate counts while typing (#92).
    private(set) var menuBarUnread = 0

    private func menuBarUnreadVerfolgen(nachAenderung: Bool = false) {
        let neu = withObservationTracking { totalUnread } onChange: { [weak self] in
            // One-shot tracking coalesces the burst. Read the latest count after the pause.
            Task { @MainActor in
                let seit = ContinuousClock.now
                while case let rest = TippAktivitaet.shared.restpause(seit: seit), rest > .zero {
                    do { try await Task.sleep(for: rest) } catch { break }
                }
                self?.menuBarUnreadVerfolgen(nachAenderung: true)
            }
        }
        if neu != menuBarUnread { menuBarUnread = neu }
        if nachAenderung { setzeDockZaehler(neu) } // The Dock may still show an intermediate count.
    }

    /// The app's own name for a web account's service, for the one silence rule.
    private func network(for account: Account) -> Network? {
        Network.allCases.first { $0.serviceID == account.serviceID }
    }

    // MARK: Private

    @discardableResult
    private func makeSession(for account: Account) -> WebAccountSession {
        if let existing = sessions[account.id] { return existing }
        let session = WebAccountSession(account: account)
        session.onNotification = { [weak self] session, note in self?.handle(note, from: session) }
        session.onUnreadChange = { [weak self] _ in self?.updateDockBadge() }
        session.onAnmeldung = { [weak self] session, _, melden in
            if melden { self?.meldeAbmeldung(session) }
        }
        if let network = Network(serviceID: account.serviceID, host: account.startURL?.host) {
            session.kennungNetzwerk = network.rawValue
            session.onKontoKennung = { [weak self] session in
                guard let kennung = session.kontoKennung else { return }
                self?.merkeKennung(kennung, konto: session.account.id, network: network)
            }
        }
        session.onPopup = { [weak self, weak session] sessionFromCallback, popup in
            self?.popups.present(popup, title: sessionFromCallback.account.displayName,
                                 accountID: sessionFromCallback.account.id,
                                 parent: sessionFromCallback.webView?.window,
                                 onClose: { [weak session] in
                                     MainActor.assumeIsolated { session?.close(popup) }
                                 })
        }
        sessions[account.id] = session
        return session
    }

    /// A service ended the session of a signed-in web account: one notice, which opens the account. Only the state
    /// word travels; the page's address, cookies and tokens stay out of the text and the log.
    private func meldeAbmeldung(_ session: WebAccountSession) {
        // The same switches as the page's own notices: the account's toggle and the pause. The rail and the settings
        // show the logout either way.
        guard session.account.notificationsEnabled, !inbox.preferences.isPaused() else { return }
        let name = DienstKacheln.webName(session.account)
        let dienst = session.account.service?.name ?? name
        notifications.post(target: .webAccount(session.account.id), source: name,
                           title: "\(name): abgemeldet",
                           body: "\(dienst) hat die Web-Anmeldung beendet. Öffne das Konto und melde dich neu an.",
                           thread: session.account.id.uuidString, canReply: false, merken: false)
    }

    /// "Neu anmelden" from the rail, the settings or the web head: shows the account and opens its sign-in page.
    func neuAnmelden(_ id: UUID) {
        guard let session = sessions[id] else { return }
        // A sleeping page wakes on its start page, which already leads to the sign-in; an awake one is sent there.
        let wach = session.webView != nil
        select(.account(id))
        if wach { session.neuAnmelden() }
    }

    private func handle(_ note: WebNotification, from session: WebAccountSession) {
        guard session.account.notificationsEnabled else { return }
        // The pause covers every service on this device, the web accounts included.
        guard !inbox.preferences.isPaused() else { return }
        // The same silence rule as for the Matrix rooms: a silenced service or app stays quiet here too.
        guard !inbox.isEverythingSilenced() else { return }
        if let network = network(for: session.account) {
            if inbox.isSilenced(network) { return }
            // A service with bridged chats reports through its rooms only: they carry mute, policy and snooze, and a
            // click opens the chat. A page notice here would open the web view when the twin check misses (late
            // sync, muted room, other text). Only a service whose login is gone keeps the page's notices.
            if inbox.rooms.contains(where: { $0.network == network }),
               !inbox.disconnectedNetworks.contains(network) { return }
        }
        // Don't notify for the account the user is looking at while the app is frontmost.
        if NSApp.isActive, selection == .account(session.account.id) { return }
        notifications.post(target: .webAccount(session.account.id), source: session.account.displayName,
                           title: note.title, body: note.body, thread: session.account.id.uuidString, canReply: false,
                           kennung: Mitteilungskennung.fuerWeb(konto: session.account.id.uuidString, tag: note.tag),
                           merken: false,
                           // The service's bridge reports the same message from the room list (`Doppelweg`).
                           abgleich: .web(dienst: session.kennungNetzwerk, titel: note.title, text: note.body))
    }

    private func open(_ target: NotificationTarget) {
        NSApp.activate(ignoringOtherApps: true)
        switch target {
        case .webAccount(let id): select(.account(id))
        case .room(let id, let eventID):
            selectedIMChatID = nil // an open iMessage chat would cover the room
            select(.inbox)
            inbox.selectRoom(id: id, focusEventID: eventID, fromNotification: true)
        }
    }

    private func reply(_ target: NotificationTarget, text: String) {
        guard case .room(let id, _) = target else { return }
        // The reply field is gone already: a send the server refused must show, or the user believes it went out.
        Task {
            if await !inbox.send(text, toRoom: id) { notifications.postReplyFailed(target: target, thread: id) }
        }
    }

    private func sleepIdleAccounts() {
        for session in sessions.values where session.shouldSleep(isSelected: selection == .account(session.account.id)) {
            session.sleep()
        }
    }

    /// Sweeps delivered notifications of already-read chats after launch restore or system wake, waiting briefly for
    /// `inbox.rooms` to reflect fresh sync receipts so newly arrived messages are never cleared prematurely.
    private func planeMitteilungsAbgleich(warteAufSync grenze: Duration) {
        aufraeumAufgabe?.cancel()
        aufraeumAufgabe = Task { [weak self] in
            guard let self else { return }
            let start = ContinuousClock.now
            while self.inbox.state != .ready, start.duration(to: .now) < .seconds(8) {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, self.inbox.state == .ready else { return }
            await self.warteAufRaumAbgleich(hoechstens: grenze)
            guard !Task.isCancelled, self.inbox.state == .ready else { return }
            await NotificationCleanup.clear(rooms: self.inbox.readRoomIDs)
            self.updateDockBadge()
        }
    }

    private func warteAufRaumAbgleich(hoechstens grenze: Duration) async {
        nonisolated final class Merker: @unchecked Sendable {
            private let lock = NSLock()
            private var gesetzt = false
            func setzen() { lock.withLock { gesetzt = true } }
            var istGesetzt: Bool { lock.withLock { gesetzt } }
        }
        let aktualisiert = Merker()
        withObservationTracking {
            _ = inbox.rooms
        } onChange: {
            aktualisiert.setzen()
        }
        let start = ContinuousClock.now
        while !aktualisiert.istGesetzt, start.duration(to: .now) < grenze {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func persist() throws { try repository.save(accounts) }

    func updateDockBadge() { setzeDockZaehler(totalUnread) }
    private func setzeDockZaehler(_ total: Int) {
        let label = total > 0 ? "\(total)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }
}

/// The local secret for `messingno://ask`. Pling creates it once, readable only by the user (0600), and compares it
/// without an early exit, so a web page cannot use the user's chats by firing a link. The token itself never appears
/// in a log, an error message, a chat or a file other than this one.
enum AskToken {
    /// The path the user hands to Raycast; printed in docs/ASSISTENT.md. It sits in the same application-support
    /// folder as the assistant's history, so one place names that path.
    static var file: URL {
        AssistantPaths.standard.directory
            .deletingLastPathComponent()
            .appendingPathComponent("raycast-token", isDirectory: false)
    }

    /// Creates the token once. An existing file stays as it is, so a Raycast script that already uses it keeps working;
    /// only the rights are renewed, because the secret must stay private.
    static func ensure() {
        let url = file
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard !FileManager.default.fileExists(atPath: url.path) else {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        var generator = SystemRandomNumberGenerator()
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
        guard let data = (token + "\n").data(using: .utf8) else { return }
        // Without a file `matches` stays false: no token, no sending, every link only fills the input field.
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Constant time over the content (the length is the same for every token, so it leaks nothing secret).
    static func matches(_ candidate: String) -> Bool {
        guard let expected = try? String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty else { return false }
        let given = Array(candidate.utf8)
        let stored = Array(expected.utf8)
        // The length counts separately: folded into one byte, a length 256 longer padded with NULs would match.
        var difference: UInt8 = given.count == stored.count ? 0 : 1
        for index in 0..<max(given.count, stored.count) {
            let left = index < given.count ? given[index] : 0
            let right = index < stored.count ? stored[index] : 0
            difference |= left ^ right
        }
        return difference == 0
    }
}

/// A token-less link may only write into the assistant's input field, never send. The field is SwiftUI's own, so the
/// text goes in through its field editor exactly like typing; the send stays the user's press.
@MainActor
enum AssistantComposer {
    static func fill(_ text: String) {
        Task { @MainActor in
            // The chat is built after the pane switch; a short bounded wait finds its field.
            for _ in 0..<40 {
                if insert(text) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private static func insert(_ text: String) -> Bool {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }),
              let field = field(in: window.contentView) else { return false }
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else { return false }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }

    private static func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField,
           identifier(of: field) == "assistant.field" || (field.placeholderString ?? "").contains("Frage an deine Chats") {
            return field
        }
        for subview in view.subviews {
            if let found = field(in: subview) { return found }
        }
        return nil
    }

    /// The identifier sits on a SwiftUI hosting view, not always on the text field itself.
    private static func identifier(of view: NSView) -> String? {
        var current: NSView? = view
        while let view = current {
            let id = view.accessibilityIdentifier()
            if !id.isEmpty { return id }
            current = view.superview
        }
        return nil
    }
}

/// Hosts in-app popups (OAuth logins, call windows) that must share the opener's session.
@MainActor
final class PopupWindows: NSObject, NSWindowDelegate {
    private var windows: [(window: NSWindow, accountID: UUID, onClose: (() -> Void)?)] = []

    func close(accountID: UUID) {
        for entry in windows where entry.accountID == accountID { entry.window.close() }
    }

    func present(_ webView: WKWebView, title: String, accountID: UUID, parent: NSWindow? = nil,
                 onClose: (() -> Void)? = nil) {
        // The page's requested `window.open` size reaches the view; the window follows it instead of always 520×680.
        let wanted = webView.frame.size
        let size = NSSize(width: max(360, wanted.width), height: max(420, wanted.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.delegate = self
        // A login window belongs next to the account it signs in: centred on the app window and aligned with its
        // top edge. `center()` alone can put it on another display or over a system dialog.
        let parent = parent ?? NSApp.keyWindow ?? NSApp.mainWindow
        let screen = parent?.screen ?? NSScreen.main
        if let parent, let visible = screen?.visibleFrame {
            var frame = window.frame
            frame.origin.x = parent.frame.midX - frame.width / 2
            frame.origin.y = parent.frame.maxY - frame.height
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        windows.append((window, accountID, onClose))
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        (window.contentView as? WKWebView)?.stopLoading()
        let entry = windows.first { $0.window === window }
        windows.removeAll { $0.window === window }
        // The person closed the window: the session must forget the popup, not keep a dead view.
        entry?.onClose?()
    }
}
