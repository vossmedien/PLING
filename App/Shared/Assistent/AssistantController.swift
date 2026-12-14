import Foundation
import MNAccess
import MNAsk
import MNMatrix
import Observation

/// Timestamp only (never message content) of the last assistant answer the user has seen.
private let assistantLastReadKey = "messingno.assistant.lastReadAt"

extension Notification.Name {
    /// iPhone jump from an answer. The Mac calls the closure directly; the phone navigates by path.
    static let assistantJump = Notification.Name("messingno.assistant.jump")
}

/// One controller for both apps. The Mac and the iPhone share this view model; only the model adapter, the speech
/// recognition and the jump are platform-specific and injected at launch.
@MainActor @Observable
final class AssistantController {
    static let shared = AssistantController()
    /// Route value for the iPhone's `NavigationStack`. It is not a room ID and never reaches the SDK.
    static let route = "assistant"

    private(set) var configured = false
    private(set) var settings = AssistantSettings()
    private(set) var entries: [AssistantEntry] = []
    private(set) var rooms: [AssistantRoom] = []
    private(set) var running = false
    private(set) var transcribing = false
    private(set) var progressLine = ""
    private(set) var errorText: String?
    private(set) var storeError: String?
    private(set) var lastAnswer: AssistantAnswer?
    /// The answer as it arrives: the bubble fills while the model writes. Empty when nothing is streaming.
    private(set) var liveAnswerText = ""
    private(set) var syncConfigured = false
    private(set) var syncCode: String?
    private(set) var syncStatus: String?
    /// N17: whether a Bedrock key is stored, where it lives, and the last „Prüfen“ result.
    private(set) var hasBedrockKey = false
    private(set) var keyModeText = ""
    private(set) var bedrockCheck: BedrockCheck?
    private(set) var checkingKey = false
    /// Why a switch did not stay on. The setup view shows it; a switch never jumps back without a reason.
    private(set) var settingsError: String?

    private var engine: AssistantEngine?
    private var access: AssistantAccess?
    private var store: AssistantStore?
    private var settingsStore: AssistantSettingsStore?
    private var speech: (@Sendable (URL) async -> String?)?
    private var jumpAction: (@MainActor (String, String) -> Void)?
    private var runTask: Task<AssistantAnswer, Error>?
    private var grants: GrantStore?
    private var audit: AuditLog?
    private var limits: LimitLedger?
    private var sync: RoomSettingsSync?
    private var putAccountData: (@Sendable (String) async -> Bool)?
    private var getAccountData: (@Sendable () async -> String?)?
    private var keyStore: BedrockKeyStore?
    private var bedrockModel: BedrockChatModel?

    /// The last answer since the user last opened the chat. The button shows a small dot for this, so an answer
    /// that arrives while the chat is closed stays visible (Mac and iPhone).
    var hasUnreadAnswer: Bool {
        guard let answered = entries.last(where: { $0.role == .assistant })?.date else { return false }
        return answered > (lastReadAt ?? .distantPast)
    }

    /// Called when the chat is opened and while it is on screen. The dot goes away with the next answer.
    func markRead() {
        let answered = entries.last(where: { $0.role == .assistant })?.date ?? Date()
        lastReadAt = answered
        UserDefaults.standard.set(answered.timeIntervalSince1970, forKey: assistantLastReadKey)
    }

    #if DEBUG
    /// Lab only: makes the last invented answer unread, so the dot can be checked without a real account.
    func labUnreadSetzen() {
        // A stored past date, not a missing key: a missing key would be baselined to the last answer on reload.
        lastReadAt = .distantPast
        UserDefaults.standard.set(Date.distantPast.timeIntervalSince1970, forKey: assistantLastReadKey)
    }
    #endif

    /// A stored, observable timestamp: the button's dot must disappear in the same turn the chat marks it read.
    /// It survives a restart; a cleared history clears it too.
    private var lastReadAt: Date? = {
        guard UserDefaults.standard.object(forKey: assistantLastReadKey) != nil else { return nil }
        return Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: assistantLastReadKey))
    }()

    /// N16: no setup and no granting. The user opens the assistant and asks.
    var excludedRooms: [AssistantRoom] { rooms.filter(\.isExcluded) }

    /// Called after a local or synced N16 change, so the inbox drops a now-forbidden voice preview at once.
    var onExclusionsChanged: (@MainActor () -> Void)?

    /// Called once per app launch. `grants` is the same signed store MCP uses, so categories and the never list have
    /// one place and one cache.
    func configure(port: any MessageReadPort, grants: GrantStore,
                   ownUserID: @escaping @Sendable () async -> String?,
                   transcriber: (any AssistantTranscriber)?,
                   speech: @escaping @Sendable (URL) async -> String?,
                   screenLocked: @escaping @Sendable () -> Bool,
                   putAccountData: @escaping @Sendable (String) async -> Bool,
                   getAccountData: @escaping @Sendable () async -> String?,
                   model: any AskModel = AssistantAppleModel(),
                   externalModel: BedrockChatModel? = nil,
                   keyStore: BedrockKeyStore? = nil,
                   paths: AssistantPaths = .standard,
                   secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.assistant"),
                   jump: @escaping @MainActor (String, String) -> Void) async {
        if configured { return }
        let settingsStore = AssistantSettingsStore(paths: paths)
        // The caller passes the assistant's own keychain service. The lab passes memory storage instead.
        let store = AssistantStore(paths: paths, secrets: secrets)
        let transcripts = AssistantTranscriptCache(paths: paths, secrets: secrets)
        let audit = AuditLog(directory: paths.directory, secrets: secrets)
        // The budget survives a restart; the file lives in the assistant folder and goes with the account.
        let limits = LimitLedger(configuration: .assistant,
                                 persistence: LimitPersistence(directory: paths.directory, secrets: secrets))
        let access = AssistantAccess(port: port, grants: grants, limits: limits, audit: audit,
                                     screenLocked: screenLocked, ownUserID: ownUserID)
        let engine = AssistantEngine(access: access, model: model, history: store,
                                     transcripts: transcripts, settings: settingsStore, transcriber: transcriber,
                                     externalModel: externalModel)
        self.settingsStore = settingsStore
        self.store = store
        self.access = access
        self.audit = audit
        self.limits = limits
        self.engine = engine
        self.bedrockModel = externalModel
        self.keyStore = keyStore
        self.speech = speech
        self.jumpAction = jump
        self.grants = grants
        self.sync = RoomSettingsSync()
        self.putAccountData = putAccountData
        self.getAccountData = getAccountData
        settings = await settingsStore.load()
        hasBedrockKey = keyStore?.read() != nil
        keyModeText = keyStore.map { Self.keyModeText($0.mode) } ?? ""
        do { try await applySwitches(try await access.switches()) }
        catch { settingsError = Self.settingsErrorText(error) }
        syncConfigured = await sync?.hasKey() ?? false
        configured = true
        do { try await access.prepare() } catch { settingsError = Self.settingsErrorText(error) }
        await reload()
        // After load, in the background: the chat opens without waiting for the event checks.
        await engine.startMaintenance()
    }

    /// `keepError` keeps a write error that this reload cannot see: reading the store may succeed while the write
    /// that just failed stays the reason the user has to know.
    func reload(keepError: Bool = false) async {
        guard let access, let store else { return }
        if let settingsStore { settings = await settingsStore.load() }
        var fehler: String?
        do { try await applySwitches(try await access.switches()) }
        catch { fehler = Self.settingsErrorText(error) }
        do {
            entries = try await store.entries()
            storeError = nil
            // First start after the update: an existing history has no read mark yet. It counts as read, so the
            // button shows no dot for answers the user has already seen.
            if lastReadAt == nil, entries.contains(where: { $0.role == .assistant }) { markRead() }
        } catch {
            entries = []
            storeError = error.localizedDescription
        }
        do {
            rooms = try await access.allRooms()
        } catch {
            // A locked file or a missing inbox must not look like "no chat excluded".
            rooms = []
            if fehler == nil { fehler = Self.settingsErrorText(error) }
        }
        settingsError = fehler ?? (keepError ? settingsError : nil)
    }

    // MARK: Asking

    func ask(_ text: String, isVoice: Bool = false) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let engine, !trimmed.isEmpty, !running else { return }
        running = true
        errorText = nil
        liveAnswerText = ""
        progressLine = "Zeitraum bestimmen …"
        // „Mit wem?“ gets the last answers, so it refers to the turn before it instead of starting alone.
        let context = conversationContext()
        let task = Task {
            try await engine.ask(trimmed, isVoice: isVoice, context: context) { [weak self] progress in
                Task { @MainActor in self?.progressLine = progress.line }
            } onAnswer: { [weak self] partial in
                await self?.setLiveAnswer(partial)
            }
        }
        runTask = task
        do {
            let answer = try await task.value
            lastAnswer = answer
            liveAnswerText = ""
            AppSounds.shared.spiele(.assistent)
            await reload()
        } catch is CancellationError {
            errorText = "Abgebrochen."
            liveAnswerText = ""
        } catch {
            errorText = error.localizedDescription
            lastAnswer = nil
            liveAnswerText = ""
        }
        runTask = nil
        running = false
        progressLine = ""
    }

    /// The streamed text belongs to the run; a late delta after cancel or finish must not overwrite the empty state.
    private func setLiveAnswer(_ text: String) {
        guard running else { return }
        liveAnswerText = text
    }

    /// The last question/answer turns, rebuilt from the stored chat so a follow-up also works after a restart.
    func conversationContext() -> [AskTurn] {
        var turns: [AskTurn] = []
        var question: String?
        for entry in entries {
            switch entry.role {
            case .user:
                question = entry.text
            case .assistant:
                if let question, let period = entry.period, let chips = entry.sourceChips {
                    turns.append(AskTurn(question: question, answer: entry.text, period: period, sources: chips))
                }
                question = nil
            }
        }
        return Array(turns.suffix(3))
    }

    func cancel() {
        runTask?.cancel()
    }

    func transcribe(_ url: URL) async -> String? {
        guard let speech else { return nil }
        transcribing = true
        defer { transcribing = false }
        return await speech(url)
    }

    func askRecording(_ url: URL) async {
        defer { try? FileManager.default.removeItem(at: url) }
        guard let text = await transcribe(url), !text.isEmpty else {
            errorText = "Die Sprachnachricht konnte nicht auf dem Gerät erkannt werden."
            return
        }
        await ask(text, isVoice: true)
    }

    func jump(to point: AssistantPoint) {
        jumpAction?(point.roomID, point.eventID)
    }

    /// A chip from the stored chat: the same jump, without a live answer object.
    func jump(to chip: AssistantSourceChip) {
        jumpAction?(chip.roomID, chip.eventID)
    }

    /// „Neuer Chat“: the visible history and with it the follow-up context go. The next question starts alone.
    func newChat() async {
        cancel()
        if let task = runTask { _ = try? await task.value }
        runTask = nil
        running = false
        liveAnswerText = ""
        progressLine = ""
        await engine?.clearHistory()
        lastAnswer = nil
        await reload()
    }

    /// A pause is a timer, not a dead end: the user can continue without restarting the app.
    func resume() async {
        await access?.resume()
        errorText = nil
        await reload()
    }

    // MARK: Settings and rooms

    func setEnabled(_ enabled: Bool) async {
        await setSwitch { try await $0.setEnabled(enabled) }
    }

    func setCloud(_ enabled: Bool) async {
        await setSwitch { try await $0.setCloud(enabled) }
    }

    func setVoiceInAnswers(_ enabled: Bool) async {
        await setSwitch { try await $0.setVoiceInAnswers(enabled) }
    }

    /// N17: the external provider is a signed switch. A missing key blocks turning it on instead of failing later.
    func setExternalAI(_ enabled: Bool) async {
        if enabled, keyStore?.read() == nil {
            bedrockCheck = .missingKey
            settingsError = "Bitte zuerst einen Schlüssel für die externe KI eintragen."
            return
        }
        await setSwitch { try await $0.setExternalAI(enabled) }
    }

    /// Saves the key in the keychain (iCloud when the entitlement allows it, otherwise this device) and checks it with
    /// a small call that contains no chat content. Only a valid key turns the external switch on.
    @discardableResult
    func saveBedrockKey(_ key: String) async -> Bool {
        guard let keyStore else { return false }
        settingsError = nil
        do {
            let mode = try keyStore.save(key)
            keyModeText = Self.keyModeText(mode)
            hasBedrockKey = true
            bedrockCheck = nil
            let check = (await bedrockModel?.checkKey()) ?? .missingKey
            bedrockCheck = check
            if check == .ok { await setExternalAI(true) }
            return check == .ok
        } catch {
            settingsError = "Der Schlüssel ließ sich nicht im Schlüsselbund speichern."
            return false
        }
    }

    func checkBedrockKey() async {
        guard keyStore?.read() != nil else {
            bedrockCheck = .missingKey
            return
        }
        checkingKey = true
        bedrockCheck = nil
        defer { checkingKey = false }
        bedrockCheck = (await bedrockModel?.checkKey()) ?? .missingKey
    }

    func removeBedrockKey() async {
        keyStore?.delete()
        hasBedrockKey = false
        keyModeText = ""
        bedrockCheck = nil
        if settings.externalAI { await setExternalAI(false) }
    }

    /// One path for the three switches: write, read back, and on any failure keep the old value and say why.
    /// A swallowed error left the switch jumping back without a word (build 427).
    private func setSwitch(_ write: (AssistantAccess) async throws -> Void) async {
        guard let access else {
            settingsError = "Der Assistent ist noch nicht bereit. Bitte kurz warten und den Schalter erneut versuchen."
            return
        }
        settingsError = nil
        do {
            try await write(access)
            applySwitches(try await access.switches())
        } catch {
            settingsError = Self.settingsErrorText(error)
        }
        await reload(keepError: true)
    }

    /// Takes the three switches over from the signed document, so a read-back never disagrees with the file.
    private func applySwitches(_ switches: AssistantSwitches) {
        settings.enabled = switches.enabled
        settings.cloudEnabled = switches.cloudEnabled
        settings.voiceInAnswers = switches.voiceInAnswers
        settings.externalAI = switches.externalAI
    }

    /// The lab never touches a real keychain; its memory store must not look like an iCloud item in the settings.
    private static func keyModeText(_ mode: BedrockKeyStore.Mode) -> String {
        SchluesselSpeicher.auswahl(.aktuell) == .system ? mode.text : "nur im Labor-Arbeitsspeicher"
    }

    private static func settingsErrorText(_ error: any Error) -> String {        if let store = error as? GrantStoreError {
            return "Der Schalter blieb aus: \(store.errorDescription ?? "Die Freigaben ließen sich nicht schreiben.") "
                + "Die Assistent-Einrichtung und MCP teilen sich diese Datei."
        }
        return "Der Schalter blieb aus: \(error.localizedDescription)"
    }

    /// N16: the only per-chat switch. Reading is not blocked by anything else, so this is the whole management.
    func setExcluded(_ excluded: Bool, room: AssistantRoom) async {
        guard let access else {
            settingsError = "Der Assistent ist noch nicht bereit. Bitte kurz warten und es erneut versuchen."
            return
        }
        do {
            try await access.setExcluded(excluded, roomID: room.id)
            await reload(keepError: true)
            onExclusionsChanged?()
            await publishRoomSettings()
        } catch {
            settingsError = Self.settingsErrorText(error)
        }
    }

    // MARK: N11: settings between the user's own devices

    /// Creates the key once and shows its code for the second device.
    func prepareSync() async {
        guard let sync else { return }
        syncCode = await sync.createKey()
        syncConfigured = syncCode != nil
        syncStatus = syncCode == nil ? "Der Abgleich ließ sich nicht einrichten." : "Code auf dem anderen Gerät eingeben."
    }

    @discardableResult
    func applySyncCode(_ code: String) async -> Bool {
        guard let sync else { return false }
        let ok = await sync.setKey(code)
        syncConfigured = await sync.hasKey()
        syncStatus = ok ? "Code übernommen. Jetzt abgleichen." : "Der Code ist ungültig."
        return ok
    }

    /// Pulls the other device's settings when they are newer, otherwise publishes this device's.
    func syncNow() async {
        guard let grants, let sync, let putAccountData, let getAccountData else { return }
        guard await sync.hasKey() else { syncStatus = "Abgleich ist nicht eingerichtet."; return }
        do {
            let remote: SharedRoomSettings? = if let payload = await getAccountData() {
                await sync.open(payload)
            } else {
                nil
            }

            // One atomic read-modify-write. A revocation or block that landed while the network request was open
            // stays: the closure sees the current document, not a snapshot from before the wait.
            let applied = try await grants.mutate { document -> Bool in
                guard let remote else { return false }
                return RoomSettingsMerge.apply(remote, to: &document)
            }

            if applied, let remote {
                await reload()
                onExclusionsChanged?()
                syncStatus = "Vom anderen Gerät übernommen: \(remote.assistantExcludedRoomIDs.count) Chats ausgenommen."
                return
            }

            // Nothing newer on the server: publish this device's state. No write after the upload, so a change that
            // lands during the upload is not overwritten by an older snapshot.
            let document = try await grants.document()
            let stamp: Date
            if let existing = document.roomSettingsUpdatedAt {
                stamp = existing
            } else {
                stamp = try await grants.mutate { doc in
                    let now = Date()
                    doc.roomSettingsUpdatedAt = now
                    return now
                }
            }
            var local = localSettings(document)
            local.updatedAt = stamp
            guard let payload = await sync.seal(local) else {
                syncStatus = "Der Abgleich ließ sich nicht verschlüsseln."
                return
            }
            let saved = await putAccountData(payload)
            syncStatus = saved
                ? "Auf den Server geschrieben: \(local.assistantExcludedRoomIDs.count) Chats ausgenommen."
                : "Der Server hat den Abgleich nicht angenommen."
        } catch {
            syncStatus = error.localizedDescription
        }
    }

    /// Publishes this device's settings after a change, when a key exists. Nothing to do otherwise.
    private func publishRoomSettings() async {
        guard let grants, let sync, let putAccountData else { return }
        guard await sync.hasKey() else { return }
        guard let document = try? await grants.document() else { return }
        let local = localSettings(document)
        guard let payload = await sync.seal(local) else { return }
        _ = await putAccountData(payload)
    }

    private func localSettings(_ document: GrantDocument) -> SharedRoomSettings {
        SharedRoomSettings(roomCategories: document.roomCategories,
                           neverRoomIDs: Array(document.neverRoomIDs).sorted(),
                           assistantExcludedRoomIDs: Array(document.assistantExcludedRoomIDs).sorted(),
                           assistantExclusionsUpdatedAt: document.assistantExclusionsUpdatedAt,
                           updatedAt: document.roomSettingsUpdatedAt ?? .distantPast)
    }

    // MARK: History

    func deleteHistory() async {
        guard let engine else { return }
        await engine.clearHistory()
        lastAnswer = nil
        await reload()
    }

    func delete(_ entry: AssistantEntry) async {
        guard let engine else { return }
        await engine.delete(entryID: entry.id)
        await reload()
    }

    /// Sign-out: the history and the transcript cache go with the account.
    func reset() async {
        await finishSignOut()
    }

    /// Runs after `SignOutCleanup`: first wait for the run (it must not append history after the cleanup), then
    /// invalidate every cache and the signed grant store, so a later `mutate` cannot write the old grants back.
    func finishSignOut() async {
        cancel()
        if let task = runTask { _ = try? await task.value }
        runTask = nil
        running = false
        progressLine = ""
        await engine?.cancelMaintenance()
        await audit?.invalidate()
        await limits?.reset()
        await grants?.invalidate()
        await engine?.reset()
        await settingsStore?.invalidate()
        await store?.invalidate()
        entries = []
        lastAnswer = nil
        lastReadAt = nil
        UserDefaults.standard.removeObject(forKey: assistantLastReadKey)
        rooms = []
        await reload()
        lastAnswer = nil
    }
}
