import Foundation
import MNCore
import MatrixRustSDK
import MNAccess
import MNCockpit
import MNCockpitMatrix
import MNPushAbruf
import Observation
import os

/// The unified inbox: Matrix login, room list across all bridged networks, the open conversation and sending.
@MainActor @Observable
public final class InboxModel {
    public private(set) var state: InboxState = .signedOut
    public private(set) var rooms: [RoomSummary] = [] {
        didSet {
            roomsVersion &+= 1
            raumPraesenzAbgleichen()
            warmeChatsAbgleichen()
        }
    }
    public private(set) var selectedRoomID: String?
    public internal(set) var conversation: ConversationModel?
    /// The open chat and the chats left last that stay warm, oldest first (`WarmeChats`). Their views stay built, so a
    /// switch back shows them instead of building every row again.
    public internal(set) var warmeChats: [ConversationModel] = []
    #if DEBUG
    /// Room whose lab conversation must survive `selectRoom` (see `labSeedConversation`).
    private var labConversationRoom: String?
    #endif
    public private(set) var userID: String?
    /// The chosen inbox filters; "Alle" while nothing is chosen. Survives a restart in `preferences`.
    public var filter: InboxFilterSelection = .all {
        didSet {
            preferences.selectedFilters = filter.filters
            preferences.selectedLabels = filter.labels.intersection(preferences.labels.ids)
            if oldValue != filter { releaseHeldRoom() }
        }
    }
    public let preferences: InboxPreferences
    public var search = "" {
        didSet { if oldValue != search { releaseHeldRoom() } }
    }
    public private(set) var messageHits: [SearchHit] = []
    public var errorMessage: String?
    /// A destructive chat action that waits for its confirmation; the dialog names service and chat.
    public private(set) var pendingChatAction: PendingChatAction?
    /// What became of the last chat action, for the notice the user sees.
    public var chatActionNotice: ChatActionNotice?
    public private(set) var debugError: String?
    /// The server no longer accepts this login. It does not heal by itself: only a new sign-in brings the sync back.
    public private(set) var needsSignIn = false
    /// Why a new sign-in is needed, when it is more than an expired login (the start check's identity mismatch).
    /// Nil for the usual expired session, so the banner keeps its short wording.
    public private(set) var signInReason: String?
    public private(set) var pushRuleState: PushRuleState = .idle
    /// Counters for the local key diagnosis; stays on this device and holds no content.
    public let keyDiagnostics = KeyDiagnostics()
    /// Device, cross-signing and backup as last read locally; nil before the first read.
    public private(set) var keyStatus: KeyStatus?
    /// Recovery, cross-signing and backup together with what this device can reach; nil before the first read.
    public private(set) var keySetup: KeySetupStatus?
    /// Set when the SDK reports a one-time key uploaded twice: a sign of two devices with the same identity.
    public var duplicateKeyWarning: String?
    /// True between a login and the recovery decision on a new device: the sync waits, so nothing is read first.
    public private(set) var recoveryRequired = false
    /// The key shown once after setup. Held only until the user confirms that it is saved, never logged or written.
    public private(set) var newRecoveryKey: String?
    /// Progress words while a recovery is created; nil when idle.
    public private(set) var keySetupProgress: String?
    /// A setup or recovery error in the user's words; cleared when the next attempt starts.
    public private(set) var keySetupError: String?
    /// True when the recovery opened but this device's keys differ from the server's copy, so the key alone cannot
    /// sign it. The settings pages then offer the guarded rebuild of the local crypto store.
    public private(set) var deviceKeyMismatch = false
    /// True while the key from the current "Gerät signieren" entry is still in memory for the confirmed rebuild.
    /// It is never written, logged or shown; cancelling, signing out or finishing drops it.
    public private(set) var canRebuildWithPendingKey = false
    @ObservationIgnored private var pendingRecoveryKey: String?
    @ObservationIgnored private var pendingKeyAblauf: Task<Void, Never>?
    public enum ReparaturEingabe: String, Identifiable {
        case passwort, schluessel
        public var id: String { rawValue }
    }
    public private(set) var geraetReparaturLaeuft = false
    /// The whole settings action, including the in-place signing before any new device: the button stays disabled.
    public private(set) var reparaturKnopfLaeuft = false
    public private(set) var reparaturEingabe: ReparaturEingabe?
    @ObservationIgnored private var reparaturAbgebrochen = false
    @ObservationIgnored private var reparaturAntwort: CheckedContinuation<String?, Never>?

    public func reparaturAntworten(_ wert: String?) {
        reparaturEingabe = nil
        let antwort = reparaturAntwort
        reparaturAntwort = nil
        antwort?.resume(returning: wert)
    }

    public func reparaturAbbrechen() {
        reparaturAbgebrochen = true
        reparaturAntworten(nil)
    }

    private func reparaturFragen(_ eingabe: ReparaturEingabe) async -> String? {
        // One open question at a time: a second one would orphan the first continuation.
        guard !reparaturAbgebrochen, reparaturAntwort == nil else { return nil }
        return await withCheckedContinuation { antwort in
            reparaturAntwort = antwort
            reparaturEingabe = eingabe
        }
    }

    /// One action from Settings. The recovery key is asked once: an ordinary unsigned device signs itself with it in
    /// place. Only a proven key mismatch needs a new device, which then reuses the same key. A password is requested
    /// only for a server password-UIA challenge.
    @discardableResult
    public func repariereGeraet() async -> Bool {
        guard !keySetupBusy, !geraetReparaturLaeuft, !reparaturKnopfLaeuft else { return false }
        // Reset only here: a page left during the in-place signing must still cancel the token repair after it.
        reparaturAbgebrochen = false
        reparaturKnopfLaeuft = true
        defer { reparaturKnopfLaeuft = false }
        if !deviceKeyMismatch {
            guard let raw = await reparaturFragen(.schluessel), await recoverKeys(with: raw) else { return false }
            if keyStatus?.crossSigning == .verified { return true }
            guard deviceKeyMismatch, pendingRecoveryKey != nil, !reparaturAbgebrochen else { return false }
        }
        // Captured now: the teardown of the old client clears the retained key before the new device needs it.
        let gemerkt = pendingRecoveryKey
        return await repariereGeraet(passwort: { [weak self] in await self?.reparaturFragen(.passwort) },
                                     schluessel: { [weak self] in
                                         if let gemerkt { return gemerkt }
                                         return await self?.reparaturFragen(.schluessel)
                                     })
    }

    /// Visible when a device could not be signed out although the switch itself succeeded or was rolled back.
    public private(set) var deviceCleanupWarning: String?
    #if DEBUG
    /// Lab only: forces the repair to fail after the new login, to exercise the rollback.
    public var labFailRepairAfterLogin = false
    /// Lab only: forces the backup gate's answer, to exercise the refusal without breaking a real backup.
    public var labBackupGateOverride: StoreRebuildGate.Decision?
    /// Lab only: lets the invented "device existed before the identity" case start without a store (the real app
    /// refuses that, see `missingCryptoStoreText`).
    public var labAllowFreshStoreAdoption = false
    /// Lab only: the first backup check passes, the binding second one after the sync stop fails.
    public var labGateFailOnSecondCheck = false
    var labGateChecks = 0
    /// Lab only: stops right after the new session is adopted, as a crash after `store.save` would.
    public var labStopAfterSave = false
    /// Lab only: makes storing the new token fail, to exercise the orphan-device cleanup.
    public var labFailNewTokenSave = false
    /// Lab only: performs the file part of the crash restore, so a test can compare the old WAL before SQLite opens
    /// the database.
    public func labRestoreStoreFiles() {
        restoreRenamedFromDisk()
    }

    /// Lab only: drops the running client without touching session or store, as a process death would.
    public func labAbandonClient() async {
        await stopSync()
        tearDown()
        client = nil
        syncService = nil
    }
    #endif
    /// Visible warning when the throwaway password-check device could not be signed out.
    public private(set) var resetProbeWarning: String?

    #if DEBUG
    /// Test hook at the client boundary: replaces only the throwaway login, not the reset flow.
    @ObservationIgnored public var passwordLoginCheck: ((String) async -> Bool)?
    #endif
    /// True while a setup, recovery or backup call runs.
    public private(set) var keySetupBusy = false
    /// Bumped on every key-status read; an older read that finishes later must not overwrite a newer one.
    private var keyStatusGeneration = 0

    /// roomID, source line, sender, body, whether it stands for a new message
    @ObservationIgnored public var onNotify: ((String, String, String, String, Bool) -> Void)?
    /// A new message in the chat on screen: no notification goes out for it, the host plays its in-app sound instead.
    @ObservationIgnored public var onNachrichtImOffenenChat: ((String) -> Void)?
    /// An own message in the open chat was confirmed by the server or failed to send.
    @ObservationIgnored public var onSendeergebnis: ((Sendeergebnis) -> Void)?
    /// A live reaction on one of the user's own messages that may be shown. The host decides toast or system
    /// notification; the inbox has already applied mute, archive, snooze, policy, the setting and the open-chat rule.
    @ObservationIgnored public var onReactionHint: ((Reaktionshinweis) -> Void)?
    /// One sync subscription per joined room, for `m.reaction` only. Cancelled on sign-out and for rooms that leave.
    @ObservationIgnored private var reactionHandles: [String: TaskHandle] = [:]
    @ObservationIgnored private var reactionListeners: [String: ReaktionsListener] = [:]
    @ObservationIgnored private var redactionListeners: [String: (listener: ReaktionsListener, handle: TaskHandle)] = [:]
    /// Event ids already handled, persisted so a restart or reconnect cannot repeat a hint.
    @ObservationIgnored private let reactionSeen = ReaktionshinweisGedaechtnis()
    /// Events whose target is being looked up right now, so a repeated sync cannot start the same work twice.
    @ObservationIgnored private var reactionInFlight: Set<String> = []
    /// Resolved target messages, bounded. Two reactions on the same message cost one look-up, not two.
    @ObservationIgnored private var reactionTargets: [String: Reaktionsziel] = [:]
    @ObservationIgnored private var reactionTargetOrder: [String] = []
    /// Newest live foreign reaction per room, before `LastMessageLookUp` finishes: keeps the read watermark from
    /// hiding it and names the event id for the server-side `m.read.private` receipt.
    @ObservationIgnored var letzteReaktionen: [String: (eventID: String, date: Date)] = [:]
    @ObservationIgnored public var onUnreadChange: (() -> Void)?
    /// Where the app removes delivered notifications. In production the Mac and iPhone bring their own store;
    /// the tests bring a recording one. Carries only room ids, never a sender or a text.
    @ObservationIgnored public var raumMitteilungen: (any RaumMitteilungen)?
    /// A chat was read here or on another device: the host removes this room's delivered notifications and sets the
    /// badge. Fires on the local read, on a read mark from the account and when the server's count falls to zero.
    @ObservationIgnored public var onRoomRead: ((String) -> Void)?
    /// Called before the sign-out clears anything, so a host that owns a socket can close it first.
    @ObservationIgnored public var onSignOut: (() async -> Void)?
    /// Called after the sign-out removed the files and keys, so no cache can resurrect them.
    @ObservationIgnored public var onSignOutFinished: (() async -> Void)?
    /// Test seam for the single-event server check. Production leaves it nil and uses the ephemeral URLSession.
    @ObservationIgnored var mcpEventTransport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    /// Asks the host whether a room is currently visible to the user (suppresses its notifications).
    @ObservationIgnored public var isRoomVisible: ((String) -> Bool)?
    #if DEBUG
    /// Lab only: the chat with this id has taken its receipt decision while opening (`ConversationModel.open`).
    @ObservationIgnored var labOeffnungEntschieden: ((String) -> Void)?
    /// Lab only: the rooms each room list diff named, so a lab sees whether the SDK sent one.
    @ObservationIgnored var labDiffRaeume: (([String]) -> Void)?
    /// Lab only: suspends a real summary read before publication to reproduce an overlapping leave diff.
    @ObservationIgnored var labNachRaumLesung: (@MainActor () async -> Void)?
    #endif
    /// The local voice-preview queue; nil until the host injects local speech recognition.
    @ObservationIgnored var sprachvorschauLauf: SprachvorschauLauf?
    /// One pending redraw for answers of the voice preview queue (`sprachvorschauBuendeln`).
    @ObservationIgnored var sprachvorschauAuftrag: Task<Void, Never>?
    /// The durable transcript cache. The app uses the shared instance, tests and labs inject their own temporary one,
    /// so `logout()` can clear the same store the chat rows wrote to.
    @ObservationIgnored public var abschriftAblage = AbschriftAblage.geteilt
    /// The media cache `logout()` clears. The app uses the shared one; a test injects a temporary folder so signing out
    /// never deletes the real cache of the machine running the test (review F5).
    @ObservationIgnored public var medienCache = MedienCache.shared

    @ObservationIgnored private let store: SessionStore
    /// Read once: the session sits in the keychain and some readers run per room.
    @ObservationIgnored lazy var session: StoredSession? = store.load()
    /// Pause between the start's keychain reads when the keychain did not answer; tests set it to zero.
    @ObservationIgnored var sitzungsLesepause: Duration = .seconds(2)
    /// Homeserver of the stored session; nil without one. Lets a lab login tell its own session from the real one.
    public var storedHomeserver: String? { session?.homeserverURL }
    @ObservationIgnored private let dataDirectory: URL
    /// One outbox for every chat: a failed attachment belongs to the message, not to the view that was open.
    @ObservationIgnored public let ausgang: Sendeausgang
    /// Already uploaded files, so the same file is not uploaded twice. No file names, no content, expiring.
    @ObservationIgnored public let medienIndex: MedienIndex
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let extensionSession: SharedExtensionSession
    @ObservationIgnored private let extensionSpiegel: ExtensionSpiegelSchreiber
    @ObservationIgnored private let merkerSpeicher: MitteilungsMerkerSpeicher
    @ObservationIgnored private let entwurfAblage: EntwurfAblage
    @ObservationIgnored var tippAktivitaet: TippAktivitaet = .shared
    @ObservationIgnored private let signOutCleanup: SignOutCleanup
    @ObservationIgnored private let repairTokens: RepairTokenStore
    @ObservationIgnored private var client: Client?
    @ObservationIgnored private var syncService: SyncService?
    /// Stopped while the iPhone app is in the background (`SyncImHintergrund`).
    @ObservationIgnored private var hintergrundSync = SyncImHintergrund()
    /// The client `Client.pause()` released for the background; resumed in front, dropped with the client.
    @ObservationIgnored private var pausierterClient: Client?
    /// Overlapping borrows of `pausierterClient` (Review N3).
    @ObservationIgnored private let leihzaehler = Leihzaehler()
    /// Every `pause()` and `resume()` of the client, one after another (#81, `Hintergrundpause.nacheinander`).
    @ObservationIgnored private let speicherreihe = Sendereihe()
    /// Background sends one after another (Review W2-G4b M1).
    @ObservationIgnored private let sendereihe = Sendereihe()
    /// Background sends still open, and those that went out after their caller heard "unterwegs", by chat and text.
    @ObservationIgnored private var offeneSendungen: Set<String> = []
    @ObservationIgnored private var spaetGesendet: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var sendevorschauHandle: TaskHandle?
    @ObservationIgnored private var geleseneVorschau: [String: String] = [:]
    @ObservationIgnored private var syncStateHandle: TaskHandle?
    /// Account-data observer for the push rules, the one account-data type the SDK lets us subscribe to.
    @ObservationIgnored private var pushRulesHandle: TaskHandle?
    @ObservationIgnored private var authErrorHandle: TaskHandle?
    @ObservationIgnored private var duplicateKeyHandle: TaskHandle?
    /// The to-device subscription for the key question between the account's own devices.
    @ObservationIgnored private var schluesselhilfeHandle: TaskHandle?
    /// When each session was last asked for, so a retry loop does not repeat the same question.
    @ObservationIgnored private var schluesselGefragt: [String: Date] = [:]
    #if DEBUG
    /// Lab only: counts of the key question between own devices. No content, no session id, no key.
    public private(set) var labSchluesselAnfragen = 0
    public private(set) var labSchluesselAntworten = 0
    public private(set) var labSchluesselAntwortEmpfangen = 0
    #endif
    /// Minimum gap between two questions for the same session.
    static let schluesselFrageAbstand: TimeInterval = 600
    @ObservationIgnored private var syncRestartTask: Task<Void, Never>?
    /// The logged-in client whose sync waits for the recovery decision on a new device.
    @ObservationIgnored private var recoveryClient: Client?
    /// Keeps the SDK progress listener alive for the running setup call.
    @ObservationIgnored private var recoveryListener: RecoveryProgressBridge?
    @ObservationIgnored private var syncRestarts = 0
    @ObservationIgnored private var syncRunningSince: ContinuousClock.Instant?
    @ObservationIgnored private var syncShortRuns = 0
    /// First refusal of a soft logout the sync has not recovered from.
    @ObservationIgnored private var softLogoutSince: ContinuousClock.Instant?
    @ObservationIgnored private var lastSoftLogout: ContinuousClock.Instant?
    @ObservationIgnored private var roomListResult: RoomListEntriesWithDynamicAdaptersResult?
    @ObservationIgnored private var roomListPages = 1
    @ObservationIgnored private var savedNotificationSources: [String: String] = [:]
    @ObservationIgnored private var notificationSourcesTask: Task<Void, Never>?
    private static let roomListPageSize: UInt32 = 200
    @ObservationIgnored private var sdkRooms: [Room] = []
    /// The ids of `sdkRooms`, in the same order. Each id is an SDK call; the index is rebuilt from these on every diff.
    @ObservationIgnored private var sdkRoomIDs: [String] = []
    /// Rows whose membership `aktualisiereListenmitgliedschaften` has read since they were listed.
    @ObservationIgnored private var mitgliedschaftGelesen: Set<String> = []
    /// The same rooms by id. A chat switch must not walk the whole list through the SDK to find one room.
    @ObservationIgnored private var sdkRoomIndex: [String: Room] = [:]
    /// Rooms with someone typing right now, for the list preview ("tippt…"). Subscribed for the top of the list only.
    public private(set) var tippendeRaeume: Set<String> = []
    @ObservationIgnored private var typingHandles: [String: TaskHandle] = [:]
    @ObservationIgnored private var typingAblauf: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var listenEmpfaenger: RoomListListener?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private(set) var listenMitgliedschaftTasks: [String: (RoomMembership, Task<Void, Never>)] = [:]
    /// One shot when the last short key wait in the room list is over; the rows then say "missing" without a tick.
    @ObservationIgnored private var keyWaitRefresh: Task<Void, Never>?
    @ObservationIgnored private var initialLoadDone = false
    @ObservationIgnored private var pendingJoins = PendingJoins()
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    /// Rooms subscribed until the sync reports their join, see `followJoins`.
    @ObservationIgnored private var followedJoins: Set<String> = []
    /// A room update during a run, whose room the run may have passed already.
    @ObservationIgnored private var joinsAskedAgain = false
    /// Finds the last message of rooms the room list stops short of.
    @ObservationIgnored private let lastMessages = LastMessageResolver<LastMessageSource>(lookUp: LastMessageLookUp.run)
    /// Bridges that were logged in from this app; lets an empty service still show its tile.
    private var bridgedNetworks: Set<String> = [] { didSet { dienstStand &+= 1 } }
    private static let bridgedNetworksKey = "messingno.bridgedNetworks.v1"
    /// Services this account ever connected. They keep the "Getrennt" hint with the way back in Settings even after
    /// a logout removed their chats; the hint must not depend on a room that is gone by design.
    @ObservationIgnored private var knownServices: Set<String> = []
    private static let knownServicesKey = "messingno.knownServices.v1"
    /// Last confirmed bridge login per service. A failed refresh keeps it, so an outage is not a logout.
    private static let loggedInBridgesKey = "messingno.loggedInBridges.v1"
    /// Every login of the bridged services, keyed by `Network.rawValue`: one entry per account, see `BridgeLogin`.
    /// Filled from the bridge's `whoami` and from its personal filtering spaces; never invented.
    public private(set) var bridgeLogins: [String: [BridgeLogin]] = [:] {
        didSet {
            dienstStand &+= 1
            conversation?.eigeneGhosts = eigeneGhosts
            // A login learned after the list was built changes which rows a ghost reads (`GhostLesestand`).
            let vorher = Eigenschaft.eigeneGhosts(logins: oldValue.values.flatMap { $0 }, eigeneKennung: userID)
            if vorher != eigeneGhosts, !sdkRooms.isEmpty { scheduleRefresh() }
        }
    }
    /// Login names the user set; the bridge's own names arrive with every `whoami`.
    private var loginNames: [String: String] = [:] { didSet { dienstStand &+= 1 } }
    var dienstwahl = DienstAuswahl() {
        didSet {
            guard oldValue != dienstwahl else { return }
            releaseHeldRoom()
            if !kindFilter.isEmpty { kindFilter = [] }
        }
    }
    /// The kind switch inside the selected service: direct chats, channels or groups. Empty shows every kind and is
    /// the only state while no single service is selected. It never changes the service or login filter.
    public var kindFilter: Set<RoomKind> = []
    /// `m.bridge` per room: the one source of a bridged room's chat kind, see `RoomClassifier`.
    @ObservationIgnored private var bridgeRooms = BridgeRoomIndex()
    private static let bridgeRoomsKey = "messingno.bridgeRooms.v1"
    /// Rooms the app last saw joined, with their service. A deletion that arrived while the app was closed is still
    /// recognised; old stock that was already left before this build is not (docs/GELOESCHTE-CHATS.md).
    @ObservationIgnored private var joinedRoomHistory: [String: String] = [:]
    private static let joinedRoomsKey = "messingno.joinedRooms.v1"
    /// Rooms the app removed itself. Their leave must not read as a service-side deletion and double-handle.
    @ObservationIgnored private var removalInFlight: Set<String> = []
    /// Rooms whose removal is deferred because the client has no server room, each reported once per run. The
    /// retry stays: local data may not go without the server's confirmation. Internal for the test.
    @ObservationIgnored var ohneServerraumGemeldet: Set<String> = []
    /// Rooms the user or the detector removed. They stay hidden only while they are really gone (left/banned); a
    /// rejoined or newly invited room leaves the set at once. The ids also leave when the SDK drops the room.
    @ObservationIgnored private var removedByUser: Set<String> = []
    /// "Du wurdest entfernt." per room, so the note survives a refresh and a restart. Cleared when the user rejoins.
    @ObservationIgnored private var removalNotices: [String: String] = [:]
    private static let removalNoticesKey = "messingno.removalNotices.v1"
    /// Rooms a logout still has to remove, and rooms of a network without a login. Persisted: a restart or a later
    /// sync must not bring those chats back (docs/MEHRFACHKONTEN.md, "Abmelden").
    @ObservationIgnored private var cleanup = BridgeCleanupState()
    private static let bridgeCleanupKey = "messingno.bridgeCleanup.v1"
    /// Rooms a logout only hid, per login. Persisted: a restart or a later sync must not bring them back, and the
    /// same login releases them when it answers again. Only "Entfernen und Daten löschen" leaves rooms
    /// (`cleanup.pendingRemovals`). See `HiddenBridgeRooms`.
    @ObservationIgnored var hiddenRooms = HiddenBridgeRooms()
    private static let hiddenRoomsKey = "messingno.hiddenBridgeRooms.v1"
    /// Logins and services kept although `whoami` stopped listing them, because nothing proves a logout. Their chats
    /// stay and Settings marks the service. Persisted, so a restart keeps chats and mark. See `BridgeStoerung`.
    /// An input of the service entries (`isServiceReachable`), so it bumps their cache stand.
    private(set) var stoerung = BridgeStoerung() { didSet { dienstStand &+= 1 } }
    private static let bridgeStoerungKey = "messingno.bridgeStoerung.v1"
    /// Test seam: a room's membership as the client knows it. Nil asks the SDK; an unknown room answers nil.
    @ObservationIgnored var raumMitgliedschaftAntwort: (@MainActor (String) -> RoomMembership?)?
    /// Test seam for slow or incomplete membership sender reads; production reads the SDK's own member event.
    @ObservationIgnored var raumAbsenderAntwort: (@MainActor (String) async -> String?)?
    /// Networks whose bridge answered this run. A network nobody answered for is unknown, never "without a login".
    /// An input of the tiles (`loginListeEindeutig`) and of the rail cleanup, so it bumps the entry stand and is
    /// observed. Written through `merkeAntworten` only, so an unchanged set notifies nobody.
    private var bridgeAnswers: Set<String> = [] { didSet { dienstStand &+= 1 } }
    /// The size of each network's login list in its last successful answer, kept across runs. Until the bridge
    /// answers again (or when it keeps failing) a list of at most one login is still a good basis for pairing a web
    /// account (`loginListeEindeutig`): a second login splits the tile again with the next answer. Only the size is
    /// stored, no login, name or chat.
    /// Rises with every sign-out: a bridge refresh that started for the old account writes nothing afterwards.
    @ObservationIgnored private var kontoGeneration = 0
    private var bestaetigteLoginZahl: [String: Int] = [:] {
        didSet {
            dienstStand &+= 1
            defaults.set(bestaetigteLoginZahl, forKey: Self.loginZahlKey)
        }
    }
    private static let loginZahlKey = "messingno.bestaetigteLoginZahl.v1"
    /// A complete room list arrived once in this run: the sync runs and no page is outstanding. Before it, a service
    /// without rooms is merely not loaded; nothing may count as gone (`bereinigeRailAltbestand`).
    public private(set) var ersteRaumlisteDa = false
    /// The start cleanup (pending removals and orphaned rooms) runs once per start.
    @ObservationIgnored private var retryRan = false
    @ObservationIgnored private var orphansRan = false
    @ObservationIgnored private var cleanupInFlight = false
    @ObservationIgnored private var bridgeSchedule = BridgeRoomSchedule()
    @ObservationIgnored private var bridgeFetchTask: Task<Void, Never>?
    /// The service-side mute (`com.beeper.mute`) of the bridged services, read only. See `BridgeMuteFetch`.
    @ObservationIgnored private var muteSchedule = BridgeMuteSchedule()
    /// A pending lift of the Matrix push rule at the end of a service mute, per room.
    @ObservationIgnored private var serviceMuteExpiry: [String: (end: Int64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var muteReadTask: Task<Void, Never>?
    /// The server's own upload ceiling for the send check. Read on every attachment send: it is one small request and
    /// the answer is the only truth — a limit raised on the server (the 413 case) must work on the next try, without
    /// a restart. A failed read falls back to the last known value instead of blocking a send.
    func serverUploadGrenze() async -> Int64? {
        if let medienkonfigurationLauf { return await medienkonfigurationLauf.value.uploadSize }
        guard let session else { return medienkonfiguration?.uploadSize }
        let transport = medienKonfigurationTransport
            ?? { try await URLSession(configuration: .ephemeral).data(for: $0) }
        let lauf = Task {
            await MedienkonfigurationAbruf.laden(homeserver: session.homeserverURL,
                                                 accessToken: session.accessToken, transport: transport)
        }
        medienkonfigurationLauf = lauf
        let ergebnis = await lauf.value
        medienkonfigurationLauf = nil
        if ergebnis.uploadSize != nil { medienkonfiguration = ergebnis }
        return ergebnis.uploadSize ?? medienkonfiguration?.uploadSize
    }

    /// Stands in for the network in tests.
    @ObservationIgnored var bridgeFetchTransport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    /// Stands in for the private receipt of a silent read in tests (`markiereStillGelesen`): room and event.
    @ObservationIgnored var privateQuittungTransport: ((String, String) async -> Bool)?
    /// Stands in for the client borrow of a silent read in tests: called once per borrow, false means the background
    /// window ran out before the work could run.
    @ObservationIgnored var leiheTransport: (() -> Bool)?
    /// Stands in for the homeserver of a silent read in tests: the `/messages` look-up and the hand-written receipt.
    @ObservationIgnored var quittungsServerTransport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    /// How long a silent read waits for the server's newest event before it notes the receipt for later.
    @ObservationIgnored var stillesLesenFrist: Duration = .seconds(5)
    /// How long one private receipt may take before it stays noted for the next run (Nachreview A N1).
    @ObservationIgnored var quittungsSendefrist: Duration = .seconds(20)
    /// Stands in for the media-config request in tests.
    @ObservationIgnored var medienKonfigurationTransport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?
    /// The homeserver's own upload ceiling (`m.upload.size`). Read once per session; a server without the endpoint
    /// stays unknown and the send then checks only app and service limit.
    @ObservationIgnored private var medienkonfiguration: Medienkonfiguration?
    @ObservationIgnored private var medienkonfigurationLauf: Task<Medienkonfiguration, Never>?
    @ObservationIgnored private var loggedBridgeCounts: BridgeRoomCounts?
    @ObservationIgnored private var loggedActivityCounts: RoomActivityCounts?
    /// Sends one event JSON as-is, outside the SDK's send queue: the path for handing the server a file it already
    /// holds (same mxc URI) without uploading it again. The caller has confirmed an unencrypted room right before; the
    /// transaction id is stable per target, so a repeated PUT after a timeout cannot create a second event.
    func sendeRohesEreignis(raum: String, inhalt: String, transaktion: String) async -> RohErgebnis {
        guard let session else { return .abgelehnt }
        let base = session.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var komponenten = URLComponents(string: base) else { return .abgelehnt }
        // URLComponents encodes the path itself; pre-encoding would escape the percent sign again.
        komponenten.path += "/_matrix/client/v3/rooms/\(raum)/send/m.room.message/\(transaktion)"
        guard let url = komponenten.url else { return .abgelehnt }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 30
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(inhalt.utf8)
        let transport = medienVersandTransport ?? { try await URLSession(configuration: .ephemeral).data(for: $0) }
        guard let (daten, antwort) = try? await transport(request), let http = antwort as? HTTPURLResponse else {
            return .unklar // timeout or lost connection: the server may have taken the event
        }
        return Self.rohErgebnis(status: http.statusCode, daten: daten)
    }

    nonisolated static func rohErgebnis(status: Int, daten: Data = Data()) -> RohErgebnis {
        switch status {
        case 200:
            // The server names the event it created. Without the id a direct send would later arrive as an own message
            // without a transaction id and could not be told apart from one of another device (S4).
            let objekt = (try? JSONSerialization.jsonObject(with: daten)) as? [String: Any]
            return .gesendet(ereignisID: objekt?["event_id"] as? String)
        case 429, 500...599:
            return .unklar
        default:
            return .abgelehnt
        }
    }

    /// Whether the server still holds this mxc: true (200/206), false (404), nil (unknown: network, auth, other).
    func medienVorhanden(mxc: String) async -> Bool? {
        guard let session, mxc.hasPrefix("mxc://") else { return nil }
        let teile = mxc.dropFirst("mxc://".count).split(separator: "/", maxSplits: 1).map(String.init)
        guard teile.count == 2 else { return nil }
        let base = session.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var komponenten = URLComponents(string: base) else { return nil }
        komponenten.path += "/_matrix/client/v1/media/download/\(teile[0])/\(teile[1])"
        guard let url = komponenten.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        // Only the status line is wanted. `bytes(for:)` returns after the headers and the body is never read; the
        // session is cancelled at once, so a server that ignores `Range` cannot make the app download the file.
        let statusTransport = medienStatusTransport ?? { anfrage in
            let sitzung = URLSession(configuration: .ephemeral)
            defer { sitzung.invalidateAndCancel() }
            let (_, antwort) = try await sitzung.bytes(for: anfrage)
            guard let http = antwort as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return http
        }
        guard let http = try? await statusTransport(request) else { return nil }
        switch http.statusCode {
        case 200, 206: return true
        case 404: return false
        default: return nil
        }
    }

    /// Stands in for the existence check's status request in tests.
    @ObservationIgnored var medienStatusTransport: (@Sendable (URLRequest) async throws -> HTTPURLResponse)?
    /// Stands in for the raw event send in tests.
    @ObservationIgnored var medienVersandTransport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?

    /// Stand in for the network in tests.
    @ObservationIgnored var pushRuleTransport: PushRuleSync.Transport?
    /// Device-to-device settings over account data; nil while signed out.
    @ObservationIgnored private var settingsSync: SettingsSync?
    /// Set when this build must not write the settings document (a newer app's format). Shown on the settings page.
    public private(set) var settingsSyncNotice: String?
    /// Rooms the user muted by hand, read from the account's push rules. The SDK's cached room info follows a rule
    /// written by another device only once something asks for it, so the list is read on a beat.
    @ObservationIgnored private var mutedRooms: Set<String> = []
    @ObservationIgnored private var muteListKnown = false
    /// Stand in for the network in tests.
    @ObservationIgnored var accountDataTransport: ((URLRequest) async throws -> (Data, URLResponse))?
    @ObservationIgnored var policyWriter: ((String) async throws -> Void)?
    @ObservationIgnored var policyReader: (() async throws -> Data?)?
    /// The choice on its way to the server. Rules and this device's notifications only follow what was saved, so a
    /// choice the server never took leaves nothing behind.
    private var pendingPolicy: NotificationPolicy?
    @ObservationIgnored private var policySave: Task<Void, Never>?
    /// Set once this session knows what the server holds. Until then the copy here can be old, and no rule follows it.
    /// Whether this session knows the server's setting. Until then the copy here decides nothing and no choice is taken.
    public internal(set) var policyHeardFromServer = false
    /// The global reaction rule did not reach the server. Room rules can be fine while the phone then misses
    /// closed-app hints only.
    public private(set) var reactionRuleFailed = false
    /// The reaction rule is checked once per session even when the account has no saved notification setting: hints
    /// are on by default, so the phone needs the rule without the user touching a switch first.
    @ObservationIgnored private var reactionRuleChecked = false
    /// The moment the sync first stood ready in this session. A delta sync after a pause may replay older events; a
    /// reaction before this moment is not live news.
    @ObservationIgnored private var syncReadyAt: Date?
    /// Counts the choices, so that an answer to a read from before one of them is dropped.
    @ObservationIgnored private var policyChoices = 0
    @ObservationIgnored private var ruleFailureTold = false
    @ObservationIgnored private var choiceAwaitsRules = false
    @ObservationIgnored private var policyReadTask: Task<Void, Never>?
    @ObservationIgnored private var pushRuleTask: Task<Void, Never>?
    @ObservationIgnored private var pushRuleRun = 0
    @ObservationIgnored private var pushRulesAskedAgain = false
    /// What the last finished run reached, so that only a real change in the rooms starts another.
    @ObservationIgnored private var pushRuleTarget: PushRuleSync.Target?
    /// Test seam: the retry tests move the due time instead of sleeping until it passes.
    @ObservationIgnored var pushRuleRetryAt: ContinuousClock.Instant?
    @ObservationIgnored var pushRuleRetryWait = InboxModel.firstRuleRetry
    /// Runs when the setting came from another device, which goes first, see `takeNotificationPolicy`.
    @ObservationIgnored private var remotePolicyTask: Task<Void, Never>?
    @ObservationIgnored private var policyReadAt: ContinuousClock.Instant?
    private static let policyReadSpacing = Duration.seconds(30)
    static let otherDeviceHeadStart = Duration.seconds(60)
    private static let firstRuleRetry = Duration.seconds(30)
    private static let longestRuleRetry = Duration.seconds(3600)

    /// Locally saved messages (bookmarks); stored in UserDefaults, never sent anywhere.
    public struct Bookmark: Identifiable, Codable, Sendable, Equatable {
        public let id: String
        public let roomID: String
        public let roomName: String
        public let sender: String
        public let body: String
        public let timestamp: Date
    }
    public private(set) var bookmarks: [Bookmark] = []
    private static let bookmarksKey = "messingno.bookmarks.v1"
    /// Unsent composer text per room, kept locally so a draft survives chat switches.
    @ObservationIgnored private var drafts: [String: String] = [:]
    @ObservationIgnored private var entwurfSchreiben: Task<Void, Never>?
    private static let draftsKey = "messingno.drafts.v1"
    /// Last message time we have seen/read per room; older re-synced unread counts stay cleared.
    @ObservationIgnored private(set) var readWatermarks: [String: Date] = [:]
    /// Rooms whose unread was checked against the user's own ghosts (`GhostLesestand`), and the checks on their way.
    @ObservationIgnored private(set) var ghostStaende: [String: GhostLesestand.Stand] = [:]
    @ObservationIgnored private var ghostPruefungen: Set<String> = []
    @ObservationIgnored private var ghostNachpruefen: Set<String> = []
    /// Ceilings of the look-ups (review M2, N2): at most `ghostGleichzeitig` at once, each started `ghostStaffel` after
    /// the one before, so a cold start with many unread chats asks a few at a time. A failed one is tried again after
    /// each of `ghostWiederholungen`; the answers that change a count are applied in one refresh `ghostEntprellung`
    /// later. Settable for tests.
    nonisolated static let ghostGleichzeitig = 3
    @ObservationIgnored var ghostStaffel: Duration = .milliseconds(250)
    @ObservationIgnored var ghostWiederholungen: [Duration] = [.seconds(2), .seconds(8)]
    @ObservationIgnored var ghostEntprellung: Duration = .milliseconds(500)
    @ObservationIgnored private var ghostLaufend = 0
    @ObservationIgnored private var ghostWartende: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var ghostNaechsterStart: ContinuousClock.Instant?
    @ObservationIgnored private var ghostNeuaufbau: Task<Void, Never>?
    /// The most look-ups that ran at once (tests).
    @ObservationIgnored private(set) var ghostHoechstGleichzeitig = 0
    private static let readWatermarksKey = "messingno.readWatermarks.v1"
    private static let statusSeenKey = "messingno.statusSeen.v1"
    /// Chats the user marked unread by hand, with the time of that choice. The SDK's own unread count does not follow
    /// the account flag, so the row is kept unread from here until the chat is read again.
    @ObservationIgnored private var markedUnread: [String: Date] = [:]
    private static let markedUnreadKey = "messingno.markedUnread.v1"
    private static let vorgemerkteQuittungenKey = "messingno.vorgemerkteQuittungen.v2"
    /// Unbound notes of lab builds of this branch before 8.11.2026; never read, only removed on sign-out.
    private static let alteVorgemerkteQuittungenKey = "messingno.vorgemerkteQuittungen.v1"
    /// Chats "Neue Nachricht" started on this device. An empty chat of this kind asks for the first message; it does
    /// not claim that the bridge lost its history. Kept across starts, so the wording stays true after a restart.
    public private(set) var createdRooms: Set<String> = []
    private static let createdRoomsKey = "messingno.createdRooms.v1"
    /// Room avatars are kept in memory only; nothing is written to disk.
    @ObservationIgnored private var avatarCache: [String: Data] = [:]
    /// The newest rows of recently open chats: a known chat shows something at once while the SDK answers.
    @ObservationIgnored private(set) var chatFenster: [String: [TimelineRow]] = [:]
    @ObservationIgnored private(set) var chatZeilenFenster: [String: [ChatZeile]] = [:]
    @ObservationIgnored private var fensterOrdnung: [String] = []
    @ObservationIgnored private var avatarLoads = Set<String>()
    @ObservationIgnored private var refreshGeneration = 0
    /// The newest refresh whose rows were shown, and when. Under a steady stream of diffs every refresh is superseded
    /// before it publishes; without a limit the rows kept old previews until the stream paused (`zeigtUeberholt`).
    @ObservationIgnored private var gezeigteGeneration = 0
    @ObservationIgnored private var zuletztGezeigt: ContinuousClock.Instant?
    /// Bumped only when the session's rooms go away: a superseded refresh may still store its reads, a torn-down one not.
    @ObservationIgnored private var lesestandSitzung = 0
    /// Since when a refresh is asked for and not yet started: a steady stream of diffs must not postpone it for good.
    @ObservationIgnored private var refreshWartetSeit: ContinuousClock.Instant?
    /// The planned refresh that is running (0: none). Requests meanwhile wait for its end instead of starting a second
    /// pass beside it; a teardown forgets it, so a new session never waits for a pass of the old one.
    @ObservationIgnored private var laufenderRefresh = 0
    @ObservationIgnored private var refreshNummer = 0
    /// Watches a running pass while a request waits for it (`wacheUeberRefresh`).
    @ObservationIgnored private var refreshWache: Task<Void, Never>?
    /// The busy step of the planned refreshes (`refreshAbstand`) and when the last pass started and ended.
    @ObservationIgnored private var refreshStufe = 0
    @ObservationIgnored private var letzterRefreshStart: ContinuousClock.Instant?
    @ObservationIgnored private var letztesRefreshEnde: ContinuousClock.Instant?
    private var refreshLaeuft: Bool { laufenderRefresh != 0 }
    /// The last SDK read per room: a room list diff re-reads only the rooms it names.
    @ObservationIgnored private var raumLesestand = RaumLesestand<RoomSummary>()
    /// Bumped whenever `rooms` changes; the visible-row cache must not recompute on every body pass.
    private(set) var roomsVersion = 0
    private struct VisibleKey: Equatable {
        var rooms: Int
        var preferences: Int
        var filter: InboxFilterSelection
        var search: String
        var dienste: DienstAuswahl
        var kinds: Set<RoomKind>
        var imOnly: Bool
        var profile: String?
        var held: String?
    }
    @ObservationIgnored private var visibleCache: (key: VisibleKey, rows: [RoomSummary])?
    /// The rail asks for every service and login tile on each body pass; one pass per room list or preference change.
    private struct EntryBadgeKey: Equatable {
        var rooms: Int
        var preferences: Int
        var profile: String?
    }
    @ObservationIgnored private var entryBadgeCache: (key: EntryBadgeKey, werte: [ServiceLoginRef: Int])?
    /// A chat asked for before the room list has it. Keeps the message, or a cold start would lose the jump to it.
    @ObservationIgnored private(set) var pendingSelection: PendingSelection?
    /// Waits for the phone's list, which opens the chat itself and may not exist yet at a cold start.
    public private(set) var notificationOpening: NotificationOpening?
    @ObservationIgnored private let createdAt = ContinuousClock.now
    /// The wall-clock start, for coverage answers. It never leaves the app except as a timestamp.
    @ObservationIgnored private let sessionStartedAt = Date()

    /// The rail's order and its service folders, shared by the Mac rail and the iPhone service row. One instance per
    /// app process: two writers on the same document could create a second service folder from stale state.
    public let railLayout: RailLayout

    /// The store place for the iPhone app: the shared App Group container, so the notification extension can decrypt a
    /// push with this device's keys. The first start of this build moves the old directory there in one rename; without
    /// the entitlement, or when the rename fails, the app stays where it was and pushes show no text in encrypted chats.
    public static func phoneDatenverzeichnis(fileManager: FileManager = .default) -> URL {
        let alt = phoneAltverzeichnis(fileManager: fileManager)
        let ergebnis = PushAblage.verzeichnis(alt: alt, neu: PushAblage.gemeinsam(fileManager: fileManager), fileManager: fileManager)
        log.info("store place umzug=\(String(describing: ergebnis.umzug), privacy: .public) gemeinsam=\(ergebnis.verzeichnis != alt, privacy: .public)")
        return ergebnis.verzeichnis
    }

    /// The store copies beside `dataDirectory` that `PushAblage.aufloesen` put aside, and on the iPhone the old place:
    /// key material of devices without a session. Sign-out and a new sign-in remove them with the store itself.
    private func entferneSpeicherReste(schonen stored: StoredSession?) {
        var alt: URL?
        #if os(iOS)
        if let gemeinsam = PushAblage.gemeinsam(), dataDirectory.standardizedFileURL == gemeinsam.standardizedFileURL {
            alt = Self.phoneAltverzeichnis()
        }
        #endif
        let entfernt = PushAblage.resteEntfernen(neu: dataDirectory, alt: alt,
                                                 schonen: stored.map { ($0.userID, $0.deviceID) })
        if !entfernt.isEmpty { Self.log.info("store copies removed: \(entfernt.count, privacy: .public)") }
    }

    /// Where builds before the shared container kept the iPhone's store; an older build installed again writes there.
    static func phoneAltverzeichnis(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MessingNo/matrix", isDirectory: true)
    }

    public init(store: SessionStore = SchluesselSpeicher.sitzung(), dataDirectory: URL? = nil, defaults: UserDefaults = .standard,
                extensionSession: SharedExtensionSession = SharedExtensionSession(keychain: SchluesselSpeicher.erweiterung()),
                signOutCleanup: SignOutCleanup = .system,
                repairTokens: RepairTokenStore = SchluesselSpeicher.reparaturToken()) {
        railLayout = RailLayout(defaults: defaults)
        if let data = defaults.data(forKey: Self.bookmarksKey),
           let saved = try? JSONDecoder().decode([Bookmark].self, from: data) {
            bookmarks = saved
        }
        if let data = defaults.data(forKey: Self.draftsKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            drafts = saved
        }
        let gespeicherteNetze = Set(defaults.stringArray(forKey: Self.bridgedNetworksKey) ?? [])
        bridgedNetworks = gespeicherteNetze
        knownServices = Set(defaults.stringArray(forKey: Self.knownServicesKey) ?? [])
        if let savedLogins = defaults.stringArray(forKey: Self.loggedInBridgesKey) {
            loggedInBridges = Set(savedLogins)
        } else {
            // Migration after the first start with this build: the configured/connected bridges are the best
            // known state. The first real answer replaces it; an outage changes nothing.
            loggedInBridges = gespeicherteNetze
        }
        if let data = defaults.data(forKey: Self.bridgeRoomsKey),
           let saved = try? JSONDecoder().decode(BridgeRoomIndex.self, from: data) {
            bridgeRooms = saved
        }
        if let data = defaults.data(forKey: Self.readWatermarksKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            readWatermarks = saved
        }
        statusSeen = Set(defaults.stringArray(forKey: Self.statusSeenKey) ?? [])
        if let data = defaults.data(forKey: Self.joinedRoomsKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            joinedRoomHistory = saved
        }
        if let data = defaults.data(forKey: Self.removalNoticesKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            removalNotices = saved
        }
        if let data = defaults.data(forKey: Self.bridgeCleanupKey),
           let saved = try? JSONDecoder().decode(BridgeCleanupState.self, from: data) {
            cleanup = saved
        }
        if let data = defaults.data(forKey: Self.hiddenRoomsKey),
           let saved = try? JSONDecoder().decode(HiddenBridgeRooms.self, from: data) {
            hiddenRooms = saved
        }
        if let data = defaults.data(forKey: Self.bridgeStoerungKey),
           let saved = try? JSONDecoder().decode(BridgeStoerung.self, from: data) {
            stoerung = saved
        }
        frischeLogins = Set(defaults.stringArray(forKey: Self.frischeLoginsKey) ?? [])
        bestaetigteLoginZahl = defaults.dictionary(forKey: Self.loginZahlKey) as? [String: Int] ?? [:]
        if let data = defaults.data(forKey: Self.markedUnreadKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            markedUnread = saved
        }
        createdRooms = Set(defaults.stringArray(forKey: Self.createdRoomsKey) ?? [])
        self.store = store
        self.repairTokens = repairTokens
        self.defaults = defaults
        self.preferences = InboxPreferences(defaults: defaults)
        self.extensionSession = extensionSession
        self.extensionSpiegel = ExtensionSpiegelSchreiber(session: extensionSession)
        self.merkerSpeicher = MitteilungsMerkerSpeicher(asynchron: extensionSession.istSystemSchluesselbund)
        self.entwurfAblage = EntwurfAblage(defaults: defaults, schluessel: Self.draftsKey)
        if extensionSession.istSystemSchluesselbund {
            merkerSpeicher.vorladen(ablage: extensionSession)
        }
        self.signOutCleanup = signOutCleanup
        self.dataDirectory = dataDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MessingNo/matrix", isDirectory: true)
        ausgang = Sendeausgang(ordner: self.dataDirectory.appendingPathComponent("sendeabgang", isDirectory: true))
        medienIndex = MedienIndex(datei: self.dataDirectory.appendingPathComponent("medien-index.json"))
        filter = InboxFilterSelection(preferences.selectedFilters, labels: preferences.selectedLabels)
        // A look-up's result is an input of the room's stored read (`RaumLesestand.Eingaben.gefunden`): only the rooms
        // whose result changed are read again. A full read per report kept the first-look pass of hundreds of rooms
        // at the start reading everything every half second.
        lastMessages.onChange = { [weak self] in self?.planeRefresh() }
        // A profile or snooze change moves the badges although no room changed: the Dock/app badge and the
        // extension's saved state follow here, in the one place that knows both.
        preferences.onBadgeChange = { [weak self] in self?.badgeChanged() }
        ausgang.echoPruefung = { [weak self] eintrag in
            guard let self, let conversation = self.conversation, conversation.roomID == eintrag.roomID else {
                return nil // chat not open: keep waiting instead of claiming a failure next to a delivered message
            }
            // The one shared rule of MNMatrix decides which row is this entry's echo; only a delivered one counts as
            // confirmation. A failed or still running echo keeps the row and its reason instead of dropping it.
            guard let echo = self.ausgang.echo(fuer: eintrag, in: conversation.rows) else { return false }
            return echo.sendState == .sent
        }
        // A kept login is known from the start: its chats keep their entry, and a proof that arrives later is a
        // removal `takeBridgeLogins` sees.
        for (raw, logins) in stoerung.logins {
            guard let network = Network(rawValue: raw), !logins.isEmpty else { continue }
            var bekannt = logins.map {
                BridgeLogin(network: network, loginID: $0.loginID, remoteName: $0.remoteName, spaceRoomID: $0.spaceRoomID)
            }
            // The login that replaced a kept one was active at the last answer: without it, the old login would be
            // the service's tile until the bridge answers (review F4). The answer replaces this list.
            for login in logins {
                guard let neu = login.nachfolgerID, !bekannt.contains(where: { $0.loginID == neu }) else { continue }
                bekannt.append(BridgeLogin(network: network, loginID: neu, remoteName: login.nachfolgerName))
            }
            bridgeLogins[raw] = bekannt
        }
        migrateLogoutRemovalsToHiding()
    }

    public var isConfigured: Bool { state != .signedOut }
    /// True when a login is stored, before the session has been restored.
    public var hasStoredSession: Bool { session != nil }
    #if DEBUG
    /// Lab only: shows invented rooms without a session, so the real inbox row and menu bar can be inspected.
    /// Never called by the app; the release build has no way to invent a room.
    public func showLabRooms(_ rooms: [RoomSummary]) {
        state = .ready
        userID = "@labor:labor"
        self.rooms = rooms
        onUnreadChange?()
    }

    /// Lab only: a key-setup state with invented values, so the real settings page can be inspected without a session.
    public func showLabKeySetup(_ status: KeySetupStatus, key: String? = nil) {
        labKeySetup = true
        keyStatus = KeyStatus(deviceID: status.deviceID, identity: status.identity,
                              crossSigning: status.crossSigning, backup: status.backup)
        keySetup = status
        newRecoveryKey = key
    }

    /// Lab only: keeps `refreshKeyStatus` from clearing the invented state when the settings page appears.
    public private(set) var labKeySetup = false

    /// Lab only: the key page in the state where the key opened but this device still has other device keys than
    /// the server, so the repair offer is visible without a real account.
    public func showLabDeviceKeyMismatch(_ status: KeySetupStatus, pendingKey: Bool = true) {
        showLabKeySetup(status)
        deviceKeyMismatch = true
        canRebuildWithPendingKey = pendingKey
        keySetupError = Self.deviceKeyMismatchText
    }

    /// Lab only: joins one invited room, so a second invented account can send an encrypted message to this device.
    public func showLabJoinRoom(_ roomID: String) async -> Bool {
        guard let client else { return false }
        return (try? await client.joinRoomById(roomId: roomID)) != nil
    }

    /// Lab only: shows the start check's clear message and the re-login request, without touching a store.
    public func showLabIdentityMismatch() {
        needsSignIn = true
        signInReason = Self.identityMismatchText
        state = .offline(Self.identityMismatchText)
    }
    /// Lab only: what a read from the list does, without an SDK room or the network.
    /// Never called by the app; the release build has no way in.
    public func labMarkRead(_ roomID: String, keepInList: Bool = true) {
        markRoomReadLocally(roomID, keepInList: keepInList)
        raumMitteilungen?.entfernen(raum: roomID)
    }

    /// Lab only: lets the real list actions (swipe, context menu) work on invented rooms without a session.
    /// The release build and the normal app never set it.
    @ObservationIgnored public var labReadWithoutSession = false
    #endif
    /// Snoozed chats are hidden from the list and stay silent, so they do not raise the count the menu bar shows.
    /// The same rule as the iPhone and the notification extension (`BadgeRule`): muted, archived, status feeds,
    /// invites and chats snoozed on this device stay out of the number.
    public var totalUnread: Int {
        // Exactly the number the Dock and the notification extension use; a second rule made them disagree. The
        // formula lives in `badgeCount` only, so the header can never drift from the icon.
        badgeCount
    }

    /// The app icon's count: the same rule as the list (`hasUnread`, no status feed, mute, archive, snooze, invite).
    /// A silenced service leaves the icon while its chats stay unread; a silenced app leaves it entirely.
    public var badgeCount: Int {
        let policy = notificationPolicy
        return BadgeRule.state(rooms, profile: preferences.activeProfile?.networks,
                               snoozed: { preferences.isSnoozed($0) },
                               silenced: policy.mutedNetworks,
                               everythingSilenced: policy.isEverythingMuted()).count
    }

    /// The app's own last badge number as the notification extension sees it. The iPhone uses it before the room list
    /// is `.ready`, so the icon never falls back to the server's own unread count.
    public var lastStoredBadgeCount: Int? {
        extensionSpiegel.letzterBadgeWert ?? extensionSession.badge()?.count
    }

    // MARK: Status stories

    /// One status room's newest story and how many of its stories are unseen. The section row shows the picture,
    /// a play mark and the ring; the count never reaches the app badge.
    public struct StatusPreview: Equatable, Sendable {
        public var image: Data?
        public var isVideo: Bool
        public var duration: Double?
        public var unseen: Int
        public var total: Int

        /// A video whose own thumbnail was missing; the row asks for the still only when it is actually visible.
        public var needsVideoFrame: Bool { isVideo && image == nil }
    }

    /// Observed: the list rows and the section head redraw when a preview or its unseen count changes.
    private var statusPreviews: [String: StatusPreview] = [:]
    @ObservationIgnored private var statusEventIDs: [String: [String]] = [:]
    @ObservationIgnored private var statusSeen: Set<String> = []
    @ObservationIgnored private var statusPreviewVersion: [String: Date] = [:]
    @ObservationIgnored private var statusPreviewTask: Task<Void, Never>?
    /// A feed whose loaded window still lacked the room's newest event: room time and attempts so far (#66).
    @ObservationIgnored private var statusVeraltet: [String: (stempel: Date, versuche: Int)] = [:]
    @ObservationIgnored private var statusNachholTask: Task<Void, Never>?
    @ObservationIgnored private var statusFrameLoads: Set<String> = []
    /// Feed version whose still attempt failed (too large, timeline unavailable); retried only on a new version.
    @ObservationIgnored private var statusFrameFailed: [String: Date] = [:]

    public func statusPreview(for roomID: String) -> StatusPreview? { statusPreviews[roomID] }

    /// Stories the user has not opened yet, across all status rooms. Deliberately not part of `badgeCount`.
    public var statusUnseenTotal: Int {
        rooms.filter(\.isStatusFeed).reduce(0) { $0 + (statusPreviews[$1.id]?.unseen ?? 0) }
    }

    /// The story feed was seen: every loaded story event is remembered on this device and travels to the other
    /// device through the account-data document (see `SettingsSync`). A WhatsApp/Telegram status has no server read
    /// state of its own, so this app value is the only shared state.
    public func markStatusSeen(roomID: String, eventIDs: [String]) {
        let neu = eventIDs.filter { statusSeen.insert($0).inserted }
        // Keep the event ids for the account-data document even when the preview has not loaded this room yet.
        let bekannt = statusEventIDs[roomID] ?? []
        statusEventIDs[roomID] = Array(Set(bekannt).union(eventIDs))
        guard !neu.isEmpty else { return }
        defaults.set(Array(statusSeen), forKey: Self.statusSeenKey)
        settingsSync?.localChangedSoon()
        guard var preview = statusPreviews[roomID] else { return }
        preview.unseen = StatusStoryState.unseen(eventIDs: statusEventIDs[roomID] ?? [], seen: statusSeen)
        statusPreviews[roomID] = preview
    }

    /// Where a status feed opens, decided only from what the loaded window proves. `zeilen` are the loaded row ids in
    /// timeline order (oldest first); `ereignisse` are the event ids the local seen state stores. The target is a row
    /// id, the same id the row carries, so `scrollTo` and `.id` cannot drift apart. A feed has no read marker, so this
    /// is the one start rule for Mac and iPhone.
    public func statusStartposition(zeilen: [String], ereignisse: [String?],
                                    reachedStart: Bool) -> StatusStoryState.StatusFeedStart {
        StatusStoryState.startposition(zeilen: zeilen, ereignisse: ereignisse, seen: statusSeen,
                                       reachedStart: reachedStart)
    }

    /// Seen story events per status room, for the device-to-device document. Only event ids, never a picture or text.
    func statusSeenValues() -> [String: [String]] {
        StatusStoryState.begrenzteSeen(bekannte: statusEventIDs, seen: statusSeen)
    }

    /// The other device saw stories in this room: union them into the local set and lower the ring at once.
    func applyRemoteStatusSeen(roomID: String, eventIDs: Set<String>) {
        let neu = eventIDs.subtracting(statusSeen)
        guard !neu.isEmpty else { return }
        statusSeen.formUnion(neu)
        defaults.set(Array(statusSeen), forKey: Self.statusSeenKey)
        if var preview = statusPreviews[roomID], let ids = statusEventIDs[roomID] {
            preview.unseen = StatusStoryState.unseen(eventIDs: ids, seen: statusSeen)
            statusPreviews[roomID] = preview
        }
    }

    /// Keeps the local seen set as small as the current feeds; rooms whose timeline did not open this round keep
    /// their seen ids instead of losing them to a temporary failure.
    private func pruneStatusSeen(rooms bekannt: Set<String>) {
        let bekannte = statusEventIDs.filter { bekannt.contains($0.key) }
        let behalte = Set(statusEventIDs.filter { !bekannt.contains($0.key) }
            .values.flatMap { $0.suffix(StatusStoryState.maxSeenPerRoom) })
        let aktuell = StatusStoryState.aktuelleSeen(statusSeen, bekannte: bekannte, behalte: behalte)
        guard aktuell != statusSeen else { return }
        statusSeen = aktuell
    }

    /// Loads the newest story, its picture and the unseen count for every status room. Runs after the room list
    /// settles, not on every body pass; the timeline is opened silently (no receipt, nothing counts as seen).
    /// The newest story is the newest of any kind, a text status included, so picture, time and line of the row
    /// belong to the same story (#66).
    public func refreshStatusPreviews() async {
        var bekannt: Set<String> = []
        var nachholen = false
        for room in rooms where room.isStatusFeed {
            let stempel = room.timestamp ?? .distantPast
            if statusPreviewVersion[room.id] == stempel, statusPreviews[room.id] != nil {
                bekannt.insert(room.id)
                continue
            }
            guard let model = await vorwaermModell(fuer: room.id) else { continue }
            for _ in 0 ..< 20 where model.rows.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            // A first window of older, locally stored stories must not win (#66): wait briefly for the room's newest
            // event, judged by the newest row of any kind (a deleted status at the top is the newest event, not a gap).
            // If it still lacks it, keep the previous preview and seen ids untouched and try again shortly.
            for _ in 0 ..< 20 where !StatusStoryState.fensterAktuell(neuesteZeile: Self.neuesteZeile(model.rows),
                                                                      raumZeit: room.timestamp) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A newer room-list update cancelled this pass: its waits returned at once and prove nothing, so no attempt
            // is counted and nothing is written; the new pass reads again.
            if Task.isCancelled {
                model.abbrechen()
                return
            }
            let stories = Self.statusStories(model.rows)
            let aktuell = StatusStoryState.fensterAktuell(neuesteZeile: Self.neuesteZeile(model.rows),
                                                          raumZeit: room.timestamp)
            if !aktuell {
                let bisher = statusVeraltet[room.id].flatMap { $0.stempel == stempel ? $0.versuche : nil } ?? 0
                if bisher < StatusStoryState.maxVeraltet {
                    statusVeraltet[room.id] = (stempel, bisher + 1)
                    model.abbrechen()
                    nachholen = true
                    continue
                }
            }
            statusVeraltet[room.id] = nil
            guard let latest = stories.last else {
                model.abbrechen()
                statusEventIDs[room.id] = []
                statusPreviews[room.id] = StatusPreview(image: nil, isVideo: false, duration: nil, unseen: 0, total: 0)
                statusPreviewVersion[room.id] = stempel
                if aktuell { bekannt.insert(room.id) }
                continue
            }
            let ids = stories.map { $0.eventID ?? $0.id }
            let unseen = StatusStoryState.unseen(eventIDs: ids, seen: statusSeen)
            // Only the event's own thumbnail here. A film without one gets its still when the visible row asks
            // (`loadStatusVideoFrame`), so a room-list update never downloads a whole video.
            let bild = StatusStoryState.hatVorschaubild(latest.kind) ? await model.thumbnail(for: latest.id) : nil
            let istVideo: Bool = if case .video = latest.kind { true } else { false }
            statusEventIDs[room.id] = ids
            statusPreviews[room.id] = StatusPreview(image: bild, isVideo: istVideo, duration: latest.videoDuration,
                                                    unseen: unseen, total: stories.count)
            statusPreviewVersion[room.id] = stempel
            // A window taken after `maxVeraltet` tries without the newest event proves no current story set: its seen
            // ids stay (no pruning), only the preview shows what was there.
            if aktuell { bekannt.insert(room.id) }
            model.abbrechen()
        }
        // Only feeds whose current stories were actually read may be pruned; a failed or stale timeline keeps its seen
        // ids.
        pruneStatusSeen(rooms: bekannt)
        defaults.set(Array(statusSeen), forKey: Self.statusSeenKey)
        if nachholen {
            // Nothing else would ask again on a quiet account: the room list does not change while the window loads.
            statusNachholTask?.cancel()
            statusNachholTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await self?.refreshStatusPreviews()
            }
        }
    }

    /// A visible status row asks for the still of a video that carried no thumbnail. Runs once per room and per
    /// feed version; the film is fetched with the 25 MB ceiling and removed directly after the frame.
    public func loadStatusVideoFrame(roomID: String) async {
        let version = statusPreviewVersion[roomID]
        guard let preview = statusPreviews[roomID],
              StatusStoryState.sollStandbildLaden(needsFrame: preview.needsVideoFrame, version: version,
                                                   failedVersion: statusFrameFailed[roomID]),
              !statusFrameLoads.contains(roomID) else { return }
        statusFrameLoads.insert(roomID)
        defer { statusFrameLoads.remove(roomID) }
        guard let model = await vorwaermModell(fuer: roomID) else {
            statusFrameFailed[roomID] = version
            return
        }
        defer { model.abbrechen() }
        for _ in 0 ..< 20 where model.rows.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        let video = model.rows.compactMap { row -> ChatMessage? in
            guard case .message(let message) = row, case .video = message.kind else { return nil }
            return message
        }.last
        guard let video, let daten = await model.videoFrame(for: video) else {
            statusFrameFailed[roomID] = version
            return
        }
        guard var aktuell = statusPreviews[roomID], aktuell.needsVideoFrame else { return }
        aktuell.image = daten
        statusPreviews[roomID] = aktuell
    }

    /// Debounced start after a room-list update. Status rooms are few; the silent timeline is only built for them.
    private func scheduleStatusPreviews() {
        guard rooms.contains(where: \.isStatusFeed) else { return }
        statusPreviewTask?.cancel()
        statusPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.refreshStatusPreviews()
        }
    }

    #if DEBUG
    /// Lab only: invented story picture and counts, no SDK room.
    public func labSetStatusPreview(_ roomID: String, image: Data?, isVideo: Bool, duration: Double?,
                                    unseen: Int, total: Int, eventIDs: [String] = []) {
        statusEventIDs[roomID] = eventIDs
        statusPreviews[roomID] = StatusPreview(image: image, isVideo: isVideo, duration: duration, unseen: unseen, total: total)
    }
    #endif

    /// Leaves the app's own unread state for the notification extension (iOS); the Mac badge is set directly.
    private func updateBadgeState() {
        #if os(iOS)
        let policy = notificationPolicy
        extensionSpiegel.saveBadge(BadgeRule.state(rooms, profile: preferences.activeProfile?.networks,
                                                   snoozed: { preferences.isSnoozed($0) },
                                                   silenced: policy.mutedNetworks,
                                                   everythingSilenced: policy.isEverythingMuted(),
                                                   silenceEnd: { policy.mute($0)?.endsAt },
                                                   appSilenceEnd: policy.appMute()?.endsAt))
        #endif
    }
    /// A badge moved although no room did — the active focus profile or a snooze changed. Both the extension's
    /// saved state and the app's own badge writer must follow at once, or the old number stays on screen until the
    /// next message arrives.
    private func badgeChanged() {
        updateBadgeState()
        onUnreadChange?()
    }
    /// The chat just read from a filtered or searched list. It stays in the list although it no longer matches,
    /// so the user does not land in an empty list after leaving the message they just read. It goes with the
    /// next list change (filter, service, search, profile) or when the list itself is left; see
    /// `releaseHeldRoom()`.
    public private(set) var heldRoomID: String?

    /// Lifts every restriction of the list, so an empty filtered list always has a visible way back.
    public func clearListFilters() {
        filter = .all
        search = ""
        networkFilter = []
        imOnly = false
        preferences.activeProfileID = nil
    }

    /// A list that restricts what it shows. Only then is a room held: in the unfiltered inbox it never leaves.
    private var listIsRestricted: Bool {
        !filter.nurBekannteLabels(preferences.labels).isEmpty || !search.trimmingCharacters(in: .whitespaces).isEmpty
            || !networkFilter.isEmpty || !loginFilter.isEmpty
    }

    /// Called when the user leaves the list. The held row then goes like any other read chat.
    public func releaseHeldRoom() {
        guard heldRoomID != nil else { return }
        heldRoomID = nil
    }

    /// Keeps a chat that was just read in a restricted list until the user changes the list.
    func holdRoomInList(_ roomID: String) {
        guard listIsRestricted, !imOnly, !preferences.isSnoozed(roomID),
              rooms.contains(where: { $0.id == roomID }) else { return }
        heldRoomID = roomID
    }

    /// Services that currently have at least one room.
    /// Shortcut from the rail: show only the native Apple Messages chats in the inbox.
    public var imOnly = false {
        didSet { if oldValue != imOnly { releaseHeldRoom() } }
    }

    public var serviceNetworks: [Network] {
        Network.allCases.filter { network in network != .matrix && rooms.contains { $0.network == network } }
    }
    /// Services offered as a filter: the ones set up on this account and allowed by the active focus profile.
    /// The current filter always stays, otherwise a profile change would leave no way to lift it.
    public var filterableNetworks: [Network] {
        let profile = preferences.activeProfile
        return sidebarNetworks.filter { network in profile?.networks.contains(network) ?? true }
    }
    public func unread(for network: Network) -> Int {
        unread(for: ServiceLoginRef(network: network))
    }
    /// Inbox rows after filter, search, snoozes and the active focus profile. Cached: the list asks on every body
    /// pass and on every scroll frame, while the rows only change with a room, a preference or a list restriction.
    public var visibleRooms: [RoomSummary] {
        let key = VisibleKey(rooms: roomsVersion, preferences: preferences.version, filter: filter, search: search,
                             dienste: dienstwahl, kinds: kindFilter, imOnly: imOnly,
                             profile: preferences.activeProfileID, held: heldRoomID)
        if let visibleCache, visibleCache.key == key { return visibleCache.rows }
        let rows = sichtbareRaeume(in: rooms)
        visibleCache = (key, rows)
        return rows
    }

    /// A search is running as soon as the field carries text: the list filter and the message search read the same input.
    public var isSearching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The rows the inbox draws, on Mac and iPhone: without a search only sections that carry a conversation; with
    /// a search also the rooms without a loaded message, so a group without history stays reachable through it.
    public var listedRooms: [RoomSummary] {
        isSearching ? visibleRooms : visibleRooms.filter(\.section.appearsInList)
    }

    /// The same filter for a room list that is not published yet: the refresh offers only what the user can see.
    func sichtbareRaeume(in rooms: [RoomSummary]) -> [RoomSummary] {
        let profile = preferences.activeProfile
        let sichtbar = filter.apply(rooms, search: search, labels: preferences.labels).filter { room in
            dienstwahl.zeigt(room)
                && (kindFilter.isEmpty || kindFilter.contains(room.roomKind))
                && (filter.contains(.archived) || !preferences.isSnoozed(room.id))
                && (profile?.networks.contains(room.network) ?? true)
        }
        // The chat just read stays under the eyes; ordering happens in the list itself (`InboxOrder`).
        let rows: [RoomSummary]
        if let heldRoomID, !sichtbar.contains(where: { $0.id == heldRoomID }),
           let gehalten = rooms.first(where: { $0.id == heldRoomID }),
           !gehalten.isArchived == !filter.contains(.archived),
           dienstwahl.zeigt(gehalten), kindFilter.isEmpty || kindFilter.contains(gehalten.roomKind),
           profile?.networks.contains(gehalten.network) ?? true,
           filter.contains(.archived) || !preferences.isSnoozed(gehalten.id) {
            rows = sichtbar + [gehalten]
        } else {
            rows = sichtbar
        }
        return rows
    }
    /// What `visibleRooms` shows, for `InboxRowOrder`: another value means other rows, not rows that moved.
    public var listContext: String {
        [filter.key, dienstwahl.eintraege.sorted().map { "\($0.network.rawValue)/\($0.loginID ?? "")" }.joined(separator: ","),
         loginFilter.sorted().joined(separator: ","), kindFilter.map(\.rawValue).sorted().joined(separator: ","),
         search, imOnly ? "im" : "", preferences.activeProfileID ?? ""].joined(separator: "|")
    }
    /// Message hits under the service filter of the rows above them.
    public var visibleMessageHits: [SearchHit] { dienstwahl.treffer(messageHits, in: rooms) }
    public var people: [Person] { PersonIndex.people(from: rooms, links: preferences.personLinks) }
    public var mentionCount: Int { rooms.filter { !$0.isArchived }.reduce(0) { $0 + $1.mentions } }
    public var selectedRoom: RoomSummary? { rooms.first { $0.id == selectedRoomID } }

    // MARK: Session

    /// Restores a stored session at launch; no-op when signed out.
    ///
    /// A store that belongs to another account or device is not adopted. The old behaviour restored the keychain
    /// session over it, which switched the crypto identity without a word. Nothing is deleted here: the app says what
    /// it found and asks for a new sign-in, which rebuilds the store.
    public func restore() async {
        #if os(iOS)
        // The notification extension runs in its own process: after a restart it must see the same pause.
        extensionSpiegel.savePause(until: preferences.pausedUntil)
        #endif
        // An empty read is only „signed out“ when the keychain answered. A foreign HOME or a keychain error must
        // neither offer a new sign-in (it would rebuild the store) nor delete anything (16.11.2026, build 1799).
        if session == nil, let hindernis = await sitzungNachlesen() {
            state = .offline(hindernis)
            errorMessage = hindernis
            return
        }
        guard let stored = session else { state = .signedOut; return }
        #if os(iOS)
        // An older build installed in between signed in again at the old place: that store is this session's, so it
        // takes the shared place before the identity check below, instead of a new sign-in and a third device.
        // The winner stands, then the copy put aside and an old place left behind go: they hold keys of a device
        // without a session (docs/MITTEILUNGEN.md, „Downgrade und erneutes Update“).
        if let gemeinsam = PushAblage.gemeinsam(), dataDirectory.standardizedFileURL == gemeinsam.standardizedFileURL {
            let start = PushAblage.zumStart(alt: Self.phoneAltverzeichnis(), neu: dataDirectory,
                                            userID: stored.userID, deviceID: stored.deviceID)
            if start.aufloesung != .keineNoetig {
                Self.log.info("store places resolved: \(String(describing: start.aufloesung), privacy: .private)")
            }
            // This session's store lies only at the old place and could not be moved back: stop here. A sign-in
            // offer would build a new device and the clean-up would drop this one's room keys.
            guard start.bereit else {
                Self.log.error("store place not ready, start held")
                state = .offline(Self.speicherplatzText)
                return
            }
        }
        #endif
        // A repair that was interrupted is finished or rolled back before anything else. The keychain session
        // decides which side of the switch the last run reached. The local part happens before connecting; the
        // device sign-out retries run in the background so a slow server cannot block the start.
        if let journal = RepairJournal.read(in: dataDirectory) {
            switch RepairRecovery.step(journal: journal, stored: stored) {
            case .rollback:
                restoreRenamedFromDisk()
                Task { await self.finishJournal(journal, step: .rollback) }
            case .complete:
                Task { await self.finishJournal(journal, step: .complete) }
            case .refuse:
                needsSignIn = true
                signInReason = Self.identityMismatchText
                state = .offline(Self.identityMismatchText)
                return
            }
        }
        let expected = StoreIdentity(userID: stored.userID, deviceID: stored.deviceID)
        switch StoreIdentity.restoreDecision(for: StoreIdentity.check(in: dataDirectory, expected: expected)) {
        case .refuse:
            needsSignIn = true
            signInReason = Self.identityMismatchText
            state = .offline(Self.identityMismatchText)
            return
        case .adopt:
            // Never adopt a session without a local crypto store: that would create new keys for an existing
            // device id, which other clients reject. A deliberate new sign-in is the way back.
            var allowFresh: Bool { 
                #if DEBUG
                return labAllowFreshStoreAdoption
                #else
                return false
                #endif
            }
            if !cryptoStoreExists() && !allowFresh {
                needsSignIn = true
                signInReason = Self.missingCryptoStoreText
                state = .offline(Self.missingCryptoStoreText)
                return
            }
        }
        state = .connecting
        do {
            let client = try await makeClient(homeserverURL: stored.homeserverURL)
            try await client.restoreSession(session: Session(
                accessToken: stored.accessToken, refreshToken: stored.refreshToken, userId: stored.userID,
                deviceId: stored.deviceID, homeserverUrl: stored.homeserverURL, oauthData: nil, slidingSyncVersion: .native))
            guard session != nil else { // signed out in the meantime
                try? FileManager.default.removeItem(at: dataDirectory)
                return
            }
            expected.write(in: dataDirectory)
            if recoveryGatePending(for: stored) {
                await holdAtRecoveryGate(client, stored: stored, unknown: false)
                return
            }
            try await start(client)
        } catch {
            guard session != nil else { return }
            state = .offline("Verbindung zum Server fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Reads the session again; nil once the keychain answered, with or without a session. A failed read is tried
    /// three times, then its text comes back and `session` stays as it was.
    private func sitzungNachlesen() async -> String? {
        var letzterFehler: Error?
        for versuch in 0..<3 {
            do {
                session = try store.laden()
                return nil
            } catch let fremd as FremderBenutzerordner {
                Self.log.error("foreign HOME, session not read: \(fremd.home, privacy: .private)")
                return fremd.errorDescription
            } catch {
                letzterFehler = error
                Self.log.error("keychain read failed: \(String(describing: error), privacy: .public)")
            }
            if versuch < 2 { try? await Task.sleep(for: sitzungsLesepause) }
        }
        return Self.schluesselbundText(letzterFehler)
    }

    static func schluesselbundText(_ fehler: Error?) -> String {
        if let fremd = fehler as? FremderBenutzerordner, let text = fremd.errorDescription { return text }
        let code = (fehler as? KeychainError).map { " (Fehler \($0.status))" } ?? ""
        return "Pling erreicht deinen Schlüsselbund gerade nicht\(code). Es wurde nichts gelöscht und nicht abgemeldet. "
            + "Entsperre das Gerät und starte Pling neu."
    }

    public func login(homeserver: String, username: String, password: String) async {
        errorMessage = nil
        // Before anything is deleted: the keychain must answer, or the new session could not be kept and the
        // store would be rebuilt for a device nobody can restore.
        do {
            _ = try store.laden()
        } catch {
            errorMessage = Self.schluesselbundText(error)
            return
        }
        state = .connecting
        do {
            try? FileManager.default.removeItem(at: dataDirectory)
            // Until the new session is in the keychain, the store belongs to no session that can be restored: a
            // start in between refuses it with a clear message instead of adopting it for the old session.
            StoreIdentity(userID: "", deviceID: "").write(in: dataDirectory)
            entferneSpeicherReste(schonen: session)
            medienIndex.leeren() // another account may follow: nothing of the old one stays in memory or on disk
            let client = try await makeClient(discovering: homeserver)
            try await client.login(username: username, password: password, initialDeviceName: Self.deviceName, deviceId: nil)
            let new = try client.session()
            let stored = StoredSession(homeserverURL: new.homeserverUrl, userID: new.userId, deviceID: new.deviceId,
                                       accessToken: new.accessToken, refreshToken: new.refreshToken)
            // The store names its device before the keychain save: when the save fails, the next start finds a store
            // of another device than the stored session and says so, instead of showing it half (16.11.2026).
            StoreIdentity(userID: stored.userID, deviceID: stored.deviceID).write(in: dataDirectory)
            try store.save(stored)
            session = stored
            signInReason = nil
            // Persist before asking: a quit in this window must not start a sync without the key on the next launch.
            persistRecoveryGate(true, for: stored)
            switch await recoveryDecision(client) {
            case .needs:
                // New device with an existing recovery: no sync, so no message is read before the key arrives.
                await holdAtRecoveryGate(client, stored: stored, unknown: false)
            case .unknown:
                // A failed server check is not "no backup". Keep the gate and let the user retry.
                await holdAtRecoveryGate(client, stored: stored, unknown: true)
            case .no:
                persistRecoveryGate(false, for: stored)
                try await start(client)
            }
        } catch {
            // A sign-in that never reached its device leaves no store of any session: its empty marker goes, so the
            // next start names the missing store instead of another device.
            if StoreIdentity.read(in: dataDirectory)?.deviceID == "" {
                try? FileManager.default.removeItem(at: StoreIdentity.file(in: dataDirectory))
            }
            state = .signedOut
            debugError = String(describing: error)
            errorMessage = Self.describe(error)
        }
    }

    /// Reads device, cross-signing, recovery and backup state. The only server call is the backup existence check,
    /// which the recovery decision needs; no content, no room, no key. A failed read leaves the state `unknown`
    /// instead of inventing "not set up".
    public func refreshKeyStatus() async {
        #if DEBUG
        if labKeySetup { return }
        #endif
        keyStatusGeneration += 1
        let generation = keyStatusGeneration
        guard let client else { keyStatus = nil; keySetup = nil; return }
        let encryption = client.encryption()
        let deviceID = try? client.deviceId()
        let snapshot: KeySnapshot
        if let userID = try? client.userId() {
            // A locally empty store may just not be filled yet. The server is asked once in that case; only its
            // empty answer means "not set up".
            snapshot = await KeyStateRules.load(
                local: SDKKeyStateSource(encryption: encryption, userID: userID, fallbackToServer: false),
                server: SDKKeyStateSource(encryption: encryption, userID: userID, fallbackToServer: true))
        } else {
            snapshot = KeySnapshot(lookup: .failed, identity: .unknown, crossSigning: .unknown)
        }
        let backup = SchluesselEinrichtung.backupState(encryption.backupState())
        let recovery = SchluesselEinrichtung.recoveryState(encryption.recoveryState())
        let onServer = (try? await encryption.backupExistsOnServer()) ?? false
        // A refresh started before a key import can finish after the one started by the import.
        guard generation == keyStatusGeneration else { return }
        keyStatus = KeyStatus(deviceID: deviceID, identity: snapshot.identity,
                              crossSigning: snapshot.crossSigning, backup: backup)
        keySetup = KeySetupStatus(deviceID: deviceID, identity: snapshot.identity,
                                  crossSigning: snapshot.crossSigning, backup: backup,
                                  recovery: recovery, backupOnServer: onServer)
    }

    /// The same read for a client whose sync has not started yet, so the login gate can describe the device.
    /// The identity is fetched from the server here: a keys query only, no room and no content. A failed read stays
    /// `unknown`; it is not turned into an unsigned device.
    private func readKeySetup(_ client: Client) async -> KeySetupStatus {
        let encryption = client.encryption()
        let snapshot: KeySnapshot
        if let userID = try? client.userId() {
            snapshot = await KeyStateRules.snapshot(
                SDKKeyStateSource(encryption: encryption, userID: userID, fallbackToServer: true))
        } else {
            snapshot = KeySnapshot(lookup: .failed, identity: .unknown, crossSigning: .unknown)
        }
        let onServer = (try? await encryption.backupExistsOnServer()) ?? false
        return KeySetupStatus(deviceID: try? client.deviceId(), identity: snapshot.identity,
                              crossSigning: snapshot.crossSigning,
                              backup: SchluesselEinrichtung.backupState(encryption.backupState()),
                              recovery: SchluesselEinrichtung.recoveryState(encryption.recoveryState()),
                              backupOnServer: onServer)
    }

    // MARK: Schlüssel-Einrichtung

    /// Creates the account's recovery key and backup after the user asked for it. The returned key is held for the
    /// confirmation sheet only; the caller decides when to forget it.
    public func beginRecoverySetup() async {
        guard let client, !keySetupBusy else { return }
        keySetupBusy = true
        keySetupError = nil
        keySetupProgress = SchluesselEinrichtung.progressText(.starting)
        let bridge = RecoveryProgressBridge { [weak self] text in
            Task { @MainActor in self?.keySetupProgress = text }
        }
        recoveryListener = bridge
        do {
            newRecoveryKey = try await client.encryption().enableRecovery(
                waitForBackupsToUpload: true, key: nil, progressListener: bridge)
            // Creating the identity signs this device. Let the key upload finish before the page reads the state.
            await client.encryption().waitForE2eeInitializationTasks()
        } catch {
            keySetupError = SchluesselEinrichtung.errorText(error)
        }
        recoveryListener = nil
        keySetupProgress = nil
        keySetupBusy = false
        await refreshKeyStatus()
    }

    /// After the user confirmed that the key is saved. The key itself is dropped here and nowhere else.
    public func confirmRecoveryKeySaved() {
        newRecoveryKey = nil
    }

    public func discardRecoveryKey() {
        newRecoveryKey = nil
    }

    /// Resets the account's recovery key after the user confirmed the warning. The returned key is shown once,
    /// like the setup key. Used when the secret store exists but the key was never shown (setup aborted) or lost.
    public func resetRecoveryKey() async {
        guard let client, !keySetupBusy else { return }
        keySetupBusy = true
        keySetupError = nil
        do {
            newRecoveryKey = try await client.encryption().resetRecoveryKey()
        } catch {
            keySetupError = SchluesselEinrichtung.errorText(error)
        }
        keySetupBusy = false
        await refreshKeyStatus()
    }

    /// Replaces the recovery key while the old key is still known: the SDK re-exports the secrets, including the
    /// backup key, under the new key. The backup stays. Returns the new key for the one-time sheet.
    @discardableResult
    public func recoverAndReset(oldKey raw: String) async -> Bool {
        guard let client, !keySetupBusy else { return false }
        switch RecoveryKeyText.parse(raw) {
        case .failure(let problem):
            keySetupError = SchluesselEinrichtung.errorText(problem)
            return false
        case .success(let key):
            keySetupBusy = true
            keySetupError = nil
            do {
                newRecoveryKey = try await client.encryption().recoverAndReset(oldRecoveryKey: key.value)
            } catch {
                keySetupError = SchluesselEinrichtung.errorText(error)
                keySetupBusy = false
                return false
            }
            keySetupBusy = false
            await refreshKeyStatus()
            return true
        }
    }

    /// Deletes the crypto identity, backup and recovery key after a lost key. The server may require UIA; the
    /// handle is completed with the account password instead of being dropped, so cross-signing is reset too.
    @discardableResult
    public func resetIdentity(password: String?) async -> Bool {
        resetProbeWarning = nil
        guard !keySetupBusy else { return false }
        guard let password, !password.isEmpty else {
            keySetupError = "Für das Zurücksetzen ist das Konto-Passwort nötig."
            return false
        }
        // Check the password before anything is deleted: a wrong password must leave the backup untouched.
        guard await passwordMatches(password) else {
            keySetupError = "Das Passwort stimmt nicht. Die Sicherung wurde nicht angefasst."
            return false
        }
        guard let client else { return false }
        keySetupBusy = true
        keySetupError = nil
        do {
            if let handle = try await client.encryption().resetIdentity() {
                switch handle.authType() {
                case .uiaa(let info):
                    let details = AuthDataPasswordDetails(identifier: (try? client.userId()) ?? "",
                                                           password: password, session: info.session)
                    try await handle.reset(auth: .password(passwordDetails: details))
                case .oAuth:
                    keySetupError = "Diese Anmeldung muss im Browser bestätigt werden; das Zurücksetzen ist hier nicht möglich."
                    keySetupBusy = false
                    return false
                }
            }
            newRecoveryKey = nil
            keySetupBusy = false
            await refreshKeyStatus()
            return true
        } catch {
            keySetupError = SchluesselEinrichtung.errorText(error)
            keySetupBusy = false
            return false
        }
    }

    /// Checks the account password with a throwaway device before the destructive reset. No backup or identity is
    /// touched when this fails.
    private func passwordMatches(_ password: String) async -> Bool {
        #if DEBUG
        if let passwordLoginCheck { return await passwordLoginCheck(password) }
        #endif
        guard let stored = session else { return false }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-reset-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let probe = try await ClientBuilder()
                .homeserverUrl(url: stored.homeserverURL)
                .sessionPaths(dataPath: directory.appendingPathComponent("data").path,
                              cachePath: directory.appendingPathComponent("cache").path)
                .build()
            var name = stored.userID
            if name.hasPrefix("@") { name.removeFirst() }
            if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
            try await probe.login(username: name, password: password,
                                  initialDeviceName: "Pling-Reset-Check", deviceId: nil)
            var loggedOut = false
            for attempt in 1...3 {
                do {
                    try await probe.logout()
                    loggedOut = true
                    break
                } catch {
                    if attempt < 3 { try? await Task.sleep(for: .seconds(1)) }
                }
            }
            if !loggedOut {
                resetProbeWarning = "Das Prüfgerät Pling-Reset-Check konnte nicht abgemeldet werden. Entferne es in den Konto-Einstellungen."
            }
            return true
        } catch {
            return false
        }
    }

    /// Turns on the backup for an account that has recovery but no upload target yet.
    public func enableBackupsNow() async {
        guard let client, !keySetupBusy else { return }
        keySetupBusy = true
        keySetupError = nil
        do {
            try await client.encryption().enableBackups()
        } catch {
            keySetupError = SchluesselEinrichtung.errorText(error)
        }
        keySetupBusy = false
        await refreshKeyStatus()
    }

    /// Prepares the account's key backup for one rescue run of a chat. Reads the SDK's three states, turns the backup
    /// on when this device's recovery is open (idempotent: no second version, no new key), and says what the run can
    /// expect. Only states are read; no key, no room and no content leaves the device.
    public func backupLageFuerRettung() async -> SchluesselRettung.BackupLage {
        guard let client else { return .unbekannt }
        let encryption = client.encryption()
        let onServer = (try? await encryption.backupExistsOnServer()) ?? false
        let recovery = SchluesselEinrichtung.recoveryState(encryption.recoveryState())
        let backup = SchluesselEinrichtung.backupState(encryption.backupState())
        switch SchluesselRettung.backupLage(recovery: recovery, backup: backup, onServer: onServer) {
        case .eingeschaltet:
            do {
                try await encryption.enableBackups()
                await refreshKeyStatus()
                return .eingeschaltet
            } catch {
                // The recovery is open but the server refused the target: the honest state is "not open here".
                return .nichtEntsperrt
            }
        case let lage:
            return lage
        }
    }

    // MARK: Schlüsselanfrage an die eigenen Geräte

    /// Listens for the two to-device messages Pling sends to its own devices. A device with the key answers by making
    /// its keys reachable in the account's backup; the asking device then retries. Nothing else is accepted: only a
    /// cryptographically attested own user id gets through, so no foreign device can make this app act.
    private func starteSchluesselhilfe(_ client: Client) {
        schluesselhilfeHandle?.cancel()
        schluesselhilfeHandle = client.subscribeToCustomToDeviceMessages(
            eventTypes: [SchluesselRettung.Draht.anfrage, SchluesselRettung.Draht.bereit],
            listener: SchluesselhilfeListener { [weak self] message in
                Task { @MainActor in await self?.empfangeSchluesselhilfe(message) }
            })
    }

    private func empfangeSchluesselhilfe(_ message: ToDeviceMessage) async {
        guard let client, let own = userID else { return }
        // Only an encrypted message carries a cryptographically attested sender. The claimed `senderId` of a clear
        // to-device event is unauthenticated, so a message without encryption info is ignored entirely.
        guard let info = message.encryptionInfo, info.senderId == own else { return }
        switch message.eventType {
        case SchluesselRettung.Draht.anfrage:
            #if DEBUG
            labSchluesselAnfragen += 1
            #endif
            // The other device misses sessions this one may hold. Make them reachable: the backup is the one path
            // this build has. No session id, no room and no content leaves the device; only one boolean goes back.
            let lage = await backupLageFuerRettung()
            let bereit = lage == .entsperrt || lage == .eingeschaltet
            if bereit {
                try? await client.encryption().waitForBackupUploadSteadyState(progressListener: nil)
            }
            if let device = info.senderDeviceId {
                await meldeSchluesselBereit(an: device, bereit: bereit)
            }
        case SchluesselRettung.Draht.bereit:
            #if DEBUG
            labSchluesselAntwortEmpfangen += 1
            #endif
            guard SchluesselRettung.Antwort.parse(message.content)?.bereit == true else { return }
            // The answer promises keys in the backup: retry here, the SDK downloads what is missing.
            await conversation?.retryDecryption()
            scheduleRefresh()
        default:
            break
        }
    }

    /// Asks the account's other devices for the sessions this chat misses. Returns whether the question went out.
    /// Repeats are throttled: the same session is not asked again within ten minutes, so a retry loop stays quiet.
    public func frageEigeneGeraete(nach sessions: [String]) async -> Bool {
        guard let client, let own = userID, !sessions.isEmpty else { return false }
        let jetzt = Date()
        let offen = sessions.filter { id in
            guard let asked = schluesselGefragt[id] else { return true }
            return jetzt.timeIntervalSince(asked) > Self.schluesselFrageAbstand
        }
        guard !offen.isEmpty else { return false }
        guard let content = SchluesselRettung.Anfrage(sessions: offen).json() else { return false }
        do {
            let outcome = try await client.sendEncryptedToDeviceMessage(
                eventType: SchluesselRettung.Draht.anfrage, recipients: [own: ["*"]], content: content)
            // A device the SDK does not know (or cannot encrypt for) is not asked. Only a send with no failures for
            // our own user counts, and only then is the repeat suppressed: otherwise the next retry may still work.
            guard outcome.failures[own, default: []].isEmpty else { return false }
            for id in offen { schluesselGefragt[id] = jetzt }
            if schluesselGefragt.count > 500 { schluesselGefragt.removeAll() } // bounded: a long session cannot grow it
            return true
        } catch {
            return false
        }
    }

    private func meldeSchluesselBereit(an deviceID: String, bereit: Bool) async {
        guard let client, let own = userID else { return }
        guard let content = SchluesselRettung.Antwort(bereit: bereit).json() else { return }
        _ = try? await client.sendEncryptedToDeviceMessage(
            eventType: SchluesselRettung.Draht.bereit, recipients: [own: [deviceID]], content: content)
        #if DEBUG
        labSchluesselAntworten += 1
        #endif
    }

    /// Downloads the identity and backup key from the recovery key. Returns whether the key was accepted.
    @discardableResult
    public func recoverKeys(with raw: String) async -> Bool {
        guard let client, !keySetupBusy else { return false }
        switch RecoveryKeyText.parse(raw) {
        case .failure(let problem):
            keySetupError = SchluesselEinrichtung.errorText(problem)
            return false
        case .success(let parsed):
            guard let userID = try? client.userId() else {
                keySetupError = "Dieses Gerät ist nicht angemeldet."
                return false
            }
            var key: String? = parsed.value
            keySetupBusy = true
            keySetupError = nil
            do {
                guard let recoveryKey = key else { keySetupBusy = false; return false }
                let result = try await KeyStateRules.applyRecoveryKey(
                    recoveryKey,
                    to: SDKKeyStateSource(encryption: client.encryption(), userID: userID,
                                          fallbackToServer: false))
                key = nil
                keySetupBusy = false
                await refreshKeyStatus()
                if keyStatus?.crossSigning == .verified {
                    deviceKeyMismatch = false
                    discardPendingRecoveryKey()
                } else {
                    // Not signed after the import. Only a key comparison decides whether the local device keys
                    // differ from the server's copy; "still unsigned" alone proves nothing.
                    switch await detectDeviceKeyMismatch() {
                    case .some(true):
                        deviceKeyMismatch = true
                        pendingRecoveryKey = recoveryKey
                        canRebuildWithPendingKey = true
                        keySetupError = Self.deviceKeyMismatchText
                    case .some(false):
                        deviceKeyMismatch = false
                        discardPendingRecoveryKey()
                        keySetupError = "Der Schlüssel ist geöffnet, der Server hat die Signatur aber noch nicht übernommen. Prüfe die Verbindung und versuche es erneut."
                    case .none:
                        deviceKeyMismatch = false
                        discardPendingRecoveryKey()
                    }
                }
                return true
            } catch {
                key = nil
                keySetupError = SchluesselEinrichtung.errorText(error)
                keySetupBusy = false
                return false
            }
        }
    }

    /// Compares this device's own ed25519 key with the server's published copy. `nil` means the comparison could
    /// not be made (network, unreadable answer); that is never treated as a mismatch, and the error stays visible.
    public func detectDeviceKeyMismatch() async -> Bool? {
        guard let client, let stored = session, let userID,
              let local = await client.encryption().ed25519Key() else { return nil }
        let port = HTTPDeviceKeysPort(homeserverURL: stored.homeserverURL, accessToken: stored.accessToken)
        do {
            let server = try await port.deviceKey(userID: userID, deviceID: stored.deviceID)
            return DeviceKeyComparison.different(local: local, server: server)
        } catch {
            keySetupError = "Der Server ließ sich nicht nach den Geräteschlüsseln fragen. Prüfe die Verbindung und versuche es erneut."
            return nil
        }
    }

    /// Compatibility entry point for the existing repair labs. Passwords are still used only for UIA.
    @discardableResult
    public func repairDeviceSignature(password: String) async -> Bool {
        guard let key = pendingRecoveryKey, deviceKeyMismatch else { return false }
        reparaturAbgebrochen = false
        return await repariereGeraet(passwort: { password }, schluessel: { key })
    }

    /// Keeps the old store and session until a fresh token-login device has proved its signature and backup.
    @discardableResult
    public func repariereGeraet(passwort: @MainActor () async -> String?,
                                schluessel: @MainActor () async -> String?) async -> Bool {
        guard var stored = session, !keySetupBusy, !geraetReparaturLaeuft else { return false }
        if RepairJournal.read(in: dataDirectory) != nil {
            keySetupError = "Eine frühere Reparatur ist noch offen. Starte Pling neu; sie wird dann abgeschlossen oder zurückgerollt."
            return false
        }
        geraetReparaturLaeuft = true
        keySetupBusy = true
        keySetupError = nil
        deviceCleanupWarning = nil
        defer {
            geraetReparaturLaeuft = false
            keySetupBusy = false
            discardPendingRecoveryKey()
        }

        // 1. Ask the backup gate while the inbox still runs: a refusal changes nothing and leaves the sync alone.
        // Before the login token, so a refusal never costs a password or a short-lived token.
        guard await backupIsComplete() else { return false }

        let login = GeraetReparatur()
        let token: GeraetReparatur.Token
        do {
            token = try await login.token(fuer: stored, passwort: passwort)
            guard !reparaturAbgebrochen else { throw GeraetReparatur.Fehler.abgebrochen }
        } catch {
            keySetupError = (error as? GeraetReparatur.Fehler)?.text ?? GeraetReparatur.Fehler.antwort.text
            return false
        }

        // 2. Stop the sync, then ask the gate again. This second answer is the binding one: no room key can have
        // arrived between it and the switch. Early exits after this point start the sync again.
        await stopSync()
        guard await backupIsComplete() else {
            await resumeSync()
            return false
        }
        // The gate may wait for uploads; an expired token must stop here, before anything is torn down.
        guard (try? token.pruefen()) != nil else {
            keySetupError = GeraetReparatur.Fehler.abgelaufen.text
            await resumeSync()
            return false
        }
        // The password question can wait long, and the SDK may have renewed the tokens meanwhile. Journal, rollback
        // and the old device's logout must use the current ones, or a rolled-back session restarts with a spent token.
        guard let aktuell = session, aktuell.deviceID == stored.deviceID, aktuell.userID == stored.userID else {
            keySetupError = GeraetReparatur.Fehler.antwort.text
            await resumeSync()
            return false
        }
        stored = aktuell

        // 3. Journal before the login: if the app dies while the new device is being created, the next start still
        // knows which side it was on. The new device is filled in as soon as its session exists. The old device's
        // token goes to the keychain first, so a later start can really sign it out.
        do {
            try repairTokens.save(RepairTokens(access: stored.accessToken, refresh: stored.refreshToken),
                                  deviceID: stored.deviceID)
        } catch {
            keySetupError = "Der Schlüsselbund konnte den Token für die Abmeldung nicht sichern. Es wurde nichts verändert."
            await resumeSync()
            return false
        }
        let oldDevice = RepairJournal.Device(stored)
        guard RepairJournal(old: oldDevice, new: nil, phase: .switching).write(in: dataDirectory) else {
            repairTokens.remove(deviceID: stored.deviceID)
            keySetupError = "Die Reparatur konnte nicht vorbereitet werden; es wurde nichts verändert."
            await resumeSync()
            return false
        }

        // 4. Tear down and move the store aside, all or nothing.
        tearDown()
        client = nil
        syncService = nil
        let alt: URL
        do {
            alt = try renameCryptoStore()
        } catch {
            repairTokens.remove(deviceID: stored.deviceID)
            RepairJournal.clear(in: dataDirectory)
            await restoreOldClient(stored)
            keySetupError = "Der lokale Speicher ließ sich nicht beiseitelegen; es wurde nichts verändert."
            return false
        }

        // 5. A new session in the real data path, so no second client ever owns the new device id.
        let neu: StoredSession
        var frischeSitzung: StoredSession?
        do {
            neu = try await login.anmelden(token, fuer: stored, geraetename: Self.deviceName)
            frischeSitzung = neu
            #if DEBUG
            if labFailNewTokenSave { throw RepairFehler.absichtlich }
            #endif
            try repairTokens.save(RepairTokens(access: neu.accessToken, refresh: neu.refreshToken), deviceID: neu.deviceID)
        } catch {
            // Only reached when the new token could not be kept: a journal naming that device would point at a token
            // the keychain never got and block every later repair. A failed logout names the device on the page.
            if let frisch = frischeSitzung { _ = await logoutAndWarn(frisch, label: "das neue Gerät") }
            repairTokens.remove(deviceID: stored.deviceID)
            RepairJournal.clear(in: dataDirectory)
            restoreRenamed(alt)
            await restoreOldClient(stored)
            // Distinct causes: the old catch-all sent users hunting for a password even when the keychain failed.
            keySetupError = (error as? GeraetReparatur.Fehler)?.text ?? (frischeSitzung == nil
                ? "Die neue Sitzung ließ sich nicht anmelden. Der alte Stand ist wiederhergestellt."
                : "Pling konnte die Anmeldung des neuen Geräts nicht im Schlüsselbund sichern. Der alte Stand ist wiederhergestellt.")
            return false
        }
        guard RepairJournal(old: oldDevice, new: RepairJournal.Device(neu), phase: .switching)
            .write(in: dataDirectory) else {
            // The journal could not name the new device, so it cannot help a later start; a failed logout is named
            // on the page instead, and the repair stays available.
            _ = await logoutAndWarn(neu, label: "das neue Gerät")
            repairTokens.remove(deviceID: stored.deviceID)
            RepairJournal.clear(in: dataDirectory)
            restoreRenamed(alt)
            await restoreOldClient(stored)
            keySetupError = "Die Reparatur konnte nicht vorbereitet werden; es wurde nichts verändert."
            return false
        }

        do {
            let neuerClient = try await makeClient(homeserverURL: stored.homeserverURL)
            try await neuerClient.restoreSession(session: Session(
                accessToken: neu.accessToken, refreshToken: neu.refreshToken, userId: neu.userID,
                deviceId: neu.deviceID, homeserverUrl: neu.homeserverURL, oauthData: nil, slidingSyncVersion: .native))
            try await start(neuerClient)
            await neuerClient.encryption().waitForE2eeInitializationTasks()
            #if DEBUG
            if labFailRepairAfterLogin { throw RepairFehler.absichtlich }
            #endif
            guard let raw = await schluessel() else { throw GeraetReparatur.Fehler.abgebrochen }
            guard case .success(let key) = RecoveryKeyText.parse(raw) else { throw RepairFehler.nichtSigniert }
            _ = try await KeyStateRules.applyRecoveryKey(
                key.value,
                to: SDKKeyStateSource(encryption: neuerClient.encryption(), userID: neu.userID,
                                      fallbackToServer: true))
            let port = HTTPDeviceKeysPort(homeserverURL: neu.homeserverURL, accessToken: neu.accessToken)
            let server = try await port.deviceKey(userID: neu.userID, deviceID: neu.deviceID)
            guard neuerClient.encryption().verificationState() == .verified,
                  server?.signedBySelfSigning == true else {
                throw RepairFehler.nichtSigniert
            }
            // The kept store may only go when the backup is still current.
            try await neuerClient.encryption().waitForBackupUploadSteadyState(progressListener: nil)

            // Verified: adopt the new session.
            guard !reparaturAbgebrochen else { throw GeraetReparatur.Fehler.abgebrochen }
            try store.save(neu)
            session = neu
            StoreIdentity(userID: neu.userID, deviceID: neu.deviceID).write(in: dataDirectory)
            persistRecoveryGate(false, for: neu)
            #if os(iOS)
            saveExtensionSession(neu)
            await reregisterPusher()
            #endif
            _ = RepairJournal(old: oldDevice, new: RepairJournal.Device(neu), phase: .adopting)
                .write(in: dataDirectory)
            #if DEBUG
            if labStopAfterSave { return true }
            #endif

            let ended = await logoutAndWarn(stored, label: "das alte Gerät")
            if ended {
                repairTokens.remove(deviceID: stored.deviceID)
                repairTokens.remove(deviceID: neu.deviceID)
                deleteRenamed(alt)
                RepairJournal.clear(in: dataDirectory)
            }
            deviceKeyMismatch = false
            await refreshKeyStatus()
            return true
        } catch {
            // Roll back: sign the new device out, put the old store back, start the old session again. When the new
            // device cannot be signed out, the journal and its token stay for the next start.
            let newEnded = await logoutAndWarn(neu, label: "das neue Gerät")
            tearDown()
            client = nil
            syncService = nil
            restoreRenamed(alt)
            await restoreOldClient(stored)
            if newEnded {
                repairTokens.remove(deviceID: neu.deviceID)
                repairTokens.remove(deviceID: stored.deviceID)
                RepairJournal.clear(in: dataDirectory)
            }
            keySetupError = "Die Reparatur ist nicht abgeschlossen. Der alte Stand ist wiederhergestellt; es wurde nichts gelöscht."
            return false
        }
    }

    enum RepairFehler: Error, Equatable {
        case nichtSigniert
        case absichtlich
    }

    /// True only when the backup is enabled and its upload has reached a steady state. It never enables the backup:
    /// the pinned SDK's `enableBackups()` creates a server backup version when none exists, and a second identity or
    /// backup over an existing account is exactly what the repair must not do.
    private func backupIsComplete() async -> Bool {
        #if DEBUG
        if labGateFailOnSecondCheck {
            labGateChecks += 1
            if labGateChecks >= 2 {
                keySetupError = "Die Raumschlüssel sind noch nicht vollständig in der Sicherung. Warte auf eine stabile Verbindung und versuche es erneut; es wurde nichts verändert."
                return false
            }
            return true
        }
        if let override = labBackupGateOverride {
            switch override {
            case .allowed:
                return true
            case .backupNotEnabled:
                keySetupError = "Die Schlüsselsicherung ist auf diesem Gerät nicht aktiv. Pling legt sie hier nicht neu an, weil dabei eine zweite Sicherung auf dem Server entstehen könnte. Öffne zuerst die Wiederherstellung; danach ist die Sicherung aktiv und die Reparatur möglich."
                return false
            case .uploadNotComplete:
                keySetupError = "Die Raumschlüssel sind noch nicht vollständig in der Sicherung. Warte auf eine stabile Verbindung und versuche es erneut; es wurde nichts verändert."
                return false
            }
        }
        #endif
        guard let client else { return false }
        let encryption = client.encryption()
        let enabled = encryption.backupState() == .enabled
        var uploaded = false
        if enabled {
            do {
                try await encryption.waitForBackupUploadSteadyState(progressListener: nil)
                uploaded = true
            } catch {
                uploaded = false
            }
        }
        switch StoreRebuildGate.decide(backupEnabled: enabled, uploadSucceeded: uploaded) {
        case .allowed:
            return true
        case .backupNotEnabled:
            keySetupError = "Die Schlüsselsicherung ist auf diesem Gerät nicht aktiv. Pling legt sie hier nicht neu an, weil dabei eine zweite Sicherung auf dem Server entstehen könnte. Öffne zuerst die Wiederherstellung; danach ist die Sicherung aktiv und die Reparatur möglich."
            return false
        case .uploadNotComplete:
            keySetupError = "Die Raumschlüssel sind noch nicht vollständig in der Sicherung. Warte auf eine stabile Verbindung und versuche es erneut; es wurde nichts verändert."
            return false
        }
    }

    /// Lab only: leaves the app in the crash window between moving the store and adopting the new session.
    #if DEBUG
    @discardableResult
    public func labPrepareRepairCrash(password: String) async -> Bool {
        guard let stored = session, !keySetupBusy else { return false }
        await stopSync()
        guard await backupIsComplete() else { await resumeSync(); return false }
        do {
            try repairTokens.save(RepairTokens(access: stored.accessToken, refresh: stored.refreshToken),
                                  deviceID: stored.deviceID)
        } catch {
            keySetupError = "Der Schlüsselbund konnte den Token für die Abmeldung nicht sichern. Es wurde nichts verändert."
            await resumeSync()
            return false
        }
        let oldDevice = RepairJournal.Device(stored)
        guard RepairJournal(old: oldDevice, new: nil, phase: .switching).write(in: dataDirectory) else {
            await resumeSync()
            return false
        }
        tearDown()
        client = nil
        syncService = nil
        guard (try? renameCryptoStore()) != nil else { return false }
        return true
    }

    /// Lab only: the crash window in the middle of the move: the database sits in the staging folder while the old
    /// -wal and -shm are still at their original names.
    @discardableResult
    public func labPrepareCrashAfterDatabaseMove() async -> Bool {
        guard let stored = session, !keySetupBusy else { return false }
        await stopSync()
        guard await backupIsComplete() else { await resumeSync(); return false }
        let oldDevice = RepairJournal.Device(stored)
        guard RepairJournal(old: oldDevice, new: nil, phase: .switching).write(in: dataDirectory) else {
            await resumeSync()
            return false
        }
        tearDown()
        client = nil
        syncService = nil
        let data = dataDirectory.appendingPathComponent("data")
        let stamp = Int(Date().timeIntervalSince1970)
        let staging = data.appendingPathComponent("\(Self.stagingPrefix)\(stamp).tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let from = data.appendingPathComponent("matrix-sdk-crypto.sqlite3")
        guard FileManager.default.fileExists(atPath: from.path),
              (try? FileManager.default.moveItem(at: from,
                                                to: staging.appendingPathComponent("matrix-sdk-crypto.sqlite3"))) != nil
        else { return false }
        return true
    }

    /// Lab only: the crash window after the new client already started (its DB, -wal and -shm exist in the kept
    /// folder while the new client's files sit at the store names).
    @discardableResult
    public func labPrepareRepairCrashAfterStart(password: String) async -> Bool {
        guard let stored = session, !keySetupBusy else { return false }
        await stopSync()
        guard await backupIsComplete() else { await resumeSync(); return false }
        do {
            try repairTokens.save(RepairTokens(access: stored.accessToken, refresh: stored.refreshToken),
                                  deviceID: stored.deviceID)
        } catch {
            keySetupError = "Der Schlüsselbund konnte den Token für die Abmeldung nicht sichern. Es wurde nichts verändert."
            await resumeSync()
            return false
        }
        let oldDevice = RepairJournal.Device(stored)
        guard RepairJournal(old: oldDevice, new: nil, phase: .switching).write(in: dataDirectory) else {
            await resumeSync()
            return false
        }
        tearDown()
        client = nil
        syncService = nil
        guard (try? renameCryptoStore()) != nil else { return false }
        guard let neuerClient = try? await makeClient(homeserverURL: stored.homeserverURL),
              let neu = try? await loginNewSession(neuerClient, stored: stored, password: password) else {
            return false
        }
        guard RepairJournal(old: oldDevice, new: RepairJournal.Device(neu), phase: .switching)
            .write(in: dataDirectory) else { return false }
        try? await start(neuerClient)
        try? await Task.sleep(for: .seconds(2))
        return true
    }
    #endif

    /// Logs in a brand-new device in the client that will own it. The login writes the session at the real data
    /// path; no temporary client ever holds the same device id.
    private func loginNewSession(_ client: Client, stored: StoredSession, password: String) async throws -> StoredSession {
        var name = stored.userID
        if name.hasPrefix("@") { name.removeFirst() }
        if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
        try await client.login(username: name, password: password,
                               initialDeviceName: Self.deviceName, deviceId: nil)
        guard let new = try? client.session() else {
            // The login created a device on the server; without a session object it cannot be addressed, so end it
            // through the client that owns it. If even that fails, the page names the device by its known id.
            let id = (try? client.deviceId()) ?? "unbekannt"
            do {
                try await client.logout()
            } catch {
                warnNotRemoved(id)
            }
            throw RepairFehler.absichtlich
        }
        let neu = StoredSession(homeserverURL: new.homeserverUrl, userID: new.userId, deviceID: new.deviceId,
                                accessToken: new.accessToken, refreshToken: new.refreshToken)
        // Immediately, before anything else can fail: the journal and the cleanup need this device's token.
        #if DEBUG
        if labFailNewTokenSave {
            let ended = await revokeFreshDevice(neu)
            if !ended { warnNotRemoved(neu.deviceID) }
            throw RepairFehler.absichtlich
        }
        #endif
        do {
            try repairTokens.save(RepairTokens(access: neu.accessToken, refresh: neu.refreshToken),
                                  deviceID: neu.deviceID)
        } catch {
            // The device exists; without its token in the store it could never be signed out later. End it now.
            let ended = await revokeFreshDevice(neu)
            if !ended { warnNotRemoved(neu.deviceID) }
            throw RepairFehler.absichtlich
        }
        return neu
    }

    /// Ends a device that was just created but cannot be used. Two attempts, no warning here: the caller names it.
    private func revokeFreshDevice(_ device: StoredSession) async -> Bool {
        for attempt in 1...2 {
            if await Self.logoutAnswer(token: device.accessToken, homeserver: device.homeserverURL) == .loggedOut {
                return true
            }
            if attempt < 2 { try? await Task.sleep(for: .seconds(1)) }
        }
        return false
    }

    /// Starts the sync again after an early exit of the repair, so the inbox keeps receiving.
    /// Starts the sync that `stopSync()` ended, without rebuilding the client (its delegate is already set). The
    /// state listener is registered again and the device status refreshed; the reason for the stop stays readable.
    private func resumeSync() async {
        let message = keySetupError
        guard let client, let service = syncService, hintergrundSync.darfStarten else { return }
        syncStateHandle = service.state(listener: SyncStateListener { [weak self] new in
            Task { @MainActor in self?.syncChanged(new) }
        })
        await service.start()
        Task { [weak self] in
            guard let self else { return }
            await client.encryption().waitForE2eeInitializationTasks()
            await self.refreshKeyStatus()
        }
        if keySetupError == nil { keySetupError = message }
    }

    /// Finishes the cleanup of an interrupted repair in the background: sign the other device out and only then
    /// drop the kept store and the journal. A 401 means the device is already gone and counts as done.
    private func finishJournal(_ journal: RepairJournal, step: RepairRecovery.Step) async {
        switch step {
        case .rollback:
            if let neu = journal.new {
                let done = await logoutDevice(neu)
                if !done { return }
                repairTokens.remove(deviceID: neu.deviceID)
            }
            repairTokens.remove(deviceID: journal.old.deviceID)
            RepairJournal.clear(in: dataDirectory)
        case .complete:
            let done = await logoutDevice(journal.old)
            guard done else { return }
            repairTokens.remove(deviceID: journal.old.deviceID)
            if let neu = journal.new { repairTokens.remove(deviceID: neu.deviceID) }
            deleteRenamedFromDisk()
            RepairJournal.clear(in: dataDirectory)
        case .refuse:
            break
        }
    }

    /// Signs one journaled device out by the keychain token. A missing token is a failure, not a success: without it
    /// the device could silently stay active. A soft logout (expired access token) is renewed with the refresh token.
    @discardableResult
    private func logoutDevice(_ device: RepairJournal.Device) async -> Bool {
        guard let tokens = repairTokens.tokens(deviceID: device.deviceID) else {
            // A journal from before the token was stored, or a device the user removed by hand: only the server's
            // device list can decide. Gone counts as done; a failed read is a failure and keeps the journal.
            if await deviceStillListed(device.deviceID) == false { return true }
            warnNotRemoved(device.deviceID)
            return false
        }
        return await logoutWithRefresh(device: device, tokens: tokens)
    }

    /// Whether the own account still lists this device. `nil` when the list could not be read.
    private func deviceStillListed(_ deviceID: String) async -> Bool? {
        guard let stored = session,
              let url = URL(string: stored.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/_matrix/client/v3/devices") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(stored.accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = root["devices"] as? [[String: Any]] else { return nil }
        return devices.contains { ($0["device_id"] as? String) == deviceID }
    }

    /// Signs one device out with the tokens of this session, stores them first, and names the device on failure.
    @discardableResult
    private func logoutAndWarn(_ stored: StoredSession, label: String) async -> Bool {
        let tokens = repairTokens.tokens(deviceID: stored.deviceID)
            ?? RepairTokens(access: stored.accessToken, refresh: stored.refreshToken)
        try? repairTokens.save(tokens, deviceID: stored.deviceID)
        return await logoutWithRefresh(device: RepairJournal.Device(stored), tokens: tokens)
    }

    /// Logout with up to three attempts. `soft_logout` means the device still exists and only the access token
    /// expired; then the refresh token renews it and the logout is tried again. Without a refresh token that is a
    /// failure and the journal stays for the next start.
    private func logoutWithRefresh(device: RepairJournal.Device, tokens start: RepairTokens) async -> Bool {
        var tokens = start
        for attempt in 1...3 {
            switch await Self.logoutAnswer(token: tokens.access, homeserver: device.homeserverURL) {
            case .loggedOut:
                repairTokens.remove(deviceID: device.deviceID)
                return true
            case .failed:
                break
            case .softLoggedOut:
                guard let refresh = tokens.refresh,
                      let renewed = await Self.refreshTokens(refresh: refresh,
                                                             homeserver: device.homeserverURL) else {
                    warnNotRemoved(device.deviceID)
                    return false
                }
                tokens = renewed
                try? repairTokens.save(tokens, deviceID: device.deviceID)
            }
            if attempt < 3 { try? await Task.sleep(for: .seconds(1)) }
        }
        warnNotRemoved(device.deviceID)
        return false
    }

    private func warnNotRemoved(_ deviceID: String) {
        let short = deviceID.count <= 6 ? deviceID : String(deviceID.prefix(6)) + "…"
        deviceCleanupWarning = "Das Gerät „Pling“ (\(short)) konnte nicht abgemeldet werden. Entferne es in den Konto-Einstellungen; sonst bleibt es in der Geräteliste."
    }

    /// The three files of the crypto store.
    private static let cryptoStoreSuffixes = [
        "matrix-sdk-crypto.sqlite3", "matrix-sdk-crypto.sqlite3-wal", "matrix-sdk-crypto.sqlite3-shm",
    ]
    private static let keptStorePrefix = "crypto-store.vor-neuaufbau-"
    private static let stagingPrefix = "neuaufbau-"

    /// Moves DB, -wal and -shm into one folder with a single timestamp. The folder is built under a temporary name
    /// and renamed once it is complete, so a partial set can never look like a whole store, and a new client's
    /// -wal/-shm can never be paired with the old database. The old store is never deleted here.
    private func renameCryptoStore() throws -> URL {
        let data = dataDirectory.appendingPathComponent("data")
        let stamp = Int(Date().timeIntervalSince1970)
        let staging = data.appendingPathComponent("\(Self.stagingPrefix)\(stamp).tmp", isDirectory: true)
        let kept = data.appendingPathComponent("\(Self.keptStorePrefix)\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for suffix in Self.cryptoStoreSuffixes {
                let from = data.appendingPathComponent(suffix)
                guard FileManager.default.fileExists(atPath: from.path) else { continue }
                try FileManager.default.moveItem(at: from, to: staging.appendingPathComponent(suffix))
            }
            try FileManager.default.moveItem(at: staging, to: kept)
        } catch {
            restoreFolder(staging, to: data)
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(at: kept)
            throw RepairFehler.absichtlich
        }
        guard FileManager.default.fileExists(
            atPath: kept.appendingPathComponent("matrix-sdk-crypto.sqlite3").path) else {
            restoreFolder(kept, to: data)
            try? FileManager.default.removeItem(at: kept)
            throw RepairFehler.absichtlich
        }
        return kept
    }

    private func restoreRenamed(_ kept: URL) {
        let data = dataDirectory.appendingPathComponent("data")
        restoreFolder(kept, to: data, replaceOriginals: true)
        try? FileManager.default.removeItem(at: kept)
    }

    /// Puts a folder's files back. With `replaceOriginals` the three names are removed first, so no new client's
    /// -wal/-shm survives next to the old database.
    private func restoreFolder(_ folder: URL, to data: URL, replaceOriginals: Bool = false) {
        if replaceOriginals {
            for suffix in Self.cryptoStoreSuffixes {
                try? FileManager.default.removeItem(at: data.appendingPathComponent(suffix))
            }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let from = folder.appendingPathComponent(name)
            let to = data.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: to)
            try? FileManager.default.moveItem(at: from, to: to)
        }
    }

    private func deleteRenamed(_ kept: URL) {
        try? FileManager.default.removeItem(at: kept)
    }

    enum StoreFolderKind: Equatable {
        case staging
        case kept
    }

    /// Kept folders and staging leftovers, newest first, with whether they hold a complete set (the database). and whether they hold the database.
    func renamedStoreFolders() -> [(folder: URL, stamp: Int, kind: StoreFolderKind, complete: Bool)] {
        let data = dataDirectory.appendingPathComponent("data")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: data.path)) ?? []
        return names.compactMap { name -> (URL, Int, StoreFolderKind, Bool)? in
            var stampText: String?
            var kind: StoreFolderKind?
            if name.hasPrefix(Self.keptStorePrefix) {
                stampText = String(name.dropFirst(Self.keptStorePrefix.count))
                kind = .kept
            } else if name.hasPrefix(Self.stagingPrefix), name.hasSuffix(".tmp") {
                stampText = String(name.dropFirst(Self.stagingPrefix.count).dropLast(4))
                kind = .staging
            }
            guard let stampText, let stamp = Int(stampText), let kind else { return nil }
            let folder = data.appendingPathComponent(name)
            let complete = FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("matrix-sdk-crypto.sqlite3").path)
            return (folder, stamp, kind, complete)
        }.sorted { $0.stamp > $1.stamp }
    }

    /// Restores the old store after a crash. A complete kept set is authoritative and replaces the originals. A
    /// staging folder is a move that was interrupted: it only fills names whose original is missing, so a real WAL
    /// or SHM that was never moved is never deleted.
    func restoreRenamedFromDisk() {
        let folders = renamedStoreFolders()
        let data = dataDirectory.appendingPathComponent("data")
        if let kept = folders.first(where: { $0.kind == .kept && $0.complete }) {
            for suffix in Self.cryptoStoreSuffixes {
                try? FileManager.default.removeItem(at: data.appendingPathComponent(suffix))
            }
            restoreFolder(kept.folder, to: data)
            try? FileManager.default.removeItem(at: kept.folder)
            for other in folders where other.folder != kept.folder {
                try? FileManager.default.removeItem(at: other.folder)
            }
            return
        }
        for folder in folders {
            restoreMissing(folder.folder, to: data)
            try? FileManager.default.removeItem(at: folder.folder)
        }
    }

    /// Moves only files whose original name is missing; an existing original stays untouched.
    private func restoreMissing(_ folder: URL, to data: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let to = data.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: to.path) else { continue }
            try? FileManager.default.moveItem(at: folder.appendingPathComponent(name), to: to)
        }
    }

    private func deleteRenamedFromDisk() {
        for folder in renamedStoreFolders() { try? FileManager.default.removeItem(at: folder.folder) }
    }

    private func cryptoStoreExists() -> Bool {
        FileManager.default.fileExists(
            atPath: dataDirectory.appendingPathComponent("data/matrix-sdk-crypto.sqlite3").path)
    }

    /// The server's answer to a logout, mapped by `LogoutRule`; 401 without `soft_logout` means the device is gone.
    nonisolated static func logoutAnswer(token: String, homeserver: String) async -> LogoutAnswer {
        guard let url = URL(string: homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/_matrix/client/v3/logout") else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return .failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return LogoutRule.answer(status: status, body: String(decoding: data, as: UTF8.self))
    }

    /// Signs a session out by its token alone, without an SDK client. An expired access token is renewed once with
    /// the refresh token.
    nonisolated static func abmeldenOhneClient(_ stored: StoredSession) async -> LogoutAnswer {
        let antwort = await logoutAnswer(token: stored.accessToken, homeserver: stored.homeserverURL)
        guard antwort == .softLoggedOut, let refresh = stored.refreshToken,
              let neu = await refreshTokens(refresh: refresh, homeserver: stored.homeserverURL) else { return antwort }
        return await logoutAnswer(token: neu.access, homeserver: stored.homeserverURL)
    }

    /// Renews an expired access token so a soft-logged-out device can still be signed out.
    nonisolated static func refreshTokens(refresh: String, homeserver: String) async -> RepairTokens? {
        guard let url = URL(string: homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/_matrix/client/v3/refresh") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": refresh])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = root["access_token"] as? String else { return nil }
        return RepairTokens(access: access, refresh: root["refresh_token"] as? String ?? refresh)
    }

    private func restoreOldClient(_ stored: StoredSession) async {
        do {
            let client = try await makeClient(homeserverURL: stored.homeserverURL)
            try await client.restoreSession(session: Session(
                accessToken: stored.accessToken, refreshToken: stored.refreshToken, userId: stored.userID,
                deviceId: stored.deviceID, homeserverUrl: stored.homeserverURL, oauthData: nil,
                slidingSyncVersion: .native))
            try await start(client)
        } catch {
            state = .offline("Der alte Stand ließ sich nicht wieder öffnen. Starte Pling neu.")
        }
    }

    /// The user declined the rebuild or left the page: the retained key is dropped at once. A mismatch message without
    /// its repair section would be a dead end (#54), so it turns into the step that leads back.
    public func discardPendingRecoveryKey() {
        pendingKeyAblauf?.cancel()
        pendingKeyAblauf = nil
        pendingRecoveryKey = nil
        canRebuildWithPendingKey = false
        if deviceKeyMismatch, keySetupError == Self.deviceKeyMismatchText {
            keySetupError = Self.repairKeyExpiredText
        }
        deviceKeyMismatch = false
    }

    /// Pling went to the background while the repair waits for the password, e.g. to fetch it from 1Password (#54):
    /// the key stays in memory for `frist` only, then it is dropped as if the page were left. Coming back in time
    /// keeps it; `pendingRecoveryKeyBleibt` ends the countdown.
    public func pendingRecoveryKeyLaeuftAb(nach frist: Duration = .seconds(180)) {
        guard deviceKeyMismatch else { return }
        pendingKeyAblauf?.cancel()
        pendingKeyAblauf = Task { [weak self] in
            try? await Task.sleep(for: frist)
            guard !Task.isCancelled, let self else { return }
            // The one-button repair holds its own copy of the key while it waits for the password: end that
            // question too, or the deadline from #54 would not bound the key's time in memory.
            if self.reparaturKnopfLaeuft || self.geraetReparaturLaeuft { self.reparaturAbbrechen() }
            self.discardPendingRecoveryKey()
        }
    }

    /// Back in Pling within the deadline: the retained key stays for the repair.
    public func pendingRecoveryKeyBleibt() {
        pendingKeyAblauf?.cancel()
        pendingKeyAblauf = nil
    }

    /// Whether a countdown for the retained key runs; for tests.
    var pendingKeyAblaufLaeuft: Bool { pendingKeyAblauf != nil }

    public static let repairKeyExpiredText = "Der Wiederherstellungsschlüssel ist nicht mehr im Speicher. Starte „Reparieren“ erneut und gib ihn einmal ein."

    /// The login gate: needs the key, does not need it, or the server could not be asked. An error must not look
    /// like "no backup": the gate stays and the user retries.
    private enum RecoveryDecision { case needs, no, unknown }

    private func persistRecoveryGate(_ on: Bool, for stored: StoredSession) {
        RecoveryGateStore.set(on, userID: stored.userID, deviceID: stored.deviceID, defaults: defaults)
    }

    private func recoveryGatePending(for stored: StoredSession) -> Bool {
        RecoveryGateStore.pending(userID: stored.userID, deviceID: stored.deviceID, defaults: defaults)
    }

    private func recoveryDecision(_ client: Client) async -> RecoveryDecision {
        let encryption = client.encryption()
        let recovery = SchluesselEinrichtung.recoveryState(encryption.recoveryState())
        do {
            let onServer = try await encryption.backupExistsOnServer()
            return SchluesselEinrichtung.needsRecoveryKey(recovery: recovery, backupOnServer: onServer) ? .needs : .no
        } catch {
            return .unknown
        }
    }

    /// Holds the sync at the gate. The flag is persisted, so a restart after quitting here shows the gate again
    /// instead of syncing without the key.
    private func holdAtRecoveryGate(_ client: Client, stored: StoredSession, unknown: Bool) async {
        persistRecoveryGate(true, for: stored)
        recoveryClient = client
        recoveryRequired = true
        if unknown {
            keySetupError = "Der Server antwortet nicht. Prüfe die Verbindung und versuche es erneut."
        }
        keySetup = await readKeySetup(client)
        // Before the first sync the SDK may not have finished its E2EE setup; reading once can show "unknown" for a
        // device that is in fact unsigned. Finish the pending initialization and read again, so the gate names a
        // real state instead of leaving the user with "Unbekannt".
        if keySetup?.crossSigning == .unknown {
            await client.encryption().waitForE2eeInitializationTasks()
            keySetup = await readKeySetup(client)
        }
        keyStatus = keySetup.map { KeyStatus(deviceID: $0.deviceID, crossSigning: $0.crossSigning, backup: $0.backup) }
        state = .ready
        syncReadyAt = Date()
        // Reached in the background (a restart there, or the app left while the gate was read): pause like `start`.
        await pausiereImHintergrund(stoppeSync: false)
    }

    /// Retries the server check while the gate is open. A network error keeps the gate and the error text.
    public func retryRecoveryCheck() async {
        guard let client = recoveryClient, !keySetupBusy else { return }
        keySetupBusy = true
        keySetupError = nil
        switch await recoveryDecision(client) {
        case .needs:
            keySetupError = "Dieses Konto hat eine Sicherung. Gib den Wiederherstellungsschlüssel ein."
        case .unknown:
            keySetupError = "Der Server antwortet nicht. Prüfe die Verbindung und versuche es erneut."
        case .no:
            if let stored = session { persistRecoveryGate(false, for: stored) }
            recoveryClient = nil
            recoveryRequired = false
            keySetupBusy = false
            do {
                try await start(client)
                await refreshKeyStatus()
            } catch {
                state = .offline("Verbindung zum Server fehlgeschlagen: \(error.localizedDescription)")
            }
            return
        }
        keySetupBusy = false
    }

    /// Ends the login gate. `raw == nil` skips the recovery on purpose, which the user confirms in the UI. Only after
    /// this does the sync start, so a new device reads nothing before the decision.
    public func finishLoginRecovery(withKey raw: String?) async {
        guard let client = recoveryClient else { return }
        var recoveryKey: String?
        if let raw, !raw.isEmpty {
            switch RecoveryKeyText.parse(raw) {
            case .failure(let problem):
                keySetupError = SchluesselEinrichtung.errorText(problem)
                return
            case .success(let key):
                recoveryKey = key.value
            }
        }
        if let key = recoveryKey {
            keySetupBusy = true
            keySetupError = nil
            do {
                try await client.encryption().recover(recoveryKey: key)
            } catch {
                keySetupError = SchluesselEinrichtung.errorText(error)
                keySetupBusy = false
                recoveryKey = nil
                return
            }
            keySetupBusy = false
        }
        if let stored = session { persistRecoveryGate(false, for: stored) }
        recoveryClient = nil
        recoveryRequired = false
        keySetupError = nil
        do {
            try await start(client)
            // The gate imported before the first sync, when the SDK could not see this device. Check the signature
            // first and repeat the same import only when it is still missing; an already signed device stays quiet.
            if let key = recoveryKey, let userID = try? client.userId() {
                let source = SDKKeyStateSource(encryption: client.encryption(), userID: userID,
                                               fallbackToServer: false)
                if source.verificationState() != .verified {
                    keySetupBusy = true
                    do {
                        try await KeyStateRules.signOwnDeviceIfNeeded(key, source: source)
                    } catch {
                        keySetupError = SchluesselEinrichtung.errorText(error)
                    }
                    keySetupBusy = false
                }
            }
            recoveryKey = nil
            await refreshKeyStatus()
        } catch {
            recoveryKey = nil
            state = .offline("Verbindung zum Server fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    public static let deviceKeyMismatchText = "Die Geräteschlüssel dieses Macs weichen von der Serverkopie ab. Mit „Reparieren“ meldet Pling ein neues Gerät an und bestätigt es mit deinem Wiederherstellungsschlüssel. Nur wenn der Server es verlangt, brauchst du das Passwort deines Pling-/Matrix-Kontos."

    /// Bridges deployed on the homeserver (provisioning API reachable), whether logged in or not.
    public private(set) var availableBridges: Set<String> = []
    /// Bridges that actually have a login for this user (provisioning whoami).
    public private(set) var loggedInBridges: Set<String> = [] { didSet { dienstStand &+= 1 } }
    /// True once the server answered the bridge state. Without it a missing login is not a lost connection.
    public private(set) var bridgeStateKnown = false { didSet { dienstStand &+= 1 } }

    /// Test seam: one bridge's `whoami` answer; nil means the bridge is not deployed or not reachable. The app path
    /// asks the provisioning API itself.
    @ObservationIgnored var bridgeLoginAnswer: (@Sendable (BridgeInfo) async -> Result<[BridgeLogin], Error>?)?

    @ObservationIgnored private var bridgeStatusLoad: (task: Task<Void, Never>, generation: Int)?
    @ObservationIgnored private var bridgeStatusLoadedAt: Date?

    /// The one startup/foreground path for the bridge state, shared by Mac and iPhone. A failed answer keeps the
    /// last confirmed state (unknown ≠ disconnected). Repeated calls within a minute are folded together.
    /// `start(_:)` calls it for every session, so a sign-in after the app started asks the bridges too.
    public func refreshBridgeStatusIfNeeded(force: Bool = false) async {
        guard session != nil else { return }
        if !force, let at = bridgeStatusLoadedAt, Date().timeIntervalSince(at) < 60 { return }
        let generation = kontoGeneration
        if let laufend = bridgeStatusLoad {
            guard laufend.generation != generation else {
                await laufend.task.value
                return
            }
            // A load of the account before this one discards its answer (`refreshBridgeAvailability`): not waited
            // for, this account asks on its own.
            bridgeStatusLoad = nil
        }
        let task = Task { [weak self] in
            await self?.refreshBridgeAvailability()
            guard let self, self.kontoGeneration == generation else { return }
            self.bridgeStatusLoadedAt = Date()
        }
        bridgeStatusLoad = (task, generation)
        await task.value
        if bridgeStatusLoad?.task == task { bridgeStatusLoad = nil }
    }

    public func refreshBridgeAvailability() async {
        let generation = kontoGeneration
        var deployed = Set<String>()
        // Unknown is not logged out: start from the last confirmed state. Only a successful answer changes it.
        var loggedIn = loggedInBridges
        var answered = false
        var answeredNetworks: Set<String> = []
        var loginZahlen = bestaetigteLoginZahl
        var fresh: [String: [BridgeLogin]] = [:]
        var stoerungNeu = stoerung
        let mitgliedschaft = raumMitgliedschaften()
        // What the spaces already say about logins, per network.
        var derived: [String: [BridgeLogin]] = [:]
        for space in bridgeRooms.loginSpaces {
            guard let network = Network(bridgeID: space.protocolID) else { continue }
            derived[network.rawValue, default: []].append(
                BridgeLogin(network: network, loginID: space.loginID, spaceRoomID: space.roomID))
            stoerungNeu.loginRaeume[space.roomID] = HiddenBridgeRooms.key(network: network, loginID: space.loginID)
        }
        for bridge in BridgeInfo.all {
            let answer: Result<[BridgeLogin], Error>?
            if let bridgeLoginAnswer {
                answer = await bridgeLoginAnswer(bridge)
            } else {
                guard let client = provisioning(bridge: bridge.id), (try? await client.flows()) != nil else { continue }
                deployed.insert(bridge.network.rawValue)
                do {
                    let logins = try await client.loginInfo()
                    answer = .success(logins.compactMap { info -> BridgeLogin? in
                        guard let id = info.id, !id.isEmpty else { return nil }
                        let name = info.name.map { Fremdtext.saeubere($0, grenze: 60) }
                        return BridgeLogin(network: bridge.network, loginID: id,
                                           remoteName: name?.isEmpty == true ? nil : name, spaceRoomID: info.spaceRoom,
                                           abgemeldet: info.istAbgemeldet)
                    })
                } catch {
                    answer = .failure(error)
                }
            }
            guard let answer else { continue }
            let network = bridge.network.rawValue
            switch answer {
            case .success(let logins):
                answered = true
                answeredNetworks.insert(network)
                // A login missing from the answer stays unless a logout is proven: the bridge skips a login it
                // cannot load and still answers 200. A kept login marks the service instead.
                for login in logins {
                    if let raum = login.spaceRoomID { stoerungNeu.loginRaeume[raum] = login.key }
                    // The bridge lists it again: whatever this app ended of it is over.
                    stoerungNeu.selbstBeendet.remove(login.key)
                }
                if !logins.isEmpty { stoerungNeu.selbstBeendet.remove("\(network)/") }
                let offen = unbelegtFehlende(bridge.network, answered: logins, derived: derived[network] ?? [],
                                             beleg: stoerungNeu, mitgliedschaft: mitgliedschaft)
                let wirksam = logins + offen
                // Only active logins count: one the service ended or the bridge no longer lists is no second account.
                loginZahlen[network] = logins.filter { !$0.abgemeldet }.count
                if wirksam.isEmpty { loggedIn.remove(network) } else { loggedIn.insert(network) }
                fresh[network] = Self.loginAnswer(answered: wirksam, known: [], derived: [])
                let aktiv = logins.filter { !$0.abgemeldet }
                stoerungNeu.logins[network] = offen.isEmpty ? nil : offen.map {
                    // The successor travels with the kept login, so the next start shows the one tile before the
                    // bridge answered again (review F4).
                    let neu = Self.nachfolger(von: $0, abgemeldet: false, aktiv: aktiv)
                    return BridgeStoerung.Login(loginID: $0.loginID, remoteName: $0.remoteName, spaceRoomID: $0.spaceRoomID,
                                                nachfolgerID: neu?.loginID, nachfolgerName: neu?.remoteName)
                }
                if !logins.isEmpty { stoerungNeu.dienste.remove(network) }
            case .failure:
                // A failed `whoami` is not "no logins": the known list stays and a login only a space names joins it.
                Self.log.error("bridge whoami failed: \(bridge.id, privacy: .public)")
                fresh[network] = Self.loginAnswer(answered: nil, known: logins(for: bridge.network),
                                                  derived: derived[network] ?? [])
            }
        }
        // Signed out while the bridges answered: their logins, counts and faults belong to the old account and
        // would survive in the defaults into the next sign-in (review G1 doppelte-dienste F1).
        guard generation == kontoGeneration else { return }
        availableBridges = deployed
        loggedInBridges = loggedIn
        defaults.set(Array(loggedInBridges), forKey: Self.loggedInBridgesKey)
        setzeStoerung(stoerungNeu)
        // A failed or missing answer is unknown, not a confirmed logout.
        if answered { bridgeStateKnown = true }
        takeBridgeLogins(fresh)
        // Committed only now, together with the login list: a refresh between the bridge loop and this line must not
        // retry a removal for a login that just came back (review R3-1).
        merkeAntworten(answeredNetworks)
        if loginZahlen != bestaetigteLoginZahl { bestaetigteLoginZahl = loginZahlen }
        uebertrageAltloginRaeume()
        pruneServiceFilter()
    }

    // MARK: Old logins after a new pairing

    /// A login that is not in use: the service ended it (`BAD_CREDENTIALS`, `LOGGED_OUT`), or the bridge no longer
    /// lists it and nothing proves a logout (kept, `nichtGeladen`). It never counts as an active login.
    public func istInaktiv(_ login: BridgeLogin) -> Bool {
        login.abgemeldet || Self.nichtGeladen(login, in: stoerung)
    }

    /// The logins of a service that are in use. Pairing a web account counts only these.
    public func aktiveLogins(for network: Network) -> [BridgeLogin] {
        logins(for: network).filter { !istInaktiv($0) }
    }

    /// The active login an inactive one was replaced by (user report 8.11.2026: after a new pairing the old login stayed
    /// listed or kept, and the service showed twice). Nil for an active login.
    public func altloginNachfolger(_ login: BridgeLogin) -> BridgeLogin? {
        guard istInaktiv(login) else { return nil }
        return Self.nachfolger(von: login, abgemeldet: login.abgemeldet, aktiv: aktiveLogins(for: login.network))
    }

    /// The one rule for "the same account, paired anew" (review F1, 8.11.2026). A login only kept because the bridge
    /// skipped it for a moment must never be pushed aside by another account:
    /// - A service whose login ID is the account identity (`DienstKennung`): only the same identity. A different ID
    ///   is a different phone number or user, so such a login keeps its tile and its hint.
    /// - Otherwise the same remote name.
    /// - No name at all: only a login the service provably ended (`abgemeldet`) while exactly one login is active.
    static func nachfolger(von login: BridgeLogin, abgemeldet: Bool, aktiv: [BridgeLogin]) -> BridgeLogin? {
        let andere = aktiv.filter { $0.loginID != login.loginID }
        let netzwerk = login.network.rawValue
        if let kennung = DienstKennung.ausLogin(netzwerk: netzwerk, loginID: login.loginID) {
            return andere.first { DienstKennung.ausLogin(netzwerk: netzwerk, loginID: $0.loginID) == kennung }
        }
        let schluessel = Self.abloeseSchluessel(login.remoteName)
        if schluessel.isEmpty { return abgemeldet && andere.count == 1 && aktiv.count == 1 ? andere[0] : nil }
        return andere.first { Self.abloeseSchluessel($0.remoteName) == schluessel }
    }

    /// The name key for replacing an old login. A phone number counts in full (review R2-3: Signal names a login by
    /// its number, and two numbers may end alike); `kontenSchluessel` keeps its last four digits for the pairing.
    static func abloeseSchluessel(_ name: String?) -> String {
        let text = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ziffern = text.filter { $0.isASCII && $0.isNumber }
        if !text.contains("…"), !ziffern.isEmpty, !text.contains(where: \.isLetter) { return "tel:" + ziffern }
        return DienstPaarungRegel.kontenSchluessel(text)
    }

    /// The login a room of `loginID` belongs to today: an old login's rooms belong to its successor.
    private func heutigerLogin(_ network: Network, _ loginID: String) -> String {
        guard let login = login(for: network, loginID: loginID), let neu = altloginNachfolger(login) else { return loginID }
        return neu.loginID
    }

    /// The logins a view shows and counts: every login except an old one beside its successor. Settings lists all.
    public func sichtbareLogins(for network: Network) -> [BridgeLogin] {
        logins(for: network).filter { altloginNachfolger($0) == nil }
    }

    /// Rows that still name an old login move to its successor, so its chats show under the one tile. Only those rows
    /// change; every other attribution stays as the summary refresh set it.
    private func uebertrageAltloginRaeume() {
        var next = rooms
        for index in next.indices {
            guard let loginID = next[index].loginID else { continue }
            next[index].loginID = heutigerLogin(next[index].network, loginID)
        }
        guard next != rooms else { return }
        rooms = next
        updateBadgeState()
    }

    /// Rail slot of an old login → slot of its successor: the one tile takes the place and folder the old login had.
    /// Only for a login the service provably ended: a kept login may come back and must find its place (review F1).
    public var altloginSlotAbbildung: [String: String] {
        var abbildung: [String: String] = [:]
        for network in Network.allCases where network != .matrix {
            for login in logins(for: network) where login.abgemeldet {
                guard let neu = altloginNachfolger(login) else { continue }
                abbildung[RailSlot.login(network, login.loginID).id] = RailSlot.login(network, neu.loginID).id
            }
        }
        return abbildung
    }

    /// The rail slots of one account become the one tile's slot: an ended old login's slot first (its successor keeps
    /// the place and folder), then the web slot of a proven pair, then the start cleanup of old slot IDs. Idempotent;
    /// the app runs it at every start and after every change of the tiles.
    public func vereinheitlicheSlots(kacheln: [DienstEintrag], kontoIDs: [UUID]) {
        let altlogins = altloginSlotAbbildung
        if !altlogins.isEmpty { railLayout.migrateSlots { altlogins[$0] ?? $0 } }
        let mapping = DienstKachelRegeln.zusammenfuehrung(kacheln)
        if !mapping.isEmpty { railLayout.migrateSlots { mapping[$0] ?? $0 } }
        bereinigeRailAltbestand(kontoIDs: kontoIDs, kachelIDs: kacheln.map(\.id))
    }

    /// The stored links as the pairing reads them, with a link to an old login handed to its successor (review F2):
    /// the web account linked to the old pairing is the web side of the new one. Nothing stored changes.
    public func wirksameVerknuepfungen(_ roh: [String: String]) -> [String: String] {
        var ersatz: [String: String] = [:] // "network/old" → "network/new"
        for network in Network.allCases where network != .matrix {
            for login in logins(for: network) {
                guard let neu = altloginNachfolger(login) else { continue }
                ersatz["\(network.rawValue)/\(login.loginID)"] = "\(network.rawValue)/\(neu.loginID)"
            }
        }
        guard !ersatz.isEmpty else { return roh }
        var ergebnis: [String: String] = [:]
        for (schluessel, link) in roh where schluessel.hasPrefix("web:") {
            ergebnis[schluessel] = ersatz[link] ?? link
        }
        // The native side carries the same value as its web side; rebuilt from the values so the successor holds it.
        for (schluessel, link) in roh where schluessel.hasPrefix("nativ:") && ersatz[link] == nil {
            ergebnis[schluessel] = link
        }
        for link in Set(ergebnis.filter { $0.key.hasPrefix("web:") }.values) {
            guard let trenner = link.firstIndex(of: "/") else { continue }
            let schluessel = "nativ:\(link[..<trenner]):\(link[link.index(after: trenner)...])"
            if ergebnis[schluessel] == nil { ergebnis[schluessel] = link }
        }
        return ergebnis
    }

    /// The active login whose account identity a web page named, if exactly one has it.
    public func login(for network: Network, kontoKennung: String) -> BridgeLogin? {
        let treffer = aktiveLogins(for: network).filter {
            DienstKennung.ausLogin(netzwerk: network.rawValue, loginID: $0.loginID) == kontoKennung
        }
        return treffer.count == 1 ? treffer[0] : nil
    }

    /// A web page named its account identity. A matching login is stored as the web account's pair, so the next start
    /// pairs it before the page loaded again (no tile that splits and joins at every start). A stored link to a login
    /// of another identity is wrong now (review R2-1: the user signed another account in): it is replaced by the
    /// matching login or marked `anderesKonto`, so the next start stays split before the page loaded. A separation the user made stays. Only the link is stored, never the identity.
    /// - Returns: true when a link to another account was dropped or replaced; the app tells the user.
    @discardableResult
    public func verknuepfeNachKennung(webKonto: UUID, network: Network, kontoKennung: String) -> Bool {
        let dienst = network.rawValue
        let bisher = preferences.verknuepfung(webKonto: webKonto, dienst: dienst)
        guard bisher != DienstPaarungRegel.getrennt else { return false }
        let widerspricht = bisher.flatMap { link -> Bool? in
            guard let trenner = link.firstIndex(of: "/") else { return nil }
            let andere = DienstKennung.ausLogin(netzwerk: String(link[..<trenner]),
                                                loginID: String(link[link.index(after: trenner)...]))
            return andere.map { $0 != kontoKennung }
        } ?? false
        if let login = login(for: network, kontoKennung: kontoKennung) {
            preferences.verknuepfe(webKonto: webKonto, dienst: dienst, netzwerk: dienst, loginID: login.loginID)
        } else if widerspricht {
            preferences.markiereAnderesKonto(webKonto: webKonto, dienst: dienst)
        }
        return widerspricht
    }

    /// One bridge's login list from its answer. Without a successful answer the known list stays, joined by logins
    /// only a space names; a successful answer replaces it. Nil means "no answer at all", so nothing is stored.
    static func loginAnswer(answered: [BridgeLogin]?, known: [BridgeLogin], derived: [BridgeLogin]) -> [BridgeLogin]? {
        if let answered { return answered }
        var union = known
        for login in derived where !union.contains(where: { $0.loginID == login.loginID }) {
            union.append(login)
        }
        return union.isEmpty ? nil : union
    }

    /// The logins of one service that a successful `whoami` left out without proof of a logout: known ones, those a
    /// joined login space names, and those kept from an earlier answer. Each stays until the bridge lists it again,
    /// this app ends it, or its space is gone (`BridgeCleanupRule.abmeldungBelegt`).
    private func unbelegtFehlende(_ network: Network, answered: [BridgeLogin], derived: [BridgeLogin],
                                  beleg: BridgeStoerung, mitgliedschaft: (String) -> RoomMembership?) -> [BridgeLogin] {
        let genannt = Set(answered.map(\.loginID))
        var kandidaten: [String: BridgeLogin] = [:]
        for login in logins(for: network) + derived where !genannt.contains(login.loginID) {
            // The space the index found wins over none; a login keeps its own name.
            if let bekannt = kandidaten[login.loginID], bekannt.spaceRoomID != nil || login.spaceRoomID == nil { continue }
            let name = kandidaten[login.loginID]?.remoteName ?? login.remoteName
            kandidaten[login.loginID] = BridgeLogin(network: network, loginID: login.loginID, remoteName: name,
                                                    spaceRoomID: login.spaceRoomID)
        }
        return kandidaten.values.filter { login in
            !beleg.abmeldungBelegt(login.key, raum: login.spaceRoomID, mitgliedschaft: mitgliedschaft)
        }.sorted { $0.loginID < $1.loginID }
    }

    /// Every room's membership, read once per pass: a login space a complete bridge fetch lost is left, otherwise
    /// the client's own state counts. Unknown rooms answer nil.
    private func raumMitgliedschaften() -> (String) -> RoomMembership? {
        if let raumMitgliedschaftAntwort { return raumMitgliedschaftAntwort }
        var bekannt: [String: RoomMembership] = [:]
        for room in client?.rooms() ?? [] { bekannt[room.id()] = RoomMembership(room.membership()) }
        let verlassen = stoerung.verlasseneRaeume
        return { verlassen.contains($0) ? .left : bekannt[$0] }
    }

    /// The login spaces a fetch may judge: those known when it started. A space a login brings while the fetch runs
    /// is not in an older answer and must not count as left.
    private var bekannteLoginRaeume: Set<String> {
        bridgeRooms.allLoginSpaceRoomIDs.union(stoerung.loginRaeume.keys)
    }

    /// The proof of a deleted login space: known when the fetch started, and a complete answer no longer names the
    /// room at all (joined or invited, whatever its `m.bridge`). An answer past the limit, without a count or with a
    /// skipped entry says nothing. Returns whether a space was newly left.
    private func merkeVerlasseneLoginRaeume(_ fetched: BridgeRoomFetch.Result, bekannt: Set<String>) -> Bool {
        var neu = stoerung
        // A space the answer names is there, whatever else the answer lacks.
        neu.verlasseneRaeume.subtract(fetched.roomIDs)
        var neuWeg = false
        if fetched.complete {
            let weg = bekannt.subtracting(fetched.roomIDs)
            neuWeg = !weg.subtracting(neu.verlasseneRaeume).isEmpty
            neu.verlasseneRaeume.formUnion(weg)
        }
        setzeStoerung(neu)
        return neuWeg
    }

    /// "Entfernen und Daten löschen …" for the whole service ends nothing at the bridge, so it is offered only while
    /// the bridge names no login of it: logged out, or every login kept without a `whoami` entry.
    public func dienstEntfernbar(_ network: Network) -> Bool {
        guard logins(for: network).allSatisfy({ Self.nichtGeladen($0, in: stoerung) }) else { return false }
        return disconnectedNetworks.contains(network) || verbindungGestoert(network)
    }

    /// A login this account keeps without a `whoami` entry: the bridge did not load it.
    static func nichtGeladen(_ login: BridgeLogin, in stoerung: BridgeStoerung) -> Bool {
        stoerung.logins[login.network.rawValue]?.contains { $0.loginID == login.loginID } == true
    }

    private func merkeAntworten(_ netze: Set<String>) {
        guard !netze.isSubset(of: bridgeAnswers) else { return }
        bridgeAnswers.formUnion(netze)
    }

    /// The network's login list is known and holds at most one login (also one without chats): only then may a web
    /// account pair with a login by the rule alone (`DienstPaarungRegel`). Known means the bridge answered in this
    /// run, or its last successful answer (kept across runs) held at most one login and nothing known now says
    /// more: a bridge that is slow or down at start must not split every service into a chat and a web tile.
    public func loginListeEindeutig(_ dienst: String) -> Bool {
        // Logged-out and kept old logins do not count (user rule 8.11.2026): one active login is the account.
        guard let network = Network(rawValue: dienst), aktiveLogins(for: network).count <= 1 else { return false }
        return bridgeAnswers.contains(dienst) || (bestaetigteLoginZahl[dienst] ?? 2) <= 1
    }

    private func setzeStoerung(_ neu: BridgeStoerung) {
        guard neu != stoerung else { return }
        stoerung = neu
        if let data = try? JSONEncoder().encode(stoerung) { defaults.set(data, forKey: Self.bridgeStoerungKey) }
    }

    #if DEBUG
    /// Test seam: a disruption as the bridge passes record it, without a bridge.
    func labSetzeStoerung(_ neu: BridgeStoerung) { setzeStoerung(neu) }
    #endif

    /// The bridge stopped listing a login of this service, or answers without any while its chats stay, and nothing
    /// proves a logout. The chats stay visible; Settings shows "Verbindung gestört – neu verbinden".
    public func verbindungGestoert(_ network: Network) -> Bool { stoerung.betrifft(network) }

    /// What the sidebar and the service filter show: only services whose bridge login is active **and** connected.
    /// A separated or logged-out service belongs to Settings › Dienste; after a logout its chats are gone from the
    /// inbox, so the hint there no longer depends on a room. This is the one source for the Mac rail and the iPhone
    /// service row.
    public var sidebarNetworks: [Network] {
        Network.allCases.filter { network in network != .matrix && serviceIsActive(network) }
    }

    /// Unknown is not disconnected: before the first definite bridge answer, services with rooms or a connected
    /// bridge stay visible. Only a confirmed login state can hide one.
    private func serviceIsActive(_ network: Network) -> Bool {
        if isServiceReachable(network) { return isBridgeConnected(network) }
        guard !bridgeStateKnown else { return false }
        return isBridgeConnected(network)
    }

    /// Services that are logged in, regardless of visible or archived rooms. Settings uses this for "Verbunden".
    public var connectedServices: [Network] {
        Network.allCases.filter { $0 != .matrix && isServiceReachable($0) }
    }

    /// Services that were connected and whose login is now definitively gone. They belong only to Settings ›
    /// Dienste, together with a loss hint and the way to reconnect.
    public var disconnectedNetworks: [Network] {
        Network.allCases.filter { network in
            network != .matrix && bridgeStateKnown && !isServiceReachable(network)
                && (rooms.contains { $0.network == network } || knownServices.contains(network.rawValue))
        }
    }

    public func markBridgeLoggedIn(_ network: Network) {
        loggedInBridges.insert(network.rawValue)
        defaults.set(Array(loggedInBridges), forKey: Self.loggedInBridgesKey)
        rememberService(network)
        bridgeStateKnown = true
        pruneServiceFilter()
    }

    public func markBridgeLoggedOut(_ network: Network) {
        loggedInBridges.remove(network.rawValue)
        defaults.set(Array(loggedInBridges), forKey: Self.loggedInBridgesKey)
        bridgeStateKnown = true
        pruneServiceFilter()
    }

    /// The server says this bridge has a login right now, or one it stopped listing is not proven logged out
    /// (`verbindungGestoert`). A service with rooms but without either is shown with a hint.
    public func isServiceReachable(_ network: Network) -> Bool {
        loggedInBridges.contains(network.rawValue) || stoerung.betrifft(network)
    }

    public func isServiceAvailable(_ network: Network) -> Bool {
        availableBridges.contains(network.rawValue)
    }

    public func isBridgeLoggedIn(_ network: Network) -> Bool {
        loggedInBridges.contains(network.rawValue) || bridgedNetworks.contains(network.rawValue)
    }

    public func isBridgeConnected(_ network: Network) -> Bool {
        _ = raumPraesenz
        return bridgedNetworks.contains(network.rawValue) || raumPraesenz.mitRaeumen.contains(network)
    }

    public func markBridgeConnected(_ network: Network) {
        // Observed: an unchanged set is not written, so a repeated connect redraws nothing.
        guard !bridgedNetworks.contains(network.rawValue) else { return }
        bridgedNetworks.insert(network.rawValue)
        defaults.set(Array(bridgedNetworks), forKey: Self.bridgedNetworksKey)
    }

    /// Remembers a service this account used. Only the "Getrennt" hint reads it, never a room or a message.
    private func rememberService(_ network: Network) {
        guard network != .matrix, knownServices.insert(network.rawValue).inserted else { return }
        defaults.set(Array(knownServices), forKey: Self.knownServicesKey)
    }

    public func markBridgeDisconnected(_ network: Network) {
        if bridgedNetworks.contains(network.rawValue) {
            bridgedNetworks.remove(network.rawValue)
            defaults.set(Array(bridgedNetworks), forKey: Self.bridgedNetworksKey)
        }
        pruneServiceFilter()
    }

    // MARK: - Logins of a service

    /// The logins of one service, as the bridge reports them. Empty when the bridge has none or is not reachable.
    /// Two logins with the same name get a counter ("Arbeit", "Arbeit 2"), so no two entries read alike.
    public func logins(for network: Network) -> [BridgeLogin] {
        let roh = bridgeLogins[network.rawValue] ?? [] // read first: registers the observation on every path
        dienstCacheAuffrischen()
        if let fertig = loginsCache[network.rawValue] { return fertig }
        let neu = Self.benannteLogins(roh)
        loginsCache[network.rawValue] = neu
        return neu
    }

    private static func benannteLogins(_ roh: [BridgeLogin]) -> [BridgeLogin] {
        let sorted = roh.sorted {
            $0.shortName.localizedCaseInsensitiveCompare($1.shortName) == .orderedAscending
        }
        var seen: [String: Int] = [:]
        return sorted.map { login in
            var copy = login
            copy.suffix = nil
            let name = copy.shortName.lowercased()
            let count = (seen[name] ?? 0) + 1
            seen[name] = count
            if count > 1 { copy.suffix = "\(count)" }
            return copy
        }
    }

    /// The slot ID a stored entry means today: a service with exactly one login used to be stored as the login-less
    /// entry (`service:<network>`), and that slot is now the login's (`service:<network>:<login>`). Zero or several
    /// logins keep their stored ID.
    public func canonicalSlotID(_ id: String) -> String {
        guard let slot = RailSlot(id: id), case .service(let network) = slot else { return id }
        let logins = sichtbareLogins(for: network)
        guard logins.count == 1 else { return id }
        return RailSlot.login(network, logins[0].loginID).id
    }

    /// Every service entry the filter and the rail offer. Each bridge login is its own entry, also when the service
    /// has only one: that is what makes a Slack workspace a service. The login-less network entry stays only for
    /// rooms no login claims (docs/MEHRFACHKONTEN.md, "Altbestand"), or when the bridge knows no login at all.
    public var serviceEntries: [ServiceLoginRef] {
        beobachteDienstEingaben()
        dienstCacheAuffrischen()
        if let fertig = serviceEntriesCache { return fertig }
        let neu = berechneServiceEntries()
        serviceEntriesCache = neu
        return neu
    }

    // MARK: Service entry cache

    /// Bumped by every input of the service entries (rooms, bridge logins and states, the disruption). The rail, the
    /// service row and the tiles ask for the entries many times per pass; build 1086 rebuilt them per row and hung at
    /// start. Rule: every value `berechneServiceEntries`, `isServiceReachable` or `serviceIsActive` reads bumps this
    /// stand in its `didSet` and is read in `beobachteDienstEingaben`, or the cache serves a stale answer.
    @ObservationIgnored private var dienstStand = 0
    @ObservationIgnored private var dienstCacheStand = -1
    @ObservationIgnored private var serviceEntriesCache: [ServiceLoginRef]?
    @ObservationIgnored private var filterableCache: (profil: Set<Network>?, eintraege: [ServiceLoginRef])?
    @ObservationIgnored private var loginsCache: [String: [BridgeLogin]] = [:]
    /// `BridgeLogin.key` of the logins a connect action brought (`istFrischVerbunden`), until their first chat.
    /// Stored, so a restart right after the connection keeps the tile.
    private var frischeLogins: Set<String> = [] {
        didSet {
            dienstStand &+= 1
            defaults.set(Array(frischeLogins), forKey: Self.frischeLoginsKey)
        }
    }
    private static let frischeLoginsKey = "messingno.frischeLogins.v1"

    /// Lets a caller cache what it derives from the entries: the value changes whenever an input changed.
    /// What the service entries need from the rooms: which networks have rooms, and which have rooms no login
    /// claims. One pass per change of `rooms`; a new chat of a known service changes neither, so the entries and the
    /// tiles built from them stay cached while a sync delivers chats.
    private struct RaumPraesenz: Equatable {
        var mitRaeumen: Set<Network> = []
        var ohneLogin: Set<Network> = []
        /// `BridgeLogin.key` of every login that holds at least one room.
        var logins: Set<String> = []
    }
    /// Observed and written only on a change, so the rail and the tiles do not redraw for every synced message.
    private var raumPraesenz = RaumPraesenz()

    private func raumPraesenzAbgleichen() {
        var neu = RaumPraesenz()
        for room in rooms {
            neu.mitRaeumen.insert(room.network)
            if let loginID = room.loginID {
                neu.logins.insert("\(room.network.rawValue)/\(loginID)")
            } else {
                neu.ohneLogin.insert(room.network)
            }
        }
        guard neu != raumPraesenz else { return }
        raumPraesenz = neu
        dienstStand &+= 1
        // A fresh login with its first chat is an ordinary login from now on.
        if !frischeLogins.isDisjoint(with: neu.logins) { frischeLogins.subtract(neu.logins) }
    }

    public var dienstEingabenStand: Int {
        beobachteDienstEingaben()
        return dienstStand
    }

    private func dienstCacheAuffrischen() {
        guard dienstCacheStand != dienstStand else { return }
        dienstCacheStand = dienstStand
        serviceEntriesCache = nil
        filterableCache = nil
        loginsCache = [:]
    }

    /// A cached answer must still tell Observation what it depends on, or a view that read it would not redraw.
    private func beobachteDienstEingaben() {
        _ = raumPraesenz
        _ = bridgedNetworks
        _ = frischeLogins
        _ = loginNames
        _ = bridgeLogins
        _ = loggedInBridges
        _ = bridgeStateKnown
        _ = stoerung
        _ = bridgeAnswers
    }

    #if DEBUG
    /// How often the entries were really built in this run. A test reads it instead of timing the cache: a wall clock
    /// made the check flaky under load, a counted computation states the same rule without a duration (review F4).
    @ObservationIgnored public private(set) var dienstBerechnungen = 0
    #endif

    private func berechneServiceEntries() -> [ServiceLoginRef] {
        #if DEBUG
        dienstBerechnungen += 1
        #endif
        var entries: [ServiceLoginRef] = []
        for network in Network.allCases where network != .matrix {
            let logins = logins(for: network)
            let hasRooms = raumPraesenz.mitRaeumen.contains(network)
            let aktivVerbunden = isServiceReachable(network) && (bridgedNetworks.contains(network.rawValue) || hasRooms)
            guard !logins.isEmpty || hasRooms || aktivVerbunden else { continue }
            if logins.isEmpty {
                entries.append(ServiceLoginRef(network: network))
                continue
            }
            // An old login beside its successor is no entry of its own: its rooms belong to the successor.
            entries.append(contentsOf: sichtbareLogins(for: network)
                .map { ServiceLoginRef(network: network, loginID: $0.loginID) })
            // A room no bridge fact claims stays reachable in the login-less entry, also when the service has only
            // one login. It is never counted twice: the login entries hold their own rooms only.
            if raumPraesenz.ohneLogin.contains(network) {
                entries.append(ServiceLoginRef(network: network))
            }
        }
        return entries.sorted()
    }

    /// The entries the service row may show: only active and connected services/logins. A workspace stays a service
    /// even before its first room has arrived, so its tile does not vanish with an empty login. A filter that falls
    /// away is reset by `pruneServiceFilter`, so nothing invisible stays selected.
    public var filterableServiceEntries: [ServiceLoginRef] {
        let profil = preferences.activeProfile?.networks
        let alle = serviceEntries // refreshes the cache stand and registers the inputs
        if let fertig = filterableCache, fertig.profil == profil { return fertig.eintraege }
        let sichtbar = alle.filter { entry in
            let allowed = profil?.contains(entry.network) ?? true
            return allowed && serviceIsActive(entry.network) && hatQuelle(entry)
        }
        // A login-less entry beside the only login of its service is that login's chats, not a second service: the
        // rail and the filter row both read this list (user report 9.11.2026, two Instagram chips for one account).
        let neu = DienstKacheln.ohneRestEintrag(sichtbar, eindeutig: loginListeEindeutig)
        filterableCache = (profil, neu)
        return neu
    }

    /// Drops a service or login filter whose entry is no longer visible. One call site for every way a bridge can
    /// disappear, so the list never looks empty without a visible filter to lift.
    private func pruneServiceFilter() {
        let sichtbar = Set(sidebarNetworks)
        let konten = Set(serviceEntries.filter { !$0.isWholeService && sichtbar.contains($0.network) })
        var neu = dienstwahl
        neu.bereinige(sichtbar: sichtbar, konten: konten) { sichtbareLogins(for: $0).count == 1 }
        if neu != dienstwahl { dienstwahl = neu }
    }

    /// No tile and no filter chip without a real source (user report 4.11.2026, build 1086: many services without
    /// chats): an entry needs chats, or it is a login connected while the app runs, whose chats are still on their
    /// way. A login the bridge still lists from an older sign-in, with no chat of its own, is no service to show;
    /// it stays in Settings and gets its tile back with its first chat.
    public func hatQuelle(_ entry: ServiceLoginRef) -> Bool {
        isLoginConnected(entry) || istFrischVerbunden(entry)
    }

    /// The user starts connecting a login of `network` on this device. Stored with the logins listed now; a login the
    /// bridge lists later that is not among them counts as fresh. Known ceiling: a connection that takes longer than
    /// `verbindungsfenster` is no longer fresh and appears with its first chat; a longer window would let an unrelated
    /// later login count as fresh.
    public func merkeVerbindungsbeginn(_ network: Network) {
        var alle = verbindungsbeginne(jetzt: Date())
        let liste = bridgeAnswers.contains(network.rawValue)
            ? Set(logins(for: network).map(\.loginID))
            : Set(stoerung.bekannteLogins(of: network).map { String($0.dropFirst(network.rawValue.count + 1)) })
        alle[network.rawValue] = Verbindungsbeginn(zeit: Date(), logins: liste)
        if let data = try? JSONEncoder().encode(alle) { defaults.set(data, forKey: Self.verbindungsbeginnEintrag) }
    }

    struct Verbindungsbeginn: Codable, Equatable {
        var zeit: Date
        var logins: Set<String>
    }
    static let verbindungsfenster: TimeInterval = 30 * 60
    private static let verbindungsbeginnEintrag = "messingno.verbindungsbeginn.v1"

    /// The connect actions still inside their window.
    func verbindungsbeginne(jetzt: Date) -> [String: Verbindungsbeginn] {
        guard let data = defaults.data(forKey: Self.verbindungsbeginnEintrag),
              let alle = try? JSONDecoder().decode([String: Verbindungsbeginn].self, from: data) else { return [:] }
        return alle.filter { jetzt.timeIntervalSince($0.value.zeit) < Self.verbindungsfenster }
    }

    /// A login a connect action of this device brought (`merkeVerbindungsbeginn`): its tile shows "Chats folgen" until
    /// the first chat arrives. A login the bridge still lists from an older sign-in is never fresh.
    public func istFrischVerbunden(_ entry: ServiceLoginRef) -> Bool {
        guard let loginID = entry.loginID else { return false }
        return frischeLogins.contains("\(entry.network.rawValue)/\(loginID)")
    }

    public func isLoginConnected(_ entry: ServiceLoginRef) -> Bool {
        _ = raumPraesenz // a view that asks redraws when a login's first room arrives
        guard let loginID = entry.loginID else { return raumPraesenz.mitRaeumen.contains(entry.network) }
        return raumPraesenz.logins.contains("\(entry.network.rawValue)/\(loginID)")
    }

    /// Whether one room counts for an entry. Same rule as the badge and the rail (`ServiceLoginRef.matches`): a
    /// login holds its attributed rooms, the login-less entry the rooms no bridge fact claims.
    public func loginMatches(_ entry: ServiceLoginRef, _ room: RoomSummary) -> Bool {
        entry.matches(room)
    }

    /// Unread of one entry. It counts exactly the chats the list shows after picking that entry: a whole-service
    /// entry holds every login (its list does too), a login entry its own chats. Invitations, status feeds, muted,
    /// archived, snoozed and profile-hidden chats are not counted, exactly like the app badge.
    public func unread(for entry: ServiceLoginRef) -> Int {
        entryBadgeValues[entry] ?? 0
    }

    /// Every entry's number for the current rooms and preferences, computed once per change (see `EntryBadgeKey`).
    private var entryBadgeValues: [ServiceLoginRef: Int] {
        let key = EntryBadgeKey(rooms: roomsVersion, preferences: preferences.version,
                                profile: preferences.activeProfileID)
        if let entryBadgeCache, entryBadgeCache.key == key { return entryBadgeCache.werte }
        let werte = BadgeRule.entryCounts(rooms, profile: preferences.activeProfile?.networks,
                                          snoozed: { preferences.isSnoozed($0) })
        entryBadgeCache = (key, werte)
        return werte
    }

    /// Unread of several entries (a folder): every chat once, even when a service and its logins are all in it.
    public func unread(for entries: [ServiceLoginRef]) -> Int {
        BadgeRule.count(rooms, entries: entries, profile: preferences.activeProfile?.networks,
                        snoozed: { preferences.isSnoozed($0) })

    }

    /// How many chats a login (or the whole service) currently has.
    public func chatCount(for entry: ServiceLoginRef) -> Int {
        rooms.filter { loginMatches(entry, $0) && !$0.isArchived }.count
    }

    /// The login's name as the row and the rail show it: the user's name, else the bridge's shortened one.
    public func login(for network: Network, loginID: String) -> BridgeLogin? {
        bridgeLogins[network.rawValue]?.first { $0.loginID == loginID }
    }

    public func displayName(for entry: ServiceLoginRef) -> String {
        accountLabel(for: entry) ?? entry.network.displayName
    }

    /// What the account is called (the user's name for it, else the service's), also for a single login: the pairing
    /// compares it with a web account's own name. Nil for the login-less entry or a login without a name.
    public func kontoName(for entry: ServiceLoginRef) -> String? {
        guard let loginID = entry.loginID, let login = login(for: entry.network, loginID: loginID) else { return nil }
        return login.customName ?? login.remoteName
    }

    /// The account's own name under its service, and only while two accounts of that service need telling apart.
    /// One connected account shows the service alone; no number or user name is decoration.
    public func accountLabel(for entry: ServiceLoginRef) -> String? {
        let gezeigt = sichtbareLogins(for: entry.network).filter {
            hatQuelle(ServiceLoginRef(network: entry.network, loginID: $0.loginID))
        }
        guard let loginID = entry.loginID, Kontokennung.zeigen(anzahl: gezeigt.count),
              let login = login(for: entry.network, loginID: loginID) else { return nil }
        return login.shortName
    }

    /// The kinds the selected entry really has, in the switch's order. Fewer than two means no switch: a service
    /// without a second kind gains no empty chip.
    public func availableRoomKinds(for entry: ServiceLoginRef) -> [RoomKind] {
        let vorhanden = Set(rooms.filter { loginMatches(entry, $0) && !$0.isArchived }.map(\.roomKind))
        return RoomKind.allCases.filter { vorhanden.contains($0) }
    }

    /// The entry the kind switch belongs to: exactly one service/login is selected.
    public var kindSwitchEntry: ServiceLoginRef? {
        guard networkFilter.count == 1, let network = networkFilter.first else { return nil }
        if loginFilter.count == 1, let loginID = loginFilter.first {
            return ServiceLoginRef(network: network, loginID: loginID)
        }
        guard loginFilter.isEmpty else { return nil }
        return ServiceLoginRef(network: network)
    }

    /// One kind on or off. The switch is a choice among the service's kinds; leaving the last one on would hide
    /// every chat, so the press that would empty the set shows all kinds again.
    public func toggleRoomKind(_ kind: RoomKind) {
        if kindFilter.contains(kind) { kindFilter.remove(kind) } else { kindFilter.insert(kind) }
        if kindFilter.count == RoomKind.allCases.count { kindFilter = [] }
    }

    /// Renames one login. The bridge's own name stays in place; only the override is kept, locally and (when the
    /// server takes it) as account data for the other devices. An empty name leaves a tombstone, so the deletion
    /// also reaches the other device.
    public func renameLogin(_ login: BridgeLogin, to name: String?) async {
        let clean = Fremdtext.saeubere(name ?? "", grenze: BridgeLoginNames.nameLimit)
        loginNames[login.key] = clean
        saveLoginNames()
        applyLoginNames()
        await putLoginNames()
    }

    private func saveLoginNames() {
        guard let account = userID else { return }
        BridgeLoginNames.saveLocal(loginNames, defaults, account: account)
    }

    private func applyLoginNames() {
        var next: [String: [BridgeLogin]] = [:]
        for (network, logins) in bridgeLogins {
            next[network] = logins.map { login in
                var copy = login
                let name = loginNames[login.key]
                copy.customName = name?.isEmpty == true ? nil : name
                return copy
            }
        }
        bridgeLogins = next
    }

    /// Writes the overrides as account data. A refusal leaves the local name in place; nothing is lost.
    /// Test seam: where the login-name document goes. The app writes account data through the client.
    @ObservationIgnored var loginNameWriter: ((String, String) async -> Bool)?

    private func putLoginNames() async {
        guard let body = BridgeLoginNames.encode(loginNames) else { return }
        if let loginNameWriter {
            _ = await loginNameWriter(BridgeLoginNames.eventType, body)
            return
        }
        guard let client else { return }
        try? await client.setAccountData(eventType: BridgeLoginNames.eventType, content: body)
    }

    /// Local names win over the stored ones, including the empty tombstone of a deleted name.
    static func mergeLoginNames(local: [String: String], remote: [String: String]) -> [String: String] {
        var merged = remote
        merged.merge(local) { _, localValue in localValue }
        return merged
    }

    /// Reads the overrides from the account, so a name set on the Mac shows on the iPhone. Local names win on merge,
    /// including the empty tombstone of a deleted one.
    private func readLoginNames() async {
        guard let client, let account = userID else { return }
        let local = BridgeLoginNames.loadLocal(defaults, account: account)
        let stored = (try? await client.accountData(eventType: BridgeLoginNames.eventType)).map(BridgeLoginNames.decode)
        loginNames = Self.mergeLoginNames(local: local, remote: stored ?? [:])
        BridgeLoginNames.saveLocal(loginNames, defaults, account: account)
        applyLoginNames()
    }

    /// Replaces the login list with what the bridges answer now. A login the bridge no longer has goes, so a logged-out
    /// account leaves no tile behind.
    func takeBridgeLogins(_ fresh: [String: [BridgeLogin]]) {
        var next: [String: [BridgeLogin]] = [:]
        for (network, logins) in fresh {
            let unique = Dictionary(logins.map { ($0.loginID, $0) }, uniquingKeysWith: { first, _ in first })
            next[network] = unique.values.map { login in
                var copy = login
                let name = loginNames[login.key]
                copy.customName = name?.isEmpty == true ? nil : name
                return copy
            }.sorted { $0.loginID < $1.loginID }
        }
        // No answer for a bridge (it did not run, or `whoami` failed) keeps the last known list: only a bridge that
        // really answered with no logins clears its entries.
        for (network, logins) in bridgeLogins where next[network] == nil { next[network] = logins }
        var gesehen = stoerung
        gesehen.bekannteLogins.formUnion(next.values.joined().map(\.key))
        setzeStoerung(gesehen)
        // A login a connect action brought: it was not listed when the action began. A late or repeated bridge
        // answer decides nothing by itself.
        let beginne = verbindungsbeginne(jetzt: Date())
        let frisch = Set(next.flatMap { network, logins in
            logins.filter { beginne[network]?.logins.contains($0.loginID) == false }.map(\.key)
        }).subtracting(raumPraesenz.logins)
        // A fresh login its bridge no longer lists (signed out before its first chat) is no longer fresh. Only a
        // network in this answer decides that; one without an answer keeps its fresh logins.
        let gelistet = Set(next.values.joined().map(\.key))
        let bleibend = frischeLogins.filter { key in
            fresh[String(key.prefix { $0 != "/" })] == nil || gelistet.contains(key)
        }.union(frisch)
        if bleibend != frischeLogins { frischeLogins = bleibend }
        guard next != bridgeLogins else { return }
        // A login the bridge no longer has (logged out here, on another device or by the service): its chats must
        // leave the inbox instead of falling back to the service entry. The rooms and the login's space are
        // remembered before the index forgets the mapping and hidden under the login's key. Nothing is left: the
        // bridge keeps its portals, and the same account finds its chats again after the next login.
        var gone: [String: String] = [:]
        var removedIDs: Set<String> = []
        for (networkRaw, old) in bridgeLogins {
            let kept = Set((next[networkRaw] ?? []).map(\.loginID))
            let removed = Set(old.map(\.loginID)).subtracting(kept)
            guard !removed.isEmpty else { continue }
            removedIDs.formUnion(removed)
            for room in rooms where room.network.rawValue == networkRaw {
                // The attribution at logout time counts. The space and the team name the removed login; the
                // sole-login rule only when the service is left without any login, so a switch from A to B does not
                // take B's unattributed rooms with it.
                let spaceLogin = bridgeRooms.loginID(of: room.id)
                let teamLogin = LoginAttribution.login(forTeam: bridgeRooms.ref(of: room.id)?.networkID, logins: old)
                let soleLogin = kept.isEmpty && old.count == 1 ? old[0].loginID : nil
                guard let attributed = spaceLogin ?? teamLogin ?? soleLogin else {
                    // Several logins left at once and nothing names this room's owner: it is hidden for the whole
                    // service now (not only at the next start), and any returning login of it brings it back.
                    if kept.isEmpty { gone[room.id] = "\(networkRaw)/" }
                    continue
                }
                guard removed.contains(attributed) else { continue }
                gone[room.id] = "\(networkRaw)/\(attributed)"
            }
            for (roomID, loginID) in bridgeRooms.loginByRoom where removed.contains(loginID) {
                gone[roomID] = "\(networkRaw)/\(loginID)"
            }
            for space in bridgeRooms.loginSpaces where removed.contains(space.loginID) {
                gone[space.roomID] = "\(networkRaw)/\(space.loginID)"
            }
        }
        // A login the bridge no longer answers for is gone for good: its tile leaves any folder immediately, so a
        // folder with one remaining service dissolves instead of keeping a ghost member.
        let entfernteSlots = bridgeLogins.flatMap { key, logins -> [String] in
            guard let network = Network(rawValue: key) else { return [] }
            let remaining = Set(next[key]?.map(\.loginID) ?? [])
            return logins.compactMap { remaining.contains($0.loginID) ? nil : RailSlot.login(network, $0.loginID).id }
        }
        bridgeLogins = next
        // A service with at most one login is represented by its own entry; a leftover single-login filter would
        // leave the row without a selected chip.
        if !loginFilter.isEmpty {
            let konten = next.values.filter { $0.count > 1 }.flatMap { $0 }.map {
                ServiceLoginRef(network: $0.network, loginID: $0.loginID)
            }
            var neu = dienstwahl
            neu.bereinige(sichtbar: networkFilter, konten: Set(konten)) { sichtbareLogins(for: $0).count == 1 }
            if neu != dienstwahl { dienstwahl = neu }
        }
        if !removedIDs.isEmpty {
            bridgeRooms.forgetLogins(removedIDs)
            saveBridgeRooms()
            applyLoginMapping()
        }
        if !entfernteSlots.isEmpty {
            railLayout.removeSlots(entfernteSlots)
        }
        // A login that is back owns its rooms again: what a previous run still owed it is no longer a removal. The
        // same holds for a whole service (`network/`) once any of its logins answers.
        var present: Set<String> = []
        for (networkRaw, logins) in next where !logins.isEmpty {
            if let network = Network(rawValue: networkRaw) { rememberService(network) }
            present.insert("\(networkRaw)/")
            for login in logins { present.insert("\(networkRaw)/\(login.loginID)") }
        }
        let before = cleanup.pendingRemovals
        cleanup.pendingRemovals = cleanup.pendingRemovals.filter { !present.contains($0.value) }
        if cleanup.pendingRemovals != before { saveCleanup() }
        // A network that has a login again is no longer orphaned: rooms hidden for it may show again.
        var clearedOrphans = false
        for (networkRaw, logins) in next where !logins.isEmpty {
            let count = cleanup.hiddenOrphans.count
            cleanup.hiddenOrphans = cleanup.hiddenOrphans.filter { $0.value != networkRaw }
            clearedOrphans = clearedOrphans || cleanup.hiddenOrphans.count != count
        }
        if clearedOrphans { saveCleanup() }
        // Each login keeps its own key, so the return of one account releases only its own chats.
        for (key, ids) in Dictionary(grouping: gone.keys, by: { gone[$0] ?? "" }) {
            hideAfterLogout(Set(ids), key: key)
        }
        // A login that answers again gets its rooms back: the same account, not a second identity. A service hidden
        // as a whole (`network/`) comes back with any of its logins.
        var revealed = false
        for (networkRaw, logins) in next where !logins.isEmpty {
            for login in logins {
                revealed = hiddenRooms.reveal(loginKey: "\(networkRaw)/\(login.loginID)") || revealed
            }
            revealed = hiddenRooms.reveal(loginKey: "\(networkRaw)/") || revealed
        }
        if revealed {
            saveHiddenRooms()
            scheduleRefresh()
        }
        ensureServiceFolders()
    }

    /// The rail document of an older build may still name logins, services and web accounts that no longer exist
    /// (813 and before). Those slots go once per service, and only for a service whose answer is complete: the first
    /// room list of the run is there and its bridge answered with its whole login list (`RailLayout.bereinigeAltbestand`).
    /// A service without an answer keeps its slots and folders untouched until a later run. Every entry the inbox
    /// knows counts as alive, also one hidden by a profile or still without chats, and every stored web account; old
    /// IDs are mapped onto today's first.
    public func bereinigeRailAltbestand(kontoIDs: [UUID], kachelIDs: [String]) {
        guard state == .ready, ersteRaumlisteDa else { return }
        let fertig = bridgeAnswers.union([RailLayout.webDienst, RailLayout.unbekannterDienst])
        guard !fertig.isSubset(of: railLayout.altbestandErledigt) else { return }
        railLayout.migrateSlots(canonicalSlotID)
        var lebend: Set<String> = [RailSlot.messages.id]
        for entry in serviceEntries {
            lebend.insert(entry.loginID.map { RailSlot.login(entry.network, $0).id } ?? RailSlot.service(entry.network).id)
        }
        lebend.formUnion(kontoIDs.map { RailSlot.account($0).id })
        lebend.formUnion(kachelIDs)
        railLayout.bereinigeAltbestand(fertig: fertig) { lebend.contains($0) }
    }

    /// The app's automatic service folders, created in one place: the model. No view creates them, so two views can
    /// never produce a second folder; a login that arrives while the app runs joins the folder before the next
    /// render, and a folder the user dissolved stays dissolved.
    public func ensureServiceFolders() {
        railLayout.migrateSlots(canonicalSlotID)
        let slackSlots = serviceEntries.compactMap { entry -> String? in
            guard entry.network == .slack, let loginID = entry.loginID else { return nil }
            return RailSlot.login(.slack, loginID).id
        }
        railLayout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slackSlots)
    }

    /// Gives every row the login its room is attributed to right now. The summary refresh does the same; this keeps
    /// the rows honest between a fetch or a logout and the next refresh.
    func applyLoginMapping() {
        // One write: each row written on its own ran the presence pass over every room again (quadratic).
        var next = rooms
        for index in next.indices {
            next[index].loginID = loginFor(next[index])
        }
        if next != rooms { rooms = next }
    }

    /// The login behind one row: the personal filtering space when it names it, else the bridge's team ID. A Slack
    /// workspace is a team, its login `<team>-<user>` and a portal's `m.bridge.network.id` the team portal, so a
    /// room the space does not claim still lands on its workspace instead of a combined entry. A service with
    /// exactly one login owns every room of it: a room from before the spaces, a portal/admin room or a room from the
    /// next sync carries no login fact of its own.
    private func loginFor(_ room: RoomSummary) -> String? {
        if let loginID = bridgeRooms.loginID(of: room.id) { return heutigerLogin(room.network, loginID) }
        let known = logins(for: room.network)
        if let byTeam = LoginAttribution.login(forTeam: bridgeRooms.ref(of: room.id)?.networkID, logins: known) {
            return heutigerLogin(room.network, byTeam)
        }
        // An old login beside its successor is not a second owner.
        let eigene = sichtbareLogins(for: room.network)
        return eigene.count == 1 ? eigene[0].loginID : nil
    }

    /// The login a room is attributed to, for the mapping tests and the logout path.
    func loginForRoom(_ roomID: String) -> String? { bridgeRooms.loginID(of: roomID) }

    /// Logs one login out at its bridge and hides only its chats. Nothing is left or forgotten: the bridge keeps its
    /// portals, and the same account finds every chat again after the next login (`HiddenBridgeRooms`). The other
    /// logins of the service stay untouched. A service with exactly one login owns every room of it, so a room
    /// without a login fact (old stock, a portal or admin space) is hidden too. Only `removeAndDelete` leaves rooms.
    public func logout(_ login: BridgeLogin) async {
        await endLogin(login, removing: false)
    }

    /// "Konto entfernen und Daten löschen": the explicit choice next to "Abmelden". Ends the login and leaves and
    /// forgets its rooms, including those an earlier logout only hid. A leave the server does not confirm stays
    /// remembered and visible as "N Chats konnten nicht entfernt werden."; the next start tries again.
    public func removeAndDelete(_ login: BridgeLogin) async {
        await endLogin(login, removing: true)
    }

    private func endLogin(_ login: BridgeLogin, removing: Bool) async {
        guard let bridge = BridgeInfo.all.first(where: { $0.network == login.network }),
              let client = provisioning(bridge: bridge.id) else {
            errorMessage = "Die Bridge für \(login.network.displayName) ist nicht erreichbar."
            return
        }
        let loginsBefore = logins(for: login.network)
        let facts = await cleanupRooms()
        let targets = BridgeCleanupRule.rooms(of: login, among: facts, loginsOfNetwork: loginsBefore)
        // The bridge must confirm the logout before any room is left (docs/BRIDGE-WEG.md, finding E).
        do {
            if let answer = bridgeLogoutAnswer {
                try await answer(login.network, login.loginID)
            } else {
                try await client.logout(loginID: login.loginID)
            }
        } catch let fehler as BridgeProvisioningClient.ProvisioningError
                    where fehler.status == 404 && Self.nichtGeladen(login, in: stoerung) {
            // A kept login is one the bridge could not load, so it is not in its cache and `logout/{id}` answers 404
            // (`PostLogout` → `GetCachedUserLoginByID`). There is nothing to end there: the choice is carried out
            // here, the same on Mac and iPhone. Should the bridge load it again, its chats come back with it.
            Self.log.info("kept login not loaded at the bridge, ended locally")
        } catch {
            Self.log.error("login logout was not confirmed by the bridge")
            let verb = removing ? "entfernt" : "abgemeldet"
            errorMessage = "\(login.network.displayName) konnte nicht \(verb) werden, weil die Bridge die Abmeldung nicht bestätigt hat. Die Chats bleiben erhalten."
            return
        }
        bridgeLogins[login.network.rawValue]?.removeAll { $0.loginID == login.loginID }
        var ohneStoerung = stoerung
        ohneStoerung.logins[login.network.rawValue]?.removeAll { $0.loginID == login.loginID }
        if ohneStoerung.logins[login.network.rawValue]?.isEmpty == true { ohneStoerung.logins[login.network.rawValue] = nil }
        ohneStoerung.selbstBeendet.insert(login.key)
        setzeStoerung(ohneStoerung)
        // A hand-made link to this login ends with it; a login added later under the same ID pairs on its own rule.
        preferences.entferneVerknuepfungen(netzwerk: login.network.rawValue, loginID: login.loginID)
        dienstwahl.entferne(login.network, logins: [login.loginID], einzelkonto: sichtbareLogins(for: login.network).count == 1)
        bridgeRooms.forgetLogins([login.loginID])
        saveBridgeRooms()
        // The chats leave the inbox at once; the server call follows and a failure keeps them out until the next
        // start retries, instead of letting the next refresh bring them back.
        let key = "\(login.network.rawValue)/\(login.loginID)"
        if removing {
            let all = targets.union(hiddenRooms.rooms(hiddenBy: key))
            forgetHidden(all)
            hideRooms(all, by: Dictionary(uniqueKeysWithValues: all.map { ($0, key) }))
            let removed = await removeRooms(all, key: key)
            let failed = all.count - removed
            if failed > 0 { errorMessage = Self.removalFailureText(failed) }
        } else {
            hideAfterLogout(targets, key: key)
        }
        // The tile leaves its folder only after the bridge confirmed the logout.
        railLayout.removeSlots([RailSlot.login(login.network, login.loginID).id])
        if logins(for: login.network).isEmpty { markBridgeDisconnected(login.network) }
        await refreshBridgeAvailability()
        scheduleRefresh()
    }

    /// Test seam: the bridge's answer to a logout. Nil asks the provisioning API itself; a lab or a test confirms
    /// without a running bridge.
    @ObservationIgnored var bridgeLogoutAnswer: (@Sendable (Network, String) async throws -> Void)?

    /// Test seam: joined rooms the SDK would add beyond the inbox list (hidden ones too), without a client.
    @ObservationIgnored var verbundeneRaeumeAntwort: (@MainActor () -> [(id: String, network: Network)])?

    /// Every room the cleanup may have to handle: the rows plus every joined room the client knows, also one the
    /// room list has not loaded yet.
    private func cleanupRooms() async -> [BridgeCleanupRoom] {
        var facts: [String: BridgeCleanupRoom] = [:]
        func fact(id: String, network: Network) -> BridgeCleanupRoom {
            let info = bridgeRooms.info(of: id)
            // A room belongs to a login through its space, or through the team ID the bridge puts into `m.bridge`
            // (Slack has no login spaces). The same attribution `loginFor` shows must drive the logout.
            let loginID = bridgeRooms.loginID(of: id)
                ?? LoginAttribution.login(forTeam: info?.ref?.networkID, logins: logins(for: network))
            var room = BridgeCleanupRoom(id: id, network: network, loginID: loginID,
                                         spaceLoginID: info?.loginID,
                                         isLoginSpace: info?.type == .personalFilteringSpace,
                                         hasBridgeFacts: info != nil)
            // A login space carries the bridge's network in its `m.bridge`; its members alone often say nothing.
            if room.isLoginSpace, let byBridge = Network(bridgeID: info?.protocolID) { room.network = byBridge }
            return room
        }
        for room in rooms { facts[room.id] = fact(id: room.id, network: room.network) }
        for (id, network) in verbundeneRaeumeAntwort?() ?? [] where facts[id] == nil {
            facts[id] = fact(id: id, network: network)
        }
        for sdk in client?.rooms() ?? [] {
            let id = sdk.id()
            guard facts[id] == nil else { continue }
            let membership = RoomMembership(sdk.membership())
            guard membership == .joined || membership == .invited || membership == .knocked else { continue }
            guard let summary = await Self.summary(for: Zimmerbox(sdk), bridgeType: bridgeRooms.type(of: id),
                                                   bridgeRef: bridgeRooms.ref(of: id)) else { continue }
            facts[id] = fact(id: id, network: summary.network)
        }
        return Array(facts.values)
    }

    /// Hides rooms after a logout under the login's key (`network/loginID`, or `network/` for a whole service). The
    /// server stays untouched; the same login releases them in `takeBridgeLogins`.
    private func hideAfterLogout(_ ids: Set<String>, key: String) {
        guard !ids.isEmpty, !key.isEmpty else { return }
        hiddenRooms.hide(ids, by: key)
        for id in ids { cleanup.hiddenOrphans[id] = nil }
        saveHiddenRooms()
        saveCleanup()
        dropRows(ids)
    }

    /// The explicit removal takes over: a room it leaves must not stay in the hidden list for a later login.
    private func forgetHidden(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        hiddenRooms.forget(ids)
        saveHiddenRooms()
    }

    private func saveHiddenRooms() {
        if let data = try? JSONEncoder().encode(hiddenRooms) { defaults.set(data, forKey: Self.hiddenRoomsKey) }
    }

    private static let logoutMigrationKey = "messingno.logoutHidesOnly.v1"

    /// Old stock: before "Abmelden" only hid, a logout queued its rooms for leaving (`pendingRemovals`), and the next
    /// start would still leave them. "Entfernen und Daten löschen" did not exist then, so every such entry came from a
    /// logout: it becomes a hidden room of the same login instead. Runs once per account.
    ///
    /// Order matters for a crash in between: the hidden rooms are stored first, then the queue is emptied, and only
    /// then the mark is set. An interrupted run leaves the mark unset, so the next start repeats it; repeating is
    /// harmless because `hide` writes the same key again. The mark must never be stored while the queue still holds
    /// these rooms, or the startup retry would leave them.
    func migrateLogoutRemovalsToHiding(crashAfter step: MigrationStep? = nil) {
        guard !defaults.bool(forKey: Self.logoutMigrationKey) else { return }
        if !cleanup.pendingRemovals.isEmpty {
            for (key, ids) in Dictionary(grouping: cleanup.pendingRemovals.keys, by: { cleanup.pendingRemovals[$0] ?? "" })
                where !key.isEmpty {
                // An interim build wrote the bare service ("whatsapp"); stored as such, no reveal would ever match.
                hiddenRooms.hide(Set(ids), by: key.contains("/") ? key : "\(key)/")
            }
            saveHiddenRooms()
            if step == .hiddenSaved { return }
            cleanup.pendingRemovals = [:]
            saveCleanup()
            if step == .queueSaved { return }
        }
        defaults.set(true, forKey: Self.logoutMigrationKey)
    }

    /// Test seam: where `migrateLogoutRemovalsToHiding` stops, as if the process ended right after that write.
    enum MigrationStep { case hiddenSaved, queueSaved }

    /// Keeps rooms out of the inbox and remembers them until the server confirmed the leave.
    private func hideRooms(_ ids: Set<String>, by network: [String: String]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            if let raw = network[id] { cleanup.pendingRemovals[id] = raw }
            cleanup.hiddenOrphans[id] = nil
            removalNotices[id] = nil
        }
        dropRows(ids)
        saveCleanup()
    }

    /// Takes rows out of the list at once, without waiting for the next sync.
    private func dropRows(_ ids: Set<String>) {
        guard rooms.contains(where: { ids.contains($0.id) }) else { return }
        rooms.removeAll { ids.contains($0.id) }
        updateBadgeState()
    }

    /// Leaves and forgets the rooms, one by one. A failure keeps the room in `pendingRemovals` under the login key
    /// (`network/loginID`, or `network/` for a whole service), so it stays hidden and the next start tries again.
    /// Returns how many the server confirmed.
    @discardableResult
    func removeRooms(_ ids: Set<String>, key: String) async -> Int {
        guard !ids.isEmpty else { return 0 }
        var removed = 0
        for id in ids {
            cleanup.pendingRemovals[id] = key
            #if DEBUG
            // Lab only: a leave the server refuses, so the visible message and the retry are provable.
            if let labLeaveFailure, labLeaveFailure(id) { continue }
            #endif
            guard let room = sdkRoom(id) else {
                // The client no longer knows the room: there is nothing left to leave.
                forgetLocalRoom(id)
                await abschriftAblage.entferne(roomID: id)
                cleanup.pendingRemovals[id] = nil
                cleanup.hiddenOrphans[id] = nil
                removed += 1
                continue
            }
            do {
                try await leaveAndForget(room)
                forgetLocalRoom(id)
                // A left or deleted chat takes its stored transcripts with it (H4); sign-out already cleared the store.
                await abschriftAblage.entferne(roomID: id)
                cleanup.pendingRemovals[id] = nil
                cleanup.hiddenOrphans[id] = nil
                removed += 1
            } catch {
                Self.log.error("logout room removal failed: \(Self.failureCode(error), privacy: .public)")
            }
        }
        saveCleanup()
        return removed
    }

    /// Leaves and forgets a room the app is giving up. An invitation must be rejected too: a server only forgets
    /// left or banned rooms, so forgetting alone would keep every unaccepted portal invite pending forever.
    /// The forget goes to the server directly: in SDK 26.10.27 `Room.forget()` resets the event cache of every
    /// loaded room, so all other chats lose their last message and leave the list until news arrives (#84; fixed
    /// upstream in 462f5e8934, release 26.11.11, which Pling pins since #85). The direct path stays: it is proven in the
    /// lab of #84 and needs no SDK behaviour. The left room stays in the SDK store, which lists no left rooms.
    private func leaveAndForget(_ room: Room) async throws {
        let membership = room.membership()
        if membership == .joined || membership == .invited || membership == .knocked {
            try await room.leave()
        }
        let status = await forgetOnServerStatus(room.id())
        guard let status, (200..<300).contains(status) else { throw ForgetRefused(status: status) }
    }

    private struct ForgetRefused: Error { let status: Int? }

    /// The server's status for `POST /rooms/{id}/forget`, nil when it did not answer.
    private func forgetOnServerStatus(_ roomID: String) async -> Int? {
        guard let stored = session else { return nil }
        let base = stored.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~!:$"))
        guard let raum = roomID.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(raum)/forget") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(stored.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        guard let (_, response) = try? await Self.http.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    private static func removalFailureText(_ count: Int) -> String {
        count == 1 ? "1 Chat konnte nicht entfernt werden. Pling versucht es beim nächsten Start erneut."
                   : "\(count) Chats konnten nicht entfernt werden. Pling versucht es beim nächsten Start erneut."
    }

    private func saveCleanup() {
        if let data = try? JSONEncoder().encode(cleanup) {
            defaults.set(data, forKey: Self.bridgeCleanupKey)
        }
    }

    /// Once per start: retry what a logout still owes, then hide and leave the rooms of networks that have no login
    /// any more. Idempotent; a network nobody answered for stays unknown and untouched.
    private func runStartupCleanupIfNeeded() async {
        guard state == .ready, client != nil, !cleanupInFlight else { return }
        if !retryRan {
            // A pending removal may belong to a login that is back (same ID on another device). Only a definite
            // bridge answer tells that; before it, leaving would delete the returning account's chats.
            let networks = Set(cleanup.pendingRemovals.values.compactMap { $0.split(separator: "/").first.map(String.init) })
            if networks.isSubset(of: bridgeAnswers) {
                cleanupInFlight = true
                retryRan = true
                pruneCleanup()
                await retryPendingRemovals()
                cleanupInFlight = false
            }
        }
        guard !orphansRan, bridgeStateKnown, !bridgeAnswers.isEmpty else { return }
        cleanupInFlight = true
        orphansRan = true
        await cleanUpOrphanedRooms()
        cleanupInFlight = false
    }

    /// Drops hidden orphans the client no longer sees joined: a room that is gone needs no hiding.
    private func pruneCleanup() {
        guard let client else { return }
        let joined = Set(client.rooms().filter { $0.membership() == .joined }.map { $0.id() })
        let before = cleanup.hiddenOrphans
        cleanup.hiddenOrphans = cleanup.hiddenOrphans.filter { joined.contains($0.key) }
        if cleanup.hiddenOrphans != before { saveCleanup() }
    }

    private func retryPendingRemovals(onlyAnswered: Bool = true) async {
        guard !cleanup.pendingRemovals.isEmpty else { return }
        let grouped = Dictionary(grouping: cleanup.pendingRemovals.keys,
                                 by: { cleanup.pendingRemovals[$0] ?? "" })
        for (key, ids) in grouped {
            if onlyAnswered, let raw = key.split(separator: "/").first.map(String.init),
               !bridgeAnswers.contains(raw) { continue }
            await removeRooms(Set(ids), key: key)
        }
        if !cleanup.pendingRemovals.isEmpty {
            errorMessage = Self.removalFailureText(cleanup.pendingRemovals.count)
        } else if errorMessage?.contains(Self.removalFailureMarker) == true {
            // The retry succeeded: the message about it must not outlive the problem.
            errorMessage = nil
        }
    }

    private static let removalFailureMarker = "konnte nicht entfernt werden"

    private func cleanUpOrphanedRooms() async {
        var facts = await cleanupRooms()
        var changed = false
        var stoerungNeu = stoerung
        let mitgliedschaft = raumMitgliedschaften()
        for network in Network.allCases where network != .matrix {
            guard bridgeAnswers.contains(network.rawValue), logins(for: network).isEmpty else { continue }
            // The index may not have seen a room that arrived after the logout. Its own `m.bridge` decides whether
            // the bridge wrote it, so a foreign or plain Matrix chat is never left on a guess.
            facts = await proveBridgeRooms(facts.filter { $0.network == network })
                + facts.filter { $0.network != network }
            // A room a logout already hid (`hiddenRooms`) is settled there: its own login brings it back (`reveal`).
            // It neither stays as an orphan nor marks the service, so a logout from before `selbstBeendet` existed
            // does not turn into "Verbindung gestört".
            let orphans = facts.filter {
                $0.network == network && !hiddenRooms.hides($0.id) && BridgeCleanupRule.isOrphan($0, networkHasLogin: false)
            }
            guard !orphans.isEmpty else {
                stoerungNeu.dienste.remove(network.rawValue)
                continue
            }
            // No login and rooms left: each room is hidden only when the logout of its own login is proven (one rule
            // per room, `BridgeCleanupRule.waiseBelegt`). The others stay, the service is marked, and what an
            // earlier, unproven pass hid of them comes back.
            let beleg = stoerungNeu
            let bekannte = beleg.bekannteLogins(of: network)
            let bekannteLogins = bekannte.map { BridgeLogin(network: network, loginID: String($0.dropFirst(network.rawValue.count + 1))) }
            let belegteWaisen = orphans.filter { room in
                var login = room.loginID ?? room.spaceLoginID
                var fremd = false
                // Slack names its workspace in `m.bridge` (`LoginAttribution`); a team no known login carries is a
                // workspace this account never saw ended.
                if login == nil, network == .slack, let team = bridgeRooms.ref(of: room.id)?.networkID {
                    login = LoginAttribution.login(forTeam: team, logins: bekannteLogins)
                    fremd = login == nil
                }
                return BridgeCleanupRule.waiseBelegt(
                    login: login.map { HiddenBridgeRooms.key(network: network, loginID: $0) }, fremd: fremd,
                    dienstBeendet: beleg.selbstBeendet.contains("\(network.rawValue)/"), bekannteLogins: bekannte,
                    belegt: { beleg.abmeldungBelegt($0, mitgliedschaft: mitgliedschaft) })
            }
            let bleiben = Set(orphans.map(\.id)).subtracting(belegteWaisen.map(\.id))
            if bleiben.isEmpty {
                stoerungNeu.dienste.remove(network.rawValue)
            } else {
                stoerungNeu.dienste.insert(network.rawValue)
                let vorher = cleanup.hiddenOrphans.count
                cleanup.hiddenOrphans = cleanup.hiddenOrphans.filter { !bleiben.contains($0.key) }
                if cleanup.hiddenOrphans.count != vorher {
                    changed = true
                    scheduleRefresh()
                }
            }
            guard !belegteWaisen.isEmpty else { continue }
            let hidden = Set(belegteWaisen.map(\.id))
            for id in hidden where cleanup.hiddenOrphans[id] == nil {
                cleanup.hiddenOrphans[id] = network.rawValue
                changed = true
            }
            // Hidden only, never left: a network without a login is usually one the user logged out of, and its
            // chats must come back with the next login (the bridge keeps its portals). Leaving is reserved for
            // "Entfernen und Daten löschen".
            dropRows(hidden)
        }
        if changed { saveCleanup() }
        setzeStoerung(stoerungNeu)
    }

    /// Reads the `m.bridge` state of rooms the index has not seen yet. Only the orphan pass needs it: a room the
    /// index knows carries the fact already, and the logout path does not have to prove a login's own rooms.
    private func proveBridgeRooms(_ facts: [BridgeCleanupRoom]) async -> [BridgeCleanupRoom] {
        guard let stored = session else { return facts }
        var proven = facts
        for index in proven.indices where !proven[index].hasBridgeFacts {
            let answer = try? await BridgeStateFetch.fetch(
                homeserver: stored.homeserverURL, roomID: proven[index].id, accessToken: stored.accessToken,
                with: { try await URLSession.shared.data(for: $0) })
            guard let info = answer?.info else { continue }
            proven[index].hasBridgeFacts = true
            proven[index].spaceLoginID = info.loginID
            proven[index].isLoginSpace = info.type == .personalFilteringSpace
            if let byBridge = Network(bridgeID: info.protocolID) { proven[index].network = byBridge }
        }
        return proven
    }

    // Used by the app's rail, so outside the DEBUG block (Release build 1120 failed when they sat inside it).
    /// The networks whose bridge answered in this run; the rail reconciles when it grows.
    public var beantworteteBridges: Set<String> { bridgeAnswers }
    /// The first complete pass of this run: the room list is in and the bridges answered once. Until then a folder
    /// whose members are all hidden says "lädt …"; after it, such a folder stays out of the rail (`RailLayout.ordnerAnzeige`).
    public var ersterAntwortpassDa: Bool { bridgeStateKnown && ersteRaumlisteDa }

    #if DEBUG
    /// Lab only: what the cleanup still owes, without room names or content.
    public var labCleanup: (pending: Int, hidden: Int) {
        (cleanup.pendingRemovals.count, cleanup.hiddenOrphans.count)
    }

    /// Lab only: the networks whose bridge answer is committed. Must lag behind the login list, never lead it.
    public var labBridgeAnswers: Set<String> { bridgeAnswers }

    /// Lab only: a leave the server refuses, so the visible message and the retry are provable.
    @ObservationIgnored var labLeaveFailure: (@Sendable (String) -> Bool)?

    /// Lab only: a room's membership as the logout proof sees it.
    public func labRaumMitgliedschaft(_ roomID: String) -> RoomMembership? { raumMitgliedschaften()(roomID) }

    /// Lab only: the app's own bridge fetch, now instead of on its schedule.
    public func labFetchBridgeRooms() async { await fetchBridgeRooms() }

    /// Lab only: the orphan pass of the start cleanup alone, also without an SDK client.
    func labCleanUpOrphanedRooms() async { await cleanUpOrphanedRooms() }

    /// Lab only: runs the start cleanup without waiting for the next sync.
    public func labRunStartupCleanup() async {
        retryRan = false
        orphansRan = false
        await runStartupCleanupIfNeeded()
    }

    /// Lab only: retries what a logout still owes, without a full start.
    public func labRetryPendingRemovals() async { await retryPendingRemovals(onlyAnswered: false) }

    /// Lab only: the rooms a logout of this login would take, without a bridge or a server.
    public func labCleanupTargets(for login: BridgeLogin) async -> Set<String> {
        BridgeCleanupRule.rooms(of: login, among: await cleanupRooms(), loginsOfNetwork: logins(for: login.network))
    }

    /// Lab only: the rooms a whole-service disconnect would take.
    public func labDisconnectTargets(_ network: Network) async -> Set<String> {
        let facts = await cleanupRooms()
        return Set(facts.filter { $0.network == network && $0.network != .matrix }.map(\.id))
    }

    /// Lab only: a cleanup a previous run still owed, as if a leave had failed.
    public func labSeedCleanup(pending: [String: String] = [:], hidden: [String: String] = [:]) {
        cleanup.pendingRemovals = pending
        cleanup.hiddenOrphans = hidden
        saveCleanup()
    }
    #endif

    public func draft(for roomID: String) -> String { drafts[roomID] ?? "" }

    public func saveDraft(_ text: String, for roomID: String) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drafts.removeValue(forKey: roomID)
        } else {
            drafts[roomID] = text
        }
        // Every key lands here: the stored copy follows after a short pause instead of re-encoding all drafts per
        // key. An emptied draft (sent) is stored at once, so a sent message never returns after a quit.
        entwurfSchreiben?.cancel()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return schreibeEntwuerfe() }
        entwurfSchreiben = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.schreibeEntwuerfe()
        }
    }

    private func schreibeEntwuerfe() {
        entwurfSchreiben = nil
        entwurfAblage.speichere(drafts)
    }

    /// Waits for queued background draft writes to land (used by tests).
    func entwuerfeAbwarten() {
        entwurfAblage.abwarten()
    }

    public func isBookmarked(_ eventID: String?) -> Bool {
        guard let eventID else { return false }
        return bookmarks.contains { $0.id == eventID }
    }

    public func toggleBookmark(_ message: ChatMessage, roomID: String, roomName: String) {
        guard let eventID = message.eventID else { return }
        if let index = bookmarks.firstIndex(where: { $0.id == eventID }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.append(Bookmark(id: eventID, roomID: roomID, roomName: roomName,
                                      sender: message.senderName, body: message.body, timestamp: message.timestamp))
        }
        if let data = try? JSONEncoder().encode(bookmarks) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
        settingsSync?.localChangedSoon()
    }

    public func removeBookmark(id: String) {
        bookmarks.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(bookmarks) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
        settingsSync?.localChangedSoon()
    }

    /// A bookmark that came from another device: only room and event travel, never the text. The row says where it
    /// came from until this device can show the message itself.
    func addRemoteBookmark(roomID: String, eventID: String, at: Date) {
        guard !bookmarks.contains(where: { $0.id == eventID }) else { return }
        bookmarks.append(Bookmark(id: eventID, roomID: roomID, roomName: roomName(for: roomID),
                                  sender: "", body: "Auf einem anderen Gerät gemerkt.", timestamp: at))
        bookmarks.sort { $0.timestamp > $1.timestamp }
        if let data = try? JSONEncoder().encode(bookmarks) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
    }

    /// Forwards a text message into another room, naming its original author in the first line of the text.
    ///
    /// The hint travels in the `body`, because that is the only part bridges and foreign Matrix clients show: an own
    /// content field would be invisible to them (see `Weiterleitung`). `absender` is the original author, not the
    /// user: `Weiterleitung.absender(fuer:)` keeps the first author of an already forwarded message.
    @discardableResult
    public func forward(_ text: String, from absender: String, toRoomID: String) async -> Bool {
        guard let room = sdkRoomIndex[toRoomID], let timeline = try? await room.timeline() else { return false }
        do {
            _ = try await timeline.send(msg: Weiterleitung.inhalt(text, absender: absender))
            return true
        } catch {
            return false
        }
    }

    /// Forwards an attachment into another room as the content it arrived with: the media stays where the homeserver
    /// holds it (an encrypted file keeps its keys inside the event, which the target room encrypts again), so
    /// nothing is downloaded or uploaded. A voice message stays one where the target's service takes its format.
    /// A sticker has no SDK message content and goes out as its own `m.sticker` event; `Room.sendRaw` encrypts it in
    /// an encrypted room but shows it only after the next sync, which the forwarding chat does not show anyway.
    @discardableResult
    public func forward(_ inhalt: Weiterleitungsinhalt, toRoomID: String) async -> Bool {
        guard let room = sdkRoomIndex[toRoomID] else { return false }
        let dienst = (rooms.first { $0.id == toRoomID }?.network ?? .matrix).rawValue
        do {
            switch inhalt.art {
            case .nachricht(let content):
                let timeline = try await room.timeline()
                let ziel = Weiterleitungsinhalt.nachricht(content, zielDienst: dienst)
                _ = try await timeline.send(msg: try contentWithoutRelationFromMessage(message: ziel))
            case .sticker(let json):
                _ = try await room.sendRaw(eventType: "m.sticker", content: json)
            }
            return true
        } catch {
            return false
        }
    }

    /// Forwards a text message into another room by sending it again (no relay through contacts).
    ///
    /// Without the forward hint: planned messages go out this way and stay ordinary messages.
    @discardableResult
    public func forwardText(_ text: String, toRoomID: String) async -> Bool {
        guard let room = sdkRoomIndex[toRoomID], let timeline = try? await room.timeline() else { return false }
        do {
            _ = try await timeline.send(msg: Nachrichteninhalt.fuer(text))
            return true
        } catch {
            return false
        }
    }

    /// Ends the session and removes everything this account left on the device. The local part never depends on
    /// the server: without a connection the token stays valid there, but nothing remains here. Only the SDK store
    /// waits for the server, the sign-out request needs it; the login form appears once that is gone too.
    public func logout() async {
        // A start held by `PushAblage.zumStart` left the session's store at the old place: it survives the first
        // clean-up and goes only after the server had its chance below, like the store itself.
        let endende = session
        await onSignOut?()
        let client = self.client
        await stopSync()
        tearDown()
        // Sign-out also drops the encrypted voice previews and the stored transcripts; a start only reloads them.
        // The transcript store holds decrypted lines in memory, so clearing only the file would let the next write
        // seal them again (B1). The epoch rises here too (B2).
        await sprachvorschauLauf?.zuruecksetzen()
        await abschriftAblage.reset()
        store.clear()
        session = nil
        notificationSourcesTask?.cancel()
        savedNotificationSources = [:]
        merkerSpeicher.zuruecksetzen()
        extensionSpiegel.abmeldenUndLeeren()
        clearAccountData()
        // Copies of the store a downgrade left behind need no server: they go at once, before the sign-out request.
        entferneSpeicherReste(schonen: endende)
        // The cache holds decrypted films; signing out takes them with it.
        await medienCache.loescheAlle()
        await signOutCleanup.run()
        await onSignOutFinished?()
        if let client {
            await Self.finishing(within: Self.serverLogoutLimit) {
                do {
                    try await client.logout()
                } catch {
                    Self.log.error("server logout failed: \(String(describing: error), privacy: .private)")
                }
            }
        } else if let endende {
            // Every sign-out without `client`: the held start (`PushAblage.zumStart`), the recovery gate (only
            // `recoveryClient`, which `tearDown` dropped), „Anmeldung nötig“ (expired, identity mismatch, crypto store
            // missing) and a start without a connection. The session's token still signs the device out, so it does
            // not stay active on the server.
            let abmelden = signOutCleanup.serverLogoutWithoutClient
            await Self.finishing(within: Self.serverLogoutLimit) {
                let antwort = await abmelden(endende)
                if antwort != .loggedOut { Self.log.error("server logout without client: \(String(describing: antwort), privacy: .public)") }
            }
        }
        try? FileManager.default.removeItem(at: dataDirectory)
        entferneSpeicherReste(schonen: nil)
        MitteilungsErgebnisse.leeren()
        medienIndex.leeren()
        state = .signedOut
    }

    private static let serverLogoutLimit = Duration.seconds(5)

    /// Returns when `work` ends, at the latest after `limit`; a call that hangs then simply runs on.
    nonisolated static func finishing(within limit: Duration, _ work: @escaping @Sendable () async -> Void) async {
        let (ended, end) = AsyncStream<Void>.makeStream()
        Task {
            await work()
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
        timer.cancel()
    }

    /// Internal for the test of a sign-out during a bridge refresh (review G1 doppelte-dienste F1).
    func clearAccountData() {
        kontoGeneration &+= 1
        // The next account asks the bridges at once, not only after the old account's one-minute fold ran out.
        bridgeStatusLoadedAt = nil
        ohneServerraumGemeldet = []
        bookmarks = []
        drafts = [:]
        readWatermarks = [:]
        geleseneVorschau.removeAll()
        letzteReaktionen = [:]
        ghostStaende = [:]
        ghostPruefungen = []
        ghostNachpruefen = []
        statusSeen = []
        statusPreviews = [:]
        statusEventIDs = [:]
        statusPreviewVersion = [:]
        heldRoomID = nil
        markedUnread = [:]
        createdRooms = []
        bridgedNetworks = []
        knownServices = []
        bridgeRooms = BridgeRoomIndex()
        muteReadTask?.cancel()
        muteReadTask = nil
        muteSchedule.reset()
        for (_, pending) in serviceMuteExpiry { pending.task.cancel() }
        serviceMuteExpiry = [:]
        removedByUser = []
        actionsInFlight = []
        deleteOrders = [:]
        lastMessages.reset()
        reactionRuleChecked = false
        reactionRuleFailed = false
        syncReadyAt = nil
        reactionInFlight.removeAll()
        reactionSeen.leeren()
        reactionTargets = [:]
        reactionTargetOrder = []
        avatarCache = [:]
        chatFenster = [:]
        chatZeilenFenster = [:]
        fensterOrdnung = []
        pendingJoins = PendingJoins()
        pendingSelection = nil
        notificationOpening = nil
        availableBridges = []
        loggedInBridges = []
        bridgeLogins = [:]
        loginFilter = []
        loginNames = [:]
        cleanup = BridgeCleanupState()
        stoerung = BridgeStoerung()
        if !bridgeAnswers.isEmpty { bridgeAnswers = [] }
        if !bestaetigteLoginZahl.isEmpty { bestaetigteLoginZahl = [:] }
        frischeLogins = []
        defaults.removeObject(forKey: Self.verbindungsbeginnEintrag)
        if ersteRaumlisteDa { ersteRaumlisteDa = false }
        retryRan = false
        orphansRan = false
        cleanupInFlight = false
        messageHits = []
        search = ""
        filter = .all
        networkFilter = []
        imOnly = false
        errorMessage = nil
        debugError = nil
        needsSignIn = false
        signInReason = nil
        keyStatus = nil
        keySetup = nil
        discardPendingRecoveryKey()
        recoveryRequired = false
        newRecoveryKey = nil
        duplicateKeyWarning = nil
        keyDiagnostics.clear()
        entwurfSchreiben?.cancel() // a pending draft write must not bring the wiped drafts back
        entwurfSchreiben = nil
        entwurfAblage.zuruecksetzen()
        for key in [Self.bookmarksKey, Self.draftsKey, Self.readWatermarksKey, Self.statusSeenKey,
                    Self.bridgedNetworksKey, Self.loggedInBridgesKey, Self.bridgeRoomsKey, Self.joinedRoomsKey,
                    Self.removalNoticesKey, Self.markedUnreadKey, Self.vorgemerkteQuittungenKey,
                    Self.alteVorgemerkteQuittungenKey, Self.createdRoomsKey,
                    Self.bridgeCleanupKey,
                    Self.knownServicesKey, Self.hiddenRoomsKey, Self.bridgeStoerungKey, Self.logoutMigrationKey,
                    LeftByUser.key,
                    Self.cockpitAcceptedKey,
                    Reaktionshaeufigkeit.schluessel] {
            defaults.removeObject(forKey: key)
        }
        hiddenRooms = HiddenBridgeRooms()
        preferences.clearAccountData()
    }

    /// Client for bridge provisioning calls (needs the live access token).
    public func provisioning(bridge: String) -> BridgeProvisioningClient? {
        guard let stored = session, let url = URL(string: stored.homeserverURL) else { return nil }
        return BridgeProvisioningClient(homeserver: url, bridge: bridge, userID: stored.userID, accessToken: stored.accessToken)
    }

    // MARK: Rooms

    /// `fromNotification` keeps the read marker in a timeline around a message: what came before the message is unread
    /// and the receipt of the open chat covers it. A search hit has no marker, its place says nothing about what is new.
    /// `silentOpen` is the assistant's jump: neither a server receipt nor a local read mark.
    public func selectRoom(id: String?, focusEventID wanted: String? = nil, silentOpen: Bool = false,
                           fromNotification: Bool = false) {
        #if DEBUG
        // Lab only: the seeded invented conversation stays open instead of being replaced by the real open path.
        if let lab = labConversationRoom, lab == id, conversation?.roomID == id { return }
        #endif
        // A status feed shows what is new, there is no place in it to go to.
        let focusEventID = rooms.first { $0.id == id }?.isStatusFeed == true ? nil : wanted
        let open = conversation.map { (roomID: $0.roomID, focusEventID: $0.focusEventID, silentOpen: $0.silentOpen) }
        if Self.keepsOpenConversation(open, forRoom: id, focusEventID: focusEventID, silentOpen: silentOpen) {
            if let id, !silentOpen, isRoomVisible?(id) == true, let current = conversation,
               let summary = rooms.first(where: { $0.id == id }), summary.hasUnread {
                current.neuesteReaktionID = aktuelleReaktion(fuer: summary)?.eventID
                current.serverUnreadStand = summary.unreadOnServer
                current.istMarkiertUngelesen = summary.isMarkedUnread
                current.markiereQuittungOffen()
                Task { await current.markRead() }
            }
            return
        }
        if let id {
            let art = warmesModell(fuer: id, focusEventID: focusEventID, silentOpen: silentOpen,
                                   fromNotification: fromNotification) != nil ? "warm"
                : focusEventID == nil && chatFenster[id] != nil ? "fenster" : "kalt"
            Chatwechselmessung.beginne(raum: id, ungelesen: rooms.first { $0.id == id }?.badgeUnread ?? 0, art: art)
        }
        // The chat that loses the selection stays warm, or stops loading; its newest rows stay for an instant reopen.
        if let alt = conversation { verlasse(alt) }
        selectedRoomID = id
        conversation = nil
        pendingSelection = nil // a later choice wins, an earlier one must not pull the user away afterwards
        guard let id else { return }
        #if DEBUG
        // Lab only: the real opening path on invented rooms, without an SDK room or the network.
        if labReadWithoutSession, rooms.contains(where: { $0.id == id }) {
            // As below: opening reads nothing by itself, only a tapped notification goes.
            if fromNotification { raumMitteilungen?.entfernen(raum: id) }
            return
        }
        #endif
        // Before `markRoomReadLocally` clears it: the conversation opens at the first unread message.
        let summary = rooms.first { $0.id == id }
        guard let room = sdkRoomIndex[id], let userID else {
            pendingSelection = PendingSelection(roomID: id, focusEventID: focusEventID, silentOpen: silentOpen,
                                                fromNotification: fromNotification) // e.g. notification clicked while the list is still loading
            return
        }
        // A search hit or a notification shows one place in the chat: what came after it stays unread, and the
        // watermark would hide it. The receipt of the open chat brings the count down as far as the user really got.
        let unreadAtOpen = focusEventID == nil || fromNotification ? summary.map(ReadMarker.unreadAtOpen) ?? 0 : 0
        let startUnread = ReadMarker.unreadForStart(summary, unreadAtOpen: unreadAtOpen)
        // Opening reads nothing by itself, also not a chat whose count says 0: the count can lag behind a message
        // that just arrived, and the app may not be in view. The receipt, the local read mark and the removal of the
        // notifications come only from `ConversationModel.markRead`, once the newest row is really visible to someone
        // (`onReadConfirmed`). It used to send from here at once for a count of 0 (review 7b72fb72).
        // A notification tap removes its notifications also when the focused view sends no receipt. The assistant's
        // silent jump and a search hit leave what the user did not see.
        if fromNotification {
            raumMitteilungen?.entfernen(raum: id)
        }
        if let warm = warmesModell(fuer: id, focusEventID: focusEventID, silentOpen: silentOpen,
                                   fromNotification: fromNotification) {
            zeigeWarm(warm, ungelesen: startUnread, hatUngelesen: unreadAtOpen > 0)
            return
        }
        let model = ConversationModel(room: room, client: client, ownUserID: userID, summary: summary,
                                      focusEventID: focusEventID, silentOpen: silentOpen,
                                      fromNotification: fromNotification,
                                      unreadAtOpen: unreadAtOpen,
                                      startUnread: startUnread,
                                      diagnostics: keyDiagnostics, bridge: bridgeRooms.info(of: id), ausgang: ausgang,
                                      startZeilen: focusEventID == nil ? chatFenster[id] ?? [] : [],
                                      startChatZeilen: focusEventID == nil ? chatZeilenFenster[id] ?? [] : [])
        model.isVisibleToUser = { [weak self] in self?.isRoomVisible?(id) ?? false }
        model.abschriftAblage = abschriftAblage
        model.eigeneGhosts = eigeneGhosts
        #if DEBUG
        model.labOeffnungEntschieden = { [weak self] in self?.labOeffnungEntschieden?(id) }
        #endif
        // The upload check asks the homeserver for its own ceiling on the first send, never while opening a chat.
        model.serverUploadGrenze = { [weak self] in await self?.serverUploadGrenze() }
        // Reuse of an already uploaded file only inside one account and only in unencrypted rooms (checked there).
        model.medienIndex = medienIndex
        model.rohesEreignis = { [weak self] raum, inhalt, transaktion in
            await self?.sendeRohesEreignis(raum: raum, inhalt: inhalt, transaktion: transaktion) ?? .abgelehnt
        }
        model.medienVorhanden = { [weak self] mxc in await self?.medienVorhanden(mxc: mxc) }
        model.medienKonto = session.map { "\($0.homeserverURL)|\($0.userID)" }
        model.onEntschluesselt = { [weak self] in self?.scheduleRefresh() }
        // „Erneut versuchen“ runs the one automatic path this build has: the server-side key backup. The inbox owns
        // the SDK states and turns the backup on when this device's recovery is open.
        model.backupVorbereiten = { [weak self] in await self?.backupLageFuerRettung() ?? .unbekannt }
        model.eigeneGeraeteFragen = { [weak self] ids in await self?.frageEigeneGeraete(nach: ids) ?? false }
        model.onRedaktion = { [weak self] in self?.scheduleRefresh() }
        model.onZeilenGeaendert = { [weak self] in
            self?.reactionTargets.removeAll()
            self?.reactionTargetOrder.removeAll()
        }
        model.onSendeergebnis = { [weak self] in self?.onSendeergebnis?($0) }
        model.onEigeneBestaetigt = { [weak self, sitzung = lesestandSitzung] event, txn in
            guard let self, self.lesestandSitzung == sitzung else { return }
            self.sendevorschau(id, event: event, txn: txn)
        }
        model.onSentWhileFocused = { [weak self, weak model] in
            // An upload can finish after the user moved on; it must not pull them back.
            guard let self, self.conversation === model else { return }
            self.selectRoom(id: id)
        }
        // The first measurement with the end visible sent the receipt: this is the one local read mark for an
        // unread chat. Leaving before the end leaves the row unread and "Neu" reachable via its menu.
        model.onReadConfirmed = { [weak self, weak model] in
            guard let self, self.conversation === model, let roomID = model?.roomID else { return }
            self.markRoomReadLocally(roomID, keepInList: true)
            self.raumMitteilungen?.entfernen(raum: roomID)
        }
        if let summary {
            model.neuesteReaktionID = aktuelleReaktion(fuer: summary)?.eventID
        }
        model.onServerLesestandNachziehen = { [weak self] bekannte in
            await self?.quittiereServerStandNach(roomID: id, bekannteNachrichten: bekannte)
        }
        conversation = model
        nimmWarmAuf(model)
        model.oeffnung = Task { [weak self] in
            defer { model.oeffnung = nil }
            await model.open()
            // Offline, or the message is gone: the chat itself is still better than a page with an error.
            // Only for someone looking at it, the live chat counts as read.
            if focusEventID != nil, model.rows.isEmpty, self?.conversation === model, self?.isRoomVisible?(id) == true {
                // A silent jump stays silent when it falls back to the live chat.
                self?.selectRoom(id: id, silentOpen: silentOpen)
            }
        }
    }

    /// Keeps a small window per chat, bounded so a long evening of switching cannot grow the memory.
    ///
    /// Rows and drawn rows go through the same filter: neither window carries the read marker, because the next
    /// open places its own and a remembered divider would flicker until the fresh timeline arrives.
    func merkeFenster(_ model: ConversationModel) {
        guard model.focusEventID == nil, !model.rows.isEmpty else { return }
        chatFenster[model.roomID] = ChatFenster.rest(model.rows)
        chatZeilenFenster[model.roomID] = ChatFenster.rest(model.zeilen)
        fensterOrdnung.removeAll { $0 == model.roomID }
        fensterOrdnung.append(model.roomID)
        while fensterOrdnung.count > 12 {
            let alt = fensterOrdnung.removeFirst()
            chatFenster[alt] = nil
            chatZeilenFenster[alt] = nil
        }
    }

    /// Opens a chat that is only meant to warm the interface: it never becomes the visible conversation, never
    /// sends a receipt and is thrown away after the first render. The first chat of a process then no longer pays
    /// for the first timeline and view construction.
    public func vorwaermModell(fuer roomID: String) async -> ConversationModel? {
        guard let room = sdkRoomIndex[roomID], let userID else { return nil }
        let model = ConversationModel(room: room, client: client, ownUserID: userID,
                                      summary: rooms.first { $0.id == roomID }, silentOpen: true, nurVorwaermen: true,
                                      unreadAtOpen: 0, bridge: bridgeRooms.info(of: roomID))
        model.isVisibleToUser = { false }
        await model.open()
        // Nothing is kept for later: this model only warms the timeline and is thrown away after the first render.
        // Diffs that arrive meanwhile publish into it, which is exactly what the warm-up is for.
        return model
    }

    /// For the phone, whose list opens the chat, see `PhoneInboxView`. The Mac selects the room directly.
    public func open(_ opening: NotificationOpening) { notificationOpening = opening }

    public func takeNotificationOpening() -> NotificationOpening? {
        defer { notificationOpening = nil }
        return notificationOpening
    }

    /// A search-hit timeline never receives new messages, so asking for its room without a hit must open the live one.
    nonisolated static func keepsOpenConversation(_ open: (roomID: String, focusEventID: String?)?, forRoom id: String?,
                                                  focusEventID: String?) -> Bool {
        keepsOpenConversation(open.map { ($0.roomID, $0.focusEventID, false) },
                              forRoom: id, focusEventID: focusEventID, silentOpen: false)
    }

    /// A silent (warm-up or assistant) timeline is never kept for a normal open: the user's chat would never send
    /// a receipt. A normal timeline is not kept for a silent open either.
    nonisolated static func keepsOpenConversation(_ open: (roomID: String, focusEventID: String?, silentOpen: Bool)?,
                                                  forRoom id: String?, focusEventID: String?, silentOpen: Bool) -> Bool {
        guard let open else { return false }
        return open.roomID == id && open.focusEventID == nil && focusEventID == nil && open.silentOpen == silentOpen
    }

    /// `false` when the room is unknown here or the server refused; a shortcut must not claim a send that failed.
    /// The open chat's pending reply is not this send's: Siri, a notification or menu bar reply and the share sheet
    /// confirm a plain message, so it goes out without the quote and the composer keeps its reply.
    @discardableResult
    public func send(_ text: String, toRoom id: String) async -> Bool {
        await sende(text, toRoom: id, frist: Self.sendequittungsFrist) == .gesendet
    }

    /// A caller without its own step budget (a notification reply, a shortcut) waits this long for the server.
    public nonisolated static let sendequittungsFrist: Duration = .seconds(20)

    /// In the background (borrowed, paused client) the queue would stop with the next pause, so a send counts only
    /// with the server's answer from the send queue (Review W2-G2 M1). `frist` is the caller's own budget, counted from
    /// here (waiting for an earlier send, resume, timeline included). Without an answer in time the result is
    /// `unterwegs`: the message stays queued, never aborted, and the client stays borrowed under an iOS background
    /// window, begun here so the wait in line counts, until the answer comes or the window ends (W2-G4b M2, W2-G4c M1).
    /// The same text to the same chat is not queued twice while one is open, and reported as `schonGesendet` for
    /// 30 s after it went out late; a late failure frees it at once. On the Mac nothing is ever paused.
    public func sende(_ text: String, toRoom id: String, frist: Duration) async -> Sendestand {
        guard pausierterClient != nil else { return await sendeOhnePause(text, toRoom: id) ? .gesendet : .fehlgeschlagen }
        let schluessel = id + "\u{1F}" + text
        if offeneSendungen.contains(schluessel) { return .unterwegs }
        if let zeit = spaetGesendet[schluessel], zeit.duration(to: .now) < .seconds(30) { return .schonGesendet }
        let hoerer = Sendequittungshoerer()
        offeneSendungen.insert(schluessel)
        #if os(iOS)
        let fenster = Sendefenster()
        fenster.beginne { [weak self] in
            // Nothing new starts; the client is paused before the window ends, so iOS never suspends it unpaused.
            hoerer.gibAuf()
            Task {
                await self?.pausiereNochPausierten()
                fenster.ende()
            }
        }
        #endif
        Task {
            await sendeImHintergrund(text, toRoom: id, hoerer: hoerer)
            offeneSendungen.remove(schluessel)
            // After the caller heard "unterwegs", the late answer is not dropped (W2-G4c M2).
            if !hoerer.aufruferHoerteAusgang {
                switch hoerer.endgueltig {
                case .angenommen:
                    spaetGesendet = spaetGesendet.filter { $0.value.duration(to: .now) < .seconds(30) }
                    spaetGesendet[schluessel] = .now
                case .abgelehnt: errorMessage = "Antwort konnte nicht gesendet werden."
                default: break
                }
            }
            #if os(iOS)
            fenster.ende()
            #endif
        }
        switch await hoerer.warte(frist: frist, alsAufrufer: true) {
        case .angenommen: return .gesendet
        case .abgelehnt:
            errorMessage = "Antwort konnte nicht gesendet werden."
            return .fehlgeschlagen
        case .unsicher, nil: return .unterwegs
        }
    }

    /// One background send, after the previous one. Ceiling: held at most 25 s for the answer; a message still queued
    /// then goes out with the next resume in front. `resume`, `timeline()` and the final `pause()` have no own
    /// deadline; a hang there holds the line until the window's end pauses the client.
    private func sendeImHintergrund(_ text: String, toRoom id: String, hoerer: Sendequittungshoerer) async {
        await sendereihe.nacheinander {
            guard !hoerer.istAufgegeben else { hoerer.scheitert(); return }
            await imGeliehenenClient {
                guard let room = sdkRoomIndex[id] else { hoerer.scheitert(); return }
                do {
                    let timeline = try await room.timeline()
                    let abo = try await room.subscribeToSendQueueUpdates(listener: hoerer)
                    defer { abo.cancel() }
                    // The window ended meanwhile: no send that could not finish (W2-G4c M1).
                    guard !hoerer.istAufgegeben else { hoerer.scheitert(); return }
                    hoerer.sendenBeginnt()
                    let handle = try await timeline.send(msg: Nachrichteninhalt.fuer(text))
                    // A refused event the caller reported as failed must not go out later behind that report. One
                    // the caller left as "unterwegs" stays visible as failed in the chat (W2-G4c M2). Never aborted on
                    // time: an abort mid-request cannot stop it and the SDK would redact it later.
                    if await hoerer.warte(frist: .seconds(25)) == .abgelehnt, hoerer.aufruferHoerteAusgang {
                        _ = try? await handle.abort(reason: nil)
                    }
                } catch {
                    hoerer.scheitert()
                }
            }
        }
    }

    /// Launched or left in the background (a Siri send or read on the iPhone), the client's stores are released; one
    /// request borrows them and gives them back (Review S2). On the Mac nothing is ever paused and this is the plain call.
    func imGeliehenenClient<T>(_ arbeit: () async -> T) async -> T {
        let pausiert = pausierterClient
        return await Hintergrundpause.geliehen(
            pausiert: pausiert != nil,
            setzeFort: { [weak self] in if let pausiert { try await self?.setzeImSpeicherFort(pausiert) } },
            arbeit: arbeit,
            nochPausiert: { [weak self] in pausiert != nil && self?.pausierterClient === pausiert },
            pausiere: { [weak self] in if let pausiert { try await self?.pausiereImSpeicher(pausiert) } },
            zaehler: leihzaehler,
            fehler: { Self.log.error("client borrow failed: \(String(describing: $0), privacy: .private)") })
    }

    private func sendeOhnePause(_ text: String, toRoom id: String) async -> Bool {
        if id == selectedRoomID, let conversation { return await conversation.send(text, alsAntwort: false) }
        guard let room = sdkRoomIndex[id] else { return false }
        do {
            let timeline = try await room.timeline()
            _ = try await timeline.send(msg: Nachrichteninhalt.fuer(text))
            return true
        } catch {
            errorMessage = "Antwort konnte nicht gesendet werden."
            return false
        }
    }

    /// Server-side full-text search for the current `search` text (debounced by the caller's task id).
    /// Full search with filters (used by the search panel and ⌘K). Date filter is applied client-side.
    public func searchMessages(_ term: String, networks: Set<Network>? = nil, roomIDs: Set<String>? = nil,
                               sender: String = "", since: Date? = nil, limit: Int = 50) async -> [SearchHit] {
        guard let stored = session, let url = URL(string: stored.homeserverURL) else { return [] }
        var rooms = roomIDs
        if let networks { rooms = Set(self.rooms.filter { networks.contains($0.network) }.map(\.id)).intersection(roomIDs ?? Set(self.rooms.map(\.id))) }
        if let rooms, rooms.isEmpty { return [] }
        let searchClient = client
        async let localTask: [SearchHit] = {
            guard let searchClient else { return [] }
            return await LocalMessageSearch.search(client: searchClient, term: term)
        }()
        let serverHits = (try? await MessageSearch(homeserver: url, accessToken: stored.accessToken)
            .search(term, limit: limit, roomIDs: rooms.map(Array.init))) ?? []
        var seen = Set<String>()
        let merged = (serverHits + (await localTask)).filter { seen.insert($0.id).inserted }
        let senderQuery = sender.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = merged.filter { hit in
            (rooms?.contains(hit.roomID) ?? true)
                && (since.map { hit.timestamp >= $0 } ?? true)
                && (senderQuery.isEmpty || hit.senderID.lowercased().contains(senderQuery) || hit.senderName.lowercased().contains(senderQuery))
        }
        return Array(filtered.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    public func searchMessages() async {
        let term = search
        guard term.trimmingCharacters(in: .whitespaces).count >= 2 else { messageHits = []; return }
        let started = ContinuousClock.now
        let hits = await searchMessages(term, limit: 100)
        guard term == search else { return }
        messageHits = hits
        let elapsed = (ContinuousClock.now - started).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        Logger(subsystem: "org.example.pling", category: "perf").info("search \(hits.count, privacy: .public) hits in \(ms, privacy: .public) ms")
    }

    /// Pushes carry ids only, so the extension learns each room's origin from here. Debounced: sync delivers rooms in bursts.
    /// The chats that are silent on this device right now, for the notification extension. Mute, archive and snooze
    /// are local decisions it cannot read; without them a reaction push could show a hint in a silent chat.
    static func silentRooms(_ rooms: [RoomSummary], preferences: InboxPreferences, policy: NotificationPolicy,
                            policyHeard: Bool, index: BridgeRoomIndex) -> Set<String> {
        Set(rooms.filter { room in
            if room.isMuted || room.isArchived || preferences.isSnoozed(room.id) { return true }
            // The same rule the Mac uses for a message: a room the setting switched off stays quiet, unless the
            // device cannot judge it yet (then the loud side wins).
            guard policyHeard else { return false }
            return !policy.allowsLocally(room, mentioned: false) && PushRuleSync.isCertain(room, index: index)
        }.map(\.id))
    }

    /// The token copy for the notification extension, always whole: user and device let it open this device's crypto
    /// store for an encrypted push. Every writer goes through here, so no path can drop a field again.
    private func saveExtensionSession(_ stored: StoredSession) {
        extensionSession.save(homeserver: stored.homeserverURL, accessToken: stored.accessToken,
                              userID: stored.userID, deviceID: stored.deviceID)
    }

    #if os(iOS)
    /// Mirrors the reaction switch, the silent chats and „Nachrichtentext in Mitteilungen“ into the extension's
    /// keychain entries. Called after every room refresh; a choice without this refresh still follows through
    /// `setNotificationPolicy`.
    private func saveExtensionChoices() {
        guard session != nil else { return }
        extensionSpiegel.saveReactionState(enabled: notificationPolicy.reactionsEnabled,
                                           silentRooms: Self.silentRooms(rooms, preferences: preferences,
                                                                         policy: notificationPolicy,
                                                                         policyHeard: policyHeardFromServer,
                                                                         index: bridgeRooms))
        let spiegel = Self.vorschauSpiegel(rooms, policy: notificationPolicy)
        extensionSpiegel.saveVorschau(spiegel)
        // A room whose choice shows no text keeps no text in the shared keychain either.
        extensionSpiegel.removeNotifications(roomIDs: Set(spiegel.raeume.filter { $0.value != .text }.keys))
    }
    #endif

    /// The choice of every known room and of every service by its ghost prefixes, for the notification extension. A
    /// room the app has not listed yet is placed by its sender's prefix, else the strictest choice applies.
    nonisolated static func vorschauSpiegel(_ rooms: [RoomSummary], policy: NotificationPolicy) -> SharedExtensionSession.VorschauSpiegel {
        let raeume = Dictionary(rooms.map { ($0.id, policy.preview(for: $0.network)) }) { erste, _ in erste }
        let dienste = Dictionary(Network.prefixes.map { ($0.0, policy.preview(for: $0.1)) }) { erste, _ in erste }
        return SharedExtensionSession.VorschauSpiegel(standard: policy.previewDefault, raeume: raeume, dienste: dienste)
    }

    /// Only a room whose choice shows the text leaves its last message for the extension (finding 7 of the review).
    nonisolated static func darfZwischenspeichern(_ room: RoomSummary, policy: NotificationPolicy) -> Bool {
        policy.preview(for: room.network) == .text
    }

    /// „Nachrichtentext in Mitteilungen“ for one chat, for the Mac's own notifications. An unknown room follows the
    /// general choice.
    public func vorschau(forRoom roomID: String) -> MitteilungsVorschau {
        notificationPolicy.preview(for: rooms.first { $0.id == roomID }?.network)
    }

    private func saveNotificationSources() {
        #if os(iOS)
        guard session != nil else { return } // a sync update can still arrive after the sign-out
        let sources = Dictionary(rooms.map { ($0.id, $0.notificationSource) }) { first, _ in first }
        guard sources != savedNotificationSources else { return }
        savedNotificationSources = sources
        notificationSourcesTask?.cancel()
        // Stays on the main actor to check session before enqueuing; the keychain write runs off-MainActor
        // behind the sign-out barrier of `extensionSpiegel`.
        notificationSourcesTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.session != nil else { return }
            self.extensionSpiegel.saveNotificationSources(sources)
        }
        #endif
    }

    /// The pusher's generic fallback. A message push always carries an alert, so a missing or failing extension can
    /// never leave it silent; the extension replaces this text with the real sender and line.
    /// A count-only push carries no alert at all and goes out as a background push (Sygnal patch).
    /// `pling.caf` lies in the app bundle; without it iOS plays the default sound. Devices that registered the old
    /// payload get this one with their next launch: the app sets the pusher again on every APNs registration, and the
    /// homeserver updates the pusher with the same app id and pushkey in place (`append: true`), nothing is deleted.
    /// `content-available` wakes the app for each message, so it syncs it before the user opens the chat (#80).
    public static let pusherDefaultPayload = #"{"aps":{"alert":{"title":"Neue Nachricht","body":"Neue Nachricht"},"sound":"pling.caf","mutable-content":1,"content-available":1}}"#

    /// Registers this device's APNs token with the homeserver so the push gateway (Sygnal) can wake the phone.
    /// `eventIdOnly`: Apple only sees room/event ids and generic text, never sender or message content.
    public func registerPusher(deviceToken: Data, sandbox: Bool, deviceName: String) async {
        guard let client, let stored = session else { return }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let appID = Self.pusherAppID(sandbox: sandbox)
        let gateway = stored.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/_matrix/push/v1/notify"
        await entferneAltePusher(client: client, neuerPushkey: token, sandbox: sandbox, geraet: stored.deviceID)
        do {
            try await client.setPusher(identifiers: PusherIdentifiers(pushkey: token, appId: appID),
                                       kind: .http(data: HttpPusherData(
                                           url: gateway, format: .eventIdOnly,
                                           defaultPayload: Self.pusherDefaultPayload)),
                                       appDisplayName: "Pling", deviceDisplayName: deviceName, profileTag: nil, lang: "de", append: true)
            saveExtensionSession(stored)
            defaults.set(token, forKey: Self.pushTokenKey)
            defaults.set(sandbox, forKey: Self.pushSandboxKey)
            defaults.set(stored.deviceID, forKey: Self.pushDeviceKey)
            Logger(subsystem: "org.example.pling", category: "push").info("pusher registered \(appID, privacy: .public)")
        } catch {
            Logger(subsystem: "org.example.pling", category: "push").error("pusher failed: \(String(describing: error), privacy: .private)")
        }
    }

    static let pushTokenKey = "pushDeviceTokenHex"
    static let pushSandboxKey = "pushSandbox"
    /// The Matrix device that registered the remembered pusher.
    static let pushDeviceKey = "pushDeviceID"
    /// A pusher whose deletion failed, retried on the next registration instead of being hidden by the new token.
    static let pushAltKey = "pushAltPusher"

    /// One pusher of this app on the homeserver, as this device remembers it: APNs key, build (app id) and the Matrix
    /// device that registered it.
    public struct PusherEintrag: Codable, Equatable, Sendable {
        public let pushkey: String
        public let appID: String
        public let geraet: String?

        public init(pushkey: String, appID: String, geraet: String?) {
            self.pushkey = pushkey
            self.appID = appID
            self.geraet = geraet
        }
    }

    public nonisolated static func pusherAppID(sandbox: Bool) -> String {
        sandbox ? "org.example.pling.ios.dev" : "org.example.pling.ios"
    }

    /// Which remembered pushers must go before this device registers `neu`. A device that switched between the dev
    /// and the production build, or got a new APNs token, would otherwise keep its old pusher next to the new one
    /// and receive every event twice. Same key and build is an in-place update and deletes nothing.
    ///
    /// The Matrix device id protects other phones: a record whose device differs from this session's came with a
    /// restored backup or a new sign-in, and its pusher belongs to another device (or to no device of this session).
    /// It is dropped from the memory, never deleted on the server. A record without a device id predates the binding;
    /// whose it is cannot be proven, so it stays on the server too: deleting a foreign pusher silences another phone,
    /// an old own one only costs a repeated push, which the extension's `MitteilungsMerker` keeps silent.
    public nonisolated static func zuEntfernendePusher(gemerkt: [PusherEintrag], neu: PusherEintrag) -> [PusherEintrag] {
        var gesehen = Set<String>()
        return gemerkt.filter { alt in
            guard let geraet = alt.geraet, !geraet.isEmpty, geraet == neu.geraet, !alt.pushkey.isEmpty,
                  alt.pushkey != neu.pushkey || alt.appID != neu.appID else { return false }
            return gesehen.insert(alt.appID + "\u{1F}" + alt.pushkey).inserted
        }
    }

    /// Deletes this device's own outdated pushers (`zuEntfernendePusher`); a failed deletion stays remembered with
    /// its device and is tried again on the next registration.
    private func entferneAltePusher(client: Client, neuerPushkey: String, sandbox: Bool, geraet: String) async {
        var gemerkt: [PusherEintrag] = []
        if let daten = defaults.data(forKey: Self.pushAltKey),
           let offen = try? JSONDecoder().decode(PusherEintrag.self, from: daten) { gemerkt.append(offen) }
        if let key = defaults.string(forKey: Self.pushTokenKey), !key.isEmpty {
            gemerkt.append(PusherEintrag(pushkey: key, appID: Self.pusherAppID(sandbox: defaults.bool(forKey: Self.pushSandboxKey)),
                                         geraet: defaults.string(forKey: Self.pushDeviceKey)))
        }
        defaults.removeObject(forKey: Self.pushAltKey)
        let neu = PusherEintrag(pushkey: neuerPushkey, appID: Self.pusherAppID(sandbox: sandbox), geraet: geraet)
        let log = Logger(subsystem: "org.example.pling", category: "push")
        for alt in Self.zuEntfernendePusher(gemerkt: gemerkt, neu: neu) {
            do {
                try await client.deletePusher(identifiers: PusherIdentifiers(pushkey: alt.pushkey, appId: alt.appID))
                log.info("old pusher removed \(alt.appID, privacy: .public)")
            } catch {
                log.error("old pusher not removed: \(String(describing: error), privacy: .private)")
                // Ceiling: one pending record. A second failure in a row keeps only the newest, the older stays
                // on the server until its gateway rejects the token (Sygnal drops rejected pushers).
                if let daten = try? JSONEncoder().encode(alt) { defaults.set(daten, forKey: Self.pushAltKey) }
            }
        }
    }

    /// After a new device, the push token has to be registered again; the extension reads the new token from the
    /// keychain. Without a remembered token the app registers on its next notification setup.
    private func reregisterPusher() async {
        guard let hex = defaults.string(forKey: Self.pushTokenKey), !hex.isEmpty else { return }
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if let byte = UInt8(hex[index..<next], radix: 16) { data.append(byte) }
            index = next
        }
        guard !data.isEmpty else { return }
        await registerPusher(deviceToken: data, sandbox: defaults.bool(forKey: Self.pushSandboxKey),
                             deviceName: Self.deviceName)
    }

    public func roomName(for id: String) -> String { rooms.first { $0.id == id }?.name ?? "Chat" }

    /// Lab only: the raw counters the SDK reports for one room, numbers and ids only, never content. Used by the
    /// two-client lab to see whether a channel's server count reaches `RoomInfo` at all.
    public func labRoomCounters(_ roomID: String) async -> String {
        guard let room = sdkRoom(roomID), let info = try? await room.roomInfo() else { return "kein Raum" }
        return "messages=\(info.numUnreadMessages) notifications=\(info.notificationCount) marked=\(info.isMarkedUnread ? 1 : 0) fully=\(info.fullyReadEventId ?? "-")"
    }

    // MARK: Notification setting

    public var notificationPolicy: NotificationPolicy { pendingPolicy ?? preferences.notificationPolicy ?? NotificationPolicy() }

    /// Services to choose from: those with chats or a login, and any with a choice in it, which must stay reachable.
    public var notificationServices: [Network] {
        Network.allCases.filter { network in
            !notificationPolicy.isOn(network) || notificationPolicy.hasOwnChoices(in: network) || isBridgeLoggedIn(network)
                || rooms.contains { $0.network == network }
        }
    }

    /// Chats that do not follow the switches. A muted chat that is also to notify always stands here twice: the mute wins.
    public var notificationExceptions: [NotificationException] {
        let muted = rooms.filter(\.isMuted).map { NotificationException(roomID: $0.id, name: $0.name, network: $0.network, kind: .muted) }
        let always = notificationPolicy.alwaysRooms.map { id in
            let room = rooms.first { $0.id == id }
            return NotificationException(roomID: id, name: room?.name ?? "Unbekannter Chat", network: room?.network, kind: .always)
        }
        return (muted + always).sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    public func remove(_ exception: NotificationException) async {
        switch exception.kind {
        case .muted: await setMuted(exception.roomID, false)
        case .always: await setAlwaysNotifies(exception.roomID, false)
        }
    }

    public func alwaysNotifies(_ roomID: String) -> Bool { notificationPolicy.alwaysNotifies(roomID) }

    /// From the chat's menu, where the page's loading state is out of sight. It takes the server's value first: a choice
    /// on an old copy would overwrite the other device's.
    public func setAlwaysNotifies(_ roomID: String, _ on: Bool) async {
        if !policyHeardFromServer { await reloadNotificationPolicy() }
        guard policyHeardFromServer else {
            errorMessage = PushRuleState.notSaved.message
            return
        }
        var next = notificationPolicy
        next.setAlwaysNotifies(roomID, on: on)
        await setNotificationPolicy(next)
        if pushRuleState == .notSaved { errorMessage = pushRuleState.message }
    }

    /// The message behind a notification on this device. The room list does not name it, so this reads `/messages`,
    /// which sends nothing and leaves the counters alone. Without an answer in time the chat just opens as usual.
    /// The event whose text the room's preview shows, or nil. Two sources read text and event together: the look-up
    /// (`lastEventID`) and the open timeline, whose row must carry exactly the room's preview line. A timestamp match
    /// alone would bind text A to event B when a bridge writes twice in the same second (review point 4).
    public func notificationEventID(for room: RoomSummary) -> String? {
        if let id = room.lastEventID { return id }
        guard let conversation, conversation.roomID == room.id,
              case .message(let message)? = conversation.rows.reversed().first(where: {
                  if case .message = $0 { return true } else { return false }
              }),
              let id = message.eventID,
              Self.zeitleistePasst(ereignisZeit: message.timestamp, raumZeit: room.timestamp,
                                   ereignisVorschau: SDKMapping.preview(message.kind, body: Weiterleitung.gesendet(message),
                                                                        caption: message.caption),
                                   raumVorschau: room.preview) else { return nil }
        return id
    }

    /// Whether the open timeline's last row is the message the room list previews. A focused timeline never receives
    /// new messages, so the same line alone ("Ok" twice) proves nothing: the row must also carry the room's time.
    nonisolated static func zeitleistePasst(ereignisZeit: Date?, raumZeit: Date?, ereignisVorschau: String,
                                            raumVorschau: String) -> Bool {
        guard let ereignisZeit, let raumZeit else { return false }
        return abs(ereignisZeit.timeIntervalSince(raumZeit)) < 1 && ereignisVorschau == raumVorschau
    }

    /// The name of the notification for the room's current message (`Mitteilungskennung`): room and server time, the
    /// same pair `shouldNotify` compares. `notifyAboutNewMessages` can report the same message again (a row that was
    /// out of the list and is back, a list rebuilt while the message is younger than two minutes), by then often with
    /// its event id, its sender's name or another preview line; the name stays, so the host's claim in
    /// `MitteilungsMerker` keeps the repeat silent.
    public func mitteilungsKennung(roomID: String) -> String? {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return nil }
        return Mitteilungskennung.fuerNachricht(raum: roomID, ereignis: notificationEventID(for: room),
                                                serverzeit: room.timestamp, absender: room.lastSender, text: room.preview)
    }

    /// The memory of reported events, the keychain entry the extension shares; cleared on sign-out.
    public var mitteilungsMerker: any MitteilungsMerkerAblage {
        GecachteMerkerAblage(session: extensionSession, speicher: merkerSpeicher)
    }

    public func newestMessageID(in roomID: String) async -> String? {
        guard let stored = session else { return nil }
        let transport = ruleTransport
        return await Self.first(within: Self.noticeLookUpLimit) {
            try? await LastMessageEvents.fetch(homeserver: stored.homeserverURL, roomID: roomID, accessToken: stored.accessToken,
                                               from: nil, with: transport).eventIDs.first
        }
    }

    private static let noticeLookUpLimit = Duration.seconds(2)

    private nonisolated static func first<T: Sendable>(within limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Rooms the user switched off that go on ringing on the phone, see `NotificationPolicy.pushRule(for:)`.
    public var roomsLoudOnPush: Int {
        let policy = notificationPolicy
        return rooms.filter { !$0.isMuted && policy.staysLoudOnPush($0) }.count
    }

    // MARK: Silence a service or the whole app

    /// The running silence of one service, nil when it is loud or its end has come.
    public func silence(_ network: Network, at now: Date = Date()) -> NotificationPolicy.Mute? {
        notificationPolicy.mute(network, at: now)
    }

    public func appSilence(at now: Date = Date()) -> NotificationPolicy.Mute? { notificationPolicy.appMute(at: now) }
    public func isSilenced(_ network: Network, at now: Date = Date()) -> Bool { notificationPolicy.isMuted(network, at: now) }
    public func isEverythingSilenced(at now: Date = Date()) -> Bool { notificationPolicy.isEverythingMuted(at: now) }

    /// A silence is account data like the rest of the rule, so it holds on Mac and iPhone.
    /// `date` nil means until the user switches it on again.
    public func silence(_ network: Network, until date: Date?) async {
        guard await heardPolicy() else { return }
        var next = notificationPolicy
        next.mute(network, until: date)
        await setNotificationPolicy(next)
        scheduleSilenceEnd()
    }

    public func unsilence(_ network: Network) async {
        guard await heardPolicy() else { return }
        var next = notificationPolicy
        next.unmute(network)
        await setNotificationPolicy(next)
        scheduleSilenceEnd()
    }

    public func silenceEverything(until date: Date?) async {
        guard await heardPolicy() else { return }
        var next = notificationPolicy
        next.muteEverything(until: date)
        await setNotificationPolicy(next)
        scheduleSilenceEnd()
    }

    public func unsilenceEverything() async {
        guard await heardPolicy() else { return }
        var next = notificationPolicy
        next.unmuteEverything()
        await setNotificationPolicy(next)
        scheduleSilenceEnd()
    }

    /// A choice on an old copy would overwrite the other device's, so the server's value is read first — the same rule
    /// as "Immer melden" in a chat's menu. Without an answer nothing changes and the reason is stated.
    private func heardPolicy() async -> Bool {
        if !policyHeardFromServer { await reloadNotificationPolicy() }
        guard policyHeardFromServer else {
            errorMessage = PushRuleState.notSaved.message
            return false
        }
        return true
    }

    /// Ends a silence whose time has come and writes the remaining setting. Called by the timer while the app runs
    /// and at every start: a phone may have slept past the end, the server rule then waits for this run.
    public func expireSilencesIfNeeded() async {
        // A choice still being saved is newer than any expiry; its own save follows through.
        guard pendingPolicy == nil else { return scheduleSilenceEnd() }
        // The other device may have changed the setting meanwhile. Read it first, so the old copy's newer stamp
        // cannot overwrite that choice. Without a reliable answer nothing is written; a short retry tries again.
        if policyHeardFromServer, session != nil {
            guard await reloadNotificationPolicy() else { return retrySilenceLater() }
            guard pendingPolicy == nil else { return scheduleSilenceEnd() }
        }
        let aktuell = notificationPolicy
        let sauber = aktuell.withoutEndedMutes()
        if sauber != aktuell {
            if policyHeardFromServer {
                await setNotificationPolicy(sauber)
            } else {
                preferences.notificationPolicy = sauber
            }
        }
        silenceRetryWait = .seconds(60)
        scheduleSilenceEnd()
    }

    @ObservationIgnored private var silenceRetryWait: Duration = .seconds(60)
    private static let longestSilenceRetry = Duration.seconds(3600)

    /// The read that the cleanup needs failed. Try again soon, backing off, instead of leaving the server rule silent
    /// until the app restarts. One task, no polling loop.
    private func retrySilenceLater() {
        silenceEndTask?.cancel()
        let wartezeit = silenceRetryWait
        silenceRetryWait = min(silenceRetryWait * 2, Self.longestSilenceRetry)
        silenceEndTask = Task { [weak self] in
            try? await Task.sleep(for: wartezeit)
            guard !Task.isCancelled else { return }
            await self?.expireSilencesIfNeeded()
        }
    }

    @ObservationIgnored private var silenceEndTask: Task<Void, Never>?

    /// One wake-up for the next end. Open-ended silences need none, they only end by the user's hand.
    private func scheduleSilenceEnd() {
        silenceEndTask?.cancel()
        guard let ende = notificationPolicy.nextMuteEnd() else { silenceEndTask = nil; return }
        silenceEndTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, ende.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            await self?.expireSilencesIfNeeded()
        }
    }

    /// The page shows the choice at once. The rules follow once it is saved, and a room stays as it is until its own is in.
    public func setNotificationPolicy(_ policy: NotificationPolicy) async {
        let next = policy.advanced(from: pendingPolicy ?? preferences.notificationPolicy)
        pendingPolicy = next
        // The tab and the Dock must not keep the old number while the choice is still being saved.
        badgeChanged()
        // The quote of a reaction row follows the preview choice at once, not with the next sync. Only with a client:
        // the refresh rebuilds the list from the SDK rooms, and without one it would empty a list set by `show`.
        if client != nil { scheduleRefresh() }
        policyChoices += 1
        let earlier = policySave
        let save = Task { [weak self] in
            await earlier?.value
            await self?.store(next)
        }
        policySave = save
        await save.value
    }

    /// One at a time, and a choice already replaced is skipped: the server ends up with the last one.
    private func store(_ policy: NotificationPolicy) async {
        guard pendingPolicy == policy else { return }
        let saved = await save(policy)
        guard pendingPolicy != nil else { return } // signed out meanwhile
        if saved {
            preferences.notificationPolicy = policy
            policyHeardFromServer = true
            #if os(iOS)
            saveExtensionChoices()
            #endif
        }
        guard pendingPolicy == policy else { return }
        pendingPolicy = nil
        guard saved else {
            pushRuleState = .notSaved
            return
        }
        if pushRuleState == .notSaved { pushRuleState = .idle }
        choiceAwaitsRules = true
        ruleFailureTold = false
        applyPushRules()
        scheduleSilenceEnd()
    }

    /// Everything on, and every rule of the app gone. What fails here the next start finishes.
    public func resetNotifications() async {
        await setNotificationPolicy(NotificationPolicy())
    }

    /// Asks the server itself: the SDK's store lags behind right after a start. Nothing saved there means there is no
    /// setting, whatever a copy here says. A value from a newer app is left alone, and rules then wait for an update.
    @discardableResult
    public func reloadNotificationPolicy() async -> Bool {
        guard let stored = session else { return false }
        let transport = ruleTransport
        let read = policyReader ?? { try await PushRuleSync.readPolicy(session: stored, with: transport) }
        let choices = policyChoices
        let answer: Data?
        do {
            answer = try await read()
        } catch {
            Self.log.error("notification setting not read: \(Self.failureCode(error), privacy: .private)")
            return false
        }
        guard session == stored, !Task.isCancelled, pendingPolicy == nil, policyChoices == choices else { return false }
        guard let answer else {
            policyHeardFromServer = true
            if preferences.notificationPolicy != nil { preferences.notificationPolicy = nil }
            followRoomsWithPushRules() // the reaction rule is on by default and needs no saved setting
            return true
        }
        guard NotificationPolicy(encoded: answer) != nil else { return false }
        let first = !policyHeardFromServer
        policyHeardFromServer = true
        takeNotificationPolicy(answer, isCurrent: true)
        if first { followRoomsWithPushRules() }
        return true
    }

    /// `isCurrent` for what comes from the server itself, which is right even with an older stamp from a clock behind.
    /// The device the user is on writes the rules. A second one in step with it could lose writes, since the server
    /// rewrites the whole rule set on each, so it only looks later: an iPhone can go to sleep halfway through.
    func takeNotificationPolicy(_ data: Data, isCurrent: Bool = false) {
        scheduleSilenceEnd()
        guard pendingPolicy == nil, let remote = NotificationPolicy(encoded: data) else { return }
        let local = preferences.notificationPolicy
        guard isCurrent ? remote != local : remote.updatedAt > local?.updatedAt ?? -1 else { return }
        preferences.notificationPolicy = remote
        if client != nil { scheduleRefresh() }
        remotePolicyTask?.cancel()
        remotePolicyTask = Task { [weak self] in
            try? await Task.sleep(for: Self.otherDeviceHeadStart)
            guard !Task.isCancelled else { return }
            self?.remotePolicyTask = nil
            self?.applyPushRules()
        }
        scheduleSilenceEnd()
        // An end that passed while this device slept: clean it up and let the rules follow.
        if remote.withoutEndedMutes() != remote {
            Task { [weak self] in await self?.expireSilencesIfNeeded() }
        }
    }

    private func save(_ policy: NotificationPolicy) async -> Bool {
        guard let content = try? policy.encoded() else { return false }
        let json = String(decoding: content, as: UTF8.self)
        do {
            if let policyWriter {
                try await policyWriter(json)
            } else if let client {
                try await client.setAccountData(eventType: NotificationPolicy.eventType, content: json)
            } else {
                return false
            }
            return true
        } catch {
            Self.log.error("notification setting not saved: \(Self.failureCode(error), privacy: .private)")
            return false
        }
    }

    var isApplyingPushRules: Bool { pushRuleTask != nil }

    private var ruleTransport: PushRuleSync.Transport {
        let http = Self.http
        return pushRuleTransport ?? { try await http.data(for: $0) }
    }

    public func applyPushRules() {
        guard pushRuleTask == nil else {
            pushRulesAskedAgain = true
            return
        }
        pushRuleRun += 1
        let run = pushRuleRun
        pushRuleTask = Task { [weak self] in
            repeat {
                self?.pushRulesAskedAgain = false
                await self?.runPushRules()
            } while self?.pushRulesAskedAgain == true && !Task.isCancelled
            if self?.pushRuleRun == run { self?.pushRuleTask = nil } // a run after a new sign-in is not this one
        }
    }

    /// The global reaction rule, independent of the per-room setting: read once, written only when it differs. A
    /// failure leaves the room rules untouched and is stated on the notification page.
    private func ensureReactionPushRule() async {
        guard let stored = session, !Task.isCancelled else { return }
        let transport = ruleTransport
        let enabled = notificationPolicy.reactionsEnabled
        guard let bestand = try? await PushRuleSync.readBestand(homeserver: stored.homeserverURL,
                                                               accessToken: stored.accessToken,
                                                               userID: stored.userID, with: transport) else { return }
        guard !Task.isCancelled else { return }
        // A bridge's invite to a chat it opens never reaches the phone as a notification of its own (#67).
        if !bestand.einladung, !(await PushRuleSync.runEinladung(homeserver: stored.homeserverURL,
                                                                 accessToken: stored.accessToken,
                                                                 userID: stored.userID, bestand: bestand,
                                                                 with: transport)) {
            Self.log.error("bridge invite push rule not saved")
        }
        // On: the rule must exist, be enabled and carry the right content. Off: no rule may stay behind, even an old
        // or disabled one that would otherwise start working again after an upgrade.
        let passt = enabled ? bestand.reactions : !bestand.reactionsVorhanden
        guard !passt else {
            reactionRuleFailed = false
            return
        }
        let ok = await PushRuleSync.runReaction(enabled: enabled, homeserver: stored.homeserverURL,
                                                accessToken: stored.accessToken, userID: stored.userID,
                                                bestand: bestand, with: transport)
        reactionRuleFailed = !ok
    }

    /// Reads back after writing: the second round finds what a device working at the same time overwrote.
    private func runPushRules() async {
        if !policyHeardFromServer { await reloadNotificationPolicy() }
        guard !Task.isCancelled else { return }
        // Status feeds are silenced without a notification setting: they are never unread.
        let hasStatus = rooms.contains(where: \.isStatusFeed)
        guard policyHeardFromServer || hasStatus else { return pushRulesFailed(.unreachable) }
        guard let stored = session else { return }
        let policy = preferences.notificationPolicy ?? NotificationPolicy()
        let statusOnly = preferences.notificationPolicy == nil
        // Without a setting and without a status feed there is nothing to write: no rule read, no server access.
        if statusOnly, !hasStatus { return }
        let families: Set<PushRuleSync.Family> = statusOnly ? [.status] : Set(PushRuleSync.Family.allCases)
        let transport = ruleTransport
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: bridgeRooms)
        var bestand = PushRuleSync.Bestand()
        for _ in 0..<3 {
            do {
                bestand = try await PushRuleSync.readBestand(homeserver: stored.homeserverURL,
                                                             accessToken: stored.accessToken,
                                                             userID: stored.userID, with: transport)
            } catch {
                Self.log.error("push rules not read: \(Self.failureCode(error), privacy: .private)")
                if !Task.isCancelled { pushRulesFailed(.unreachable) }
                return
            }
            guard !Task.isCancelled else { return }
            let plan = PushRuleSync.Plan(actual: bestand.rooms, target: target, families: families)
            guard !plan.isEmpty else { break }
            pushRuleState = .applying(done: 0, total: plan.count)
            let outcome = await PushRuleSync.run(plan, homeserver: stored.homeserverURL, accessToken: stored.accessToken, with: transport, progress: { [weak self] done in
                if !Task.isCancelled { self?.pushRuleState = .applying(done: done, total: plan.count) }
            })
            guard !Task.isCancelled else { return }
            guard outcome.isClean else {
                Self.log.error("push rules open: \(outcome.notSilenced, privacy: .public) \(outcome.notRestored, privacy: .public)")
                pushRulesFailed(.incomplete(notSilenced: outcome.notSilenced, notRestored: outcome.notRestored))
                return
            }
        }
        pushRuleTarget = target
        pushRuleRetryAt = nil
        pushRuleRetryWait = Self.firstRuleRetry
        ruleFailureTold = false
        choiceAwaitsRules = false
        if pushRuleState != .notSaved { pushRuleState = .idle }

        // The global reaction rule is not a room rule and survives a reset of the room choices as long as hints stay
        // on. Written only after the room plan, so a server that refuses those is not asked twice.
        guard !Task.isCancelled else { return }
        let reactionPasst = policy.reactionsEnabled ? bestand.reactions : !bestand.reactionsVorhanden
        if !reactionPasst {
            let ok = await PushRuleSync.runReaction(enabled: policy.reactionsEnabled, homeserver: stored.homeserverURL,
                                                    accessToken: stored.accessToken, userID: stored.userID,
                                                    bestand: bestand, with: transport)
            reactionRuleFailed = !ok
            if !ok { Self.log.error("reaction push rule not saved") }
        } else {
            reactionRuleFailed = false
        }
    }

    /// Tries again by itself, later each time. Most runs start in the background, so the first miss of a series also
    /// goes to the inbox: a chat stuck the wrong way must not stay a secret of the settings page. An unreachable server
    /// alone says nothing about a chat, it only counts when the user is waiting for a choice to take hold.
    private func pushRulesFailed(_ state: PushRuleState) {
        pushRuleState = state
        pushRuleTarget = nil
        var concernsChats = choiceAwaitsRules
        if case .incomplete = state { concernsChats = true }
        if concernsChats, !ruleFailureTold {
            errorMessage = state.message
            ruleFailureTold = true
        }
        pushRuleRetryAt = .now + pushRuleRetryWait
        pushRuleRetryWait = min(pushRuleRetryWait * 2, Self.longestRuleRetry)
    }

    private func readPolicyAgain() async {
        guard policyHeardFromServer else {
            await reloadNotificationPolicy()
            return
        }
        guard let client, let content = try? await client.accountData(eventType: NotificationPolicy.eventType),
              self.client === client, !Task.isCancelled else { return }
        takeNotificationPolicy(Data(content.utf8))
    }

    /// New rooms, and rooms that turned out to be something else. One read of the server per session, later reads stay
    /// on this device, in the SDK's store. Without a saved setting no rule is touched.
    func followRoomsWithPushRules() {
        if policyReadAt.map({ .now - $0 >= Self.policyReadSpacing }) ?? true {
            policyReadAt = .now
            policyReadTask = Task { [weak self] in await self?.readPolicyAgain() }
        }
        // Hints are on by default: the one global reaction rule is checked even when the account has no saved
        // notification setting, so a fresh install hears reactions on the phone with the app closed.
        if policyHeardFromServer, !reactionRuleChecked {
            reactionRuleChecked = true
            Task { [weak self] in await self?.ensureReactionPushRule() }
        }
        guard remotePolicyTask == nil, pushRuleTask == nil else { return }
        if let pushRuleRetryAt, .now < pushRuleRetryAt { return }
        let hasStatus = rooms.contains(where: \.isStatusFeed)
        guard policyHeardFromServer || hasStatus else { return }
        let policy = preferences.notificationPolicy ?? NotificationPolicy()
        guard PushRuleSync.target(rooms: rooms, policy: policy, index: bridgeRooms) != pushRuleTarget else { return }
        applyPushRules()
    }

    // MARK: Organisation (pin/archive/mute sync via the server, snooze/schedule stay local)

    @discardableResult
    public func setFavourite(_ roomID: String, _ on: Bool) async -> Bool {
        await organise(roomID, failure: on ? "Chat konnte nicht angeheftet werden." : "Chat konnte nicht gelöst werden.") { room in
            try await room.setIsFavourite(isFavourite: on, tagOrder: nil)
            if on { try await room.setIsLowPriority(isLowPriority: false, tagOrder: nil) }
        }
    }

    @discardableResult
    public func setArchived(_ roomID: String, _ on: Bool) async -> Bool {
        await organise(roomID, failure: on ? "Chat konnte nicht archiviert werden." : "Chat konnte nicht aus dem Archiv geholt werden.") { room in
            try await room.setIsLowPriority(isLowPriority: on, tagOrder: nil)
            if on { try await room.setIsFavourite(isFavourite: false, tagOrder: nil) }
        }
    }

    @discardableResult
    public func setMuted(_ roomID: String, _ on: Bool) async -> Bool {
        let failure = on ? "Chat konnte nicht stummgeschaltet werden." : "Stummschaltung konnte nicht aufgehoben werden."
        guard let client else { errorMessage = failure; return false }
        let settings = await client.getNotificationSettings()
        do {
            if on {
                try await settings.setRoomNotificationMode(roomId: roomID, mode: .mute)
            } else {
                try await settings.restoreDefaultRoomNotificationMode(roomId: roomID)
            }
        } catch {
            Self.log.error("mute failed: \(String(describing: error), privacy: .private)")
            if session != nil { errorMessage = failure } // otherwise the sign-in form would show it
            scheduleRefresh()
            return false
        }
        if on { mutedRooms.insert(roomID) } else { mutedRooms.remove(roomID) }
        scheduleRefresh()
        return true
    }

    /// Silences one chat: here as the Matrix push rule, and for WhatsApp, Telegram and Instagram also at the service.
    ///
    /// The service side goes as the mute PDU `ChatMuteCommand.eventType`. If the bridge does not take it, nothing
    /// changes here either: a local rule would be overwritten by the next service sync and would claim a silence the
    /// service does not have.
    private func mute(_ room: RoomSummary, on: Bool, until date: Date?) async -> ChatActionOutcome {
        if let service = ChatActionCatalog.supportsMute(room.network) ? room.network.displayName : nil {
            guard let sdk = sdkRoom(room.id) else { return .failed("Der Chat ist nicht mehr geöffnet.") }
            do {
                _ = try await sdk.sendRaw(eventType: ChatMuteCommand.eventType,
                                          content: ChatMuteCommand.content(muted: on, until: date))
            } catch {
                Self.log.error("mute event failed: \(String(describing: error), privacy: .private)")
                return .failed("\(service) hat den Auftrag nicht angenommen. In Pling bleibt der Chat, wie er war.")
            }
            // The service owns the state now; a stale read must not flip the row back before its answer.
            bridgeRooms.setServiceMute(nil, for: room.id)
            muteSchedule.read(room.id)
            saveBridgeRooms()
            guard await setMuted(room.id, on) else {
                return .failed("\(service) hat den Auftrag erhalten; in Pling ließ sich die Stummschaltung nicht setzen.")
            }
            return .handedOver(on
                ? "Stummschaltung an \(service) übergeben; die Bridge bestätigt sie von hier nicht. Die Matrix-Pushregel in Pling gilt zusätzlich."
                : "Aufhebung der Stummschaltung an \(service) übergeben; die Bridge bestätigt sie von hier nicht. Die Matrix-Pushregel in Pling ist zurückgenommen.")
        }
        guard await setMuted(room.id, on) else {
            return .failed(on ? "Chat konnte nicht stummgeschaltet werden." : "Stummschaltung konnte nicht aufgehoben werden.")
        }
        return .confirmed(on ? "Stummgeschaltet – nur in Pling." : "Stummschaltung aufgehoben – nur in Pling.")
    }

    /// Remembers a service mute's end and lifts the Matrix push rule when it passes. A read after the end (app was
    /// closed) lifts it on the next refresh; a new end cancels the old task.
    private func scheduleServiceMuteExpiry(roomID: String, state: BridgeMuteState) {
        if let existing = serviceMuteExpiry[roomID], existing.end == state.mutedUntil { return }
        serviceMuteExpiry[roomID]?.task.cancel()
        let end = state.mutedUntil
        let delay = max(0, Double(end) / 1000 - Date().timeIntervalSince1970)
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.expireServiceMute(roomID: roomID, end: end)
        }
        serviceMuteExpiry[roomID] = (end, task)
    }

    private func expireServiceMute(roomID: String, end: Int64) async {
        guard let state = bridgeRooms.serviceMute(of: roomID), state.mutedUntil == end else { return }
        if state.isMuted() {
            // The service extended the mute; the next refresh schedules the new end.
            scheduleServiceMuteExpiry(roomID: roomID, state: state)
            return
        }
        serviceMuteExpiry[roomID] = nil
        if await setMuted(roomID, false) {
            bridgeRooms.setServiceMute(nil, for: roomID)
            saveBridgeRooms()
        }
        scheduleRefresh()
    }

    /// These go to the server and the list follows only after the next sync: a change that failed has to say so,
    /// from the outside it looks like nothing happened.
    @discardableResult
    private func organise(_ roomID: String, failure: String, _ change: (Room) async throws -> Void) async -> Bool {
        guard let room = sdkRoom(roomID) else { errorMessage = failure; return false }
        do {
            try await change(room)
        } catch {
            Self.log.error("organise failed: \(String(describing: error), privacy: .private)")
            if session != nil { errorMessage = failure } // otherwise the sign-in form would show it
            scheduleRefresh()
            return false
        }
        scheduleRefresh()
        return true
    }

    /// Stays on this device. Only a choice against the detection is kept, so a later correct detection is not pinned.
    public func setFollowed(_ roomID: String, _ on: Bool) {
        guard let index = rooms.firstIndex(where: { $0.id == roomID }) else { return }
        preferences.setFollowChoice(roomID, on == rooms[index].isFollowedByDetection ? nil : on)
        rooms[index].isFollowed = on
    }

    // MARK: Chat actions (docs/CHAT-AKTIONEN.md)

    #if DEBUG
    /// Lab only: hands the extension the same session the app uses, so a simulator run can prove the count-only push
    /// without an APNs token and without a real account.
    public func labCopySessionForExtension() {
        guard let stored = session else { return }
        saveExtensionSession(stored)
    }

    /// Lab only: what this device thinks about one room's mute, from the room list and from the notification settings.
    /// Never in a release build and without content.
    public func labMuteFacts(roomID: String) async -> String {
        guard let client, let room = sdkRoom(roomID) else { return "kein raum" }
        let info = try? await room.roomInfo()
        let settings = await client.getNotificationSettings()
        let mode = try? await settings.getRoomNotificationSettings(roomId: roomID,
                                                                   isEncrypted: info?.encryptionState == .encrypted,
                                                                   isOneToOne: info?.isDirect ?? false)
        return "cached=\(String(describing: info?.cachedUserDefinedNotificationMode)) mode=\(String(describing: mode?.mode)) default=\(String(describing: mode?.isDefault))"
    }

    /// Lab only: the row's unread state next to the stored read mark. No content.
    public func labReadFacts(roomID: String) -> String {
        let room = rooms.first { $0.id == roomID }
        let stamp = readWatermarks[roomID].map { Int($0.timeIntervalSince1970 * 1000) } ?? -1
        let marked = markedUnread[roomID].map { Int($0.timeIntervalSince1970 * 1000) } ?? -1
        return "unread=\(room?.unread ?? -1) server=\(room?.unreadOnServer ?? -1) ts=\(room?.timestamp.map { Int($0.timeIntervalSince1970 * 1000) } ?? -1) watermark=\(stamp) marked=\(marked)"
    }

    /// Lab only: invented rooms and bridge facts, no server and no account. The app never calls this; the lab scene
    /// "aktionen" renders the real menu and dialog over it.
    #if DEBUG
    /// Lab only: the real chat view with invented rows, without an SDK room or the network.
    public func labSeedConversation(roomID: String, summary: RoomSummary, rows: [TimelineRow]) {
        labConversationRoom = roomID
        conversation = ConversationModel(labRoomID: roomID, summary: summary, rows: rows)
    }
    #endif

    /// `raumlisteVollstaendig: false` is the start before the first room list: the state is ready, the rooms are not.
    public func labSeed(rooms seeded: [RoomSummary], bridge: [String: BridgeRoomInfo] = [:],
                        raumlisteVollstaendig: Bool = true) {
        for (id, info) in bridge { bridgeRooms.set(info, for: id) }
        show(seeded)
        state = .ready
        if raumlisteVollstaendig, !ersteRaumlisteDa { ersteRaumlisteDa = true }
    }

    /// Lab only: invented bridge logins, so the rail and the service row can be inspected with two accounts of one
    /// service. Never called by the app; a release build has no way to invent a login.
    public func labSeedLogins(_ logins: [String: [BridgeLogin]]) {
        for network in logins.keys { markBridgeConnected(Network(rawValue: network) ?? .matrix) }
        takeBridgeLogins(logins)
    }

    /// Lab only: one round of invented bridge answers through the app's own refresh, so the bridge state becomes
    /// known as after a real start. A network missing here gives no answer; an empty list is a removed bridge.
    public func labBridgeAntworten(_ antworten: [String: [BridgeLogin]]) async {
        bridgeLoginAnswer = { bridge in antworten[bridge.network.rawValue].map { .success($0) } }
        await refreshBridgeAvailability()
    }

    /// Lab only: a running silence as if it had come from the account, without a server or a write.
    public func labSeedSilence(_ network: Network, until date: Date?) {
        var policy = preferences.notificationPolicy ?? NotificationPolicy()
        policy.mute(network, until: date)
        preferences.notificationPolicy = policy
    }

    /// Lab only: the whole app silenced, without a server or a write.
    public func labSeedAppSilence(until date: Date?) {
        var policy = preferences.notificationPolicy ?? NotificationPolicy()
        policy.muteEverything(until: date)
        preferences.notificationPolicy = policy
    }

    /// Lab only: marks invented story events as seen, so a feed can be opened with a partial unseen tail. No release
    /// build has a way to set a read state from outside.
    /// Lab only: how many story events count as seen, to explain a start decision without content.
    public var labStatusSeenCount: Int { statusSeen.count }

    /// Lab only: drops every remembered story event, so a lab seed is the only state a run starts from. A deleted
    /// lab home alone does not clear the preferences daemon's in-memory copy.
    public func labResetStatusSeen() {
        statusSeen = []
        statusEventIDs = [:]
        statusPreviews = [:]
        defaults.removeObject(forKey: Self.statusSeenKey)
    }

    public func labSeedStatusSeen(eventIDs: [String]) {
        guard !eventIDs.isEmpty else { return }
        statusSeen.formUnion(eventIDs)
        defaults.set(Array(statusSeen), forKey: Self.statusSeenKey)
    }

    /// Lab only: an invented name override, as if it had been read from the account. No store, no network.
    public func labSeedLoginNames(_ names: [String: String]) {
        loginNames = names
        applyLoginNames()
    }
    #endif

    /// How long an action waits for the bridge's confirmation and how often it looks. Tests shorten both.
    @ObservationIgnored var chatActionWait = Duration.seconds(8)
    @ObservationIgnored var chatActionPoll = Duration.milliseconds(400)
    /// One run per action and room at a time, so a double tap does not send twice.
    @ObservationIgnored private var actionsInFlight: Set<String> = []
    /// A delete order that went to the bridge, with the moment it was sent. A second order waits for the cooldown:
    /// the service may have failed, and then the user must be able to try again without a restart.
    @ObservationIgnored private var deleteOrders: [String: ContinuousClock.Instant] = [:]
    /// How long a second delete waits for the first one. Tests shorten it.
    @ObservationIgnored var deleteOrderCooldown = Duration.seconds(60)

    /// Pure, so the wait is testable without a Matrix room.
    static func maySendDelete(last: ContinuousClock.Instant?, now: ContinuousClock.Instant, cooldown: Duration) -> Bool {
        guard let last else { return true }
        return now - last >= cooldown
    }

    public func chatActionFacts(_ roomID: String) -> ChatActionFacts? {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return nil }
        return ChatActionFacts(network: room.network, isDirect: room.isDirect, isGroup: room.isGroup,
                               isStatusFeed: room.isStatusFeed, isFollowed: room.isFollowed,
                               isInvite: room.isInvite, isFavourite: room.isFavourite,
                               isMuted: room.isMuted, isArchived: room.isArchived,
                               bridge: bridgeRooms.info(of: roomID))
    }

    public func chatActionCapability(_ action: ChatAction, in roomID: String) -> ChatActionCapability? {
        chatActionFacts(roomID).map { ChatActionCatalog.capability(action, in: $0) }
    }

    /// Only what this room's service or the app really does; nothing that would fail.
    public func chatActions(for roomID: String) -> [ChatActionCapability] {
        chatActionFacts(roomID).map { ChatActionCatalog.capabilities(for: $0) } ?? []
    }

    /// A destructive action waits for the dialog, which names service and chat; the others run at once.
    public func requestChatAction(_ action: ChatAction, on roomID: String) {
        guard let room = rooms.first(where: { $0.id == roomID }),
              let capability = chatActionCapability(action, in: roomID), capability.isAvailable else { return }
        guard action.isDestructive else {
            Task { [weak self] in await self?.runChatAction(action, on: roomID) }
            return
        }
        pendingChatAction = PendingChatAction(roomID: roomID, action: action, roomName: room.name, network: room.network)
    }

    public func cancelPendingChatAction() { pendingChatAction = nil }

    /// The dialog was dismissed; only the stored choice goes. The confirmation carries its own copy of the action.
    public func dismissPendingChatAction() { pendingChatAction = nil }

    /// The button's way: it carries the action from the dialog, because dismissing already cleared the stored one.
    public func confirmChatAction(_ pending: PendingChatAction) async {
        if pendingChatAction?.id == pending.id { pendingChatAction = nil }
        await runChatAction(pending.action, on: pending.roomID)
    }

    /// Programmatic path (tests, later the assistant); the dialog uses `confirmChatAction(_:)`.
    public func confirmPendingChatAction() async {
        guard let pending = pendingChatAction else { return }
        await confirmChatAction(pending)
    }

    private func runChatAction(_ action: ChatAction, on roomID: String) async {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return }
        let key = roomID + "#" + action.rawValue
        guard !actionsInFlight.contains(key) else { return }
        actionsInFlight.insert(key)
        defer { actionsInFlight.remove(key) }
        let outcome = await performChatAction(action, room)
        chatActionNotice = switch outcome {
        case .confirmed(let text): ChatActionNotice(title: action.title, text: text, isError: false)
        case .handedOver(let text): ChatActionNotice(title: action.title, text: text, isError: false)
        case .failed(let text): ChatActionNotice(title: action.title, text: text, isError: true)
        }
    }

    private func performChatAction(_ action: ChatAction, _ room: RoomSummary) async -> ChatActionOutcome {
        switch action {
        case .markRead:
            let sent = await markRead(room.id)
            return sent ? .confirmed("Als gelesen markiert. Der Dienst erhält die Lesebestätigung.")
                        : .handedOver("Der Chat gilt in Pling als gelesen. Die Lesebestätigung an den Dienst wurde nicht gesendet.")

        case .markUnread:
            return await markUnread(room.id) ? .confirmed("Als ungelesen markiert – auf allen deinen Geräten.")
                                              : .failed("Der Chat konnte nicht als ungelesen markiert werden.")

        case .pin:
            return await setFavourite(room.id, true) ? .confirmed("Angeheftet – nur in Pling.")
                                                      : .failed("Chat konnte nicht angeheftet werden.")
        case .unpin:
            return await setFavourite(room.id, false) ? .confirmed("Gelöst – nur in Pling.")
                                                       : .failed("Chat konnte nicht gelöst werden.")
        case .archive:
            return await setArchived(room.id, true) ? .confirmed("Archiviert – nur in Pling.")
                                                     : .failed("Chat konnte nicht archiviert werden.")
        case .unarchive:
            return await setArchived(room.id, false) ? .confirmed("Aus dem Archiv geholt – nur in Pling.")
                                                      : .failed("Chat konnte nicht aus dem Archiv geholt werden.")
        case .mute:
            return await mute(room, on: true, until: nil)
        case .unmute:
            return await mute(room, on: false, until: nil)

        case .leave, .unfollow:
            guard sdkRoom(room.id) != nil else { return .failed("Der Chat ist nicht mehr geöffnet.") }
            // Leave and forget (#84): a left room the SDK still holds came back after a sync or restart whenever the
            // sender read failed, and other devices kept it as a left room.
            guard await forgetRemovedRoom(room.id) == .removed else {
                return .failed("Der Chat konnte nicht verlassen werden. Der Verlauf bleibt erhalten; ein neuer Versuch ist möglich.")
            }
            show(rooms.filter { $0.id != room.id })
            if room.network == .matrix {
                return .confirmed(action == .unfollow ? "Broadcast verlassen und aus Pling vergessen."
                                                      : "Raum verlassen und aus Pling vergessen.")
            }
            // The bridge's refusal is invisible after the leave; a group it joins again gets a note (applyRemovals).
            var left = LeftByUser.load(from: defaults)
            left.recordLeave(room.id, network: room.network, isGroup: room.isGroup || room.isStatusFeed)
            left.save(to: defaults)
            let done = action == .unfollow ? "Broadcast entfolgt" : "Gruppe verlassen"
            return .handedOver("\(done) und aus Pling vergessen. Die Bridge gibt es an \(room.network.displayName) weiter; lehnt der Dienst ab, kommt der Chat mit einem Hinweis zurück.")

        case .block, .unblock:
            let block = action == .block
            guard let sdk = sdkRoom(room.id) else { return .failed("Der Chat ist nicht mehr geöffnet.") }
            do {
                _ = try await sdk.sendRaw(eventType: "com.beeper.block_user",
                                          content: #"{"block":\#(block)}"#)
            } catch {
                Self.log.error("block event failed: \(String(describing: error), privacy: .private)")
                return .failed("Die Bridge hat den Auftrag nicht angenommen.")
            }
            let confirmed = await awaitRoomState(room.id) { $0.info?.userBlocked == block }
            guard confirmed else {
                return .handedOver("Der Auftrag liegt bei der Bridge. Sie hat ihn noch nicht bestätigt; der Kontakt gilt erst als \(block ? "blockiert" : "entblockt"), wenn die Bridge es meldet.")
            }
            return .confirmed(block ? "Kontakt blockiert; die Bridge hat es bestätigt."
                                    : "Kontakt entblockt; die Bridge hat es bestätigt.")

        case .deleteChat:
            if room.network == .matrix {
                guard let sdk = sdkRoom(room.id) else { return .failed("Der Chat ist nicht mehr geöffnet.") }
                do {
                    try await sdk.leave()
                    try await sdk.forget()
                } catch {
                    Self.log.error("matrix delete failed: \(String(describing: error), privacy: .private)")
                    return .failed("Der Chat konnte nicht gelöscht werden.")
                }
                if selectedRoomID == room.id { selectRoom(id: nil) }
                scheduleRefresh()
                return .confirmed("Chat verlassen und vergessen.")
            }
            guard let sdk = sdkRoom(room.id) else { return .failed("Der Chat ist nicht mehr geöffnet.") }
            let sentAt = ContinuousClock.now
            guard Self.maySendDelete(last: deleteOrders[room.id], now: sentAt, cooldown: deleteOrderCooldown) else {
                return .handedOver("Der Löschauftrag liegt bereits bei der Bridge und ist noch nicht bestätigt. Ein zweiter Auftrag folgt erst nach einer Weile.")
            }
            do {
                _ = try await sdk.sendRaw(eventType: "com.beeper.delete_chat", content: #"{"delete_for_everyone":false}"#)
            } catch {
                Self.log.error("delete event failed: \(String(describing: error), privacy: .private)")
                return .failed("Die Bridge hat den Auftrag nicht angenommen.")
            }
            deleteOrders[room.id] = sentAt
            let gone = await awaitRoomState(room.id) { !$0.isMember }
            if gone {
                deleteOrders[room.id] = nil
                if selectedRoomID == room.id { selectRoom(id: nil) }
                scheduleRefresh()
                return .confirmed("Chat beim Dienst gelöscht; die Bridge hat den Raum entfernt.")
            }
            return .handedOver("Der Auftrag liegt bei der Bridge. Der Raum ist noch nicht entfernt; der Chat gilt erst als gelöscht, wenn die Bridge es meldet. Ein neuer Versuch ist nach kurzer Wartezeit möglich.")

        case .removeChat:
            guard await forgetRemovedRoom(room.id) == .removed else {
                return .failed("Der Chat konnte nicht entfernt werden. Der Verlauf bleibt erhalten; ein neuer Versuch ist möglich.")
            }
            var left = LeftByUser.load(from: defaults)
            left.recordLeave(room.id, network: room.network, isGroup: room.isGroup)
            left.save(to: defaults)
            return .confirmed("Chat verlassen und aus Pling vergessen.")
        }
    }

    /// Reads one room's bridge state until it matches, which is the confirmation the bridge writes after the
    /// service answered. Polls only; writes nothing, so it causes no receipt. Internal for the confirmation tests.
    func awaitRoomState(_ roomID: String, _ isDone: (BridgeStateFetch.Answer) -> Bool) async -> Bool {
        guard let stored = session else { return false }
        let transport = bridgeFetchTransport ?? { try await Self.http.data(for: $0) }
        // Counted attempts, not a wall clock: a slow poll must not cut short the bridge's answer after one look.
        let attempts = max(1, Int(chatActionWait / chatActionPoll))
        for _ in 0..<attempts {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: chatActionPoll)
            guard let answer = try? await BridgeStateFetch.fetch(homeserver: stored.homeserverURL, roomID: roomID,
                                                                 accessToken: stored.accessToken, with: transport) else { continue }
            if !answer.isMember { return isDone(answer) }
            if let info = answer.info {
                bridgeRooms.set(info, for: roomID)
                saveBridgeRooms()
                scheduleRefresh()
            }
            if isDone(answer) { return true }
        }
        return false
    }

    /// Sets the account's unread flag for a chat. The contact receives no receipt; the other devices of the account
    /// show the chat as unread again. The local watermark is dropped, or it would keep the badge at zero here.
    @discardableResult
    public func markUnread(_ roomID: String) async -> Bool {
        guard let room = sdkRoom(roomID) else { return false }
        do {
            try await room.setUnreadFlag(newValue: true)
        } catch {
            Self.log.error("mark unread failed: \(String(describing: error), privacy: .private)")
            scheduleRefresh()
            return false
        }
        markedUnread[roomID] = Date()
        defaults.set(try? JSONEncoder().encode(markedUnread), forKey: Self.markedUnreadKey)
        geleseneVorschau[roomID] = nil
        if readWatermarks.removeValue(forKey: roomID) != nil {
            Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
        }
        settingsSync?.localChangedSoon()
        scheduleRefresh()
        return true
    }

    /// What the other devices should know about this chat's read state: read up to `at`, or marked unread. Room IDs
    /// and times only, never a message.
    func readMarkValues() -> [String: (kind: String, at: Date)] {
        var marks: [String: (kind: String, at: Date)] = [:]
        for (roomID, at) in readWatermarks { marks[roomID] = ("read", at) }
        for (roomID, at) in markedUnread where at > (readWatermarks[roomID] ?? .distantPast) {
            marks[roomID] = ("unread", at)
        }
        return marks
    }

    /// Applies another device's read mark. No receipt goes out: the user already read the chat there, only this
    /// device's row follows.
    func applyReadMark(roomID: String, kind: String, at: Date) {
        // SettingsSync has already merged by revision. A read carries the message time,
        // an unread the action time. They are comparable only within the same kind.
        var changed = false
        if kind == "read" {
            if (readWatermarks[roomID] ?? .distantPast) < at {
                readWatermarks[roomID] = at
                geleseneVorschau[roomID] = nil
                Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
                changed = true
            }
            if markedUnread.removeValue(forKey: roomID) != nil {
                defaults.set(try? JSONEncoder().encode(markedUnread), forKey: Self.markedUnreadKey)
                changed = true
            }
        } else {
            if (markedUnread[roomID] ?? .distantPast) < at {
                markedUnread[roomID] = at
                defaults.set(try? JSONEncoder().encode(markedUnread), forKey: Self.markedUnreadKey)
                changed = true
            }
            geleseneVorschau[roomID] = nil
            if readWatermarks.removeValue(forKey: roomID) != nil {
                Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
                changed = true
            }
        }
        guard changed else { return }
        defer { scheduleRefresh() }
        if kind == "read" {
            // A delayed mark from another device cannot dismiss a newer message or reaction.
            if let index = rooms.firstIndex(where: { $0.id == roomID }) {
                let row = rooms[index]
                if row.lesestandZeit != nil, !RoomUnread.countsAsRead(row, watermark: at,
                    neuesteAktivitaet: letzteReaktionen[roomID]?.date) { return }
                if clearBadgeInRow(index) { badgeChanged() }
            }
            onRoomRead?(roomID)
        }
    }

    /// Keeps the read marks bounded: only rooms still in the list or marks from the last 90 days, at most the newest
    /// 300. Without this the account-data document would grow with every room ever read.
    private func pruneReadMarks() {
        let roomIDs = Set(rooms.map(\.id))
        let cutoff = Date().addingTimeInterval(-90 * 24 * 3600)
        var changed = false
        func prune(_ marks: inout [String: Date]) {
            let filtered = marks.filter { roomIDs.contains($0.key) || $0.value > cutoff }
            var next = filtered
            if next.count > Geraetesync.maxReadMarks {
                next = Dictionary(uniqueKeysWithValues: next.sorted { $0.value > $1.value }
                    .prefix(Geraetesync.maxReadMarks).map { ($0.key, $0.value) })
            }
            if next != marks {
                marks = next
                changed = true
            }
        }
        prune(&readWatermarks)
        geleseneVorschau = geleseneVorschau.filter { readWatermarks[$0.key] != nil }
        prune(&markedUnread)
        guard changed else { return }
        Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
        defaults.set(try? JSONEncoder().encode(markedUnread), forKey: Self.markedUnreadKey)
    }

    /// A read mark from the account: the row shows the chat as read at once, so the badge the host writes next is the
    /// new one and not the number from before the mark.
    private func clearBadgeInRow(_ index: Int) -> Bool {
        var row = rooms[index]
        guard row.unread > 0 || row.unreadMessages > 0 || row.mentions > 0 ||
                row.unreadOnServer > 0 || row.isMarkedUnread else { return false }
        row.unread = 0
        row.unreadMessages = 0
        row.mentions = 0
        row.unreadOnServer = 0
        row.isMarkedUnread = false
        rooms[index] = row
        return true
    }

    /// Sends the receipt of `ReadReceiptRule`.
    @discardableResult
    public func markRead(_ roomID: String) async -> Bool {
        await markRead(roomID, because: .markedRead)
    }

    @discardableResult
    private func markRead(_ roomID: String, because trigger: ReadReceiptTrigger) async -> Bool {
        let summary = rooms.first { $0.id == roomID }
        return await markRead(roomID, receipt: ReadReceiptRule.type(for: summary?.network, followed: summary?.isFollowed ?? false), counted: trigger)
    }

    @discardableResult
    private func markRead(_ roomID: String, receipt: ReceiptType, counted trigger: ReadReceiptTrigger? = nil) async -> Bool {
        guard let room = sdkRoom(roomID) else {
            #if DEBUG
            // Lab only: the real swipe and menu act on invented rooms, exactly through this path.
            if labReadWithoutSession {
                markRoomReadLocally(roomID, keepInList: true)
                raumMitteilungen?.entfernen(raum: roomID)
                return true
            }
            #endif
            return false
        }
        let quittiert = await completeReadReceipt(roomID: roomID, room: room,
                                                  accepted: (try? await room.markAsRead(receiptType: receipt)) != nil,
                                                  type: receipt)
        // Only a receipt the server took may clear the badge here. Otherwise the chat would vanish without a way to
        // try again, and the contact never saw it.
        guard quittiert else {
            scheduleRefresh()
            return false
        }
        markRoomReadLocally(roomID, keepInList: true)
        // The chat is read: its delivered notifications belong away, also the one the user just acted on.
        raumMitteilungen?.entfernen(raum: roomID)
        if receipt == .read, let trigger { ReadReceiptCounter.shared.record(trigger) }
        try? await room.setUnreadFlag(newValue: false)
        scheduleRefresh()
        return true
    }

    /// The one receipt path for a single chat and for the batch: the SDK's receipt, then the hand-written fallback on
    /// the newest event for channels/state-heavy rooms, then the fully-read marker. Both actions use exactly this.
    private func completeReadReceipt(roomID: String, room: Room, accepted: Bool, type: ReceiptType) async -> Bool {
        var quittiert = accepted
        if let timeline = try? await room.timeline(), let eventID = await timeline.latestEventId() {
            if !quittiert { quittiert = await sendReceiptFallback(roomID: roomID, eventID: eventID, type: type) }
            try? await room.markAsFullyReadUnchecked(eventId: eventID)
        }
        let summary = rooms.first { $0.id == roomID }
        let reaktionID = summary.flatMap(aktuelleReaktion(fuer:))?.eventID
        if quittiert, ReaktionsLesestand.brauchtServerQuittung(summary: summary, reaktionEventID: reaktionID) {
            await quittiereServerStandNach(roomID: roomID, bekannteNachrichten: [], alleErlaubt: true)
        }
        return ReadReceiptDecision.accepted(sdk: accepted, fallback: quittiert)
    }

    /// The SDK's room receipt when it cannot reach a room whose newest event is not a plain message. Numbers and ids
    /// only; the server answers with `{}`.
    private func sendReceiptFallback(roomID: String, eventID: String, type: ReceiptType) async -> Bool {
        let status = await sendReceiptFallbackStatus(roomID: roomID, eventID: eventID, type: type)
        return status.map { (200..<300).contains($0) } ?? false
    }

    /// The server's status for the hand-written receipt, nil when it did not answer.
    func sendReceiptFallbackStatus(roomID: String, eventID: String, type: ReceiptType) async -> Int? {
        guard let stored = session else { return nil }
        let base = stored.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let art = type == .readPrivate ? "m.read.private" : "m.read"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~!:$"))
        guard let raum = roomID.addingPercentEncoding(withAllowedCharacters: allowed),
              let event = eventID.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(raum)/receipt/\(art)/\(event)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(stored.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let transport = quittungsServerTransport ?? { try await Self.http.data(for: $0) }
        guard let (_, response) = try? await transport(request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    /// Which chats a batch "Alle als gelesen" takes: a badge, and neither muted nor archived. A snoozed chat is
    /// already quiet and reads as read; it stays out as well.
    public var badgeChats: [RoomSummary] {
        rooms.filter { BadgeRule.counts($0, profile: preferences.activeProfile?.networks,
                                        snoozed: { preferences.isSnoozed($0) }) }
    }

    /// Chats that are read: the host uses this after a launch to remove notifications that arrived while the app was
    /// closed and were read elsewhere in the meantime.
    public var readRoomIDs: Set<String> {
        Set(rooms.filter { $0.unread == 0 && !$0.isInvite }.map(\.id))
    }

    /// The receipts a batch would send, one line per service that shows them to contacts.
    public var readReceiptServices: [Network] {
        Array(Set(badgeChats.map(\.network))).sorted { $0.displayName < $1.displayName }
    }

    /// Marks every chat with a badge as read and says what the server did not take. A partial failure stays visible
    /// instead of passing for success.
    @discardableResult
    public func markEveryBadgeRead() async -> (read: Int, failed: Int) {
        var read = 0, failed = 0
        for room in badgeChats {
            let receipt = ReadReceiptRule.type(for: room.network, followed: room.isFollowed)
            let sdk = sdkRoom(room.id)
            let sent: Bool
            if let sdk {
                sent = await completeReadReceipt(roomID: room.id, room: sdk,
                                                 accepted: (try? await sdk.markAsRead(receiptType: receipt)) != nil,
                                                 type: receipt)
            } else {
                #if DEBUG
                // Lab only: the real batch path on invented rooms.
                sent = labReadWithoutSession
                #else
                sent = false
                #endif
            }
            // A failed receipt leaves the badge and the chat where they are: the user can try again.
            guard sent else {
                failed += 1
                continue
            }
            markRoomReadLocally(room.id)
            raumMitteilungen?.entfernen(raum: room.id)
            if receipt == .read { ReadReceiptCounter.shared.record(.markedAllRead) }
            if let sdk { try? await sdk.setUnreadFlag(newValue: false) }
            read += 1
        }
        scheduleRefresh()
        return (read, failed)
    }

    // MARK: Pause (this device)

    /// No notification until `date`; chats, badges and read state stay as they are. The same check as mute,
    /// archive and snooze, so nothing shows twice.
    public func pauseNotifications(until date: Date) {
        preferences.pauseNotifications(until: date)
        #if os(iOS)
        extensionSpiegel.savePause(until: date) // the notification extension reads it from the keychain
        #endif
    }

    public func resumeNotifications() {
        preferences.resumeNotifications()
        #if os(iOS)
        extensionSpiegel.savePause(until: nil)
        #endif
    }

    /// Clears the badge immediately and remembers the newest seen message, so a bridge
    /// re-sync cannot resurrect an already read chat. `keepInList` leaves the row in a restricted list until the
    /// user changes the list: reading a chat from "Ungelesen" must not drop the user into an empty list.
    func markRoomReadLocally(_ roomID: String, keepInList: Bool = false) {
        var geaendert = false
        if markedUnread.removeValue(forKey: roomID) != nil {
            defaults.set(try? JSONEncoder().encode(markedUnread), forKey: Self.markedUnreadKey)
            geaendert = true
        }
        geleseneVorschau[roomID] = nil
        if let index = rooms.firstIndex(where: { $0.id == roomID }) {
            // A watermark needs the time of the newest message. Without one it would have to guess, and a guess
            // hides every later thread or reaction event as well: such a room is left alone.
            if let basis = rooms[index].lesestandZeit {
                geleseneVorschau[roomID] = rooms[index].lastEventID
                let reaktionZeit = aktuelleReaktion(fuer: rooms[index])?.date
                let kandidat = reaktionZeit.map { max(basis, $0) } ?? basis
                // Never move a persisted watermark backwards (e.g. after restart before `LastMessageLookUp` restores
                // a reaction timestamp newer than `timestamp`).
                let stempel = readWatermarks[roomID].map { max($0, kandidat) } ?? kandidat
                if readWatermarks[roomID] != stempel {
                    readWatermarks[roomID] = stempel
                    geaendert = true
                }
            } else if readWatermarks.removeValue(forKey: roomID) != nil {
                geaendert = true
            }
            if clearBadgeInRow(index) { geaendert = true }
        } else if readWatermarks.removeValue(forKey: roomID) != nil {
            // The room is not in the list yet: nothing proves a time, so no watermark is invented.
            geaendert = true
        }
        if keepInList { holdRoomInList(roomID) }
        guard geaendert else { return } // a chat visited again does not redraw the inbox
        // Persisting the watermark is bookkeeping, not part of opening a chat: writing it on the main thread
        // held the first open of a chat for hundreds of milliseconds on the simulator.
        Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
        updateBadgeState()
        settingsSync?.localChangedSoon()
        onUnreadChange?()
        onRoomRead?(roomID)
    }

    /// The one way to read a chat without telling the service (Siri, shortcuts, any later receipt-free path such as a
    /// notification action). The chat is read on this device as in the list, and the account's server hears a
    /// private receipt `m.read.private`: it clears the server's notification count and reaches the user's other
    /// devices through sync, so Mac and iPhone count 0 alike (user finding 8.11.2026). Nobody else sees it: the
    /// spec forbids sending it to any other user, Tuwunel 1.9.4 hands only `m.read` to appservices
    /// (`readreceipt_update` → `send_edu_room_appservices`), and mautrix-go bridgev2 forwards only
    /// `ReceiptTypeRead` (`handleMatrixReceipts`). No `m.read`, no `m.fully_read`, no `/read_markers`.
    ///
    /// `ereignis` is what was read, fixed by the caller (Review L2): Siri's newest read-out message, or nil for "the
    /// server's newest message now". Whether something newer came since is asked of the server (`serverStand`,
    /// Review W4 M1): on the iPhone in the background the sync is stopped and Siri reads through its own
    /// `/messages`, so the local timeline still ends at an older message. A foreign message after `ereignis` →
    /// `false`, nothing is marked, and the chat stays unread on every device (lab 8.11.2026, `siri-danach-a`).
    ///
    /// The look-up waits at most `frist` (Review W4 M3: Siri passes what is left of its 8.5 s step). Without an answer
    /// in time the chat is read here and the receipt is noted; the server is asked again before it goes out. The
    /// receipt itself never holds the caller: it leaves in `starteQuittungslauf`, inside the client borrow and an iOS
    /// background window (Review L1). The note is bound to the account (Review W4 M2): a sign-out while the look-up
    /// runs writes nothing back, and another account never sends it.
    @discardableResult
    func markiereStillGelesen(_ roomID: String, bis ereignis: String?, frist: Duration? = nil) async -> Bool {
        guard let konto = session?.userID, rooms.contains(where: { $0.id == roomID }) else { return false }
        let generation = kontoGeneration
        let stand = await serverStand(roomID, gelesen: ereignis, frist: frist ?? stillesLesenFrist)
        guard generation == kontoGeneration, session?.userID == konto, rooms.contains(where: { $0.id == roomID }) else {
            Self.log.info("silent read: account or chat gone meanwhile, nothing written")
            return false
        }
        let ziel: String?
        switch stand {
        case .neuer:
            Self.log.info("silent read: newer message since the read-out, the chat stays unread")
            return false
        case .neuestes(let neuestes): ziel = ereignis ?? neuestes
        // No answer in time: `ereignis` is checked again before it goes out. The shortcut read nothing, so without
        // the server there is no event it may name; this device and the read mark carry it then.
        case .unbekannt: ziel = ereignis
        case .verweigert: ziel = nil
        }
        markRoomReadLocally(roomID, keepInList: true)
        raumMitteilungen?.entfernen(raum: roomID)
        if let ziel {
            notiereQuittung(raum: roomID, ereignis: ziel, seit: Date())
            starteQuittungslauf()
        } else {
            Self.log.info("silent read: no event to confirm, only this device and the read mark know it")
        }
        return true
    }

    /// Asks the server for the room's newest messages once per reported count and newest message (`GhostLesestand`).
    /// The answer is kept in `ghostStaende`; one that changes the row's count schedules a refresh, bundled with the
    /// others (`planeGhostNeuaufbau`). When an own ghost wrote the newest message, a private receipt on exactly that
    /// event is noted and sent the way the silent read sends one: the server is asked again first, and a foreign
    /// message since drops it (Tuwunel clears the whole room count on any receipt). So the server count, the push
    /// badge and every other device reach the same number.
    ///
    /// Ceiling (review N1): between that second look and the receipt lies one network round. A foreign message that
    /// arrives exactly then is cleared at the server with it, on every device. The receipt itself never names a later
    /// event than the ghost's. Upgrade path: send only once the ghost is some seconds old.
    @discardableResult
    func pruefeGhostLesestand(_ roomID: String, gemeldet: Int, zeit: Date?, ghosts: Set<String>) -> Task<Void, Never>? {
        guard let stored = session else { return nil }
        guard ghostPruefungen.insert(roomID).inserted else {
            // The row changed while its look-up runs: that answer may no longer fit, so a refresh follows it and asks
            // again if needed (review R2-N1).
            ghostNachpruefen.insert(roomID)
            return nil
        }
        let generation = kontoGeneration
        let transport = quittungsServerTransport ?? { try await Self.http.data(for: $0) }
        let wiederholungen = ghostWiederholungen
        return Task { [weak self] in
            guard let self else { return }
            await self.ghostPlatz()
            defer { self.ghostPlatzFrei() }
            var seite: LastMessagePage?
            // A failure is tried again, a bounded number of times; a final refusal (left, removed) is not.
            for pause in [Duration.zero] + wiederholungen {
                if pause > .zero { try? await Task.sleep(for: pause) }
                guard generation == self.kontoGeneration else { break }
                do {
                    seite = try await LastMessageEvents.fetch(homeserver: stored.homeserverURL, roomID: roomID,
                                                              accessToken: stored.accessToken, from: nil,
                                                              pageSize: min(gemeldet + 1, 50), with: transport)
                    break
                } catch LastMessageEvents.Failure.status(let status) where Self.endgueltig(status) {
                    break
                } catch {
                    continue
                }
            }
            guard generation == self.kontoGeneration, self.session?.userID == stored.userID else { return }
            self.ghostPruefungen.remove(roomID)
            let auswertung = seite.flatMap {
                GhostLesestand.auswerten($0.events, gemeldet: gemeldet, eigeneKennung: stored.userID, eigeneGhosts: ghosts)
            }
            // No answer after the retries: the raw count stays until the count or the newest message changes.
            let stand = GhostLesestand.Stand(gemeldet: gemeldet, zeit: zeit, fremde: auswertung?.fremde ?? gemeldet)
            self.ghostStaende[roomID] = stand
            if let ereignis = auswertung?.ghostEreignis {
                self.notiereQuittung(raum: roomID, ereignis: ereignis, seit: Date())
                self.starteQuittungslauf()
            }
            // The ghost path showed zero already, and an answer of the reported count changes nothing: no refresh,
            // unless the row changed meanwhile.
            let nachpruefen = self.ghostNachpruefen.remove(roomID) != nil
            if nachpruefen || (auswertung?.ghostEreignis == nil && stand.fremde < gemeldet) { self.planeGhostNeuaufbau() }
        }
    }

    /// The own-ghost rules on one row: the newest message is the user's own line ("Du: …", issue #82) whatever the
    /// counts say, and `GhostLesestand` lowers the counts, carries a known answer on or asks the server.
    private func wendeGhostRegelAn(_ summary: inout RoomSummary, ghosts: Set<String>) {
        summary.erkenneEigenenGhost(ghosts)
        switch GhostLesestand.anwenden(to: &summary, eigeneGhosts: ghosts, stand: ghostStaende[summary.id]) {
        case .keine: break
        case .noetig(let gemeldet):
            pruefeGhostLesestand(summary.id, gemeldet: gemeldet, zeit: summary.timestamp, ghosts: ghosts)
        case .fortgeschrieben(let stand):
            ghostStaende[summary.id] = stand
        case .verworfen:
            ghostStaende[summary.id] = nil
        }
    }

    /// Waits for one of `ghostGleichzeitig` places, then for this look-up's turn in the stagger.
    private func ghostPlatz() async {
        if ghostLaufend < Self.ghostGleichzeitig {
            ghostLaufend += 1
        } else {
            await withCheckedContinuation { ghostWartende.append($0) } // the place is handed over in `ghostPlatzFrei`
        }
        ghostHoechstGleichzeitig = max(ghostHoechstGleichzeitig, ghostLaufend)
        let jetzt = ContinuousClock.now
        let start = max(jetzt, ghostNaechsterStart ?? jetzt)
        ghostNaechsterStart = start + ghostStaffel
        if start > jetzt { try? await Task.sleep(until: start, clock: .continuous) }
    }

    private func ghostPlatzFrei() {
        if ghostWartende.isEmpty { ghostLaufend -= 1 } else { ghostWartende.removeFirst().resume() }
    }

    /// One refresh for every answer that arrives within `ghostEntprellung`, instead of one per answer.
    private func planeGhostNeuaufbau() {
        guard ghostNeuaufbau == nil else { return }
        let pause = ghostEntprellung
        ghostNeuaufbau = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard let self else { return }
            self.ghostNeuaufbau = nil
            if !self.sdkRooms.isEmpty { self.scheduleRefresh() }
        }
    }

    /// Waits for a bundled refresh on its way (tests): true when one was planned.
    func ghostNeuaufbauAbwarten() async -> Bool {
        guard let lauf = ghostNeuaufbau else { return false }
        await lauf.value
        return true
    }

    /// What the server says about a silent read: the newest message (nil: none), a foreign message newer than the
    /// read one, no answer in time, or the room refused (left, removed).
    enum Serverstand: Equatable, Sendable { case neuestes(String?), neuer, unbekannt, verweigert }

    /// The newest messages of the room straight from the server (`/messages?dir=b`, the same message filter Siri
    /// reads with), never the local timeline and never through the SDK's pagination, which would fill the event cache.
    /// An own message after the read one does not count as new (Review W4 N3): nothing foreign is unheard. Ceiling:
    /// only message events count, as in `LastMessageEvents`; a call invite after the read-out would not, and the
    /// first `standSeite` events decide (more own messages than that → "newer", the safe side).
    func serverStand(_ roomID: String, gelesen: String?, frist: Duration) async -> Serverstand {
        guard let stored = session, frist > .zero else { return .unbekannt }
        let transport = quittungsServerTransport ?? { try await Self.http.data(for: $0) }
        let seite = Self.standSeite
        let ghosts = eigeneGhosts
        let ergebnis: Serverstand? = await Self.first(within: frist) {
            do {
                let page = try await LastMessageEvents.fetch(homeserver: stored.homeserverURL, roomID: roomID,
                                                             accessToken: stored.accessToken, from: nil,
                                                             pageSize: seite, with: transport)
                return Self.stand(page.events, gelesen: gelesen, eigen: stored.userID, ghosts: ghosts)
            } catch LastMessageEvents.Failure.status(let status) where Self.endgueltig(status) {
                return .verweigert
            } catch {
                return .unbekannt
            }
        }
        return ergebnis ?? .unbekannt
    }

    private static let standSeite = 10

    /// A page the filter left empty (only edits or deletions, say) proves nothing about a newer message: unknown, so
    /// the chat is read here and noted, but no receipt goes out on it (Nachreview A N3).
    /// A message of the user's own bridge ghost (`Eigenschaft`) is the user's own here too: nothing foreign.
    nonisolated static func stand(_ events: [LastMessagePage.Event], gelesen: String?, eigen: String,
                                  ghosts: Set<String> = []) -> Serverstand {
        guard !events.isEmpty else { return .unbekannt }
        guard let gelesen else { return .neuestes(events.first?.id) }
        for event in events {
            if event.id == gelesen { return .neuestes(gelesen) }
            if !Eigenschaft.istEigen(sender: event.sender ?? "", eigeneKennung: eigen, eigeneGhosts: ghosts) {
                return .neuer
            }
        }
        return .neuer
    }

    /// A refusal no retry changes: the room is gone for this account or the request is wrong. 401 (token) and 429
    /// stay retryable.
    nonisolated static func endgueltig(_ status: Int) -> Bool { [400, 403, 404].contains(status) }

    /// A noted private receipt: whose it is, what it names, since when.
    struct Vormerkung: Codable, Equatable, Sendable {
        var konto: String
        var ereignis: String
        var seit: Date
    }

    /// Ceilings of the notes (Review W4 M2): the newest `vormerkungenHoechstens`, none older than a week.
    nonisolated static let vormerkungenHoechstens = 50
    nonisolated static let vormerkungHoechstensAlter: TimeInterval = 7 * 24 * 3600

    /// Room → note, persisted: a suspended or killed app sends them at the next front. Only ids, no content.
    private var vormerkungen: [String: Vormerkung] {
        get {
            defaults.data(forKey: Self.vorgemerkteQuittungenKey)
                .flatMap { try? JSONDecoder().decode([String: Vormerkung].self, from: $0) } ?? [:]
        }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Self.vorgemerkteQuittungenKey) }
            else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.vorgemerkteQuittungenKey)
            }
        }
    }

    /// Only the signed-in account's notes, young enough, at most `vormerkungenHoechstens` (newest first kept).
    nonisolated static func beschnitten(_ alle: [String: Vormerkung], konto: String?, jetzt: Date) -> [String: Vormerkung] {
        guard let konto else { return [:] }
        let gueltig = alle.filter {
            $0.value.konto == konto && jetzt.timeIntervalSince($0.value.seit) <= vormerkungHoechstensAlter
        }
        let behalten = gueltig.sorted { $0.value.seit > $1.value.seit }.prefix(vormerkungenHoechstens)
        return Dictionary(uniqueKeysWithValues: behalten.map { ($0.key, $0.value) })
    }

    /// The signed-in account's noted receipts, room → event. Setting it (tests) notes them for this account now.
    var vorgemerkteQuittungen: [String: String] {
        get { Self.beschnitten(vormerkungen, konto: session?.userID, jetzt: Date()).mapValues(\.ereignis) }
        set {
            guard let konto = session?.userID else { return }
            vormerkungen = newValue.mapValues { Vormerkung(konto: konto, ereignis: $0, seit: Date()) }
        }
    }

    func notiereQuittung(raum: String, ereignis: String, seit: Date) {
        guard let konto = session?.userID else { return }
        var alle = vormerkungen
        alle[raum] = Vormerkung(konto: konto, ereignis: ereignis, seit: seit)
        vormerkungen = Self.beschnitten(alle, konto: konto, jetzt: Date())
    }

    private func entferneVormerkung(_ raum: String, _ ereignis: String) {
        var alle = vormerkungen
        guard alle[raum]?.ereignis == ereignis else { return } // a newer read of the room replaced it meanwhile
        alle[raum] = nil
        vormerkungen = alle
    }

    /// The running send of noted receipts. Each new one waits for the one before, so two never send the same receipt
    /// (Review W4 N2); the caller does not wait for it (Review W4 M3).
    @ObservationIgnored private var quittungslauf: Task<Void, Never>?

    private func starteQuittungslauf() {
        let vorher = quittungslauf
        quittungslauf = Task { [weak self] in
            await vorher?.value
            await self?.sendeVorgemerkteQuittungen()
        }
    }

    /// Waits for the receipts on their way (tests, lab).
    func quittungslaufAbwarten() async { await quittungslauf?.value }

    /// Sends every noted private receipt of the signed-in account, each inside the client borrow and an iOS
    /// background window. One that went out leaves the list, unless a newer read of the same room replaced it.
    ///
    /// Before it goes out the server is asked again (`serverStand`): a receipt whose message is no longer the newest
    /// foreign one is dropped. Tuwunel 1.9.4 clears the whole room count on any unthreaded receipt, whatever event it
    /// names (`reset_notification_counts_for_thread`, `src/service/pusher/notification.rs`), so it would also mark
    /// the later, unheard message read on every device; the other devices keep the chat unread, the safe side.
    /// Dropped as well (Review W4 M2): another account's note, one older than a week, a room no longer in the list,
    /// and a final refusal (400/403/404). Only no answer, a network error or a window that ran out keep it noted.
    func sendeVorgemerkteQuittungen() async {
        guard let konto = session?.userID else { return }
        let generation = kontoGeneration
        let alle = vormerkungen
        let gueltig = Self.beschnitten(alle, konto: konto, jetzt: Date())
        if gueltig != alle { vormerkungen = gueltig }
        // Before the list arrived (a cold start) nothing proves a room gone; the next front decides.
        guard !rooms.isEmpty else { return }
        for (roomID, eintrag) in gueltig {
            guard generation == kontoGeneration else { return }
            guard rooms.contains(where: { $0.id == roomID }) else {
                Self.log.info("silent read: chat gone, noted receipt dropped")
                entferneVormerkung(roomID, eintrag.ereignis)
                continue
            }
            let stand = await imHintergrundfenster { () async -> Quittungsstand? in
                switch await self.serverStand(roomID, gelesen: eintrag.ereignis, frist: Self.nachsendeFrist) {
                case .neuer: return .ueberholt
                case .verweigert: return .verworfen
                case .unbekannt: return nil
                case .neuestes:
                    guard generation == self.kontoGeneration else { return nil }
                    return await self.sendePrivateQuittung(roomID, eintrag.ereignis, konto: konto)
                }
            }
            guard generation == kontoGeneration else { return }
            switch stand {
            case .gesendet?, .ueberholt?, .verworfen?:
                if stand == .ueberholt { Self.log.info("silent read: newer message since, receipt left out") }
                if stand == .verworfen { Self.log.info("silent read: server refused, receipt dropped") }
                if stand == .gesendet { entferneSenkung(roomID) }
                entferneVormerkung(roomID, eintrag.ereignis)
            case nil:
                Self.log.info("silent read: private receipt noted for later")
            }
        }
    }

    private enum Quittungsstand: Sendable { case gesendet, ueberholt, verworfen }

    /// A receipt went out: the server counts this room from it on, so the app's saved lowering (`BadgeState.gesenkt`)
    /// is out of date and leaves the extension's badge state at once (review R3-M1).
    private func entferneSenkung(_ raum: String) {
        extensionSpiegel.entferneBadgeSenkung(raum: raum)
    }

    /// The value of `arbeit`, or nil once `frist` is over. The work is not awaited past the deadline, also when it
    /// ignores cancellation (an FFI call): it is cancelled and left to end on its own. Ceiling: such a hanging call
    /// keeps its task alive until it returns; one per run at most, since the next run waits only for this deadline.
    private static func mitFrist<T: Sendable>(_ frist: Duration, _ arbeit: @escaping @MainActor () async -> T) async -> T? {
        let einmal = EinmalErgebnis<T>()
        return await withCheckedContinuation { fortsetzung in
            einmal.setze(fortsetzung)
            let lauf = Task { @MainActor in einmal.liefere(await arbeit()) }
            Task {
                try? await Task.sleep(for: frist)
                einmal.liefere(nil)
                lauf.cancel()
            }
        }
    }

    /// The look-up before a noted receipt goes out; it runs inside the background window, which bounds it on the iPhone.
    private static let nachsendeFrist: Duration = .seconds(10)

    /// One piece of work on the client while the app may be in the background: borrowed (`imGeliehenenClient`, the
    /// stores are taken back for it only) and, on the iPhone, under a background window like a send. When the window
    /// runs out the client is paused at once, as in `sende`; the work then reports nothing and its receipt stays
    /// noted. On the Mac nothing is paused and this is the plain call. `leiheTransport` stands in for tests.
    private func imHintergrundfenster<T>(_ arbeit: () async -> T?) async -> T? {
        if let leiheTransport { return leiheTransport() ? await arbeit() : nil }
        #if os(iOS)
        guard pausierterClient != nil else { return await arbeit() }
        let fenster = Sendefenster()
        let abgelaufen = Fensterablauf()
        fenster.beginne { [weak self] in
            abgelaufen.ist = true
            Task {
                await self?.pausiereNochPausierten()
                fenster.ende()
            }
        }
        let ergebnis = await imGeliehenenClient { await arbeit() }
        fenster.ende()
        return abgelaufen.ist ? nil : ergebnis
        #else
        return await imGeliehenenClient { await arbeit() }
        #endif
    }

    /// Whether a background window ran out while its work was on the way.
    @MainActor private final class Fensterablauf { var ist = false }

    /// `m.read.private` on exactly `eventID`, unthreaded: the SDK's single receipt, else the hand-written one. Never a
    /// public type and never "mark as read", which would take whatever is newest at that moment. The hand-written one
    /// goes out only while `konto` is still signed in, so another account's token never carries it.
    /// Bounded by `quittungsSendefrist` (Nachreview A N1): the SDK call has no deadline of its own, and on the Mac no
    /// background window ends it, so a hanging one would hold every later run. After the deadline it stays noted.
    private func sendePrivateQuittung(_ roomID: String, _ eventID: String, konto: String) async -> Quittungsstand? {
        let ergebnis = await Self.mitFrist(quittungsSendefrist) { [weak self] () async -> Quittungsstand? in
            await self?.sendePrivateQuittungOhneFrist(roomID, eventID, konto: konto)
        }
        if ergebnis == nil { Self.log.info("silent read: private receipt took too long, noted for later") }
        return ergebnis ?? nil
    }

    private func sendePrivateQuittungOhneFrist(_ roomID: String, _ eventID: String, konto: String) async -> Quittungsstand? {
        if let privateQuittungTransport { return await privateQuittungTransport(roomID, eventID) ? .gesendet : nil }
        if let room = sdkRoom(roomID),
           (try? await room.sendSingleReceipt(receiptType: .readPrivate, thread: .unthreaded, eventId: eventID)) != nil {
            return .gesendet
        }
        guard session?.userID == konto else { return nil }
        switch await sendReceiptFallbackStatus(roomID: roomID, eventID: eventID, type: .readPrivate) {
        case let status? where (200..<300).contains(status): return .gesendet
        case let status? where Self.endgueltig(status): return .verworfen
        default: return nil
        }
    }

    /// Remembers a chat that "Neue Nachricht" created here, so its empty state asks for the first message instead of
    /// claiming the bridge lost the history. Persisted: the wording must stay true after a restart.
    public func markRoomCreated(_ roomID: String) {
        guard !roomID.isEmpty, createdRooms.insert(roomID).inserted else { return }
        defaults.set(Array(createdRooms), forKey: Self.createdRoomsKey)
    }

    public func isCreatedRoom(_ roomID: String) -> Bool { createdRooms.contains(roomID) }

    /// For the extensions beside this file (`InboxModel+Notizen`): the signed-in client and a joined-room check.
    var matrixClient: Client? { client }
    func istBeigetreten(_ roomID: String) -> Bool { sdkRoom(roomID)?.membership() == .joined }

    /// Writes the read watermarks away from the main thread; the in-memory value is already current.
    private nonisolated static func speichereWasserzeichen(_ werte: [String: Date], in defaults: UserDefaults,
                                                          schluessel: String) {
        Wasserzeichenablage(defaults: defaults, schluessel: schluessel).speichere(werte)
    }

    /// What a settled room list changes about delivered notifications: only a chat that was unread in the previous
    /// list and is read in this one loses its notifications. A room the list does not know yet (a fresh push, a
    /// start with a cached list) and an invite are never touched: their notifications cannot be proven stale.
    /// Calls `raumMitteilungen` when wired (app hosts) or falls back to `onRoomRead` (labs/tests without a store),
    /// never both for the same room.
    func announceReadTransitions(previous: [String: RoomSummary], next: [RoomSummary]) {
        for roomID in RoomUnread.becameRead(previous: previous, next: next) {
            if let raumMitteilungen {
                raumMitteilungen.entfernen(raum: roomID)
            } else {
                onRoomRead?(roomID)
            }
        }
    }

    /// Waits until every queued watermark write is on disk, e.g. when the app goes away.
    public nonisolated static func wasserzeichenAbwarten() { Wasserzeichenablage.abwarten() }

    /// The game wrote a new best on this device: hand it to the device sync right away instead of waiting for the beat.
    public func plingyBestwertMelden() {
        settingsSync?.localChangedSoon()
    }

    public func markAllRead() async {
        for room in visibleRooms where room.hasUnread { await markRead(room.id, because: .markedAllRead) }
    }

    /// Marks every unread chat of one service as read.
    public func markAllRead(for network: Network) async {
        for room in rooms where room.network == network && room.hasUnread {
            await markRead(room.id, because: .markedAllRead)
        }
    }

    /// The same for one login (or the whole service when the entry names no login). `hasUnread` like the two above:
    /// a room that is unread only at the server or by the user's mark keeps the tile's number otherwise (#78).
    public func markAllRead(for entry: ServiceLoginRef) async {
        for room in rooms where loginMatches(entry, room) && room.hasUnread {
            await markRead(room.id, because: .markedAllRead)
        }
    }

    /// Postponing is not reading: whatever the room, contacts see no read state.
    public func snooze(_ roomID: String, until date: Date) async {
        preferences.snooze(roomID, until: date)
        // The read path removes the chat's delivered notifications on success.
        await markRead(roomID, receipt: .readPrivate)
        if selectedRoomID == roomID { selectRoom(id: nil) }
    }

    public func scheduleMessage(_ text: String, in roomID: String, at date: Date) {
        preferences.schedule(ScheduledMessage(roomID: roomID, text: text, sendAt: date, ownerDeviceID: session?.deviceID))
    }

    /// Called periodically by the host: wakes due snoozes (marked unread + reminder) and sends due scheduled messages.
    /// Messages only leave while connected: offline the SDK would take them into its send queue, and a failure
    /// there reaches nobody. They take the room's own timeline, the open conversation could turn them into a
    /// reply to whatever the composer is answering.
    public func tick() async {
        for roomID in preferences.takeDueSnoozes() {
            try? await sdkRoom(roomID)?.setUnreadFlag(newValue: true)
            guard !preferences.isPaused() else { continue } // the chat stays unread, only the note is silent
            let room = rooms.first { $0.id == roomID }
            onNotify?(roomID, room?.name ?? "Chat", "Erinnerung", room?.previewText ?? "Du wolltest dir das nochmal ansehen.", false)
        }
        if state == .ready { await sendDueScheduled() }
        scheduleRefresh()
    }

    /// What cannot go out stays scheduled, unless the account signed out while this was waiting. Only the device that
    /// owns a plan sends it, so two running apps send a synced plan exactly once; the other one shows it and waits.
    func sendDueScheduled() async {
        for message in preferences.takeDueScheduled(owner: session?.deviceID) {
            if await !forwardText(message.text, toRoomID: message.roomID), session != nil { preferences.schedule(message) }
        }
    }

    // MARK: - Cockpit-Chat

    /// The coupling's registration as the account data says (ARCHITEKTUR §1.3). Any device of the account and the
    /// server can write it, so it only names a candidate: the room becomes the transport only once
    /// `checkCockpitTransport` accepts it (§1.4, review 2b B1). It is not a chat: the trusted room never appears in the
    /// inbox and it is never opened as a conversation, because opening would send a read receipt.
    public internal(set) var cockpitRegistration: CockpitRegistration? {
        didSet { if oldValue != cockpitRegistration { scheduleCockpitCheck() } }
    }
    /// The registration that passed the check on this device; only it reaches the app.
    public private(set) var trustedCockpitRegistration: CockpitRegistration? {
        didSet { if oldValue != trustedCockpitRegistration { onCockpitRegistration?(trustedCockpitRegistration) } }
    }
    /// Why the registered room does not carry orders, or nil.
    public private(set) var cockpitProblem: String? {
        didSet { if oldValue != cockpitProblem { onCockpitProblem?(cockpitProblem) } }
    }
    /// The app connects these to `CockpitModel`: the trusted registration (or its end), the reason it is refused,
    /// and every event of the trusted room.
    public var onCockpitRegistration: ((CockpitRegistration?) -> Void)?
    public var onCockpitProblem: ((String?) -> Void)?
    public var onCockpitEvent: ((CockpitEventFacts) async -> Void)?
    private var cockpitFeed: CockpitMirrorFeed?
    private var cockpitCheck: Task<Void, Never>?
    /// Seam for tests: the room facts of a registration and whether the user verified its service. The default
    /// reads both from the SDK.
    var cockpitTransportFacts: ((CockpitRegistration) async -> (room: CockpitRoomFacts?, serviceVerified: Bool))?

    static let cockpitAcceptedKey = "cockpit.registrierung.angenommen"

    /// The registration this device took over once. A different one is not taken over silently: it waits for the
    /// setup on the Mac (`registerCockpit`) or an explicit `adoptCockpitRegistration`.
    private var acceptedCockpitRegistration: CockpitRegistration? {
        get { defaults.string(forKey: Self.cockpitAcceptedKey).flatMap(CockpitRegistration.decode) }
        set {
            if let newValue { defaults.set(CockpitCoding.string(newValue), forKey: Self.cockpitAcceptedKey) }
            else { defaults.removeObject(forKey: Self.cockpitAcceptedKey) }
        }
    }

    public enum CockpitSendError: LocalizedError {
        case notReady(String)
        public var errorDescription: String? {
            switch self { case .notReady(let reason): reason }
        }
    }

    /// The room hidden from the inbox: the one this device took over, even while a check fails (a third member must
    /// not turn it into an openable chat). A registration not taken over hides nothing; on a device's first start
    /// the room shows until its first check passes (seconds).
    public var registeredCockpitRoomID: String? { acceptedCockpitRegistration?.roomID }

    /// Reads the registration another device (or the setup on this Mac) stored, and checks it.
    private func loadCockpitRegistration() async {
        guard let client else { return }
        let stored = (try? await client.accountData(eventType: CockpitRegistration.eventType))
            .flatMap(CockpitRegistration.decode)
        cockpitRegistration = stored
        await checkCockpitTransport()
    }

    /// The coupling's last step on the Mac: store the registration in the account, join the service's room and
    /// mute it, so it neither shows nor rings anywhere. The room must be the one the service invited us to. The
    /// setup is the explicit take-over; the check still has to pass.
    public func registerCockpit(_ registration: CockpitRegistration) async throws {
        guard let client else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        if let room = sdkRoom(registration.roomID), room.membership() == .invited {
            _ = try await client.joinRoomById(roomId: registration.roomID)
        }
        try await client.getNotificationSettings().setRoomNotificationMode(roomId: registration.roomID, mode: .mute)
        try await client.setAccountData(eventType: CockpitRegistration.eventType,
                                        content: CockpitCoding.string(registration))
        acceptedCockpitRegistration = registration
        cockpitRegistration = registration
        await checkCockpitTransport()
        scheduleRefresh()
    }

    /// The user confirmed a changed registration in the setup on the Mac (2c). It still has to pass the check.
    public func adoptCockpitRegistration() async {
        acceptedCockpitRegistration = cockpitRegistration
        await checkCockpitTransport(); scheduleRefresh()
    }

    // The setup on the Mac (`CockpitEinrichtung`, package 2c) drives the user's side of the coupling through these.

    public var cockpitOwnerID: String? { userID }
    public var cockpitHomeserver: String? { storedHomeserver }
    public var cockpitAcceptedRoomID: String? { registeredCockpitRoomID }

    /// Rejects an unsigned or unknown own device before setup opens the service's coupling window.
    public func cockpitCheckOwnDevice() async throws {
        guard let client else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        try await CockpitSAS.pruefeGeraet(client: client)
    }

    public func cockpitOwnPin() async throws -> CockpitDevicePin {
        guard let client, let key = await client.encryption().curve25519Key() else {
            throw CockpitSendError.notReady(CockpitTransportCheck.notReady)
        }
        return CockpitDevicePin(deviceID: try client.deviceId(), curve25519Key: key)
    }

    /// The user's other confirmed devices for step 3: the server's public device keys, checked along the chain from
    /// the master key of the identity this verified device holds. Without a verified identity or on a failed read the offer is empty.
    public func cockpitOwnSignedDevices() async -> [CockpitGeraetVorschlag] {
        // Only against the identity this device verified itself; the server's keys alone are never trusted.
        let log = Logger(subsystem: "org.example.pling", category: "cockpit")
        guard let stored = session, let client else {
            log.info("geraeteangebot: keine Sitzung")
            return []
        }
        // Trust anchor: this device is verified and the identity's master key equals the one pinned the first time
        // (OwnMasterPin). `isVerified()` of the own identity stays false after this recovery, so it cannot be used.
        let encryption = client.encryption()
        let deviceVerified = encryption.verificationState() == .verified
        let identity = try? await encryption.userIdentity(userId: stored.userID, fallbackToServer: false)
        guard deviceVerified, let identity, let master = identity.masterKey() else {
            log.info("geraeteangebot: Geraet verifiziert \(deviceVerified, privacy: .public) Master \(identity?.masterKey() != nil, privacy: .public)")
            return []
        }
        let pinKey = "messingno.cockpit.eigenerMaster.v1.\(stored.userID)"
        switch OwnMasterPin.decide(stored: defaults.string(forKey: pinKey), current: master,
                                   violation: identity.hasVerificationViolation()) {
        case .refused:
            log.error("geraeteangebot: eigene Identitaet weicht vom gemerkten Master ab, nichts angeboten")
            return []
        case .trusted(let pinNow):
            if pinNow { defaults.set(master, forKey: pinKey) }
        }
        let port = HTTPDeviceKeysPort(homeserverURL: stored.homeserverURL, accessToken: stored.accessToken)
        let devices: [ServerSignedDevice]
        do {
            devices = try await port.signedDevices(userID: stored.userID, trustedMasterKey: master)
        } catch {
            log.error("geraeteangebot: Abfrage gescheitert \(String(describing: error), privacy: .public)")
            return []
        }
        log.info("geraeteangebot: eigene Sitzung \(stored.deviceID.prefix(4), privacy: .public), signiert \(devices.map { String($0.deviceID.prefix(4)) }.joined(separator: ","), privacy: .public)")
        return devices.filter { $0.deviceID != stored.deviceID }
            .map { CockpitGeraetVorschlag(deviceID: $0.deviceID, name: $0.name, curve25519Key: $0.curve25519) }
    }

    /// The service invites the user right after its sign-in; the invitation arrives with the sync. Ceiling: 30 s.
    public func cockpitJoinServiceRoom(_ roomID: String) async throws {
        guard let client else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        for _ in 0..<60 {
            if let room = sdkRoom(roomID) {
                switch room.membership() {
                case .joined: return
                case .invited:
                    _ = try await client.joinRoomById(roomId: roomID)
                    return
                default: break
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw CockpitSendError.notReady("Die Einladung des Cockpit-Dienstes ist nicht angekommen.")
    }

    /// Pling asks for the user verification of the service account (§1.3 Nr. 1); only Pling starts the SAS.
    public func cockpitRequestVerification(of serviceUserID: String, in roomID: String) async throws -> any CockpitEigeneSAS {
        guard let client else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        let sas = CockpitSAS(controller: try await client.getSessionVerificationController())
        try await sas.request(user: serviceUserID, roomID: roomID, client: client)
        return sas
    }

    /// Whether this user holds the service's identity as verified; the SDK then refuses another verification
    /// request, and the setup offers no coupling (#39). Without a client or an identity nothing is verified.
    public func cockpitServiceVerified(_ serviceUserID: String) async -> Bool {
        guard let client else { return false }
        return (try? await client.encryption().userIdentity(userId: serviceUserID, fallbackToServer: true))?
            .isVerified() == true
    }

    /// This device as the service checks it before a coupling without emojis (#62).
    public func cockpitOwnKeys() async throws -> CockpitGeraeteSchluessel {
        guard let client, let curve = await client.encryption().curve25519Key(),
              let ed = await client.encryption().ed25519Key() else {
            throw CockpitSendError.notReady(CockpitTransportCheck.notReady)
        }
        return CockpitGeraeteSchluessel(deviceID: try client.deviceId(), curve25519Key: curve, ed25519Key: ed)
    }

    /// #62: the service's device against the service identity this user verified, with keys read from the server
    /// now. Without a client nothing is proven.
    public func cockpitPruefeDienstgeraet(_ geraet: CockpitGeraeteSchluessel, von serviceUserID: String) async
        -> CockpitGeraeteNachweis.Ergebnis {
        guard let client else { return .abgelehnt(.unklar) }
        return await CockpitGeraetePruefung.nachweis(client: client, nutzer: serviceUserID, geraet: geraet)
    }

    /// §1.3 Nr. 4: after the coupling Pling shares a new room key that carries the verified identity.
    public func cockpitRenewRoomKey(_ roomID: String) async throws {
        guard let room = sdkRoom(roomID) else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        try await CockpitSAS.renewRoomKey(room)
    }

    private func scheduleCockpitCheck() {
        guard cockpitCheck == nil else { return }
        cockpitCheck = Task { [weak self] in
            await self?.checkCockpitTransport()
            self?.cockpitCheck = nil
        }
    }

    /// The registration carries orders only when this device accepted it and the room and the service pass §1.4.
    /// Runs before the mirror is attached and before every send; a failure detaches the mirror and locks the composer.
    @discardableResult
    func checkCockpitTransport() async -> CockpitRegistration? {
        guard let registration = cockpitRegistration else {
            refuseCockpit(nil)
            return nil
        }
        if let accepted = acceptedCockpitRegistration, accepted != registration {
            refuseCockpit(CockpitTransportCheck.changed)
            return nil
        }
        let facts = await (cockpitTransportFacts ?? matrixCockpitFacts)(registration)
        // The registration changed while the facts were read: that newer state decides in its own check.
        guard cockpitRegistration == registration else { return nil }
        if let refusal = CockpitTransportCheck.refusal(room: facts.room, serviceVerified: facts.serviceVerified,
                                                       registration: registration) {
            refuseCockpit(refusal)
            return nil
        }
        if acceptedCockpitRegistration == nil { acceptedCockpitRegistration = registration }
        cockpitProblem = nil
        trustedCockpitRegistration = registration
        if cockpitFeed == nil { startCockpitFeed(registration) }
        return registration
    }

    private func refuseCockpit(_ problem: String?) {
        cockpitFeed?.cancel()
        cockpitFeed = nil
        trustedCockpitRegistration = nil
        cockpitProblem = problem
    }

    func matrixCockpitFacts(_ registration: CockpitRegistration) async
        -> (room: CockpitRoomFacts?, serviceVerified: Bool) {
        guard let client, let userID, let room = sdkRoom(registration.roomID), room.membership() == .joined else {
            return (nil, false)
        }
        let facts = await CockpitMatrixFacts.room(room, registered: true, userID: userID,
                                                  serviceUserID: registration.serviceUserID)
        let identity = try? await client.encryption().userIdentity(userId: registration.serviceUserID,
                                                                   fallbackToServer: true)
        return (facts, identity?.isVerified() == true)
    }

    /// The mirror follows the trusted room from the sync on.
    private func startCockpitFeed(_ registration: CockpitRegistration) {
        cockpitFeed?.cancel()
        cockpitFeed = nil
        guard let userID, let room = sdkRoom(registration.roomID), room.membership() == .joined else { return }
        cockpitFeed = CockpitMirrorFeed(room: room, userID: userID, serviceUserID: registration.serviceUserID) {
            [weak self] facts in
            await self?.deliverCockpitEvent(facts)
        }
    }

    private func deliverCockpitEvent(_ facts: CockpitEventFacts) async { await onCockpitEvent?(facts) }

    /// Sends one cockpit event into the trusted room, after checking it again. Only the service treats these as
    /// orders; a normal message never is one. `relatesTo` makes it a Matrix reply to that room event (an answer,
    /// N12); the service still checks it against the encrypted target.
    public func sendCockpitEvent(type: String, body: String, relatesTo: String?) async throws {
        guard let registration = await checkCockpitTransport() else {
            throw CockpitSendError.notReady(cockpitProblem ?? CockpitTransportCheck.notReady)
        }
        guard let room = sdkRoom(registration.roomID) else { throw CockpitSendError.notReady(CockpitTransportCheck.notReady) }
        _ = try await room.sendRaw(eventType: type, content: Self.cockpitContent(body, relatesTo: relatesTo))
    }

    nonisolated static func cockpitContent(_ body: String, relatesTo: String?) -> String {
        guard let relatesTo,
              var object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return body }
        object["m.relates_to"] = ["m.in_reply_to": ["event_id": relatesTo]]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return body }
        return text
    }

    func sdkRoom(_ id: String) -> Room? {
        if let room = sdkRoomIndex[id] { return room }
        guard let client else { return nil }
        return try? client.getRoom(roomId: id)
    }

    /// Networks that currently have chats in the inbox.
    public var connectedNetworks: [Network] {
        Array(Set(rooms.filter { !$0.isArchived }.map(\.network))).filter { $0 != .matrix }.sorted { $0.displayName < $1.displayName }
    }

    /// Disconnects a network: logs every bridge login out on the server, then hides all its rooms here, including
    /// the login spaces and rooms without a login fact. Nothing is left or forgotten: each room is hidden under the
    /// login it belongs to (or the whole service), so the same account finds its chats again after the next login.
    public func disconnect(_ network: Network) async {
        await endService(network, removing: false)
    }

    /// "Entfernen und Daten löschen" for a whole service: logs every login out, then leaves and forgets all its rooms,
    /// also those an earlier logout only hid. Nothing is left unless the bridge confirmed the logout, see
    /// `disconnecting`. A room whose leave the server refuses stays remembered and is retried.
    public func removeAndDelete(_ network: Network) async {
        await endService(network, removing: true)
    }

    /// "Entfernen und Daten löschen" for a service this device shows as logged out ("Getrennt"). That state may be
    /// stale: the same account may have signed in again on another device. The bridge is the source of truth, so it
    /// is asked right before anything happens. With a login there now, nothing is logged out or left; the view is
    /// refreshed to "Verbunden" and a message says why. Without an answer nothing happens either.
    public func removeLoggedOutService(_ network: Network) async {
        await endService(network, removing: true, onlyWhenLoggedOut: true)
    }

    /// The bridge's current login IDs for one service, asked now. Nil when the bridge gave no answer.
    private func currentLoginIDs(_ network: Network) async -> [String]? {
        guard let bridge = BridgeInfo.all.first(where: { $0.network == network }) else { return nil }
        if let bridgeLoginAnswer {
            guard case .success(let logins)? = await bridgeLoginAnswer(bridge) else { return nil }
            return logins.map(\.loginID)
        }
        return try? await provisioning(bridge: bridge.id)?.logins()
    }

    private func endService(_ network: Network, removing: Bool, onlyWhenLoggedOut: Bool = false) async {
        let bridge = BridgeInfo.all.first { $0.network == network }.flatMap { provisioning(bridge: $0.id) }
        let done: Bool
        if onlyWhenLoggedOut {
            // Checked here and not in the view, right before the rooms are touched; there is nothing to log out.
            guard let current = await currentLoginIDs(network) else {
                errorMessage = "\(network.displayName) konnte nicht entfernt werden, weil die Bridge den Anmeldestand nicht bestätigt hat. Die Chats bleiben erhalten."
                return
            }
            guard current.isEmpty else {
                Self.log.info("removal of a logged-out service stopped: the bridge has a login again")
                errorMessage = "\(network.displayName) ist inzwischen wieder angemeldet, etwa auf einem anderen Gerät. Es wurde nichts entfernt; die Chats kommen zurück."
                await refreshBridgeAvailability()
                scheduleRefresh()
                return
            }
            done = true
        } else if let answer = bridgeLogoutAnswer {
            let ids = logins(for: network).map(\.loginID)
            done = await Self.disconnecting(bridge: (logins: { ids }, logout: { try await answer(network, $0) }),
                                            leaveRooms: {})
        } else {
            done = await Self.disconnecting(bridge: bridge.map { client in
                (logins: { try await client.logins() }, logout: { try await client.logout(loginID: $0) })
            }, leaveRooms: {})
        }
        guard done else {
            Self.log.error("disconnect stopped before leaving any room")
            errorMessage = "\(network.displayName) konnte nicht getrennt werden, weil die Abmeldung bei der Bridge nicht bestätigt ist. Die Chats bleiben erhalten."
            return
        }
        merkeAntworten([network.rawValue])
        markBridgeDisconnected(network)
        var ohneStoerung = stoerung
        ohneStoerung.logins[network.rawValue] = nil
        ohneStoerung.dienste.remove(network.rawValue)
        ohneStoerung.selbstBeendet.insert("\(network.rawValue)/")
        ohneStoerung.selbstBeendet.formUnion(logins(for: network).map(\.key))
        setzeStoerung(ohneStoerung)
        let facts = await cleanupRooms()
        // Disconnecting a service removes every room of it, also old stock no login claims and with several logins.
        let targets = Set(facts.filter { $0.network == network && $0.network != .matrix }.map(\.id))
        let loginsBefore = logins(for: network)
        bridgeLogins[network.rawValue] = []
        for id in loginsBefore.map(\.loginID) + [""] {
            preferences.entferneVerknuepfungen(netzwerk: network.rawValue, loginID: id)
        }
        dienstwahl.entferne(network, logins: Set(loginsBefore.map(\.loginID)), einzelkonto: false)
        bridgeRooms.forgetLogins(Set(loginsBefore.map(\.loginID)))
        saveBridgeRooms()
        let key = "\(network.rawValue)/"
        if removing {
            let all = targets.union(hiddenRooms.rooms(of: network))
            forgetHidden(all)
            hideRooms(all, by: Dictionary(uniqueKeysWithValues: all.map { ($0, key) }))
            let removed = await removeRooms(all, key: key)
            let failed = all.count - removed
            if failed > 0 { errorMessage = Self.removalFailureText(failed) }
        } else {
            // The login a room belongs to keeps it, so one returning account gets back exactly its own chats. With
            // exactly one login, an unattributed room is that login's, as in `endLogin` and `takeBridgeLogins`.
            let sole = loginsBefore.count == 1 ? loginsBefore[0].loginID : nil
            let byLogin = Dictionary(grouping: facts.filter { targets.contains($0.id) }) { fact in
                (fact.loginID ?? fact.spaceLoginID ?? sole).map { "\(network.rawValue)/\($0)" } ?? key
            }
            for (loginKey, rooms) in byLogin { hideAfterLogout(Set(rooms.map(\.id)), key: loginKey) }
        }
        await refreshBridgeAvailability()
        scheduleRefresh()
    }

    /// Leaving is a membership event, and while the login lives the bridge reports everything up to it as read
    /// (docs/BRIDGE-WEG.md, finding E). So the rooms go only after every logout is confirmed. Without a client
    /// there is no confirmation either. Returns whether the rooms were left.
    static func disconnecting(bridge: (logins: () async throws -> [String], logout: (String) async throws -> Void)?,
                              leaveRooms: () async -> Void) async -> Bool {
        guard let bridge else { return false }
        do {
            for login in try await bridge.logins() { try await bridge.logout(login) }
        } catch {
            return false
        }
        await leaveRooms()
        return true
    }

    /// Loads a room's avatar (provided by the bridge as mxc) through the media API, memory only.
    public func avatarData(for roomID: String) async -> Data? {
        if let cached = avatarCache[roomID] { return cached }
        guard !avatarLoads.contains(roomID),
              let stored = session,
              let room = rooms.first(where: { $0.id == roomID }),
              let mxc = room.avatarURL, mxc.hasPrefix("mxc://") else { return nil }
        let parts = mxc.dropFirst("mxc://".count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        avatarLoads.insert(roomID)
        defer { avatarLoads.remove(roomID) }
        let base = stored.homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/_matrix/client/v1/media/download/\(parts[0])/\(parts[1])") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(stored.accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await Self.http.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        avatarCache[roomID] = data
        return data
    }

    /// Joins pending bridge invites, one after the other: a new login brings hundreds at once. In a task of its own,
    /// because every room update cancels the running refresh and a cancelled join would look like a failed one.
    /// Asks the client's full room set, the list of `sdkRooms` is limited by its pages.
    private func joinBridgeInvites() {
        guard joinTask == nil else {
            joinsAskedAgain = true
            return
        }
        joinTask = Task { [weak self] in
            repeat {
                self?.joinsAskedAgain = false
                await self?.runBridgeJoins()
            } while self?.joinsAskedAgain == true && !Task.isCancelled
            if !Task.isCancelled { self?.joinTask = nil }
        }
    }

    private func runBridgeJoins() async {
        guard let client else { return }
        let invited = await Raumliste.einladungen(client)
        guard !Task.isCancelled, self.client === client else { return }
        let invitedIDs = Set(invited.map { $0.id() })
        pendingJoins.keep(invited: invitedIDs)
        endFollowingJoins(except: invitedIDs)
        var joined: [String] = []
        for room in invited where !Task.isCancelled {
            let id = room.id()
            guard !pendingJoins.isHeld(id) else { continue }
            let route = await joinRoute(for: room)
            // No hold here: a new invite often comes before its inviter, and the next sync settles the route.
            guard case .marker = route else {
                if route == .refused { Self.log.debug("bridge invite left alone") }
                continue
            }
            pendingJoins.hold(id, for: PendingJoins.afterJoin)
            do {
                try await join(room, route)
                joined.append(id)
            } catch {
                pendingJoins.hold(id, for: PendingJoins.afterFailure)
                Self.log.error("bridge join failed: \(Self.failureCode(error), privacy: .private)")
            }
        }
        await followJoins(joined)
    }

    /// A join over REST goes past the SDK, and a sync already under way can miss it. The room would stay an invite
    /// here for good and no message would reach it. A subscription asks the server for the room's state directly,
    /// which is only a read. It ends once the sync has reported the join.
    ///
    /// `setRoomSubscriptions` replaces the whole set, so each call names every followed room, and a call that a newer
    /// one has overtaken sends again.
    private func followJoins(_ ids: [String]) async {
        guard !ids.isEmpty, let list = syncService?.roomListService() else { return }
        followedJoins.formUnion(ids)
        var sent: Set<String> = []
        while sent != followedJoins {
            sent = followedJoins
            do {
                try await list.setRoomSubscriptions(roomIds: Array(sent))
            } catch {
                Self.log.error("following a join failed")
                return
            }
        }
    }

    private func endFollowingJoins(except invited: Set<String>) {
        let settled = followedJoins.subtracting(invited)
        guard !settled.isEmpty else { return }
        followedJoins.subtract(settled)
        try? syncService?.roomListService().removeRoomSubscriptions(roomIds: Array(settled))
    }

    /// An invite carries little state, so the inviter is often all there is to go on.
    private func joinRoute(for room: Room) async -> BridgeJoin.Route {
        let server = (userID ?? "").split(separator: ":").dropFirst().joined(separator: ":")
        let info = try? await room.roomInfo()
        let inviter = (try? await room.inviter())?.userId ?? info?.inviter?.userId
        let members = (info?.heroes.map(\.userId) ?? []) + (info?.serviceMembers ?? []) + [inviter].compactMap { $0 }
        return BridgeJoin.route(network: Network.detect(userIDs: members, homeserver: server), inviter: inviter, homeserver: server)
    }

    /// Every way into a room ends here.
    private func join(_ room: Room, _ route: BridgeJoin.Route) async throws {
        try await BridgeJoin.perform(route, withMarker: { marker in
            guard let stored = session else { throw BridgeJoin.Failure.notSignedIn }
            let request = try BridgeJoin.request(homeserver: stored.homeserverURL, roomID: room.id(),
                                                 accessToken: stored.accessToken, marker: marker)
            try await BridgeJoin.send(request) { try await Self.http.data(for: $0) }
        }, plain: {
            _ = try await room.join()
        })
    }

    /// The status or error code alone: the text of a URL error names the room.
    private static func failureCode(_ error: Error) -> String {
        if error is BridgeJoin.Failure || error is BridgeRoomFetch.Failure { return String(describing: error) }
        return "\((error as NSError).domain) \((error as NSError).code)"
    }

    /// Asks the server for `m.bridge` when the app starts and when a joined room shows up that nobody has looked at.
    /// An invite carries no state, so a room counts from its join on. Only reads, see `BridgeRoomFetch`.
    func fetchBridgeRoomsIfDue() {
        let unknown = joinedRoomIDs.contains { !bridgeRooms.knows($0) }
        guard bridgeFetchTask == nil, !needsSignIn, !rooms.isEmpty, let wait = bridgeSchedule.wait(roomsUnknown: unknown) else { return }
        bridgeFetchTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.fetchBridgeRooms()
        }
    }

    private var joinedRoomIDs: Set<String> { Set(rooms.filter { !$0.isInvite }.map(\.id)) }

    private func fetchBridgeRooms() async {
        guard let stored = session else {
            bridgeFetchTask = nil
            return
        }
        let asked = joinedRoomIDs
        let bekannt = bekannteLoginRaeume
        bridgeSchedule.started()
        let result: Result<BridgeRoomFetch.Result, Error>
        do {
            let http = Self.http
            result = .success(try await BridgeRoomFetch.fetch(homeserver: stored.homeserverURL, accessToken: stored.accessToken,
                                                              with: bridgeFetchTransport ?? { try await http.data(for: $0) }))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled else { return } // signed out or restarted: `tearDown` already moved on
        bridgeFetchTask = nil
        switch result {
        case .success(let fetched):
            bridgeSchedule.finished(succeeded: true)
            if fetched.total > BridgeRoomFetch.roomLimit { Self.log.notice("bridge rooms past the limit: \(fetched.total, privacy: .public)") }
            let raumVerlassen = merkeVerlasseneLoginRaeume(fetched, bekannt: bekannt)
            bridgeRooms.merge(fetched.rooms, asked: asked)
            saveBridgeRooms()
            applyLoginMapping()
            scheduleRefresh()
            // A space that just went is the proof a kept login waited for: ask the bridge again now.
            if raumVerlassen, stoerung.logins.values.contains(where: { !$0.isEmpty }) || !stoerung.dienste.isEmpty {
                Task { [weak self] in await self?.refreshBridgeStatusIfNeeded(force: true) }
            }
        case .failure(let error):
            bridgeSchedule.finished(succeeded: false)
            Self.log.error("bridge room fetch failed: \(Self.failureCode(error), privacy: .private)")
            fetchBridgeRoomsIfDue()
        }
    }

    private func saveBridgeRooms() {
        if let data = try? JSONEncoder().encode(bridgeRooms) { defaults.set(data, forKey: Self.bridgeRoomsKey) }
    }

    // MARK: Service-side mute (com.beeper.mute)

    /// Reads the service's own mute for the three services that carry one. Nothing is written: the state only shows
    /// in the room summary, so a read cannot become an order back to the bridge (docs/CHAT-AKTIONEN.md).
    func readBridgeMutesIfDue() {
        guard muteReadTask == nil, !needsSignIn, let stored = session else { return }
        let candidates = rooms.filter { !$0.isInvite && ChatActionCatalog.supportsMute($0.network) }.map(\.id)
        let due = muteSchedule.due(candidates)
        guard !due.isEmpty else { return }
        muteReadTask = Task { [weak self] in await self?.readBridgeMutes(due, session: stored) }
    }

    private func readBridgeMutes(_ roomIDs: [String], session stored: StoredSession) async {
        let transport = bridgeFetchTransport ?? { try await Self.http.data(for: $0) }
        var changed = false
        for roomID in roomIDs {
            if Task.isCancelled { break }
            muteSchedule.read(roomID)
            do {
                let state = try await BridgeMuteFetch.fetch(homeserver: stored.homeserverURL, userID: stored.userID,
                                                            roomID: roomID, accessToken: stored.accessToken, with: transport)
                if bridgeRooms.serviceMute(of: roomID) != state {
                    bridgeRooms.setServiceMute(state, for: roomID)
                    changed = true
                }
            } catch {
                // Retried by the schedule, and the status alone: the text of a URL error names the room.
                Self.log.error("mute read failed: \(Self.failureCode(error), privacy: .private)")
            }
        }
        muteReadTask = nil
        guard !Task.isCancelled, changed else { return }
        saveBridgeRooms()
        scheduleRefresh()
    }

    public func acceptInvite(_ id: String) async {
        guard let room = sdkRoomIndex[id] else { return }
        do {
            let route = await joinRoute(for: room)
            try await join(room, route)
            pendingJoins.hold(id, for: PendingJoins.afterJoin)
            if case .marker = route { await followJoins([id]) }
        } catch {
            errorMessage = "Einladung konnte nicht angenommen werden."
        }
    }

    // MARK: Private

    private nonisolated static let log = Logger(subsystem: "org.example.pling", category: "inbox")
    /// Message texts and pictures pass through here, so nothing of it may reach the system's URL cache on disk.
    static let http = URLSession(configuration: .ephemeral)
    /// Events per room in the room list. With fewer, a few late status events push a message out (docs/BRIDGE-WEG.md).
    private static let roomListWindow: UInt32 = 5
    private static let offlineText = "Keine Verbindung zum Server. Pling verbindet sich von selbst wieder."
    private static let signInText = "Deine Anmeldung ist abgelaufen. Melde dich neu an."
    static let identityMismatchText = "Der lokale Verschlüsselungsspeicher gehört zu einem anderen Konto oder Gerät. Es wurde nichts gelöscht. Eine neue Anmeldung baut ihn neu auf und entfernt die lokal gespeicherten Chats, Entwürfe und Lesezeichen dieses Geräts."
    static let speicherplatzText = "Pling konnte seinen Verschlüsselungsspeicher nicht an seinen Platz legen. Es wurde nichts gelöscht. Beende Pling und öffne es erneut; melde dich nicht neu an, sonst gehen die Raumschlüssel dieses Geräts verloren."
    static let missingCryptoStoreText = "Der lokale Verschlüsselungsspeicher fehlt zu dieser gespeicherten Sitzung. Pling übernimmt sie nicht mit neuen Schlüsseln, weil andere Geräte das ablehnen würden. Melde dich neu an; die Wiederherstellung bringt die Raumschlüssel zurück."
    public static let duplicateKeyText = "Möglicher Identitätswechsel: Ein Schlüssel wurde doppelt hochgeladen. Prüfe die Geräte in deinem Matrix-Konto."
    private static let syncHoldTime = Duration.seconds(60)
    /// Covers the backoff of the sync several times over, so a server that recovers never shows the sign-in hint.
    static let softLogoutLimit = Duration.seconds(300)

    private static var deviceName: String {
        #if os(iOS)
        "Pling (iPhone)"
        #else
        "Pling (Mac)"
        #endif
    }

    /// A stored session needs no discovery: a start without network must still reach the local chats.
    private func makeClient(homeserverURL: String) async throws -> Client {
        try await clientBuilder().homeserverUrl(url: homeserverURL).build()
    }

    private func makeClient(discovering homeserver: String) async throws -> Client {
        try await clientBuilder().serverNameOrHomeserverUrl(serverNameOrUrl: homeserver).build()
    }

    private func clientBuilder() throws -> ClientBuilder {
        let data = dataDirectory.appendingPathComponent("data").path
        let cache = dataDirectory.appendingPathComponent("cache").path
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let builder = ClientBuilder()
            .sessionPaths(dataPath: data, cachePath: cache)
            .slidingSyncVersionBuilder(versionBuilder: .native)
            // Creates the account's cross-signing identity once, when none exists. An existing identity is never
            // replaced, so a new device keeps the account it is logging in to.
            .autoEnableCrossSigning(autoEnableCrossSigning: true)
            // The SDK default is `.manual`: a recovered device would keep showing locked messages. Fetch the one
            // room key from the backup when an event fails to decrypt, never the whole backup up front.
            .backupDownloadStrategy(backupDownloadStrategy: .afterDecryptionFailure)
            .setSessionDelegate(sessionDelegate: SessionTokenListener(store: store) { [weak self] renewed in
                Task { @MainActor in self?.tokensRenewed(renewed) }
            })
        #if os(iOS)
        // The notification extension opens the same crypto store to decrypt a push; each process holds the SDK's
        // cross-process lock under its own name, so neither advances the store under the other.
        return builder.crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: VerschluesselterAbruf.appHalter))
        #else
        return builder
        #endif
    }

    // Own sends need not move the unread count or the SDK room-list marker (#82, #93).
    private func sendevorschau(_ id: String, event: String?, txn: String?) {
        guard lastMessages.bestaetigt(id, event: event, txn: txn) else { return }
        raumLesestand.neu([id])
        lastMessages.lookAgain(id)
        planeRefresh()
    }

    private func start(_ client: Client) async throws {
        await stopSync()
        tearDown()
        self.client = client
        let empfang = SendevorschauListener { [weak self, weak client] id, event, txn in
            Task { @MainActor in
                guard let self, let client, self.client === client else { return }
                self.sendevorschau(id, event: event, txn: txn)
            }
        }
        let abo = try? await client.subscribeToSendQueueUpdates(listener: empfang)
        guard self.client === client else { abo?.cancel(); return }
        sendevorschauHandle = abo
        // Show attachment progress and resume queues parked by a previous run.
        client.enableSendQueueUploadProgress(enable: true)
        await client.enableAllSendQueues(enable: true)
        userID = try? client.userId()
        let service = try await client.syncService().withOfflineMode().withRoomListTimelineLimit(limit: Self.roomListWindow).finish()
        guard self.client === client else { return } // signed out in the meantime
        syncService = service
        authErrorHandle = try client.setDelegate(delegate: AuthErrorListener { [weak self] softLogout in
            Task { @MainActor in self?.sessionRejected(softLogout: softLogout) }
        })
        duplicateKeyHandle = client.subscribeToDuplicateKeyUploadErrors(listener: DuplicateKeyListener { [weak self] _ in
            Task { @MainActor in self?.duplicateKeyWarning = Self.duplicateKeyText }
        })
        starteSchluesselhilfe(client)
        Task {
            // Finish E2EE initialization first. A device that already holds the private cross-signing keys is signed
            // while its keys are uploaded, so the settings page must not read the state before that upload ran.
            await client.encryption().waitForE2eeInitializationTasks()
            await refreshKeyStatus()
            // A recovery that is open here but has no running backup is the one state in which this device holds
            // room keys the account's other devices cannot reach: their only automatic path is the server backup.
            // Turn the upload on without waiting for a button. Idempotent, and no key leaves the device.
            _ = await backupLageFuerRettung()
        }
        syncStateHandle = service.state(listener: SyncStateListener { [weak self] new in
            Task { @MainActor in self?.syncChanged(new) }
        })
        let list = try await service.roomListService().allRooms()
        guard self.client === client, !Task.isCancelled else { return }
        let listener = RoomListListener { [weak self] updates in self?.apply(updates) }
        listenEmpfaenger = listener
        let result = list.entriesWithDynamicAdapters(pageSize: Self.roomListPageSize, listener: listener)
        roomListResult = result
        _ = result.controller().setFilter(kind: RoomListEntriesDynamicFilterKind.all(filters: [.nonSpace, .nonLeft]))
        // A mute on the other device lands in the account's push rules; observe them so the row does not wait for the
        // next room-list change (the SDK has no listener for the app's own account-data types).
        pushRulesHandle = client.observeAccountDataEvent(eventType: .pushRules, listener: AccountDataChangeListener { [weak self] in
            Task { @MainActor in self?.otherDeviceRulesChanged() }
        })
        // Launched in the background (a push): the sync starts once the app comes to the front.
        if hintergrundSync.darfStarten { await service.start() }
        // A silence that ran out while this app was closed: clean it up and take its server rule back.
        Task { [weak self] in await self?.expireSilencesIfNeeded() }
        // Every session asks the bridges: the app's own start request runs before a later sign-in and finds no
        // session, so without this the service row stayed empty until the next app start. Forced: a sign-in within a
        // minute of the last answer (an expired session) must ask too.
        Task { [weak self] in await self?.refreshBridgeStatusIfNeeded(force: true) }
        await readLoginNames()
        await loadCockpitRegistration()
        startSettingsSync(client)
        if state == .connecting { state = .ready; syncReadyAt = Date() }
        // Started in the background (a background push): the client holds its stores open, so it pauses like one
        // that went to the background later.
        await pausiereImHintergrund(stoppeSync: false)
    }

    /// The device-to-device settings document. Read and written over the same client as everything else; the closures
    /// keep the controller away from the session and the SDK.
    private func startSettingsSync(_ client: Client) {
        guard let stored = session else { return }
        settingsSync?.stop()
        let sync = SettingsSync(
            host: SettingsSync.Host(
                preferences: preferences, defaults: defaults, deviceID: stored.deviceID,
                bookmarks: { [weak self] in self?.bookmarks ?? [] },
                addBookmark: { [weak self] roomID, eventID, at in
                    self?.addRemoteBookmark(roomID: roomID, eventID: eventID, at: at)
                },
                removeBookmark: { [weak self] eventID in self?.removeBookmark(id: eventID) },
                readMarks: { [weak self] in self?.readMarkValues() ?? [:] },
                applyReadMark: { [weak self] roomID, kind, at in self?.applyReadMark(roomID: roomID, kind: kind, at: at) },
                statusSeen: { [weak self] in self?.statusSeenValues() ?? [:] },
                applyStatusSeen: { [weak self] roomID, ids in
                    self?.applyRemoteStatusSeen(roomID: roomID, eventIDs: ids)
                },
                spielBestwert: { [defaults] in PlingyBestwert(defaults: defaults).eintrag },
                applySpielBestwert: { [defaults] eintrag in
                    let bestwert = PlingyBestwert(defaults: defaults)
                    bestwert.uebernehmen(eintrag)
                },
                spielStand: { [defaults] in PlingySpielstandAblage(defaults: defaults).lesen() },
                applySpielStand: { [defaults] stand in
                    PlingySpielstandAblage(defaults: defaults).schreiben(stand)
                }),
            load: { [weak self] in await self?.loadSettingsDocument() },
            save: { [weak self] text in await self?.saveSettingsDocument(text) ?? false },
            rereadMutes: { [weak self] in await self?.refreshRuleMutes() },
            rereadPolicy: { [weak self] in await self?.readPolicyFromOtherDevice() },
            log: { line in Self.log.error("\(line, privacy: .private)") })
        settingsSync = sync
        sync.onNotice = { [weak self] text in self?.settingsSyncNotice = text }
        preferences.onLocalChange = { [weak self] in self?.settingsSync?.localChangedSoon() }
        Task { [weak self] in
            guard let self, self.client === client else { return }
            await self.refreshRuleMutes()
            await sync.start()
        }
    }

    /// Reads the account's room mutes. One request, no content. A room without such a rule is not muted by hand; the
    /// service-side mute of a bridge is applied separately in `refreshSummaries`.
    func refreshRuleMutes() async {
        guard let stored = session else { return }
        let transport = ruleTransport
        let muted: Set<String>
        do {
            muted = try await PushRuleSync.readRoomMutes(homeserver: stored.homeserverURL,
                                                         accessToken: stored.accessToken, with: transport)
        } catch {
            return // the next beat asks again; the rows keep what they had
        }
        guard session == stored, !Task.isCancelled else { return }
        let changed = muted != mutedRooms || !muteListKnown
        mutedRooms = muted
        muteListKnown = true
        if changed { scheduleRefresh() }
    }

    private func loadSettingsDocument() async -> String? {
        guard let client else { return nil }
        return try? await client.accountData(eventType: Geraetesync.eventType)
    }

    private func saveSettingsDocument(_ text: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.setAccountData(eventType: Geraetesync.eventType, content: text)
            return true
        } catch {
            return false
        }
    }

    /// A push-rule change from another device: mute/unmute arrives as a room rule. Reload what the page shows and let
    /// the list recompute the rows.
    func otherDeviceRulesChanged() {
        guard session != nil else { return }
        Task { [weak self] in
            await self?.refreshRuleMutes()
            await self?.reloadNotificationPolicy()
        }
        scheduleRefresh()
    }

    /// The notification document has no listener of its own; the setting loop reads it now and then.
    private func readPolicyFromOtherDevice() async {
        guard session != nil, pendingPolicy == nil else { return }
        await reloadNotificationPolicy()
    }

    /// Offline mode brings the sync back by itself; an error or a termination ends it for good unless it is restarted.
    private func syncChanged(_ new: SyncServiceState) {
        guard syncService != nil, !needsSignIn else { return } // reported just before the sign-out or the stop below
        Self.log.info("sync \(String(describing: new), privacy: .public)")
        switch new {
        case .running:
            syncRunningSince = .now
            syncRestartTask?.cancel()
            state = .ready
            syncReadyAt = Date()
            lastMessages.retryFailed()
            refreshReactionSubscriptions()
        case .offline:
            state = .offline(Self.offlineText)
            slowDownSyncThatDoesNotHold()
        case .error, .terminated:
            state = .offline(Self.offlineText)
            restartSyncSoon()
        case .idle:
            break
        }
    }

    /// A hard rejection is final, so the sync stops and the inbox says what is needed instead of "no connection".
    /// A soft logout keeps the session and all its data: the SDK renews the token where it holds a refresh token and
    /// the running sync asks again, so the user sees at most the usual "reconnecting". Only a server that goes on
    /// refusing through `softLogoutLimit` needs a new sign-in. Nothing here deletes anything, that takes the user.
    func sessionRejected(softLogout: Bool = false, at now: ContinuousClock.Instant = .now) {
        guard session != nil else { return } // the token ends with the sign-out, too
        if softLogout {
            if let syncRunningSince, now - syncRunningSince >= Self.syncHoldTime { softLogoutSince = nil }
            // A server that came back without a renewal leaves no other trace than the silence since its last refusal.
            if let lastSoftLogout, now - lastSoftLogout > Self.softLogoutLimit { softLogoutSince = nil }
            lastSoftLogout = now
            let since = softLogoutSince ?? now
            softLogoutSince = since
            guard now - since >= Self.softLogoutLimit else { return }
        }
        needsSignIn = true
        state = .offline(Self.signInText)
        Task { await stopSync() }
    }

    /// The SDK renewed the access token. It only lives in memory there; the next start needs it from the store.
    func tokensRenewed(_ renewed: Session) {
        // Signed out in the meantime, or a late answer for the device before a new sign-in.
        guard var stored = session, stored.userID == renewed.userId, stored.deviceID == renewed.deviceId else { return }
        stored.accessToken = renewed.accessToken
        stored.refreshToken = renewed.refreshToken
        session = stored
        softLogoutSince = nil
        do {
            try store.save(stored)
        } catch {
            Self.log.error("renewed token not saved: \(String(describing: error), privacy: .private)")
        }
        #if os(iOS)
        saveExtensionSession(stored)
        saveExtensionChoices()
        #endif
    }

    /// In offline mode the SDK starts over as soon as the server answers. A server that answers but refuses the sync,
    /// as with a revoked token, would run that circle dozens of times a second, so repeated short runs take the backoff.
    private func slowDownSyncThatDoesNotHold() {
        guard let syncService, let syncRunningSince else { return }
        syncShortRuns = ContinuousClock.now - syncRunningSince < .seconds(10) ? syncShortRuns + 1 : 0
        guard syncShortRuns >= 3 else { return }
        syncShortRuns = 0
        Task {
            await syncService.stop()
            if self.syncService === syncService { restartSyncSoon() }
        }
    }

    private func restartSyncSoon() {
        guard let syncService, !needsSignIn, hintergrundSync.darfStarten else { return }
        // A start can report `running` right before it fails, so only a sync that held resets the backoff.
        if let syncRunningSince, ContinuousClock.now - syncRunningSince > Self.syncHoldTime { syncRestarts = 0 }
        syncRunningSince = nil
        let delay = Self.syncRestartDelay(attempt: syncRestarts)
        syncRestarts += 1
        syncRestartTask?.cancel()
        syncRestartTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, self.hintergrundSync.darfStarten else { return }
            await syncService.start()
        }
    }

    /// 2, 4, 8 … seconds, at most one minute.
    nonisolated static func syncRestartDelay(attempt: Int) -> Int { min(60, 2 << min(attempt, 5)) }

    /// The app leaves the screen: the sync stops, then the client pauses (send queues off, stores released), so the
    /// app holds no lock on the shared store when iOS suspends it. The caller keeps a background task open until this
    /// returns; `pause()` waits for the operations in flight.
    public func appImHintergrund() async {
        let schritt = hintergrundSync.wechsel(imVordergrund: false, syncDa: syncService != nil && !needsSignIn)
        if schritt == .anhalten { Self.log.info("sync stops for the background") }
        await pausiereImHintergrund(stoppeSync: schritt == .anhalten)
    }

    /// Back in front: the client takes its stores back, then the sync that `appImHintergrund` stopped starts again.
    public func appImVordergrund() async {
        let schritt = hintergrundSync.wechsel(imVordergrund: true, syncDa: syncService != nil && !needsSignIn)
        // Only the client still in use takes its stores back; one replaced meanwhile stays released and goes.
        let pausiert = Hintergrundpause.fortzusetzen(pausiert: pausierterClient, aktiv: client ?? recoveryClient)
        pausierterClient = nil
        let starteSync: (() async -> Void)? = schritt == .fortsetzen ? { [weak self] in
            guard let self else { return }
            Self.log.info("sync resumes in front")
            // Launched in the background, the sync was built with its listener but never started; otherwise
            // `appImHintergrund` stopped it together with the listener.
            if self.syncStateHandle == nil { await self.resumeSync() } else { await self.syncService?.start() }
        } : nil
        await Hintergrundpause.fortsetzen(pausiert: pausiert != nil,
                                          setzeFort: { [weak self] in if let pausiert { try await self?.setzeImSpeicherFort(pausiert) } },
                                          starteSync: starteSync,
                                          fehler: { Self.log.error("client resume failed: \(String(describing: $0), privacy: .private)") })
        // Private receipts of silent reads the background had no time for (Review L1); the front never waits for them.
        starteQuittungslauf()
    }

    /// Pauses the client that holds the stores once per background phase: the running one, or at the recovery gate
    /// the one waiting there (often while the user fetches the key from a password manager). Also at the end of a
    /// start or a gate that ran in the background.
    private func pausiereImHintergrund(stoppeSync: Bool) async {
        guard !hintergrundSync.darfStarten, pausierterClient == nil,
              let client = Hintergrundpause.ziel(client: client, wiederherstellung: recoveryClient) else {
            if stoppeSync { await stopSync() }
            return
        }
        pausierterClient = client
        _ = await Hintergrundpause.anhalten(stoppeSync: stoppeSync ? { [weak self] in await self?.stopSync() } : nil,
                                            pausiere: { [weak self] in try await self?.pausiereImSpeicher(client) },
                                            fehler: { Self.log.error("client pause failed: \(String(describing: $0), privacy: .private)") })
    }

    /// The client's pause in its line (#81): it runs only while `client` is still the paused one when its turn comes. A
    /// move to the front meanwhile (`appImVordergrund` clears `pausierterClient` before it resumes) drops it, so no
    /// pause lands after that resume and leaves the stores closed in front.
    private func pausiereImSpeicher(_ client: Client) async throws {
        let noch = { [weak self] () -> Bool in
            guard self?.pausierterClient === client else {
                Self.log.notice("client pause dropped, the app came to the front meanwhile")
                return false
            }
            return true
        }
        try await Hintergrundpause.nacheinander(speicherreihe, nurWenn: noch) {
            Self.log.notice("client pauses")
            try await client.pause()
        }
    }

    /// The client's resume in its line (#81): after any pause still on its way, never beside it.
    private func setzeImSpeicherFort(_ client: Client) async throws {
        try await Hintergrundpause.nacheinander(speicherreihe) {
            Self.log.notice("client resumes")
            try await client.resume()
        }
    }

    /// The end of an iOS background window: the paused client, if there still is one, pauses again in its line.
    private func pausiereNochPausierten() async {
        guard let pausiert = pausierterClient else { return }
        do { try await pausiereImSpeicher(pausiert) } catch {
            Self.log.error("client pause failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// The state listener goes first: a stop reports `terminated`, which must not restart the sync.
    private func stopSync() async {
        syncStateHandle?.cancel()
        syncStateHandle = nil
        syncRestartTask?.cancel()
        syncRestartTask = nil
        await syncService?.stop()
    }

    private func tearDown() {
        refreshTask?.cancel()
        laufenderRefresh = 0
        refreshWache?.cancel()
        refreshWache = nil
        listenMitgliedschaftTasks.values.forEach { $0.1.cancel() }
        listenMitgliedschaftTasks = [:]
        cockpitCheck?.cancel()
        cockpitCheck = nil
        cockpitFeed?.cancel()
        cockpitFeed = nil
        cockpitRegistration = nil
        trustedCockpitRegistration = nil
        cockpitProblem = nil
        preferences.onLocalChange = nil
        settingsSync?.stop()
        settingsSync = nil
        settingsSyncNotice = nil
        mutedRooms = []
        muteListKnown = false
        pushRulesHandle?.cancel()
        pushRulesHandle = nil
        sendevorschauHandle?.cancel()
        sendevorschauHandle = nil
        geleseneVorschau.removeAll()
        schluesselhilfeHandle?.cancel()
        schluesselhilfeHandle = nil
        schluesselGefragt.removeAll()
        keyWaitRefresh?.cancel()
        keyWaitRefresh = nil
        // Only the in-memory state: a normal start reloads the cache, while `logout` removes file and key below.
        sprachvorschauLauf?.abbrechen()
        lastMessages.reset()
        joinTask?.cancel()
        joinTask = nil
        followedJoins = []
        bridgeFetchTask?.cancel()
        bridgeFetchTask = nil
        muteReadTask?.cancel()
        muteReadTask = nil
        pushRuleTask?.cancel()
        pushRuleTask = nil
        remotePolicyTask?.cancel()
        remotePolicyTask = nil
        policyReadTask?.cancel()
        policyReadTask = nil
        policySave?.cancel()
        policySave = nil
        pendingPolicy = nil
        policyHeardFromServer = false
        ruleFailureTold = false
        choiceAwaitsRules = false
        pushRulesAskedAgain = false
        pushRuleTarget = nil
        pushRuleRetryAt = nil
        pushRuleRetryWait = Self.firstRuleRetry
        policyReadAt = nil
        pushRuleState = .idle
        bridgeSchedule = BridgeRoomSchedule()
        refreshGeneration += 1 // a refresh still running must not bring rooms or cached texts back
        listenEmpfaenger?.beenden()
        listenEmpfaenger = nil
        roomListResult = nil
        roomListPages = 1
        syncRestartTask?.cancel() // a report of the old service can still have queued a restart during the stop
        syncRestartTask = nil
        authErrorHandle?.cancel()
        authErrorHandle = nil
        duplicateKeyHandle?.cancel()
        duplicateKeyHandle = nil
        needsSignIn = false
        signInReason = nil
        keyStatus = nil
        keySetup = nil
        discardPendingRecoveryKey()
        recoveryClient = nil
        recoveryRequired = false
        newRecoveryKey = nil
        keySetupProgress = nil
        keySetupError = nil
        keySetupBusy = geraetReparaturLaeuft
        duplicateKeyWarning = nil
        syncRestarts = 0
        syncRunningSince = nil
        syncShortRuns = 0
        softLogoutSince = nil
        syncService = nil
        client = nil
        cancelReactionSubscriptions()
        sdkRooms = []
        sdkRoomIDs = []
        mitgliedschaftGelesen = []
        sdkRoomIndex = [:]
        raumLesestand.leeren()
        lesestandSitzung += 1
        rooms = []
        retryRan = false
        orphansRan = false
        cleanupInFlight = false
        if !bridgeAnswers.isEmpty { bridgeAnswers = [] }
        if ersteRaumlisteDa { ersteRaumlisteDa = false }
        if !tippendeRaeume.isEmpty { tippendeRaeume = [] }
        typingHandles.values.forEach { $0.cancel() }
        typingHandles = [:]
        typingAblauf.values.forEach { $0.cancel() }
        typingAblauf = [:]
        ausgang.raeumen()
        conversation = nil
        beendeWarmeChats()
        selectedRoomID = nil
        initialLoadDone = false
    }

    private func apply(_ updates: [RoomListEntriesUpdate]) {
        // Cancellation alone does not stop an awaited detached SDK read. An older summary may never republish
        // its joined snapshot after this diff, especially while scrolling postpones the replacement refresh.
        refreshGeneration += 1
        Diff.apply(updates, to: &sdkRooms) { $0 }
        // Only the rooms a diff brings in are asked for their id (issue #87): asking all of them on every diff was a
        // synchronous SDK call per room on the main thread, and a sync catching up sends many diffs.
        var genannt: [String] = []
        Diff.apply(updates, to: &sdkRoomIDs) { room in
            let id = room.id()
            genannt.append(id)
            return id
        }
        sdkRoomIndex = Dictionary(zip(sdkRoomIDs, sdkRooms), uniquingKeysWith: { _, neu in neu })
        // Only listed ids, once per diff. Even scrolling must not postpone a proven own leave.
        aktualisiereListenmitgliedschaften(nur: Set(genannt))
        raumLesestand.neu(genannt)
        #if DEBUG
        labDiffRaeume?(genannt)
        #endif
        refreshReactionSubscriptions()
        // The list hands out one page at a time and stops there until it is asked for the next one.
        if sdkRooms.count >= Int(Self.roomListPageSize) * roomListPages {
            roomListPages += 1
            roomListResult?.controller().addOnePage()
        }
        planeRefresh()
    }

    /// Coalesces bursts of refresh requests into one summary refresh. Anything but a room list diff may have changed
    /// what every room shows, so it reads all rooms again.
    private func scheduleRefresh() {
        raumLesestand.alleNeu()
        planeRefresh()
    }

    private func planeRefresh() {
        let seit = refreshWartetSeit ?? .now
        refreshWartetSeit = seit
        // One refresh at a time (issue #87): a request during a running pass is noted above and served right after it.
        // Starting a second pass beside it read and walked every room again on the main thread while the first one
        // was still awaiting its SDK reads; under a sync backlog the start of build 1974 did little else.
        guard !refreshLaeuft else {
            wacheUeberRefresh()
            return
        }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            // A list being scrolled must not be re-sorted and re-diffed under the finger: one dropped frame per sync
            // update was the report. The refresh runs as soon as the scroll phase ends; data and badges are unaffected.
            // Each request restarts the short wait, but never past `refreshHoechstwartezeit` since the first one: a
            // busy account sends diffs faster than the wait, and the list stood still (report 16.11.2026).
            // In a busy phase the passes also keep their spacing (`refreshAbstand`).
            while !Task.isCancelled {
                guard let self else { return }
                let pausiert = self.sollRefreshAufschieben(seit: seit)
                let stille = Self.refreshStille
                let rest = max(.zero, seit + Self.refreshHoechstwartezeit - .now)
                let stufe = self.naechsteRefreshStufe(seit: seit, ohnePause: rest <= stille)
                let sperre = self.letzterRefreshStart.map { max(.zero, $0 + Self.refreshAbstand(stufe) - .now) } ?? .zero
                try? await Task.sleep(for: pausiert ? .milliseconds(150) : max(min(stille, rest), sperre))
                guard !Task.isCancelled else { return }
                if self.sollRefreshAufschieben(seit: seit) { continue }
                self.refreshStufe = stufe
                self.letzterRefreshStart = .now
                self.refreshWartetSeit = nil
                self.refreshNummer += 1
                let nummer = self.refreshNummer
                self.laufenderRefresh = nummer
                await self.refreshSummaries()
                guard self.laufenderRefresh == nummer else { return }
                self.laufenderRefresh = 0
                self.refreshWache?.cancel()
                self.refreshWache = nil
                self.letztesRefreshEnde = .now
                // Asked for again while it ran: the next pass follows, its wait counted from that first request.
                if self.refreshWartetSeit != nil { self.planeRefresh() }
                return
            }
        }
    }

    /// A pass that hangs on an SDK or server read must not hold the list: after `refreshHaengegrenze`, a request that
    /// waits starts the next pass beside it, as every request did before issue #87. The newer pass supersedes the
    /// hanging one (`refreshGeneration`); its late end changes nothing.
    private func wacheUeberRefresh() {
        guard refreshWache == nil else { return }
        let nummer = laufenderRefresh
        refreshWache = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshHaengegrenze)
            guard !Task.isCancelled, let self else { return }
            self.refreshWache = nil
            guard self.laufenderRefresh == nummer, self.refreshWartetSeit != nil else { return }
            self.laufenderRefresh = 0
            self.planeRefresh()
        }
    }

    /// No newer refresh has started or been asked for since `generation` began: its rows are the ones to show.
    private func istNeuesterRefresh(_ generation: Int) -> Bool {
        generation == refreshGeneration && (refreshWartetSeit == nil || !refreshLaeuft)
    }

    nonisolated static var refreshHoechstwartezeit: Duration { .milliseconds(400) }
    /// The pause after the last request that starts a refresh.
    nonisolated static var refreshStille: Duration { .milliseconds(80) }
    /// How long a pass may run before a waiting request starts the next one beside it (`wacheUeberRefresh`).
    nonisolated static var refreshHaengegrenze: Duration { .seconds(3) }
    /// A request this soon after the end of the last pass belongs to a busy phase.
    nonisolated static var refreshDichte: Duration { .seconds(1) }
    /// The highest busy step: passes then start at most every 1.6 s.
    nonisolated static var refreshStufen: Int { 3 }

    /// The least time between the starts of two passes on busy step `stufe`: none, 0.4, 0.8, 1.6 s.
    ///
    /// Every pass walks all rooms on the main thread and every publication redraws the list and the rail. After a
    /// start the requests keep coming for many seconds (room list pages, last-message checks, a sync catching up), and
    /// two to three publications per second left the main thread of build 1974 busy for a quarter of its time and more
    /// under load (issue #87). While requests keep coming without a pause, or within a second after a pass, each pass
    /// raises the step; the first quiet second sets it back to none, so a single new message still shows after the
    /// short pause. The rows end with the same order, messages and counts; a busy phase only skips states in between.
    nonisolated static func refreshAbstand(_ stufe: Int) -> Duration {
        stufe <= 0 ? .zero : refreshHoechstwartezeit * (1 << (stufe - 1))
    }

    /// The busy step a pass for requests since `seit` runs on. `ohnePause`: the requests came without a pause until
    /// the ceiling.
    private func naechsteRefreshStufe(seit: ContinuousClock.Instant, ohnePause: Bool) -> Int {
        let dicht = letztesRefreshEnde.map { seit - $0 < Self.refreshDichte } ?? false
        return ohnePause || dicht ? min(refreshStufe + 1, Self.refreshStufen) : 0
    }

    /// True while a list scrolls or the user is actively typing (capped at `TippAktivitaet.hoechstDauer`).
    func sollRefreshAufschieben(seit: ContinuousClock.Instant, jetzt: ContinuousClock.Instant = .now) -> Bool {
        scrollPause || tippAktivitaet.pausiertRefresh(seit: seit, jetzt: jetzt)
    }

    /// True while a list scrolls. `MN_OHNE_SCROLLPAUSE` is the lab's before-measurement and never set by the app.
    private var scrollPause: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_OHNE_SCROLLPAUSE"] == "1" { return false }
        #endif
        return ScrollActivity.shared.active
    }

    /// A superseded refresh may still show its rows when nothing newer was shown for a second and the session's rooms
    /// are still there: the latest message and reaction reach the row while a bridge keeps sending diffs.
    private func zeigtUeberholt(_ generation: Int, sitzung: Int) -> Bool {
        guard sitzung == lesestandSitzung, generation > gezeigteGeneration else { return false }
        guard let zuletztGezeigt else { return true }
        return ContinuousClock.now - zuletztGezeigt > .seconds(1)
    }

    func refreshSummaries() async {
        joinBridgeInvites()
        refreshGeneration += 1
        let generation = refreshGeneration
        let sitzung = lesestandSitzung
        var next: [RoomSummary] = []
        next.reserveCapacity(sdkRooms.count)
        var lookUps: [LastMessageResolver<LastMessageSource>.Candidate] = []
        // The SDK reads run away from the main actor: a 300-room refresh in one turn froze the interface for hundreds
        // of milliseconds and a chat switch had to wait behind it. Only rooms a diff named, or all after any other
        // trigger, are read; the rest keep their last read.
        let auftrag = raumLesestand.auftrag()
        let idsImAuftrag = Raumliste.eindeutigeIDs(sdkRoomIDs, anzahl: sdkRoomIndex.count)
        let eintraege = idsImAuftrag.map { id in
            let eingaben = RaumLesestand<RoomSummary>.Eingaben(art: bridgeRooms.type(of: id), ref: bridgeRooms.ref(of: id),
                                                               gefunden: lastMessages.found[id])
            return (id, sdkRoomIndex[id].map(Zimmerbox.init), eingaben, raumLesestand.gespeichert(id, eingaben: eingaben, auftrag: auftrag),
                    raumLesestand.vorher(id)?.lookUpMarker?.bestaetigt)
        }
        let roh = await Task.detached(priority: .userInitiated) { () -> [RoomSummary?] in
            var werte: [RoomSummary?] = []
            werte.reserveCapacity(eintraege.count)
            for (_, zimmer, eingaben, gespeichert, vorher) in eintraege {
                if let gespeichert { werte.append(gespeichert); continue }
                guard let zimmer else { werte.append(nil); continue }
                werte.append(await Self.summary(for: zimmer, bridgeType: eingaben.art, bridgeRef: eingaben.ref,
                                                found: eingaben.gefunden, vorher: vorher))
            }
            return werte
        }.value
        #if DEBUG
        await labNachRaumLesung?()
        #endif
        // Stored also when a diff superseded this refresh: otherwise a full read under a steady stream of diffs starts
        // over each time and never ends (report 16.11.2026). `RaumLesestand` keeps the newer diff's marks and never
        // lets this read replace a later one; only publishing below waits for the newest refresh.
        if sitzung == lesestandSitzung {
            var gelesen: [String: (RoomSummary?, RaumLesestand<RoomSummary>.Eingaben)] = [:]
            for ((id, _, eingaben, gespeichert, _), wert) in zip(eintraege, roh) where gespeichert == nil {
                gelesen[id] = (wert, eingaben)
            }
            raumLesestand.speichere(gelesen, behalte: Set(sdkRoomIndex.keys), auftrag: auftrag)
        }
        // Keep superseded reads, but let the newer pass derive and publish the rows (#87).
        guard istNeuesterRefresh(generation) || zeigtUeberholt(generation, sitzung: sitzung) else { return }
        let now = Date()
        let ghosts = eigeneGhosts
        for ((id, zimmer, _, _, _), summary) in zip(eintraege, roh) {
            guard let room = zimmer?.raum, var summary else { continue }
            // A logout still owes this room, or it belongs to a network without a login: it stays out of the list
            // until the server confirmed the leave (docs/MEHRFACHKONTEN.md, "Abmelden").
            // A logged-out login's rooms are only hidden until the same account answers again.
            guard !cleanup.hides(id), !hiddenRooms.hides(id) else { continue }
            summary.loginID = loginFor(summary)
            // The service's mute is the silence for a bridged chat with no local choice; a past end lifts it.
            let serviceMute = bridgeRooms.serviceMute(of: id)
            summary.applyServiceMute(serviceMute, at: now)
            if let serviceMute, serviceMute.mutedUntil > 0 {
                if serviceMute.isMuted(at: now) {
                    scheduleServiceMuteExpiry(roomID: id, state: serviceMute)
                } else {
                    // The end passed while the app was closed: lift the rule and forget the state.
                    serviceMuteExpiry[id]?.task.cancel()
                    serviceMuteExpiry[id] = nil
                    if await setMuted(id, false) {
                        bridgeRooms.setServiceMute(nil, for: id)
                        summary.isMuted = false
                    }
                }
            } else if let serviceMute, serviceMute.mutedUntil == 0 {
                serviceMuteExpiry[id]?.task.cancel()
                serviceMuteExpiry[id] = nil
            }
            if let live = letzteReaktionen[summary.id], let msgZeit = summary.timestamp, msgZeit > live.date {
                letzteReaktionen[summary.id] = nil
            }
            if let watermark = readWatermarks[summary.id] {
                RoomUnread.applyWatermark(to: &summary, watermark: watermark,
                                          neuesteAktivitaet: letzteReaktionen[summary.id]?.date, gelesenesEreignis: geleseneVorschau[summary.id])
            }
            // A message under the user's own ghost reads what came before it (review K2), before the mode derives
            // `unread` from the counts below.
            wendeGhostRegelAn(&summary, ghosts: ghosts)
            if markedUnread[summary.id] != nil {
                summary.isMarkedUnread = true
                summary.unread = max(summary.unread, 1)
            }
            if let marker = summary.lookUpMarker, let source = lookUpSource(for: room, id: id, gelistet: marker.abgleich) {
                lookUps.append(.init(id: id, marker: marker, source: source))
            }
            next.append(summary)
        }
        // A newer refresh superseded this; it still publishes when the rows have waited too long (`zeigtUeberholt`).
        guard istNeuesterRefresh(generation) || zeigtUeberholt(generation, sitzung: sitzung) else { return }
        let previous = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        // The account's room mutes decide the row; a service mute of a bridge stays in force next to them.
        if muteListKnown {
            let muted = mutedRooms
            let at = Date()
            for index in next.indices {
                let serviceMuted = bridgeRooms.serviceMute(of: next[index].id)?.isMuted(at: at) ?? false
                next[index].isMuted = muted.contains(next[index].id) || serviceMuted
            }
        }
        // The app's own push rules are the modes it writes to the server. A mentions-only rule means the server
        // reports notification_count 0 for ordinary messages, so that count must not clear the row.
        for index in next.indices {
            Self.applyUnreadMode(to: &next[index], policy: preferences.notificationPolicy)
            next[index].wendeReaktionsregelAn(zeigtText: notificationPolicy.preview(for: next[index].network) == .text,
                                              eigeneGhosts: ghosts)
        }
        Self.markImported(&next, now: Date())
        // A room the service deleted leaves the list; a Matrix admin kick keeps its row with a note.
        await applyRemovals(to: &next, previous: rooms)
        // applyRemovals awaits the server; a newer refresh must not be overwritten by this one.
        guard istNeuesterRefresh(generation) || zeigtUeberholt(generation, sitzung: sitzung) else { return }
        if generation != refreshGeneration {
            // Rooms a later diff removed stay out; the newer refresh brings the rest up to date.
            next.removeAll { sdkRoomIndex[$0.id] == nil }
        }
        gezeigteGeneration = generation
        zuletztGezeigt = .now
        // A room that is gone needs no delete guard; a room still there keeps it only for its cooldown.
        let ids = Set(next.map(\.id))
        let deleteNow = ContinuousClock.now
        deleteOrders = deleteOrders.filter { id, sent in
            ids.contains(id) && !Self.maySendDelete(last: sent, now: deleteNow, cooldown: deleteOrderCooldown)
        }
        let jetzt = Date()
        show(InboxOrder.sorted(next, section: \.section, date: { $0.anzeigezeit(jetzt: jetzt) }, id: \.id))
        if !ersteRaumlisteDa, syncRunningSince != nil, sdkRooms.count < Int(Self.roomListPageSize) * roomListPages {
            ersteRaumlisteDa = true
        }
        // A logout's failed leaves and a network without a login are handled once the list is there; the hidden
        // rooms above never reach it.
        await runStartupCleanupIfNeeded()
        announceReadTransitions(previous: previous, next: next)
        pruneReadMarks()
        saveNotificationSources()
        #if os(iOS)
        saveExtensionChoices()
        #endif
        lastMessages.look(at: lookUps)
        fetchBridgeRoomsIfDue()
        readBridgeMutesIfDue()
        logBridgeCounts()
        logActivityCounts()
        followRoomsWithPushRules()
        if initialLoadDone {
            notifyAboutNewMessages(previous: previous)
        } else if !next.isEmpty {
            initialLoadDone = true
            let ms = (ContinuousClock.now - createdAt).components
            Logger(subsystem: "org.example.pling", category: "perf")
                .info("room list visible \(ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000, privacy: .public) ms after launch, rooms \(next.count, privacy: .public)")
        }
        onUnreadChange?()
        if let pending = pendingSelection, sdkRoomIndex[pending.roomID] != nil {
            pendingSelection = nil
            selectedRoomID = nil
            selectRoom(id: pending.roomID, focusEventID: pending.focusEventID, silentOpen: pending.silentOpen,
                       fromNotification: pending.fromNotification)
        }
    }

    // MARK: Reaktionen

    /// One sync subscription per joined room for `m.reaction`. The SDK reports these from sync only, never from
    /// pagination, so the first sync and older history cannot produce a hint; the persisted ids guard a reconnect.
    private func refreshReactionSubscriptions() {
        guard state == .ready, userID != nil else { return }
        let ids = Set(sdkRoomIndex.keys)
        for (id, handle) in reactionHandles where !ids.contains(id) {
            handle.cancel()
            reactionHandles[id] = nil
            reactionListeners[id] = nil
            redactionListeners.removeValue(forKey: id)?.handle.cancel()
        }
        for id in ids where reactionHandles[id] == nil {
            guard let room = sdkRoomIndex[id] else { continue }
            let listener = ReaktionsListener()
            listener.onEvent = { [weak self] event in
                Task { @MainActor [weak self] in self?.reactionArrived(roomID: id, event: event) }
            }
            reactionListeners[id] = listener
            reactionHandles[id] = room.subscribeToMessageLikeEvents(
                eventType: messageLikeEventTypeFromString(s: "m.reaction"), listener: listener)
            let ruecknahme = ReaktionsListener()
            ruecknahme.onEvent = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.raumLesestand.verwerfe(id)
                    self?.lastMessages.nachAktualisierung(id)
                    self?.planeRefresh()
                }
            }
            redactionListeners[id] = (ruecknahme, room.subscribeToMessageLikeEvents(
                eventType: messageLikeEventTypeFromString(s: "m.room.redaction"), listener: ruecknahme))
        }
    }

    private func cancelReactionSubscriptions() {
        for (_, handle) in reactionHandles { handle.cancel() }
        reactionHandles = [:]
        reactionListeners = [:]
        for (_, eintrag) in redactionListeners { eintrag.handle.cancel() }
        redactionListeners = [:]
    }

    /// A live reaction arrived. Cheap gates run before any look-up: own reactions, old sync replays, muted or archived
    /// chats, snoozes, the device pause, the notification policy and the switch cost nothing and leave no entry in the
    /// device's seen list.
    private func reactionArrived(roomID: String, event: RoomMessageLikeEvent) {
        // Any reaction, an own one too, may now be the newest thing the chat list shows for this room.
        lastMessages.lookAgain(roomID)
        guard state == .ready, let eigen = userID, session != nil else { return }
        guard let eingang = Reaktionsereignis(contentJSON: event.contentJson, eventID: event.eventId,
                                              sender: event.sender, timestamp: event.timestamp) else { return }
        guard eingang.sender != eigen else { return }
        if letzteReaktionen[roomID].map({ eingang.timestamp >= $0.date }) ?? true {
            letzteReaktionen[roomID] = (eventID: eingang.eventID, date: eingang.timestamp)
        }
        // After a long pause the delta sync can deliver events that are already old; the phone pushed those. Only a
        // live moment is worth a toast or a Mac notification.
        guard let bereit = syncReadyAt,
              ReaktionshinweisRegel.istFrisch(eingang.timestamp, syncBereit: bereit) else { return }
        guard !reactionSeen.enthaelt(eingang.eventID), !reactionInFlight.contains(eingang.eventID) else { return }
        guard let room = rooms.first(where: { $0.id == roomID }) else { return }
        guard notificationPolicy.reactionsEnabled, !room.isMuted, !room.isArchived,
              !preferences.isSnoozed(roomID), !preferences.isPaused() else { return }
        guard richtlinieErlaubt(room) else { return }

        reactionInFlight.insert(eingang.eventID)
        Task { [weak self] in
            guard let self else { return }
            defer { self.reactionInFlight.remove(eingang.eventID) }
            // Without a target there is no proof that the message is the user's own; no entry is written, so a later
            // replay may try again instead of losing the hint forever.
            guard let ziel = await self.reactionTarget(roomID: roomID, eventID: eingang.zielEventID) else { return }
            guard let aktuell = self.rooms.first(where: { $0.id == roomID }) else { return }
            let sichtbar = self.reactionMessageVisible(roomID: roomID, eventID: eingang.zielEventID)
            let lage = ReaktionshinweisLage(reaktionenAn: self.notificationPolicy.reactionsEnabled,
                                            stumm: aktuell.isMuted, archiviert: aktuell.isArchived,
                                            zurueckgestellt: self.preferences.isSnoozed(roomID),
                                            pausiert: self.preferences.isPaused(),
                                            richtlinieErlaubt: self.richtlinieErlaubt(aktuell),
                                            chatSichtbar: sichtbar)
            let grund = ReaktionshinweisRegel.grund(eingang, eigenUserID: eigen, ziel: ziel, lage: lage)
            guard grund == nil || grund == .chatSichtbar else { return }
            // A hint that the open chat already shows is handled; the event must not speak again after a replay.
            self.reactionSeen.merke(eingang.eventID)
            guard grund == nil else { return }
            let person = await self.reactionPerson(roomID: roomID, userID: eingang.sender)
            self.onReactionHint?(Reaktionshinweis(id: eingang.eventID, roomID: roomID, roomName: aktuell.name,
                                                  network: aktuell.network, person: person, emoji: eingang.emoji,
                                                  bezug: ziel.bezug, zielEventID: ziel.eventID,
                                                  timestamp: eingang.timestamp))
        }
    }

    /// The same policy gate the Mac uses for a message: only a room this device can judge is silenced by the setting.
    private func richtlinieErlaubt(_ room: RoomSummary) -> Bool {
        !(policyHeardFromServer
          && notificationPolicy.allowsLocally(room, mentioned: false) == false
          && PushRuleSync.isCertain(room, index: bridgeRooms))
    }

    /// The open chat counts as visible only when the reacted-to row is really loaded; otherwise the toast is the only
    /// way to find out where something happened.
    private func reactionMessageVisible(roomID: String, eventID: String) -> Bool {
        guard isRoomVisible?(roomID) == true, let conversation, conversation.roomID == roomID else { return false }
        return conversation.rows.contains {
            if case .message(let message) = $0 { return message.eventID == eventID }
            return false
        }
    }

    /// The reacted-to message: from the open timeline when it is there, else a focused read-only timeline. The focused
    /// path sends no receipt and reports no undecryptable events (`docs/MCP-PLAN.md` §3); without an answer the hint is
    /// dropped rather than guessed.
    private func reactionTarget(roomID: String, eventID: String) async -> Reaktionsziel? {
        if let cached = reactionTargets[eventID] { return cached }
        let ziel: Reaktionsziel?
        if let conversation, conversation.roomID == roomID,
           let message = conversation.rows.compactMap({ row -> ChatMessage? in
               if case .message(let message) = row { return message }
               return nil
           }).first(where: { $0.eventID == eventID }) {
            ziel = Reaktionsziel(eventID: eventID, istEigene: message.isOwn,
                                 bezug: ReaktionshinweisText.bezug(kind: message.kind, body: message.body))
        } else {
            ziel = await focusedReactionTarget(roomID: roomID, eventID: eventID)
        }
        if let ziel {
            reactionTargets[eventID] = ziel
            reactionTargetOrder.append(eventID)
            while reactionTargetOrder.count > 100 {
                reactionTargets[reactionTargetOrder.removeFirst()] = nil
            }
        }
        return ziel
    }

    private func focusedReactionTarget(roomID: String, eventID: String) async -> Reaktionsziel? {
        guard let room = sdkRoomIndex[roomID] else { return nil }
        return await Self.first(within: .seconds(3)) {
            guard let timeline = try? await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: .event(eventId: eventID, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)),
                filter: .all, internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled,
                reportUtds: false)),
                let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventID),
                case .msgLike(let message) = item.content else { return nil }
            let gemappt = SDKMapping.kind(message.kind)
            return Reaktionsziel(eventID: eventID, istEigene: item.isOwn,
                                 bezug: ReaktionshinweisText.bezug(kind: gemappt.kind, body: gemappt.body))
        }
    }

    /// The reacting person's name, without the service suffix bridges append. No name is a localpart, never an
    /// invented one.
    private func reactionPerson(roomID: String, userID: String) async -> String {
        if let conversation, conversation.roomID == roomID,
           let name = conversation.absenderNamen[userID], !name.isEmpty {
            let sauber = Self.cleanedName(name)
            if sauber != "Jemand" { return sauber }
        }
        if let room = sdkRoomIndex[roomID], let member = try? await room.member(userId: userID),
           let name = member.displayName, !name.isEmpty {
            let sauber = Self.cleanedName(name)
            if sauber != "Jemand" { return sauber }
        }
        let localpart = userID.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? userID
        return Self.cleanedName(localpart)
    }

    nonisolated static func cleanedName(_ name: String) -> String {
        let ohneDienst = name.replacingOccurrences(
            of: #"\s*\((WA|Signal|Slack|Telegram|Messenger|Instagram|Discord|LinkedIn)\)\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        let sauber = Fremdtext.saeubere(ohneDienst, grenze: Fremdtext.reaktionNameGrenze)
        return sauber.isEmpty ? "Jemand" : sauber
    }

    /// A message for this room reaches the user in the open chat, not as a notification: the host plays its in-app
    /// sound for it, and the push in front stays without its own (iPhone `PushDelegate`).
    public func istOffenerChatMitAppTon(_ roomID: String) -> Bool {
        isRoomVisible?(roomID) == true && conversation?.isFocused != true
    }

    private func meldungErlaubt(_ room: RoomSummary, mentioned: Bool) -> Bool {
        // A silence is the user's explicit order and needs no room certainty, unlike a type switch.
        if notificationPolicy.mutes(room) { return false }
        return !(policyHeardFromServer && preferences.notificationPolicy?.allowsLocally(room, mentioned: mentioned) == false
          && PushRuleSync.isCertain(room, index: bridgeRooms))
    }

    func notifyAboutNewMessages(previous: [String: RoomSummary]) {
        for room in rooms where Self.shouldNotify(room, previous: previous[room.id]) {
            if room.isMuted || room.isArchived || preferences.isSnoozed(room.id) || preferences.isPaused()
                || notificationPolicy.mutes(room) { continue }
            #if os(iOS) // only the notification extension reads this cache, and it also runs for the chat on screen
            cacheNotification(for: room)
            #endif
            let mentioned = room.mentions > previous[room.id]?.mentions ?? 0
            // A timeline around one message never receives new ones, the user would not see this one arrive.
            if istOffenerChatMitAppTon(room.id) {
                // Same rule as for the notification: a chat the policy silences gets no in-app sound either.
                if meldungErlaubt(room, mentioned: mentioned) { onNachrichtImOffenenChat?(room.id) }
                continue
            }
            if !meldungErlaubt(room, mentioned: mentioned) { continue }
            onNotify?(room.id, room.notificationSource, room.lastSender ?? room.name, room.previewText, true)
        }
    }

    /// Leaves a room's last message for the notification extension, bound to the event it belongs to. Without that
    /// proof the entry goes away: an older event's text under the next push's sender was the repeated message from
    /// build 294, and a guessed id can bind the same text to a second message of the same second.
    private func cacheNotification(for room: RoomSummary) {
        guard Self.darfZwischenspeichern(room, policy: notificationPolicy),
              let eventID = notificationEventID(for: room), !room.previewText.isEmpty else {
            extensionSpiegel.removeNotification(roomID: room.id)
            return
        }
        extensionSpiegel.saveNotification(roomID: room.id, eventID: eventID,
                                          title: room.lastSender ?? room.name,
                                          // The line the notification shows: for a key notice the sender's text is empty.
                                          body: room.previewText)
    }

    /// For the comparison with the bridges' portals at the first real start, so it stays readable afterwards.
    private func logBridgeCounts() {
        let counts = BridgeRoomCounts(rooms: rooms, index: bridgeRooms)
        guard counts != loggedBridgeCounts else { return }
        loggedBridgeCounts = counts
        counts.log(to: Logger(subsystem: "org.example.pling", category: "bridge"))
    }

    private func logActivityCounts() {
        let counts = RoomActivityCounts(rooms: rooms)
        guard counts != loggedActivityCounts else { return }
        loggedActivityCounts = counts
        counts.log(to: Logger(subsystem: "org.example.pling", category: "bridge"))
    }

    private func lookUpSource(for room: Room, id: String, gelistet: LastMessagePage.Vorgaenger? = nil) -> LastMessageSource? {
        guard let session else { return nil }
        let (homeserver, token, http) = (session.homeserverURL, session.accessToken, Self.http)
        return LastMessageSource(room: room, page: { from in
            try await LastMessageEvents.fetch(homeserver: homeserver, roomID: id, accessToken: token, from: from) {
                try await http.data(for: $0)
            }
        }, gelistet: gelistet)
    }

    /// Reads the choices here, after the awaits above: a choice made during a refresh is not lost.
    func show(_ next: [RoomSummary]) {
        let cockpitRoom = registeredCockpitRoomID
        // A registered room this device had not joined yet, or one that failed: check again on a room-list change.
        if cockpitRegistration != nil, trustedCockpitRegistration == nil || cockpitFeed == nil { scheduleCockpitCheck() }
        var gefiltert = aktuelleListenmitglieder(next).filter { !hiddenRooms.hides($0.id) && $0.id != cockpitRoom }.map { room in
            var room = room
            room.isFollowed = FollowedChat.resolve(detected: room.isFollowedByDetection, choice: preferences.followChoices[room.id])
            return room
        }
        scheduleKeyWaitRefresh()
        // A stored voice short version survives the refresh; only the exact message it was read from receives it.
        sprachvorschauLauf?.ladeFallsNoetig()
        sprachvorschauLauf?.wendeAn(&gefiltert)
        // Only the rows the user can see are processed; hidden chats wait until they are visible again.
        sprachvorschauLauf?.anbieten(sichtbareRaeume(in: gefiltert))
        // A refresh that changed nothing must not redraw the whole inbox; the list diff over hundreds of rows
        // was one of the occasional long main-thread blocks.
        guard gefiltert != rooms else { return }
        rooms = gefiltert
        if let offen = conversation, let aktuell = gefiltert.first(where: { $0.id == offen.roomID }) {
            let reaktionID = aktuelleReaktion(fuer: aktuell)?.eventID
            if offen.aktualisiereServerStand(unreadOnServer: aktuell.unreadOnServer,
                                             unreadMessages: aktuell.unreadMessages,
                                             isMarkedUnread: aktuell.isMarkedUnread,
                                             reaktionEventID: reaktionID,
                                             hatUngelesen: aktuell.hasUnread,
                                             stummOderFeed: aktuell.isMuted || aktuell.isStatusFeed),
               isRoomVisible?(offen.roomID) == true {
                Task { [weak offen] in
                    guard let offen else { return }
                    await offen.warteAufAufbau()
                    await offen.markRead()
                }
            }
        }
        updateBadgeState()
        pruneServiceFilter()
        scheduleStatusPreviews()
        typingAbonnieren()
    }

    /// Whether someone in this room types right now (list preview).
    public func tippt(roomID: String) -> Bool { tippendeRaeume.contains(roomID) }

    /// Subscribes to typing for the top of the list. Every room needs its own listener; hundreds would cost more
    /// than the preview is worth, so the first 30 rows of the current list are covered. A ceiling, not a promise.
    private func typingAbonnieren() {
        let gewuenscht = Set(rooms.prefix(30).map(\.id))
        for (id, handle) in typingHandles where !gewuenscht.contains(id) {
            handle.cancel()
            typingHandles[id] = nil
            typingAblauf[id]?.cancel()
            typingAblauf[id] = nil
            if tippendeRaeume.contains(id) { tippendeRaeume.remove(id) }
        }
        for id in gewuenscht where typingHandles[id] == nil {
            guard let room = sdkRoomIndex[id] else { continue }
            typingHandles[id] = room.subscribeToTypingNotifications(listener: TypingListener { [weak self] ids in
                Task { @MainActor [weak self] in self?.setzeTippen(roomID: id, ids: ids) }
            })
        }
    }

    @MainActor
    private func setzeTippen(roomID: String, ids: [String]) {
        let fremde = ids.filter { $0 != userID }
        typingAblauf[roomID]?.cancel()
        typingAblauf[roomID] = nil
        // Written only on a real change: every write tells each row and the chat header to look again.
        guard !fremde.isEmpty else {
            if tippendeRaeume.contains(roomID) { tippendeRaeume.remove(roomID) }
            return
        }
        if !tippendeRaeume.contains(roomID) { tippendeRaeume.insert(roomID) }
        typingAblauf[roomID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Tippanzeige.ablauf))
            guard !Task.isCancelled, let self else { return }
            if self.tippendeRaeume.contains(roomID) { self.tippendeRaeume.remove(roomID) }
            self.typingAblauf[roomID] = nil
        }
    }

    /// A late preview changes only its exact message's text, never membership, order or removed rows.
    func applySprachvorschau(_ next: [RoomSummary]) {
        let vorschauen = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
        let next = aktuelleListenmitglieder(rooms).map { room in
            guard let preview = vorschauen[room.id], preview.lastEventID == room.lastEventID else { return room }
            var row = room
            row.sprachvorschau = preview.sprachvorschau
            row.sprachvorschauEventID = preview.sprachvorschauEventID
            return row
        }
        if next.count != rooms.count { show(next); return }
        guard next != rooms else { return }
        rooms = next
    }

    /// Publication uses the facts already read by the diff/summary pass, never `client.rooms()`.
    private func aktuelleListenmitglieder(_ next: [RoomSummary]) -> [RoomSummary] {
        next.filter { row in
            // A restored own-leave notice was decided with the own user as sender; after a restart whose sender read
            // failed it still hides the row (review #52 F1). A rejoin changes the membership and lists it again.
            if row.membership == .left, row.removalNotice == ChatRemovalRule.ownLeaveNotice { return false }
            return row.removalNotice == "Chat konnte nicht entfernt werden."
                || !ChatRemovalRule.hidesFromRoomList(membership: row.membership,
                    memberEventSender: row.memberEventSender, ownUserID: session?.userID)
        }
    }

    /// Reads only listed ids, once per diff. Each ended membership resolves independently: a slow kick sender
    /// cannot delay another room's own leave, and unrelated message diffs do not cancel/restart pending reads.
    /// Publication only when a fact changed.
    ///
    /// `nur`: the rooms a diff named. A membership changes only with a diff that names its room, so the other rows
    /// keep what was read for them; a row not read since it was listed is always read. Reading every row on every diff
    /// was a synchronous SDK call per room on the main thread (issue #87). Nil reads every row.
    func aktualisiereListenmitgliedschaften(nur genannt: Set<String>? = nil) {
        let ids = Set(rooms.map(\.id))
        for id in Array(listenMitgliedschaftTasks.keys) where !ids.contains(id) {
            listenMitgliedschaftTasks.removeValue(forKey: id)?.1.cancel()
        }
        mitgliedschaftGelesen.formIntersection(ids)
        var next = rooms
        var geaendert = false
        for index in next.indices {
            let id = next[index].id
            if let genannt, !genannt.contains(id), mitgliedschaftGelesen.contains(id) { continue }
            let room = sdkRoom(id)
            guard let membership = raumMitgliedschaftAntwort?(id) ?? room.map({ RoomMembership($0.membership()) }) else {
                continue
            }
            mitgliedschaftGelesen.insert(id)
            if let pending = listenMitgliedschaftTasks[id], pending.0 != membership {
                pending.1.cancel()
                listenMitgliedschaftTasks[id] = nil
            }
            let previousMembership = next[index].membership
            if previousMembership != membership || next[index].isInvite != (membership == .invited) {
                next[index].membership = membership
                next[index].isInvite = membership == .invited
                geaendert = true
            }
            if previousMembership != membership, next[index].memberEventSender != nil {
                next[index].memberEventSender = nil
                geaendert = true
            }
            // Only an own leave hides a row; a ban never does, so its sender is not read per diff.
            guard membership == .left else { continue }
            // A resolved, unchanged kick already carries its sender. An unresolved read continues across diffs.
            guard next[index].memberEventSender == nil, listenMitgliedschaftTasks[id] == nil else { continue }
            let senderAnswer = raumAbsenderAntwort
            let task = Task { [weak self] in
                let sender: String?
                if let senderAnswer {
                    sender = await senderAnswer(id)
                } else if let room, let details = try? await room.memberWithSenderInfo(userId: room.ownUserId()) {
                    sender = details.senderInfo?.userId
                } else {
                    sender = nil
                }
                guard !Task.isCancelled, let self else { return }
                self.listenMitgliedschaftTasks[id] = nil
                self.show(self.rooms.map { room in
                    guard room.id == id else { return room }
                    var row = room
                    row.membership = membership
                    row.memberEventSender = sender
                    return row
                })
            }
            listenMitgliedschaftTasks[id] = (membership, task)
        }
        if geaendert { show(next) }
    }

    // MARK: Rooms the service removed (docs/GELOESCHTE-CHATS.md)

    /// Leaves and forgets rooms whose bridge removed them, and keeps a kicked Matrix room with its note. Only a room
    /// the app saw joined before is removed automatically; old stock stays for the deliberate cleanup in the settings.
    ///
    /// The room list drops a kicked room entirely, so the reason is read from the client's own room afterwards. That
    /// is also what covers a deletion that arrived while the app was closed.
    /// Leaves and forgets only rooms the service really deleted, and keeps every other ended membership with a note.
    /// The room list drops a kicked room entirely, so the reason is read from the client's own room afterwards. That
    /// is also what covers a deletion that arrived while the app was closed.
    private func applyRemovals(to next: inout [RoomSummary], previous: [RoomSummary]) async {
        guard state == .ready, let ownUserID = session?.userID else { return }
        let previousJoined = joinedRoomHistory
        let previousNotices = removalNotices
        var kept: [RoomSummary] = []
        kept.reserveCapacity(next.count + 1)
        var forgotten: [RoomSummary] = []
        var handled: Set<String> = []
        var leftByUser = LeftByUser.load(from: defaults)
        var returned: [(name: String, note: String)] = []

        func decide(_ room: RoomSummary, wasJoined: Bool) -> ChatRemovalDecision {
            ChatRemovalRule.decide(ChatRemovalFacts(
                isOwnBridgeRoom: room.network != .matrix,
                isMatrixRoom: room.network == .matrix,
                membership: room.membership, ownUserID: ownUserID,
                memberEventSender: room.memberEventSender,
                senderIsOwnBridgeBot: room.membershipSenderIsOwnBridgeBot,
                membershipChangeReason: room.membershipChangeReason,
                tombstone: room.hasTombstone,
                wasJoined: wasJoined,
                appInitiated: removalInFlight.contains(room.id)))
        }

        func keep(_ room: RoomSummary) {
            if room.hasTombstone {
                removalNotices[room.id] = ChatRemovalRule.replacedNotice
                var row = room
                row.removalNotice = ChatRemovalRule.replacedNotice
                kept.append(row)
                return
            }
            kept.append(room)
        }

        for var room in next {
            handled.insert(room.id)
            // A room this app removed stays hidden only while it is really gone (left/banned). A rejoined or newly
            // invited room is visible again at once.
            if removedByUser.contains(room.id) {
                if RoomRemovalGate.keepsExclusion(membership: room.membership) { continue }
                removedByUser.remove(room.id)
            }
            switch decide(room, wasJoined: joinedRoomHistory[room.id] != nil) {
            case .keep:
                if room.membership == .joined, !room.hasTombstone {
                    joinedRoomHistory[room.id] = room.network.rawValue
                    removalNotices[room.id] = nil
                    // A group left in Pling and joined again by its bridge: the service refused the leave (#84).
                    if let note = ChatRemovalRule.noticeAfterReturn(leftIn: leftByUser.network(of: room.id),
                                                                   membership: room.membership) {
                        returned.append((room.name, note))
                        leftByUser.clear(room.id)
                    }
                }
                room.removalNotice = removalNotices[room.id]
                keep(room)
            case .keepWithNotice(let note):
                removalNotices[room.id] = note
                room.removalNotice = note
                kept.append(room)
            case .forget:
                forgotten.append(room)
            }
        }

        if let message = ChatRemovalRule.returnMessage(returned) {
            leftByUser.save(to: defaults)
            chatActionNotice = ChatRemovalRule.joining(message, to: chatActionNotice)
        }

        // Rooms that left the room list. Only once no page is outstanding: during paging, a room that is merely not
        // loaded yet looks the same as a removed one.
        let listComplete = sdkRooms.count < Int(Self.roomListPageSize) * roomListPages
        var vanished = Set(previous.filter { $0.membership == .joined && !sdkRoomIndex.keys.contains($0.id) }.map(\.id))
        if initialLoadDone, listComplete {
            vanished.formUnion(joinedRoomHistory.keys.filter { !sdkRoomIndex.keys.contains($0) })
        }
        for id in vanished where !handled.contains(id) {
            handled.insert(id)
            guard !removedByUser.contains(id) else { continue }
            guard let client, let room = try? client.getRoom(roomId: id) else {
                // Without a server room nothing can be confirmed: keep the local data. `forgetRemovedRoom` needs that
                // room too, so the deferral is reported once per room and refresh instead of on every pass.
                if meldeVerzugOhneServerraum(id) {
                    Self.log.error("chat removal deferred without a server room")
                }
                if let old = previous.first(where: { $0.id == id }) {
                    var row = old
                    row.removalNotice = "Chat konnte nicht entfernt werden."
                    kept.append(row)
                }
                continue
            }
            guard let summary = await Self.summary(for: Zimmerbox(room), bridgeType: bridgeRooms.type(of: id)) else {
                continue
            }
            switch decide(summary, wasJoined: true) {
            case .keep:
                // A joined room the list dropped is still a chat: keep showing it, with the counts every row gets
                // (watermark, own ghost, unread mode; review N4).
                guard summary.membership == .joined else { break }
                var row = summary
                if let watermark = readWatermarks[id] {
                    RoomUnread.applyWatermark(to: &row, watermark: watermark,
                                              neuesteAktivitaet: letzteReaktionen[id]?.date, gelesenesEreignis: geleseneVorschau[id])
                }
                wendeGhostRegelAn(&row, ghosts: eigeneGhosts)
                if markedUnread[id] != nil { row.isMarkedUnread = true }
                Self.applyUnreadMode(to: &row, policy: preferences.notificationPolicy)
                kept.append(row)
            case .keepWithNotice(let note):
                removalNotices[id] = note
                var row = summary
                row.removalNotice = note
                kept.append(row)
            case .forget:
                forgotten.append(summary)
            }
        }

        // A kept notice row survives a restart although the room list no longer carries it.
        for (id, note) in removalNotices where !handled.contains(id) && !removedByUser.contains(id) {
            handled.insert(id)
            guard let client, let room = try? client.getRoom(roomId: id),
                  let summary = await Self.summary(for: Zimmerbox(room), bridgeType: bridgeRooms.type(of: id)) else {
                continue
            }
            var row = summary
            row.removalNotice = note
            kept.append(row)
        }

        // The local state and the row go only after the server confirmed leave/forget. A failure keeps the chat and
        // is retried on the next refresh.
        var removed = 0
        for summary in forgotten where !removalInFlight.contains(summary.id) {
            switch await forgetRemovedRoom(summary.id, automatic: true) {
            case .removed:
                removed += 1
            case .abortedRejoin:
                // The user is back in the room: no error note, the next refresh shows it as joined.
                scheduleRefresh()
            case .failed, .noServerRoom:
                var row = summary
                row.removalNotice = "Chat konnte nicht entfernt werden."
                kept.append(row)
            }
        }
        next = kept
        // Once the client dropped the room, the exclusion is no longer needed.
        removedByUser = removedByUser.filter { sdkRoomIndex[$0] != nil }
        if previousJoined != joinedRoomHistory || previousNotices != removalNotices { saveRemovalState() }
        if removed > 0 {
            // Numbers only: no room, no name.
            Self.log.notice("chats removed after a service delete \(removed, privacy: .public)")
        }
    }

    /// Whether a deferred removal is news for the log: once per room, until the client has the room again. The
    /// removal itself is retried on every refresh either way.
    func meldeVerzugOhneServerraum(_ roomID: String) -> Bool { ohneServerraumGemeldet.insert(roomID).inserted }

    /// The room is gone: leave and forget it on the server first, then drop notifications, drafts, schedule and
    /// watermark. Only `.removed` means the server confirmed; `.failed`/`.noServerRoom` keep everything local and
    /// `.abortedRejoin` means the user is back. `automatic` is the detector's path: it re-reads the membership and
    /// aborts if the user rejoined.
    @discardableResult
    private func forgetRemovedRoom(_ roomID: String, automatic: Bool = false) async -> RoomRemovalOutcome {
        guard !removalInFlight.contains(roomID) else { return .failed }
        removalInFlight.insert(roomID)
        defer { removalInFlight.remove(roomID) }
        let serverRoom = sdkRoom(roomID)
        guard RoomRemovalGate.mayClearLocal(hasServerRoom: serverRoom != nil), let room = serverRoom else {
            // No server room, no confirmation: drafts, schedule and snooze stay for the next refresh. The retry
            // stays, but the line is news once per room: an unresolvable room deferred on every refresh logged six
            // times in ten minutes in build 1824.
            if meldeVerzugOhneServerraum(roomID) {
                Self.log.error("chat removal deferred without a server room")
            }
            return .noServerRoom
        }
        ohneServerraumGemeldet.remove(roomID)
        if automatic {
            let fresh = (try? await room.roomInfo())?.membership
            if RoomRemovalGate.abortsAutomatic(freshMembership: fresh.map(RoomMembership.init)) {
                Self.log.notice("automatic chat removal aborted after a rejoin")
                scheduleRefresh()
                return .abortedRejoin
            }
        }
        do {
            try await leaveAndForget(room)
        } catch {
            Self.log.error("chat removal failed: \(Self.failureCode(error), privacy: .public)")
            return .failed
        }
        forgetLocalRoom(roomID)
        // The manual, automatic and service-delete removals meet here: the confirmed removal drops the transcripts
        // too (review P2). `removeRooms` (logout/whole service) clears them on its own path as well.
        await abschriftAblage.entferne(roomID: roomID)
        scheduleRefresh()
        return .removed
    }

    /// Drops the local state of a room whose leave the server confirmed. One place for a service delete, a manual
    /// removal and the logout path.
    private func forgetLocalRoom(_ roomID: String) {
        ohneServerraumGemeldet.remove(roomID)
        if selectedRoomID == roomID { selectRoom(id: nil) }
        extensionSpiegel.removeNotification(roomID: roomID)
        preferences.forgetRoom(roomID)
        saveDraft("", for: roomID)
        if readWatermarks[roomID] != nil {
            readWatermarks[roomID] = nil
            geleseneVorschau[roomID] = nil
            Self.speichereWasserzeichen(readWatermarks, in: defaults, schluessel: Self.readWatermarksKey)
        }
        letzteReaktionen[roomID] = nil
        chatFenster[roomID] = nil
        chatZeilenFenster[roomID] = nil
        fensterOrdnung.removeAll { $0 == roomID }
        removalNotices[roomID] = nil
        joinedRoomHistory[roomID] = nil
        removedByUser.insert(roomID)
        saveRemovalState()
    }

    private func saveRemovalState() {
        if let data = try? JSONEncoder().encode(joinedRoomHistory) {
            defaults.set(data, forKey: Self.joinedRoomsKey)
        }
        if let data = try? JSONEncoder().encode(removalNotices) {
            defaults.set(data, forKey: Self.removalNoticesKey)
        }
    }

    /// The manual cleanup from the settings: own bridge rooms the user already left, which the app saw joined before.
    /// Built on demand from every room the client knows. Foreign `m.bridge` and plain Matrix rooms never appear.
    public func findOrphanedBridgeChats() async -> [RoomSummary] {
        var found: [RoomSummary] = []
        var seen: Set<String> = []
        for room in client?.rooms() ?? [] {
            let membership = RoomMembership(room.membership())
            guard membership == .left || membership == .banned else { continue }
            let id = room.id()
            seen.insert(id)
            if let known = rooms.first(where: { $0.id == id }) {
                if ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: known.network != .matrix,
                                                      membership: membership,
                                                      wasJoined: joinedRoomHistory[id] != nil) {
                    found.append(known)
                }
                continue
            }
            guard let summary = await Self.summary(for: Zimmerbox(room), bridgeType: bridgeRooms.type(of: id)) else { continue }
            if ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: summary.network != .matrix,
                                                  membership: membership,
                                                  wasJoined: joinedRoomHistory[id] != nil) {
                found.append(summary)
            }
        }
        for known in rooms where !seen.contains(known.id) {
            if ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: known.network != .matrix,
                                                  membership: known.membership,
                                                  wasJoined: joinedRoomHistory[known.id] != nil) {
                found.append(known)
            }
        }
        return found.sorted { $0.network.displayName == $1.network.displayName
            ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
            : $0.network.displayName < $1.network.displayName }
    }

    /// Removes the confirmed list. Returns how many the server confirmed.
    @discardableResult
    public func removeOrphanedBridgeChats(_ ids: [String]) async -> Int {
        var removed = 0
        for id in ids {
            if await forgetRemovedRoom(id) == .removed { removed += 1 }
        }
        if !ids.isEmpty { scheduleRefresh() }
        return removed
    }

    /// Follows a tombstone's successor from the old room's note. A successor already in the list is opened; one not
    /// listed is fetched and joined if invited, then opened. Only the tombstone names it, never a guess.
    public func openSuccessor(of roomID: String) {
        guard let room = rooms.first(where: { $0.id == roomID }),
              let successorID = room.successorRoomID, !successorID.isEmpty else { return }
        if let known = TombstoneSuccessor.destination(successorRoomID: successorID,
                                                      knownRoomIDs: Set(rooms.map(\.id))) {
            selectRoom(id: known)
            return
        }
        Task { [weak self] in
            guard let self, let client = self.client, let target = try? client.getRoom(roomId: successorID) else {
                return
            }
            if target.membership() == .invited {
                do {
                    try await target.join()
                } catch {
                    Self.log.error("successor join failed: \(Self.failureCode(error), privacy: .public)")
                    return
                }
            }
            self.scheduleRefresh()
            self.selectRoom(id: successorID)
        }
    }

    /// The inbox row derives its key text at draw time, but nothing redraws it on its own. One timer at the end of the
    /// last short wait makes the row turn into "missing" without waiting for the next sync or tick.
    private func scheduleKeyWaitRefresh() {
        keyWaitRefresh?.cancel()
        keyWaitRefresh = nil
        let now = Date()
        let next = rooms.compactMap { room -> Date? in
            guard room.keyFailure?.canStillArrive == true, let started = room.timestamp else { return nil }
            let end = started.addingTimeInterval(SchluesselAnzeige.waitWindow)
            return end > now ? end : nil
        }.min()
        guard let next else { return }
        keyWaitRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow) + 0.2))
            guard !Task.isCancelled, let self else { return }
            self.raumLesestand.alleNeu()
            await self.refreshSummaries()
        }
    }

    #if DEBUG
    /// Lab only: invented rows without a session, so the menu bar scene shows its real layout with made-up chats.
    /// Never in a release build, and nothing here reaches the network.
    public func labShow(_ invented: [RoomSummary]) { show(invented) }

    /// Lab only: what the room list says and what the look-up found for one room, as words without content.
    /// Never in a release build.
    public func labLastMessageFacts(roomID: String) async -> String? {
        guard let room = sdkRooms.first(where: { $0.id() == roomID }) else { return nil }
        let listed = LatestFact(await room.latestEvent())
        let found = lastMessages.found[roomID].map(Self.labDescribe)
        return "listed=\(Self.labDescribe(listed)) found=\(found ?? "-")"
    }

    /// Lab only: one look-up for a room, without waiting for the sync, reported without content.
    public func labLookUp(roomID: String) async -> String {
        guard let room = sdkRoomIndex[roomID], let source = lookUpSource(for: room, id: roomID) else {
            return "kein Raum"
        }
        switch await LastMessageLookUp.run(source) {
        case .found(let message):
            return "found date=\(Int(message.date.timeIntervalSince1970)) key=\(message.keyFailure?.rawValue ?? "-") own=\(message.isOwn ? 1 : 0) "
                + "text=\(message.preview.isEmpty ? 0 : 1) sender=\(message.sender == nil ? 0 : 1) event=\(message.eventID == nil ? 0 : 1)"
        case .nothing: return "nothing"
        case .failed: return "failed"
        }
    }

    nonisolated static func labDescribe(_ message: LastMessage) -> String {
        "message date=\(Int(message.date.timeIntervalSince1970)) key=\(message.keyFailure?.rawValue ?? "-") own=\(message.isOwn ? 1 : 0) "
            + "text=\(message.preview.isEmpty ? 0 : 1) sender=\(message.sender == nil ? 0 : 1) event=\(message.eventID == nil ? 0 : 1)"
    }

    nonisolated static func labDescribe(_ fact: LatestFact) -> String {
        switch fact {
        case .none: return "none"
        case .nonMessage(let date): return "nonMessage date=\(Int(date.timeIntervalSince1970))"
        case .invite(let date): return "invite date=\(Int(date.timeIntervalSince1970))"
        case .message(let message): return Self.labDescribe(message)
        }
    }
    #endif

    /// A bridge history import without real times gives many rooms the same message minute. That time is not real
    /// activity, so those rooms go to the end of the inbox. `timestamp` only comes from messages: the joins and
    /// invites of a new login fall in one minute, too, and are no import.
    nonisolated static func markImported(_ rooms: inout [RoomSummary], now: Date) {
        guard let burst = importBurstMinute(of: rooms.compactMap(\.timestamp), now: now) else { return }
        for index in rooms.indices {
            if let ts = rooms[index].timestamp, Int(ts.timeIntervalSince1970 / 60) == burst {
                rooms[index].isImported = true
                // Imported history is already read on the phone; hide its badges without
                // sending read receipts (that would be visible to the contacts).
                rooms[index].unread = 0
                rooms[index].mentions = 0
            }
        }
    }

    /// The minute a bridge imported history in, if there is one. Several chats active at once look the same, and
    /// the badges of real messages must survive that: the last ten minutes never count, and it takes more chats
    /// than people write in at once. A smaller or fresh import shows as unread instead, which one click clears.
    nonisolated static func importBurstMinute(of timestamps: [Date], now: Date) -> Int? {
        var byMinute: [Int: Int] = [:]
        for ts in timestamps where now.timeIntervalSince(ts) > 600 {
            byMinute[Int(ts.timeIntervalSince1970 / 60), default: 0] += 1
        }
        guard let burst = byMinute.max(by: { $0.value < $1.value }), burst.value >= 20 else { return nil }
        return burst.key
    }

    /// Notify only for a new, recent message from someone else (not for backfilled history of freshly bridged rooms).
    nonisolated static func shouldNotify(_ room: RoomSummary, previous: RoomSummary?, now: Date = Date()) -> Bool {
        guard room.unread > (previous?.unread ?? 0), room.timestamp != previous?.timestamp,
              let ts = room.timestamp, now.timeIntervalSince(ts) < 120, room.lastSender != "Du", !room.isOwnLast, !room.isInvite else { return false }
        return true
    }

    /// Collects SDK facts and lookup results for `RoomClassifier`.
    nonisolated static func summary(for zimmer: Zimmerbox, bridgeType: BridgeRoomType?,
                                    bridgeRef: BridgeRoomRef? = nil, found: LastMessage? = nil, vorher: LastMessage? = nil) async -> RoomSummary? {
        let room = zimmer.raum
        guard let info = try? await room.roomInfo() else { return nil }
        let isInvite = info.membership == .invited
        let vorschau = ListenVorschau(await room.latestEvent(), vorher: isInvite ? nil : vorher,
                                      unread: max(Int(info.numUnreadMessages), Int(info.notificationCount)),
                                      behind: info.notificationCount > info.numUnreadMessages)
        let listed = vorschau.gelistet
        let latest = isInvite ? listed : listed.completed(by: found)
        let name = Self.cleanRoomName(info.displayName ?? info.rawName ?? room.id())
        let canSend = info.powerLevels?.canOwnUserSendMessage(message: .roomMessage)
        let classification = RoomClassifier.classify(RoomFacts(
            homeserver: room.ownUserId().split(separator: ":").dropFirst().joined(separator: ":"),
            name: name, topic: info.topic, isInvite: isInvite, isDirectFlag: info.isDirect || info.isDm,
            inviter: info.inviter?.userId, heroes: info.heroes.map(\.userId), serviceMembers: info.serviceMembers,
            joinedMembers: Int(info.joinedMembersCount), memberEstimate: Int(max(info.joinedMembersCount, info.activeMembersCount)),
            canSend: canSend, bridgeType: bridgeType, latest: latest))
        var summary = RoomSummary(id: info.id, name: name, network: classification.network, avatarURL: info.avatarUrl, preview: "",
                           unread: Int(info.numUnreadMessages), mentions: Int(info.numUnreadMentions), isInvite: isInvite,
                           isEncrypted: info.encryptionState == .encrypted, isFavourite: info.isFavourite,
                           isArchived: info.isLowPriority, isMuted: info.cachedUserDefinedNotificationMode == .mute)
        // The SDK's message count alone misses groups whose unread events are thread replies, reactions or system
        // events (`notificationCount`) and an explicit "mark unread" (`isMarkedUnread`). One place decides it.
        summary.unread = RoomUnread.count(messages: Int(info.numUnreadMessages), notifications: Int(info.notificationCount),
                                          mentions: Int(info.numUnreadMentions), markedUnread: info.isMarkedUnread,
                                          isStatusFeed: classification.isStatusFeed)
        summary.isMarkedUnread = info.isMarkedUnread
        summary.apply(classification)
        if !isInvite, (classification.kind == .direct || classification.network == .slack) {
            summary.appKennung = OriginalAppKatalog.kennung(heroes: info.heroes.map(\.userId),
                                                           serviceMembers: info.serviceMembers,
                                                           inviter: info.inviter?.userId,
                                                           netzwerk: classification.network, topic: info.topic,
                                                           teamID: bridgeRef?.networkID,
                                                           channelID: bridgeRef?.channelID)
        }
        summary.isKnownWell = info.encryptionState != .unknown && canSend != nil && info.joinedMembersCount > 0
        // The SDK's message count can lag behind a receipt another device sent. The server count is the shared source;
        // a muted room keeps its message count for the quiet dot, but never for Neu or the badge.
        let serverUnread = Int(info.notificationCount)
        let mode: RoomUnreadMode = switch info.cachedUserDefinedNotificationMode {
        case .mentionsAndKeywordsOnly?: .mentions
        case .mute?: .mute
        default: .all
        }
        let mutedByServer = mode == .mute
        summary.unreadMode = mode
        summary.unreadMessages = Int(info.numUnreadMessages)
        summary.unread = RoomUnread.effectiveUnread(messages: Int(info.numUnreadMessages), notifications: serverUnread,
                                                    mentions: Int(info.numUnreadMentions),
                                                    markedUnread: info.isMarkedUnread, muted: mutedByServer, mode: mode,
                                                    isStatusFeed: classification.isStatusFeed)
        summary.unreadOnServer = serverUnread
        summary.countDisplacedMessage(listed: listed, latest: latest)
        summary.memberCount = Int(info.joinedMembersCount)
        summary.isDirectOnServer = info.isDirect
        summary.membership = RoomMembership(info.membership)
        // A tombstone replaces a room the user is usually still in, so it is read for every room. The successor is
        // never forgotten; the app keeps the old room and links the new one.
        if let successor = room.successorRoom() {
            summary.hasTombstone = true
            summary.successorRoomID = successor.roomId.isEmpty ? nil : successor.roomId
        }
        if summary.membership == .left || summary.membership == .banned {
            // Only for the rare not-joined room: who ended our membership and why.
            if let details = try? await room.memberWithSenderInfo(userId: room.ownUserId()) {
                summary.memberEventSender = details.senderInfo?.userId
                summary.membershipChangeReason = details.roomMember.membershipChangeReason
                if let sender = details.senderInfo?.userId {
                    summary.membershipSenderIsOwnBridgeBot = ChatRemovalRule.isOwnBridgeBot(
                        sender: sender, ownUserID: room.ownUserId(), network: classification.network)
                }
            }
        }
        // Only the look-up reads text and event id together; then the cache may use this id for this very text.
        if case .message(let shown) = latest, let id = shown.eventID, id == found?.eventID {
            summary.lastEventID = id
        }
        if case .message(let shown) = latest { summary.reaktion = shown.reaktion }
        if info.membership == .joined {
            if case .invite = listed { summary.hasLeftoverInvite = true }
            summary.lookUpMarker = vorschau.marker
        }
        return summary
    }

    /// Applies the SDK/policy mode and recomputes the row's unread from the raw counts. One function, so the room
    /// list and the tests cannot use different rules.
    nonisolated static func applyUnreadMode(to room: inout RoomSummary, policy: NotificationPolicy?) {
        if let mode = policy?.unreadMode(for: room) { room.unreadMode = mode }
        room.unread = RoomUnread.effectiveUnread(messages: room.unreadMessages, notifications: room.unreadOnServer,
                                                 mentions: room.mentions, markedUnread: room.isMarkedUnread,
                                                 muted: room.isMuted, mode: room.unreadMode,
                                                 isStatusFeed: room.isStatusFeed)
    }

    /// Bridges append their service to room names ("Kontakt (WA)"); the row already shows the service.
    nonisolated static func cleanRoomName(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s*\((WA|Signal|Slack|Telegram|Messenger|Instagram|Discord|LinkedIn)\)\s*$"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
    }

    static func describe(_ error: Error) -> String {
        if error is KeychainError || error is FremderBenutzerordner {
            let code = (error as? KeychainError).map { " (Fehler \($0.status))" } ?? ""
            return "Die Anmeldung am Server klappte, aber Pling konnte sie nicht im Schlüsselbund sichern\(code). "
                + "Beende Pling, starte es neu und melde dich dann erneut an."
        }
        let text = "\(error)"
        if text.contains("M_FORBIDDEN") { return "Benutzername oder Passwort stimmt nicht." }
        if text.contains("M_LIMIT_EXCEEDED") { return "Zu viele Anmeldeversuche. Bitte warte ein paar Minuten." }
        if text.lowercased().contains("server") || text.contains("URL") { return "Server nicht erreichbar. Prüfe die Adresse." }
        return "Anmeldung fehlgeschlagen."
    }
}

/// An SDK room on its way through a background call. The core behind the handle is thread-safe.
final class Zimmerbox: @unchecked Sendable {
    let raum: Room
    init(_ raum: Room) { self.raum = raum }
}

// MARK: - Read-only seam for MCP and the on-device assistant

/// The only opening the rules get. It hands out closures, never `Client`, `Room` or the session token, and it never
/// opens a chat: no chat model, no room selection, no live timeline, no receipt.
extension InboxModel {
    public func mcpReadSource() -> SilentReadSource {
        SilentReadSource(
            status: { [weak self] in
                guard let self else { throw ReadPortError.notConfigured }
                return try await self.mcpStatus()
            },
            rooms: { [weak self] in
                guard let self else { throw ReadPortError.notConfigured }
                return await self.mcpRooms()
            },
            messages: { [weak self] roomID, limit, before in
                guard let self else { throw ReadPortError.notConfigured }
                return try await self.mcpMessages(roomID: roomID, limit: limit, before: before)
            },
            event: { [weak self] roomID, eventID in
                guard let self else { throw ReadPortError.notConfigured }
                return try await self.mcpEvent(roomID: roomID, eventID: eventID)
            },
            search: { [weak self] term, limit, allowed in
                guard let self else { throw ReadPortError.notConfigured }
                return try await self.mcpSearch(term: term, limit: limit, allowedRoomIDs: allowed)
            })
    }

    /// N11: the encrypted room settings as account data. The server stores the ciphertext from `RoomSettingsSync`;
    /// it never learns a room or a category.
    public func putRoomSettings(_ ciphertext: String) async -> Bool {
        guard let client else { return false }
        let escaped = ciphertext.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let content = "{\"v\":1,\"data\":\"\(escaped)\"}"
        do {
            try await client.setAccountData(eventType: RoomSettingsSync.eventType, content: content)
            return true
        } catch {
            return false
        }
    }

    public func roomSettings() async -> String? {
        guard let client, let content = try? await client.accountData(eventType: RoomSettingsSync.eventType),
              let data = content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ciphertext = object["data"] as? String, !ciphertext.isEmpty else { return nil }
        return ciphertext
    }

    /// One voice message for the assistant (F3), downloaded without the media cache and only into the assistant's own
    /// folder. `getMediaContent` would fill the unencrypted SDK media store (`docs/MCP-PLAN.md` §10.9).
    public func assistantMediaFile(roomID: String, eventID: String,
                                   tempDir: URL) async -> (url: URL, seconds: Double?)? {
        guard let client, let room = sdkRooms.first(where: { $0.id() == roomID }) else { return nil }
        guard let timeline = try? await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .event(eventId: eventID, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)),
            filter: .all, internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled,
            reportUtds: false)),
            let event = try? await timeline.getEventTimelineItemByEventId(eventId: eventID),
            case .msgLike(let message) = event.content,
            case .message(let content) = message.kind,
            case .audio(let audio) = content.msgType else { return nil }
        guard let handle = try? await client.getMediaFile(mediaSource: audio.source, filename: audio.filename,
                                                          mimeType: audio.info?.mimetype ?? "audio/ogg",
                                                          useCache: false, tempDir: tempDir.path),
              let path = try? handle.path() else { return nil }
        // The handle deletes its file when it goes away; keep one copy inside the assistant's 0700 folder.
        let name = audio.filename.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? "sprachnachricht"
        let target = tempDir.appendingPathComponent("mn-\(UUID().uuidString)-\(name)")
        do { try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target) } catch { return nil }
        return (target, audio.info?.duration)
    }

    private func mcpStatus() async throws -> PortStatus {
        guard let client else { throw ReadPortError.notConfigured }
        let sizes = try await client.getStoreSizes()
        var stores: [StoreKind: UInt64] = [:]
        if let value = sizes.cryptoStore { stores[.crypto] = value }
        if let value = sizes.stateStore { stores[.state] = value }
        if let value = sizes.eventCacheStore { stores[.eventCache] = value }
        if let value = sizes.mediaStore { stores[.media] = value }
        if let value = sizes.searchIndex { stores[.searchIndex] = value }
        let byNetwork = Dictionary(grouping: rooms, by: \.network.rawValue).mapValues(\.count)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        return PortStatus(appVersion: version, startedAt: sessionStartedAt, stores: stores,
                          roomsByNetwork: byNetwork, roomsTotal: rooms.count, unreadableRooms: 0)
    }

    private func mcpRooms() async -> [ReadRoom] {
        rooms.map { room in
            ReadRoom(id: room.id, network: room.network.rawValue, isDirect: room.isDirect, isGroup: room.isGroup,
                     isEncrypted: room.isEncrypted, unread: room.unread, mentions: room.mentions,
                     lastActivity: room.anzeigezeit, memberCount: room.memberCount, name: room.name,
                     isMuted: room.isMuted, isStatusFeed: room.isStatusFeed)
        }
    }

    private func mcpMessages(roomID: String, limit: Int, before: String?) async throws -> PortPage {
        guard let stored = session, let room = sdkRooms.first(where: { $0.id() == roomID }) else {
            throw ReadPortError.roomUnavailable
        }
        let pageSize = max(1, min(50, limit))
        let page = try await LastMessageEvents.fetch(homeserver: stored.homeserverURL, roomID: roomID,
                                                     accessToken: stored.accessToken, from: before, pageSize: pageSize) {
            try await Self.http.data(for: $0)
        }
        let encrypted = (try? await room.roomInfo())?.encryptionState == .encrypted
        var messages: [ReadMessage] = []
        var unreadable = 0
        for id in page.eventIDs.prefix(pageSize) {
            switch await mcpRead(id, in: room, names: page.names, encrypted: encrypted) {
            case .message(let message): messages.append(message)
            case .unreadable: unreadable += 1
            case .noMessage: continue
            case .failed: throw ReadPortError.backend("Ereignis nicht lesbar.")
            }
        }
        // Siri and MCP name the same times as the chat (`Anzeigezeit.seite`); the network time stays for comparisons.
        for (stelle, zeit) in Anzeigezeit.seite(messages.map(\.timestamp)).enumerated() {
            messages[stelle].netzwerkzeit = messages[stelle].timestamp
            messages[stelle].timestamp = zeit
        }
        return PortPage(messages: messages, unreadable: unreadable,
                        truncated: page.eventIDs.count > pageSize, nextCursor: page.end,
                        redactedEventIDs: page.redactedEventIDs)
    }

    func mcpEvent(roomID: String, eventID: String) async throws -> ReadMessage? {
        guard let stored = session else { throw ReadPortError.notConfigured }
        // The focused timeline may still hold the text of an event the contact deleted after we read it. Ask the
        // server first; only an event that is still there may be served from the local copy.
        let transport = mcpEventTransport ?? { try await Self.http.data(for: $0) }
        let state = try await LastMessageEvents.eventState(homeserver: stored.homeserverURL, roomID: roomID,
                                                           eventID: eventID, accessToken: stored.accessToken,
                                                           with: transport)
        guard state == .available else { throw ReadPortError.eventUnavailable }
        guard let room = sdkRooms.first(where: { $0.id() == roomID }) else { throw ReadPortError.roomUnavailable }
        let encrypted = (try? await room.roomInfo())?.encryptionState == .encrypted
        switch await mcpRead(eventID, in: room, names: [:], encrypted: encrypted) {
        case .message(var message):
            // One event alone has no next message: it is judged like the newest one (`Anzeigezeit`).
            message.netzwerkzeit = message.timestamp
            message.timestamp = Anzeigezeit.neueste(message.timestamp)
            return message
        case .unreadable(let date, let senderID, let senderName):
            return ReadMessage(eventID: eventID, roomID: roomID, senderID: senderID, senderName: senderName,
                               timestamp: Anzeigezeit.neueste(date), body: "Nachricht nicht entschlüsselbar", kind: .undecryptable,
                               isEdited: false, isEncrypted: encrypted, netzwerkzeit: date)
        case .noMessage: throw ReadPortError.eventUnavailable
        case .failed: throw ReadPortError.backend("Ereignis nicht lesbar.")
        }
    }

    /// The SDK's search index stays empty without a persisted index store, so a search over it returned nothing.
    /// This scans the newest messages of the *granted* rooms only, keeps the term local and never touches a locked
    /// room. It is narrower than a full index; the coverage note says so.
    private func mcpSearch(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage {
        guard client != nil else { throw ReadPortError.notConfigured }
        let wanted = max(1, limit)
        var hits: [ReadMessage] = []
        var unreadable = 0
        var partial = false
        for roomID in allowedRoomIDs.sorted() {
            do {
                let page = try await mcpMessages(roomID: roomID, limit: 50, before: nil)
                unreadable += page.unreadable
                if page.truncated { partial = true }
                hits.append(contentsOf: page.messages.filter {
                    $0.body.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                })
            } catch {
                // One unavailable granted room must not hide the hits of the others, but the answer says it is partial.
                partial = true
            }
        }
        let sorted = hits.sorted { $0.timestamp > $1.timestamp }
        return PortPage(messages: Array(sorted.prefix(wanted)), unreadable: unreadable,
                        truncated: partial || sorted.count > wanted, nextCursor: nil)
    }

    private enum MCPRead {
        case message(ReadMessage)
        case unreadable(Date, String, String)
        case noMessage
        case failed
    }

    /// The fixed read path from `docs/MCP-PLAN.md` §3: a focused timeline with no context, no receipt tracking and
    /// no UTD reports. It never uses the chat model, the room selection or a live timeline.
    private func mcpRead(_ id: String, in room: Room, names: [String: String], encrypted: Bool) async -> MCPRead {
        guard let timeline = try? await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .event(eventId: id, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)), filter: .all,
            internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false)) else {
            return .failed
        }
        guard let event = try? await timeline.getEventTimelineItemByEventId(eventId: id) else { return .failed }
        guard case .msgLike(let message) = event.content else { return .noMessage }
        let mapped = SDKMapping.kind(message.kind)
        let known = names[event.sender].map(SDKMapping.cleanServiceSuffix)
        let sender = event.isOwn ? "Du" : known ?? SDKMapping.name(event.senderProfile, fallback: event.sender)
        if mapped.kind == .undecryptable {
            return .unreadable(SDKMapping.date(event.timestamp), event.sender, sender)
        }
        // A redacted event never becomes a message of its own; the page and event paths already filter it out.
        if mapped.kind == .redacted { return .noMessage }
        let body: String
        if mapped.body.isEmpty {
            body = SDKMapping.preview(event.content) ?? ""
        } else {
            body = mapped.body
        }
        return .message(ReadMessage(eventID: id, roomID: room.id(), senderID: event.sender, senderName: sender,
                                    timestamp: SDKMapping.date(event.timestamp), body: body,
                                    kind: Self.mcpKind(mapped.kind), isEdited: mapped.edited,
                                    isEncrypted: encrypted, redacted: false))
    }

    private static func mcpKind(_ kind: MessageKind) -> MNAccess.MessageKind {
        switch kind {
        case .text: .text
        case .notice: .notice
        case .emote: .emote
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .file: .file
        case .location: .location
        case .sticker: .sticker
        case .undecryptable: .undecryptable
        case .redacted: .redacted
        case .other: .other
        }
    }
}

struct PendingSelection: Equatable, Sendable {
    var roomID: String
    var focusEventID: String?
    var silentOpen = false
    var fromNotification = false
}

/// Where a tapped notification leads.
public struct NotificationOpening: Equatable, Sendable {
    public let roomID: String
    public let eventID: String?

    public init(roomID: String, eventID: String?) {
        self.roomID = roomID
        self.eventID = eventID
    }

    /// The ids a push carries, the same the notification extension reads.
    public init?(push userInfo: [AnyHashable: Any]) {
        guard let roomID = userInfo["room_id"] as? String, !roomID.isEmpty else { return nil }
        self.init(roomID: roomID, eventID: (userInfo["event_id"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// A chat that does not follow the switches of the notification setting.
public struct NotificationException: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case muted, always }

    public let roomID: String
    public let name: String
    /// Nil for a chat this device does not know, say one left since.
    public let network: Network?
    public let kind: Kind

    public var id: String { "\(kind.rawValue)-\(roomID)" }
}

/// Writes the read watermarks on one serial utility queue: a later snapshot can never be overwritten by an older
/// one, and a flush on app termination loses nothing.
final class Wasserzeichenablage: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "org.example.pling.wasserzeichen", qos: .utility)
    private let defaults: UserDefaults
    private let schluessel: String
    init(defaults: UserDefaults, schluessel: String) { self.defaults = defaults; self.schluessel = schluessel }
    func speichere(_ werte: [String: Date]) {
        let defaults = self.defaults, schluessel = self.schluessel
        Self.queue.async {
            guard let data = try? JSONEncoder().encode(werte) else { return }
            defaults.set(data, forKey: schluessel)
        }
    }
    static func abwarten() { queue.sync {} }
}

/// The SDK reports one-time keys uploaded twice; the keys themselves stay out of the app's own state.
final class DuplicateKeyListener: DuplicateKeyUploadErrorListener, @unchecked Sendable {
    private let onDuplicate: @Sendable (DuplicateOneTimeKeyErrorMessage?) -> Void
    init(_ onDuplicate: @escaping @Sendable (DuplicateOneTimeKeyErrorMessage?) -> Void) { self.onDuplicate = onDuplicate }
    func onDuplicateKeyUploadError(message: DuplicateOneTimeKeyErrorMessage?) { onDuplicate(message) }
}

/// Receives the two custom to-device messages of the key question between the account's own devices. Only the
/// message value goes on; the caller checks the attested sender.
final class SchluesselhilfeListener: ToDeviceMessageListener, @unchecked Sendable {
    private let onMessage: @Sendable (ToDeviceMessage) -> Void
    init(_ onMessage: @escaping @Sendable (ToDeviceMessage) -> Void) { self.onMessage = onMessage }
    func onMessage(message: ToDeviceMessage) { onMessage(message) }
}

/// Without this delegate the SDK renews tokens in memory only: the next start would read the old ones from the store.
final class SessionTokenListener: ClientSessionDelegate, @unchecked Sendable {
    private let store: SessionStore
    private let onRenewed: @Sendable (Session) -> Void
    init(store: SessionStore, onRenewed: @escaping @Sendable (Session) -> Void) {
        self.store = store
        self.onRenewed = onRenewed
    }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let stored = store.load(), stored.userID == userId else { throw NoStoredSession() }
        return Session(accessToken: stored.accessToken, refreshToken: stored.refreshToken, userId: stored.userID,
                       deviceId: stored.deviceID, homeserverUrl: stored.homeserverURL, oauthData: nil, slidingSyncVersion: .native)
    }

    func saveSessionInKeychain(session: Session) { onRenewed(session) }

    private struct NoStoredSession: Error {}
}

/// Receives the SDK's live `m.reaction` events of one room and hands them to the main actor. It holds no state and
/// no content of its own.
final class ReaktionsListener: RoomMessageLikeEventsListener, @unchecked Sendable {
    var onEvent: ((RoomMessageLikeEvent) -> Void)?
    func onEvent(event: RoomMessageLikeEvent) { onEvent?(event) }
}

/// Bridges the SDK's account-data observer to a plain closure. The value itself is read from the store when needed;
/// this only says that it changed.
final class AccountDataChangeListener: AccountDataListener, @unchecked Sendable {
    private let fire: @Sendable () -> Void
    init(_ fire: @escaping @Sendable () -> Void) { self.fire = fire }
    func onChange(event: AccountDataEvent) { fire() }
}

/// The user's side of the cockpit setup on the Mac (package 2c); the methods sit with the other cockpit members.
extension InboxModel: CockpitEinrichtungsKonto {}

/// Hands a continuation exactly one value, whichever side comes first (`InboxModel.mitFrist`). Ceiling: a lock per
/// call, fine for one receipt at a time.
private final class EinmalErgebnis<T: Sendable>: @unchecked Sendable {
    private let sperre = NSLock()
    private var fortsetzung: CheckedContinuation<T?, Never>?
    private var geliefert = false

    func setze(_ fortsetzung: CheckedContinuation<T?, Never>) {
        sperre.lock(); defer { sperre.unlock() }
        self.fortsetzung = fortsetzung
    }

    func liefere(_ wert: T?) {
        sperre.lock()
        guard !geliefert, let fortsetzung else { sperre.unlock(); return }
        geliefert = true
        self.fortsetzung = nil
        sperre.unlock()
        fortsetzung.resume(returning: wert)
    }
}
