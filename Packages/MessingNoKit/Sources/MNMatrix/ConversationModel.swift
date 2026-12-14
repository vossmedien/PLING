import AVFoundation
import CryptoKit
import Foundation
import MNCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import UniformTypeIdentifiers
#if canImport(ImageIO)
import ImageIO
#endif
import MatrixRustSDK
import MNSummary
import Observation
import os

/// The open conversation: live timeline, back-pagination, sending, replies, reactions, read receipts.
@MainActor @Observable
public final class ConversationModel {
    public private(set) var rows: [TimelineRow] = []
    /// The message rows in delivery order, before the display order sorts them. The arrival rule reads this order.
    public private(set) var geliefert: [TimelineRow] = []
    /// The rows the view draws, with sender group and neighbour already decided. Built away from the main actor.
    public private(set) var zeilen: [ChatZeile] = []
    /// Grouped rows with consecutive media collapsed into albums; precomputed off the main actor alongside `zeilen`.
    public private(set) var albumZeilen: [AlbumZeile] = []
    /// Newest message from someone else, stored so the composer's `.task(id:)` fires on a new message.
    public private(set) var letzteEingehende: ChatMessage?
    /// Sender names from the last build; stored so a typing row sees the current name.
    public private(set) var absenderNamen: [String: String] = [:]
    /// Members of this chat for the info view: display name, picture, bridge bot flag. Loaded once after the first
    /// frame, never per row.
    public private(set) var mitglieder: [String: ChatMitglied] = [:]
    /// The signed-in account: its own receipt is never "read by someone else".
    public var eigeneKennung: String { ownUserID }
    /// The chat opens at its read marker because unread messages follow it; computed once per build.
    public private(set) var startetAnMarke = false
    public private(set) var isLoadingOlder = false
    @ObservationIgnored var oeffnung: Task<Void, Never>?
    @ObservationIgnored private var seitenWartende: [CheckedContinuation<Void, Never>] = []
    public private(set) var reachedStart = false {
        didSet {
            // The final diff can precede the SDK's end-of-history result. With exactly as many
            // incoming rows as unread, that result is what makes the first row a valid target.
            if reachedStart, !oldValue, startUnread > 0, firstUnreadID == nil { planeAufbau() }
        }
    }
    /// The last older page failed; the chat then pages again only on the reader's scroll (review W1).
    public private(set) var aeltereSeiteGescheitert = false
    public private(set) var summary: RoomSummary?
    /// The homeserver's own upload ceiling (`m.upload.size`). Read lazily by the first send, so opening a chat stays
    /// network-free; nil means unknown and only app and service limit apply.
    @ObservationIgnored public var serverUploadGrenze: (@MainActor () async -> Int64?)?
    /// The last server ceiling this chat read, for a late "zu groß" refusal from the send queue.
    @ObservationIgnored private var letzteServerBytes: Int64?
    /// Which account the media index belongs to (homeserver + user id); nil disables reuse.
    @ObservationIgnored public var medienKonto: String?
    /// The shared index of already uploaded files. Nil in tests and before a session exists: then every file uploads.
    @ObservationIgnored public var medienIndex: MedienIndex?
    /// The durable transcript cache of this chat. The inbox hands in its own store, so a test or lab never touches the
    /// real account folder (H5); rows and redaction use the same instance.
    @ObservationIgnored public var abschriftAblage = AbschriftAblage.geteilt
    /// Sends one event JSON outside the SDK queue (roomID, content); nil before a session exists.
    /// Parameters: room id, event JSON, transaction id (stable per target, so a repeat cannot duplicate the event).
    @ObservationIgnored public var rohesEreignis: (@MainActor (String, String, String) async -> RohErgebnis)?
    /// Whether the server still holds an mxc (true/false) or cannot say (nil). Without it nothing is reused.
    @ObservationIgnored public var medienVorhanden: (@MainActor (String) async -> Bool?)?
    /// The video step as a port: it receives exactly what would go to `timeline.sendVideo` (params, thumbnail source,
    /// info). The app binds the SDK; a test binds a recorder and proves the event carries a real thumbnail.
    public typealias VideoSendePort = @MainActor (UploadParameters, UploadSource?, VideoInfo) async throws -> Void
    /// Test port for the video step. Nil uses the SDK timeline.
    @ObservationIgnored public var videoSendePort: VideoSendePort?
    /// Asked right before every raw send: true only for a freshly confirmed unencrypted room. Tests inject it.
    @ObservationIgnored var verschluesselungsPruefung: (@MainActor () async -> Bool)?
    /// The room's latest encryption state; tests replace it. Default: the SDK room (needs a session).
    @ObservationIgnored var zustandAbfrage: (@MainActor () async throws -> EncryptionState)?
    /// Fail-closed: an encrypted room encrypts each file for itself, and an unknown state counts as encrypted. It turns
    /// false only after a fresh `latestEncryptionState() == .notEncrypted` (see `bestaetigtUnverschluesselt`).
    @ObservationIgnored var verschluesselt = true
    /// Event ids whose resend is running or done, so the button is locked while sending and gone afterwards.
    public private(set) var zustellungLaeuft: Set<String> = []
    public private(set) var zugestellt: Set<String> = []
    /// Events a bridge failure notice in this timeline reports as not bridged.
    public private(set) var bridgeAbgelehnt: Set<String> = []

    /// The bridge limits of this room, so `toggleReaction` enforces the same set the bar and picker show.
    public let bridge: BridgeRoomInfo?
    public var replyingTo: ChatMessage?
    /// How a reply in this room reaches the service: a real reply, or a quote in the text.
    public var antwortweg: Antwortweg {
        Antwortweg.fuer(network: summary?.network ?? .matrix, features: bridge?.features)
    }
    /// The one hint every composer and the overlay show when a reply goes out as a quote.
    public var antworthinweis: String? { antwortweg.hinweis(summary?.network ?? .matrix) }
    /// The one row that shows its reaction bar, fed by hover and keyboard focus. Rows read only this, so a second
    /// bar cannot appear; the selection lives here rather than in each row's own state.
    ///
    /// Only a changed selection notifies. Every row that leaves the timeline reports here, and every row reads the
    /// selection: with the plain property each row scrolled away re-ran all rows on screen (13.11.2026, a quarter
    /// of the main thread while older pages load).
    public var zeilenauswahl: Zeilenauswahl {
        get { access(keyPath: \.zeilenauswahl); return gespeicherteAuswahl }
        set { guard newValue != gespeicherteAuswahl else { return }
              withMutation(keyPath: \.zeilenauswahl) { gespeicherteAuswahl = newValue } }
    }
    @ObservationIgnored private var gespeicherteAuswahl = Zeilenauswahl()
    public var errorMessage: String?
    public let roomID: String
    /// The message the chat opened at (notification, search hit, reaction hint, assistant jump); the view scrolls
    /// there. It says nothing about the timeline: see `isFocused`.
    public let focusEventID: String?
    /// Set by the assistant's jump: this conversation never sends a read receipt (N15).
    public let silentOpen: Bool
    /// A covered warm-up model: it only builds the timeline for the view and touches no network, no typing, no
    /// receipt and no member list. It is thrown away after the first render.
    public let nurVorwaermen: Bool
    /// Came from a notification rather than a search hit: the highlight there is brief and quiet, the hit keeps its tint.
    public let fromNotification: Bool
    /// The timeline is the detached window around `focusEventID` (`FokusZeitleiste.fokussiert`): it never receives
    /// new messages, and „Zu den neuesten Nachrichten“ leads to the live chat. A message within reach of the live
    /// history opens in the live timeline, which keeps receiving.
    public private(set) var isFocused = false
    /// Opened at one message and the view has not landed there yet (`fokusGelandet`): no read receipt until then.
    @ObservationIgnored public private(set) var sprungAusstehend = false
    /// The reader moved the chat before the jump landed (`leserUebernimmt`): the view jumps no more and the live
    /// timeline is kept, so the chat stays where the reader is and what is in view is what gets read.
    @ObservationIgnored public private(set) var sprungAufgegeben = false
    /// Time the view gets after the timeline choice to land at the message (`landungBefristen`); tests shorten it.
    @ObservationIgnored var landeFrist = FokusZeitleiste.landeFrist
    /// How long `open()` keeps trying to build the timeline (client still resuming); tests shorten it.
    @ObservationIgnored var aufbauFrist = Aufbaufrist.frist
    /// Language of the chat for the overview chrome (title, loading, help, done). Sampled from the
    /// loaded text messages and refreshed when the row count changes.
    @ObservationIgnored private var languageSampleCount = -1
    public private(set) var overviewLanguage: SummaryLanguage = .german

    private func updateOverviewLanguage() {
        guard rows.count != languageSampleCount else { return }
        languageSampleCount = rows.count
        let sample = rows.compactMap { row -> String? in
            guard case .message(let m) = row, !m.body.isEmpty else { return nil }
            return m.body
        }.prefix(12)
        overviewLanguage = SummaryLanguage.detect(in: Array(sample), fallback: .german)
    }

    /// The newest message above the read marker: when the user last read. Nil without a marker.
    public var readMarkerDate: Date? {
        guard let index = rows.firstIndex(where: { $0.id == "read-marker" }) else { return nil }
        return ReadMarker.lastRead(in: rows, before: index)
    }
    /// Wording of the separator at the read marker, nil when the chat has no unread messages to separate.
    public var newMessagesLabel: String? {
        guard let index = rows.firstIndex(where: { $0.id == "read-marker" }) else { return nil }
        return NewMessagesSeparator.label(since: ReadMarker.lastRead(in: rows, before: index))
    }
    /// Users currently typing in this room (bridges forward this when the network supports it).
    public private(set) var typingUsers: [String] = []
    /// Wording for the typing bubble; nil when nobody types.
    public var tippText: String? {
        let name = summary?.isGroup == true ? typingUsers.first.map { name(for: $0) } : nil
        return Tippanzeige.text(anzahl: typingUsers.count, name: name)
    }
    /// The inbox's outbox: one for every chat, so an unfinished attachment survives a chat switch and a restart.
    @ObservationIgnored public let ausgang: Sendeausgang

    /// Internal for the bot button press (`ConversationModel+BotKnoepfe`), which sends a raw reply.
    @ObservationIgnored let room: Room?
    @ObservationIgnored private let client: Client?
    /// Redaction rights, injectable so a model without an SDK room (tests, preview) never asks the SDK.
    /// `nil` means: ask the real room, but only when a client session exists.
    @ObservationIgnored private let rechteAbfrage: (@MainActor () async throws -> RoomPowerLevels?)?
    @ObservationIgnored private var mediaSources: [String: MediaSource] = [:]
    /// Media identity per row from the event JSON; carries the key an encrypted film needs.
    @ObservationIgnored private var medienRoh: [String: MedienRoh] = [:]
    @ObservationIgnored private var thumbnailSources: [String: MediaSource] = [:]
    @ObservationIgnored private var videoIDs = Set<String>()
    /// Per row: counts the media handles that newly arrived for it. A remembered window paints before them, and its
    /// rows keep their ids across the handover (P4); a media row includes this in its load key, so a first failure is
    /// retried once the SDK delivered the handle. Deliberately per message: a conversation-wide counter would cancel
    /// and restart unrelated media loads (a running film download) whenever any other handle arrives.
    public private(set) var medienStaende: [String: Int] = [:]
    @ObservationIgnored private var utdSessions = Set<String>()
    @ObservationIgnored private var waitRefresh: Task<Void, Never>?
    @ObservationIgnored private var thumbnails: [String: Data] = [:]
    /// Where a row's still is kept. The app uses the protected shared cache; a test brings its own folder.
    @ObservationIgnored public var standbildCache = MedienCache.shared
    /// Produces the still for a row (download the film, read one frame). Nil uses the real media path; a test injects
    /// a counter or a breaker, so the rules around it (limit, cancel, join) are provable without a server.
    @ObservationIgnored var standbildErzeuger: (@MainActor (ChatMessage) async -> Data?)?
    /// Events whose still could not be produced in this conversation. Remembered in memory, so a row that becomes
    /// visible again does not fetch up to 25 MB again; a fresh open of the conversation may try once more.
    @ObservationIgnored private var standbildFehlgeschlagen = Set<String>()
    /// One running still load per event: the chat row and the album tile of the same message share it.
    @ObservationIgnored let standbildLaeufe = VorschauLaeufe()
    /// Decrypted files written for a viewer; removed when the view closes or the chat is left.
    @ObservationIgnored private var temporaereMedien = Set<URL>()
    @ObservationIgnored private let ownUserID: String
    @ObservationIgnored private var timeline: Timeline?
    @ObservationIgnored private var handle: TaskHandle?
    @ObservationIgnored private var typingHandle: TaskHandle?
    @ObservationIgnored private var typingResetTask: Task<Void, Never>?
    /// Clears a typing indicator whose stop event never arrived; Matrix typing events expire as well.
    @ObservationIgnored private var typingAblauf: Task<Void, Never>?
    @ObservationIgnored private var lastTypingSent = Date.distantPast
    /// Owns the SDK items and maps new diffs off the main actor; only plain rows come back.
    @ObservationIgnored private let bau = Zeitleistenbau()
    @ObservationIgnored private var posten: [Zeilenposten] = []
    @ObservationIgnored private var emptyPages = 0
    /// Room's unread count when this conversation opened; see `ReadMarker`. It decides when the receipt may go.
    @ObservationIgnored private let unreadAtOpen: Int
    /// The count the start position follows. Only a status/broadcast feed differs from `unreadAtOpen`: it opens at its
    /// newest post, see `ReadMarker.unreadForStart`.
    @ObservationIgnored private var startUnread: Int
    @ObservationIgnored private var firstUnreadID: String?
    /// On screen in the chat column. A warm chat in the background (`InboxModel.warmeChats`) keeps its live timeline
    /// and its view, so a switch back only shows it again; meanwhile it reads nothing: no receipt, no read mark.
    @ObservationIgnored public private(set) var imVordergrund = true
    /// Counts the times the chat went to the background; a return that is overtaken by the next leave stays there.
    @ObservationIgnored private var ruhephasen = 0
    /// A warm chat came back with unread messages and its marker is not on screen yet: no receipt (`aufwachen`).
    @ObservationIgnored public private(set) var markeAusstehend = false
    /// The open failed (no timeline): such a chat never stays warm, the next open tries again (review W3).
    @ObservationIgnored public private(set) var oeffnenGescheitert = false
    /// Bumped when a warm chat comes back with a new read marker: the view jumps to it as at a fresh open.
    public private(set) var markenSprung = 0
    /// Bumped when a warm chat comes back and there is no marker to go to (nothing unread, or none could be placed):
    /// the view goes to the chat's end as at a fresh open, wherever the reader left it (issue #79).
    public private(set) var endeSprung = 0
    /// Left for good (`abbrechen`): a warm chat that ended is never shown again.
    public var istAbgebrochen: Bool { abgebrochen }
    /// Rows the timeline really delivered. The remembered start window is *not* counted here: paging decides on
    /// what is loaded, and the window only spares the first paint.
    @ObservationIgnored var loadedRows: [TimelineRow] = []
    /// Whether the user can see this chat right now. Opening runs in the background and the app can lose the focus
    /// meanwhile; a receipt left out is sent later by the view, one sent by mistake cannot be taken back.
    @ObservationIgnored var isVisibleToUser: () -> Bool = { false }
    #if DEBUG
    /// Lab only: the open path has taken its receipt decision (and awaited a receipt it sent). Tests wait for this
    /// event instead of a fixed pause; a request still on its way to the server needs their own quiet window.
    @ObservationIgnored var labOeffnungEntschieden: (() -> Void)?
    #endif
    /// Whether the newest row is really on screen. Only the visibility measurement sets it (one source); a receipt is
    /// sent only while it is true, so a reader scrolled up does not mark unseen messages as read. It starts false:
    /// before the first measurement nothing is known, and a receipt must not go out on a guess.
    public var amEndeSichtbar = false
    /// Lets the host swap a search-hit timeline for the live one once a message went out.
    @ObservationIgnored var onSentWhileFocused: (() -> Void)?
    /// The server took the read receipt: the row may now leave "Neu" on this device too.
    @ObservationIgnored var onReadConfirmed: (@MainActor () -> Void)?
    /// Clears a server-side notification that `timeline.markAsRead` cannot reach (e.g. a reaction on an own message).
    @ObservationIgnored var onServerLesestandNachziehen: (@MainActor (Set<String>) async -> Void)?
    /// Newest reaction event id still ahead of the newest message; changes the receipt key even without a new row.
    @ObservationIgnored var neuesteReaktionID: String?
    /// Live server unread count & explicit unread flag mirrored without mutating `@Observable summary`.
    @ObservationIgnored var serverUnreadStand = 0
    @ObservationIgnored var istMarkiertUngelesen = false
    /// Last server-only unread signature (`serverUnreadStand`, `neuesteReaktionID`, `istMarkiertUngelesen`) that
    /// `markRead` already handled, preventing repeated room-list refreshes from re-triggering `markRead`.
    @ObservationIgnored private var quittierterServerStand: ServerLesestandSignatur?

    private struct ServerLesestandSignatur: Equatable {
        let server: Int
        let reaktion: String?
        let markiert: Bool
    }
    /// Prepares the account's key backup for one rescue run and says what this device can do with it. The inbox binds
    /// it to the SDK; tests and previews leave it nil, and the run then claims nothing about a backup.
    @ObservationIgnored public var backupVorbereiten: (@MainActor () async -> SchluesselRettung.BackupLage)?
    /// Asks the account's own devices for the sessions this chat misses. The other device answers by making its keys
    /// reachable in the backup, then this run retries. Nil in tests and previews.
    @ObservationIgnored public var eigeneGeraeteFragen: (@MainActor ([String]) async -> Bool)?
    /// What the last rescue run in this chat tried and produced. Shown under the affected rows; nil before a run.
    public private(set) var schluesselRettung: SchluesselRettung.Zustand?
    /// One rescue run at a time. A second trigger (a tap while the first run polls, or the answer of another device)
    /// waits for the running attempt instead of starting a competing one that would overwrite its result.
    @ObservationIgnored private var rettungLaeuft = false
    @ObservationIgnored private var rettungNochmal = false
    /// A key arrived and rows changed from "key missing" to text: the inbox preview must follow without a restart.
    @ObservationIgnored var onEntschluesselt: (() -> Void)?
    /// A row was redacted (by us or by someone else): the room list preview and the open chat must follow.
    @ObservationIgnored var onRedaktion: (() -> Void)?
    /// Redacted message ids of the last build, so the preview refresh runs only when one appears.
    @ObservationIgnored private var redigierteIDs = Set<String>()
    /// Room power levels decide whether "Für alle löschen" is offered. Unknown stays false: no menu item on a guess.
    public private(set) var canRedactOwn = false
    public private(set) var canRedactOthers = false
    /// A row changed: an edit or a deletion can make a cached reaction target stale. The inbox drops its small cache.
    @ObservationIgnored var onZeilenGeaendert: (() -> Void)?
    @ObservationIgnored var onEigeneBestaetigt: ((String?, String?) -> Void)?
    @ObservationIgnored var onSendeergebnis: ((Sendeergebnis) -> Void)?
    /// Counts the causes per event for the local diagnosis, shared with the inbox.
    @ObservationIgnored private let diagnostics: KeyDiagnostics?
    /// The receiver of the timeline instance attached right now; it carries that instance's fixed generation.
    @ObservationIgnored private var empfaenger: TimelineItemsListener?
    /// The timeline instance whose diffs count; a handover to the focused window replaces it (S11).
    @ObservationIgnored private let stufe = Zeitleistenstufe()
    /// Measured for AC-06 (Chatwechsel): time from open() to first rows.
    @ObservationIgnored public private(set) var firstRowsAfter: Duration?
    @ObservationIgnored private var openedAt: ContinuousClock.Instant?
    /// Event ids of direct HTTP sends (reused file, „Erneut zustellen“) made on this device. Such a send creates no
    /// local echo, so the id the server answered is the only proof that the row arriving in the timeline is ours.
    public private(set) var eigeneEreignisse: Set<String> = []

    /// The last build that reached the view, and how a running build coalesces further diffs into one.
    @ObservationIgnored private var bild: Zeilenbild?
    @ObservationIgnored private var bauLaeuft = false
    @ObservationIgnored private var bauNochmal = false
    @ObservationIgnored private var bauGeneration = 0
    @ObservationIgnored private var uebernommeneGeneration = 0
    @ObservationIgnored private var bauWartende: [CheckedContinuation<Void, Never>] = []
    /// Set when the user moves to another chat: the open and its pages stop instead of loading on for nobody.
    @ObservationIgnored private var abgebrochen = false
    /// Lab seam (perf build only): with batching off, every build and every diff behaves like the old code. The
    /// shipping app never changes these; the perf app sets them from its command line.
    public nonisolated(unsafe) static var buendelungAktiv = true
    public nonisolated(unsafe) static var diffStromAktiv = true
    /// One consumer loop for all diffs: the order the SDK delivered them in is the order they reach the builder.
    @ObservationIgnored private var diffStrom: AsyncStream<DiffPaket>.Continuation?
    @ObservationIgnored private var diffAufgabe: Task<Void, Never>?
    /// Publishes at most once per window; hundreds of decryption diffs must not each trigger a layout.
    @ObservationIgnored private var letzteVeroeffentlichung: ContinuousClock.Instant?
    @ObservationIgnored private var veroeffentlichung: Task<Void, Never>?
    /// Back-off for the decryption retry: it must not feed itself with new diffs.
    @ObservationIgnored private var utdVersuche = 0
    @ObservationIgnored private var utdSitzungen: Set<String> = []
    @ObservationIgnored private var entschluesselungsTimer: Task<Void, Never>?
    /// Newest message the read receipt already covered; opening a chat must not send a second one.
    @ObservationIgnored private var quittiert: String?
    /// A receipt was already sent before the first rows were known; the next call only records their id.
    @ObservationIgnored private var quittungLeerGesendet = false

    #if DEBUG
    /// Tests only: the timeline items the next build reads, as a page of the timeline would deliver them.
    func labSetzePosten(_ neu: [Zeilenposten]) { posten = neu }

    /// Lab only: an invented thumbnail, so a media row shows the real picture view instead of the retry placeholder.
    public func labSeedThumbnail(_ daten: Data, for messageID: String) { thumbnails[messageID] = daten }

    /// Lab-only conversation without a Matrix room: invented rows for the real chat view. A scene that needs a settled
    /// outbox (the sender's own still while sending) passes its own.
    public init(labRoomID: String, summary: RoomSummary?, rows: [TimelineRow], bridge: BridgeRoomInfo? = nil,
                ausgang: Sendeausgang? = nil) {
        self.focusEventID = nil
        self.silentOpen = true
        self.fromNotification = false
        self.unreadAtOpen = 0
        self.startUnread = 0
        self.nurVorwaermen = false
        self.room = nil
        self.client = nil
        self.rechteAbfrage = nil
        self.roomID = labRoomID
        self.ownUserID = "Du"
        self.summary = summary
        self.neuesteReaktionID = summary?.reaktion?.eventID
        self.serverUnreadStand = summary?.unreadOnServer ?? 0
        self.istMarkiertUngelesen = summary?.isMarkedUnread ?? false
        self.bridge = bridge
        self.diagnostics = nil
        self.ausgang = ausgang ?? Sendeausgang(ordner: FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-summary-lab"))
        self.rows = rows
        // The view renders the grouped rows, not the raw timeline.
        let gebaut = Zeilenaufbau.zeilen(fuer: rows)
        self.zeilen = gebaut
        self.albumZeilen = AlbumZeile.baue(gebaut)
    }
    #endif

    init(room: Room, client: Client?, ownUserID: String, summary: RoomSummary?, focusEventID: String? = nil,
         silentOpen: Bool = false, nurVorwaermen: Bool = false, fromNotification: Bool = false, unreadAtOpen: Int = 0,
         startUnread: Int? = nil,
         diagnostics: KeyDiagnostics? = nil,
         bridge: BridgeRoomInfo? = nil,
         ausgang: Sendeausgang = Sendeausgang(ordner: FileManager.default.temporaryDirectory.appendingPathComponent("mn-sendeausgang")),
         startZeilen: [TimelineRow] = [], startChatZeilen: [ChatZeile] = [],
         rechteAbfrage: (@MainActor () async throws -> RoomPowerLevels?)? = nil) {
        self.focusEventID = focusEventID
        self.sprungAusstehend = focusEventID != nil
        self.silentOpen = silentOpen
        self.nurVorwaermen = nurVorwaermen
        self.fromNotification = fromNotification
        self.unreadAtOpen = unreadAtOpen
        self.startUnread = startUnread ?? unreadAtOpen
        // Both timelines briefly display the bottom while the first unread page is loading.
        markeAusstehend = focusEventID == nil && (startUnread ?? unreadAtOpen) > 0
        self.room = room
        self.client = client
        self.rechteAbfrage = rechteAbfrage
        self.roomID = room.id()
        self.ownUserID = ownUserID
        self.summary = summary
        self.neuesteReaktionID = summary?.reaktion?.eventID
        self.serverUnreadStand = summary?.unreadOnServer ?? 0
        self.istMarkiertUngelesen = summary?.isMarkedUnread ?? false
        self.bridge = bridge
        self.diagnostics = diagnostics
        self.ausgang = ausgang
        // The newest window of the last visit: a known chat shows something at once instead of staying empty
        // until the SDK has answered. The fresh timeline replaces it as soon as it is there.
        if !startZeilen.isEmpty {
            // Display only: `loadedRows` stays empty, so the paging decision below sees the real state.
            let fenster = Array(startZeilen.suffix(60))
            rows = fenster
            // The grouped rows come with the window: a chat visited again does not regroup its rows on the main thread.
            let gebaut = startChatZeilen.isEmpty ? Zeilenaufbau.zeilen(fuer: fenster) : startChatZeilen
            zeilen = gebaut
            albumZeilen = AlbumZeile.baue(gebaut)
        }
        let (strom, fort) = AsyncStream<DiffPaket>.makeStream()
        diffStrom = fort
        diffAufgabe = Task { [weak self] in
            for await paket in strom {
                guard let self, !self.abgebrochen else { return }
                // A diff of the timeline instance that was replaced meanwhile belongs to other items (S11).
                guard self.stufe.nimmtAn(paket) else { continue }
                let ergebnis = await self.bau.verarbeite(paket)
                guard !self.abgebrochen else { return }
                self.uebernehme(ergebnis)
            }
        }
    }

    /// A receiver for one timeline instance. Its generation is fixed here, when the instance is attached: the SDK
    /// keeps calling the listener of the instance it replaced, and such a late diff must not pass as the new one's
    /// (S11). The continuation is captured locally so the SDK's thread never reads a main-actor property.
    private func neuerEmpfaenger(generation: Int) -> TimelineItemsListener {
        let eigen = ownUserID
        let strom = diffStrom
        return TimelineItemsListener(generation: generation, stufe: stufe, eigeneKennung: eigen) { [weak self] paket in
            if Self.diffStromAktiv {
                strom?.yield(paket)
            } else {
                // Old path for the red probe: one task per diff, no ordering guarantee.
                Task { @MainActor [weak self] in
                    guard let self, !self.abgebrochen else { return }
                    let ergebnis = await self.bau.verarbeite(paket)
                    guard !self.abgebrochen else { return }
                    self.uebernehme(ergebnis)
                }
            }
        }
    }

    deinit {
        handle?.cancel()
        waitRefresh?.cancel()
        veroeffentlichung?.cancel()
        diffAufgabe?.cancel()
        diffStrom?.finish()
        entschluesselungsTimer?.cancel()
        if !bauWartende.isEmpty { bauWartende.forEach { $0.resume() } }
    }

    /// The chat leaves the screen but stays warm: its timeline keeps running, it reads nothing until `aufwachen`.
    public func ruhen() {
        ruhephasen &+= 1
        markeAusstehend = false
        guard imVordergrund else { return }
        imVordergrund = false
        stopTyping()
    }

    /// A warm chat comes back on screen with the room's unread count of this moment. Runs in the switch itself, so a
    /// second switch right after it sends this chat back to rest before anything of it ran (review da4c82ee W2).
    ///
    /// With unread messages the read marker goes in front of the first of them as at a fresh open (older pages load
    /// until it has its place, bounded by the unread count), and the view jumps to it (`markenSprung`). Until the marker is on screen
    /// or the reader scrolls (`markeErreicht`), the chat sends no receipt (`markeAusstehend`): its hidden view stood at
    /// the end, and a receipt from there would mark messages read the user has not seen (review W1). Without a marker
    /// after the pages the lock goes, and the chat stays at its end as a fresh open would (review W8).
    @discardableResult
    public func aufwachen(ungelesen: Int, hatUngelesen: Bool = false) -> Task<Void, Never> {
        guard !abgebrochen else { return Task {} }
        let phase = ruhephasen
        imVordergrund = true
        // A warm chat that returns unread (e.g. a reaction or manual unread mark without a new message row) must
        // confirm again instead of being blocked by the earlier receipt key.
        if hatUngelesen || ungelesen > 0 {
            quittiert = nil
            quittungLeerGesendet = false
            quittierterServerStand = nil
        }
        guard ungelesen > 0 || startUnread > 0 || firstUnreadID != nil else {
            endeSprung += 1
            return Task { [weak self] in
                guard let self, phase == self.ruhephasen, self.isVisibleToUser() else { return }
                await self.markRead()
            }
        }
        markeAusstehend = ungelesen > 0
        startUnread = ungelesen
        firstUnreadID = nil
        amEndeSichtbar = false
        planeAufbau()
        // Nothing unread: the old marker goes with this build and no new one comes.
        if ungelesen == 0 { endeSprung += 1 }
        return Task { [weak self] in
            guard let self else { return }
            // The first open may still be attaching the listener or fetching its first page.
            // A missing timeline at that point says nothing about the unread history.
            if ungelesen > 0 { await self.oeffnung?.value }
            guard !self.abgebrochen, phase == self.ruhephasen, !self.oeffnenGescheitert else { return }
            await self.ladeBisZurMarke(phase: phase)
            // Left again meanwhile: it rests, the next return places the marker anew.
            guard !self.abgebrochen, phase == self.ruhephasen, self.markeAusstehend else { return }
            // Publish the target and the jump in the same main actor turn, even if a previous refresh
            // is still inside the batching window. A jump to a missing (or old) marker is lost.
            self.zeigeAusstehendeZeilen()
            if self.firstUnreadID != nil, self.startetAnMarke {
                self.markenSprung += 1
            } else {
                self.endeSprung += 1
                self.markeErreicht()
            }
        }
    }

    private func ladeBisZurMarke(phase: Int, schonGeladen: Int = 0) async {
        let grenze = ReadMarker.seitenlimit(ungelesen: startUnread)
        var seiten = schonGeladen
        while !abgebrochen, phase == ruhephasen, !Task.isCancelled {
            await warteAufAufbau()
            guard !abgebrochen, phase == ruhephasen, !Task.isCancelled, startUnread > 0 else { return }
            guard markeAusstehend || (fromNotification && sprungAusstehend && !sprungAufgegeben) else { return }
            // A page requested by the view is already in flight. Join it without using up the budget.
            if isLoadingOlder {
                await withCheckedContinuation { seitenWartende.append($0) }
                continue
            }
            guard seiten < grenze, firstUnreadID == nil, !reachedStart, !aeltereSeiteGescheitert, timeline != nil else { return }
            seiten += 1
            await loadOlder()
        }
    }

    /// The read marker of a warm chat that came back is on screen, or the reader scrolled: from here the chat reads
    /// as any open chat, by what its view measures.
    public func markeErreicht() {
        guard markeAusstehend else { return }
        markeAusstehend = false
        if isVisibleToUser() { Task { await markRead() } }
    }

    /// The room's summary of this moment for a warm chat that comes back: a removal, a successor room or the follow
    /// state changed while it rested (review W5).
    /// The room's summary of this moment for a warm chat that comes back: a removal, a successor room or the follow
    /// state changed while it rested (review W5).
    public func uebernimm(summary neu: RoomSummary?, reaktionEventID: String? = nil) {
        if let neu, neu != summary { summary = neu }
        if let reaktionEventID {
            neuesteReaktionID = reaktionEventID
        } else if let neu {
            neuesteReaktionID = neu.reaktion?.eventID
        }
        if let neu {
            serverUnreadStand = neu.unreadOnServer
            istMarkiertUngelesen = neu.isMarkedUnread
        }
    }

    /// Updates the non-observed read-state metadata of an open chat from a room-list refresh without redrawing the
    /// timeline. Returns true once when a new unread server-only state (reaction, server count, or explicit flag)
    /// warrants a read confirmation.
    @discardableResult
    func aktualisiereServerStand(unreadOnServer: Int, unreadMessages: Int, isMarkedUnread: Bool,
                                 reaktionEventID: String?, hatUngelesen: Bool, stummOderFeed: Bool) -> Bool {
        serverUnreadStand = unreadOnServer
        istMarkiertUngelesen = isMarkedUnread
        neuesteReaktionID = reaktionEventID
        guard hatUngelesen, !stummOderFeed else { return false }
        let relevant = isMarkedUnread || (unreadOnServer > 0 && (unreadMessages == 0 || reaktionEventID != nil))
        guard relevant else { return false }
        let signatur = ServerLesestandSignatur(server: unreadOnServer, reaktion: reaktionEventID,
                                               markiert: isMarkedUnread)
        guard signatur != quittierterServerStand else { return false }
        quittiert = nil
        quittungLeerGesendet = false
        return true
    }

    /// Resets the receipt guard once when the user re-selects an open chat that still shows as unread.
    func markiereQuittungOffen() {
        quittiert = nil
        quittungLeerGesendet = false
        quittierterServerStand = nil
    }

    /// Leaves this chat: running pages and late diffs are dropped, the host keeps a small window for the next visit.
    public func abbrechen() {
        guard !abgebrochen else { return }
        abgebrochen = true
        veroeffentlichung?.cancel()
        veroeffentlichung = nil
        bauGeneration += 1
        handle?.cancel()
        typingHandle?.cancel()
        typingResetTask?.cancel()
        typingAblauf?.cancel()
        diffAufgabe?.cancel()
        diffStrom?.finish()
        entschluesselungsTimer?.cancel()
        if !bauWartende.isEmpty { bauWartende.forEach { $0.resume() }; bauWartende = [] }
        seiteBeendet()
    }

    private static let log = Logger(subsystem: "org.example.pling", category: "timeline")

    /// SDK handles that travel through a background call. The core behind them is thread-safe.
    private final class Zimmer: @unchecked Sendable {
        let room: Room
        init(_ room: Room) { self.room = room }
    }
    private final class Zeitachse: @unchecked Sendable {
        let timeline: Timeline
        init(_ timeline: Timeline) { self.timeline = timeline }
    }

    private nonisolated static func zeitachse(fuer zimmer: Zimmer, focus: String?) async throws -> Zeitachse {
        let room = zimmer.room
        let timeline: Timeline
        if let focus {
            timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: .event(eventId: focus, numContextEvents: 30, threadMode: .automatic(hideThreadedEvents: false)),
                filter: .all, internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .messageLikeEvents,
                reportUtds: false))
        } else {
            timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: .live(hideThreadedEvents: false), filter: .all, internalIdPrefix: nil,
                dateDividerMode: .daily, trackReadReceipts: .messageLikeEvents, reportUtds: false))
        }
        return Zeitachse(timeline)
    }

    func open() async {
        guard let room else { return }
        openedAt = ContinuousClock.now
        // A fresh open may try a still that failed in this session once more: the film or the network may have
        // changed since (review point 1).
        standbildFehlgeschlagen.removeAll()
        verschluesselt = !(await bestaetigtUnverschluesselt())
        do {
            // Building a timeline for a long room reads the store: in the simulator that alone took hundreds of
            // milliseconds. It runs off the main actor; only the finished handle comes back.
            // Always the live timeline first, also for a message to open at: an event-focused timeline never receives
            // new messages (3.11.2026). `fokusZeitleisteWaehlen` swaps it only for a message beyond the live history.
            // A client that is still resuming from the background fails here for a moment (`Aufbaufrist`).
            let timeline = try await Aufbaufrist.bauen(frist: aufbauFrist, abgebrochen: { [weak self] in self?.abgebrochen ?? true }) {
                try await Self.zeitachse(fuer: Zimmer(room), focus: nil).timeline
            }
            guard !abgebrochen else { return }
            self.timeline = timeline
            let liste = neuerEmpfaenger(generation: stufe.generation)
            empfaenger = liste
            handle = await timeline.addListener(listener: liste)
            guard !abgebrochen else { return }
            if nurVorwaermen {
                // Only the local timeline window: no typing subscription, no pages, no member lookup, no receipt.
                return
            }
            // Delete permissions belong to the room; without a value no menu item is shown. A failing lookup or a
            // model without an SDK session must not stop the chat from opening.
            if let levels = await redaktionsrechte() {
                canRedactOwn = levels.canOwnUserRedactOwn()
                canRedactOthers = levels.canOwnUserRedactOther()
            }
            typingHandle = room.subscribeToTypingNotifications(listener: TypingListener { [weak self] ids in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.setzeTippende(ids)
                }
            })
            // The remembered window counts as visible rows: its chat does not page again just because the fresh
            // timeline has not arrived yet.
            if rows.count < 30 { await loadOlder() }
            // The newest rows are already on screen; the read marker is placed as soon as the page that holds
            // the first unread message is there. No empty window while that happens: the view jumps to the
            // marker once it exists, unless the reader has started scrolling.
            if startUnread > 0 { await ladeBisZurMarke(phase: 0, schonGeladen: 1) }
            guard !abgebrochen else { return }
            if ruhephasen == 0, markeAusstehend {
                zeigeAusstehendeZeilen()
                if !startetAnMarke { markeErreicht() }
            }
            if let focusEventID {
                await fokusZeitleisteWaehlen(focusEventID, room: room)
                landungBefristen()
            }
            if abgebrochen { return }
            // After the first frame: resolving members triggers a diff and a re-layout, and the reader should see
            // the rows before that happens.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await timeline.fetchMembers()
                await self.ladeMitglieder()
            }
            if isVisibleToUser(), unreadAtOpen == 0 { await markRead(trigger: .chatOpened) }
            #if DEBUG
            labOeffnungEntschieden?()
            #endif
            #if DEBUG || LABOR
            // Lab only: report where the chat really opened, as numbers without content. The lab scene reads it to
            // prove the start position of invented rooms (status feed, broadcast list, channel, group) on Mac and iPhone.
            if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
                let grenze = ContinuousClock.now.advanced(by: .seconds(3))
                while !abgebrochen, ContinuousClock.now < grenze,
                      bild == nil || (bild!.rows.count < 30 && !reachedStart) {
                    await warteAufAufbau()
                    if bild == nil || (bild!.rows.count < 30 && !reachedStart) {
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                }
                print("labor.start raum=\(roomID) ungelesen=\(startUnread) startzaehler=\(unreadAtOpen) anfang=\(reachedStart ? 1 : 0) "
                      + "marke=\(bild?.markeIndex ?? -1) startet=\(bild?.startetAnMarke == true ? 1 : 0) "
                      + "zeilen=\(bild?.zeilen.count ?? 0) ersterUngelesener=\(bild?.ersterUngelesener == nil ? 0 : 1)")
            }
            #endif
        } catch {
            Self.log.error("open failed: \(String(describing: error), privacy: .private)")
            errorMessage = "Chat konnte nicht geladen werden."
            oeffnenGescheitert = true
        }
    }

    /// Keeps the live timeline when the message to open at is loaded, on its way or a page or two back; otherwise
    /// swaps in the detached window around it. Its first update replaces the rows (`reset`), so nothing mixes.
    private func fokusZeitleisteWaehlen(_ focus: String, room: Room) async {
        var seiten = 0
        var ereignisZeit: Date?
        var zeitGelesen = false
        while !abgebrochen, !sprungAufgegeben {
            await warteAufAufbau()
            let nachrichten = loadedRows.lazy.compactMap { row -> ChatMessage? in
                if case .message(let message) = row { message } else { nil }
            }
            let enthalten = nachrichten.contains { $0.eventID == focus }
            if !enthalten, !zeitGelesen {
                zeitGelesen = true
                ereignisZeit = (try? await room.loadOrFetchEvent(eventId: focus)).map { SDKMapping.date($0.timestamp()) }
            }
            let schritt = FokusZeitleiste.schritt(enthalten: enthalten, ereignisZeit: ereignisZeit,
                                                  neuesteZeit: nachrichten.map(\.timestamp).max(), amAnfang: reachedStart,
                                                  seiten: seiten)
            Self.log.info("focus step=\(String(describing: schritt), privacy: .public) pages=\(seiten, privacy: .public)")
            switch schritt {
            case .live:
                return
            case .weiterBlaettern:
                await loadOlder()
                seiten += 1
            case .fokussiert:
                do {
                    let fenster = try await Self.zeitachse(fuer: Zimmer(room), focus: focus).timeline
                    // The reader took over meanwhile: the rows they are reading stay.
                    guard !abgebrochen, !sprungAufgegeben else { return }
                    // Late diffs of the live timeline must not land in the focused window's items.
                    let neu = stufe.weiter()
                    handle?.cancel()
                    timeline = fenster
                    reachedStart = false
                    aeltereSeiteGescheitert = false
                    emptyPages = 0
                    isFocused = true
                    let liste = neuerEmpfaenger(generation: neu)
                    empfaenger = liste
                    handle = await fenster.addListener(listener: liste)
                } catch {
                    // The live chat stays: better than no chat at all.
                    Self.log.error("focused timeline failed: \(String(describing: error), privacy: .private)")
                }
                return
            }
        }
    }

    private func seiteBeendet() {
        isLoadingOlder = false
        seitenWartende.forEach { $0.resume() }
        seitenWartende.removeAll()
    }

    public func loadOlder() async {
        guard let timeline, !isLoadingOlder, !reachedStart, !abgebrochen else { return }
        isLoadingOlder = true
        defer { seiteBeendet() }
        // Keep paging until visible rows grow: state/membership events add timeline items but no rows,
        // and the view only re-triggers when the first row changes.
        for _ in 0..<6 where !reachedStart {
            if abgebrochen { return }
            do {
                let before = loadedRows.count
                Self.log.info("paginate start rows=\(before, privacy: .public)")
                reachedStart = try await timeline.paginateBackwards(numEvents: 50)
                aeltereSeiteGescheitert = false
                Self.log.info("paginate done reachedStart=\(self.reachedStart, privacy: .public) rows=\(self.loadedRows.count, privacy: .public)")
                // Diffs arrive asynchronously; give them up to 2 s before counting the page as empty.
                for _ in 0..<20 where loadedRows.count == before && !reachedStart { try? await Task.sleep(for: .milliseconds(100)) }
                if loadedRows.count > before {
                    emptyPages = 0
                    await warteAufAufbau() // the marker is known before the caller asks
                    return
                }
                emptyPages += 1
                // Nothing visible left on the server: a heuristic, two pages without growth within 2 s each, that
                // `Lesebestaetigung.ohneZeile` also reads as the start of the history (its ceiling names this).
                if emptyPages >= 2 { reachedStart = true }
            } catch {
                Self.log.error("paginate failed: \(String(describing: error), privacy: .private)")
                errorMessage = "Ältere Nachrichten konnten nicht geladen werden."
                aeltereSeiteGescheitert = true
                return
            }
        }
    }

    /// The timeline a send goes through. The composer takes text the moment the chat shows, and `open()` builds this
    /// chat's timeline off the main actor: a message sent in that first moment found none and was dropped, after
    /// the field had already been emptied (13.11.2026, lab „senden-nach-wechsel“). Until the open has delivered, and
    /// when the chat was left or its open failed meanwhile, the room's own timeline takes the message, as it does
    /// for a reply to a chat that is not open (`InboxModel.sendeOhnePause`). The send queue belongs to the room, so
    /// the message shows in this chat as soon as its timeline is there. A send without any timeline says so.
    private func zeitachseZumSenden() async -> Timeline? {
        if let timeline { return timeline }
        guard let room else { return nil }
        if let ersatz = try? await room.timeline() { return timeline ?? ersatz }
        errorMessage = "Nachricht konnte nicht gesendet werden."
        return nil
    }

    /// Sends a text, as a reply when one is pending in the composer. `alsAntwort: false` is for sends that do not
    /// come from this composer (Siri, a notification or menu bar reply, the share sheet): they never pick up the
    /// reply the user started here and leave it pending. `true` only once the server took the message.
    @discardableResult
    public func send(_ text: String, alsAntwort: Bool = true) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let timeline = await zeitachseZumSenden() else { return false }
        // A service without replies gets the quote in the text instead of a relation the bridge would drop.
        let ausgang = Antwortbezug.ausgang(text: trimmed, antwort: alsAntwort ? replyingTo : nil, weg: antwortweg)
        let content = Nachrichteninhalt.fuer(ausgang.text)
        do {
            if let reply = ausgang.antwortAuf {
                _ = try await timeline.sendReply(msg: content, eventId: reply)
            } else {
                _ = try await timeline.send(msg: content)
            }
            if alsAntwort { stopTyping() }
            sent(antwortVerbraucht: alsAntwort)
            return true
        } catch {
            errorMessage = "Nachricht konnte nicht gesendet werden."
            return false
        }
    }

    /// Uploads a file, image or video from disk into the conversation (as a reply when one is pending).
    /// The entry stands in the chat before anything is copied and stays when the upload fails — never a silent loss.
    /// Returns whether the upload reached the send queue, so the GIF picker only records a recent after a real send.
    @discardableResult
    public func sendAttachment(_ url: URL, caption: String? = nil) async -> Bool {
        guard let timeline else { return false }
        // The size is read inside the picker's security scope, where it is reliable (review 2, point 5).
        let eintrag = ausgang.anlegen(url: url, roomID: roomID, art: Self.anhangArt(fuer: url),
                                      caption: Self.captionText(caption))
        return await sende(eintrag, mit: timeline, von: url)
    }

    /// Trim a caption and treat an empty field as none. One rule for the outbox and the event.
    nonisolated static func captionText(_ caption: String?) -> String? {
        guard let caption else { return nil }
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }


    /// The kind of event an attachment goes out as; a `.mov` must not become a plain document.
    nonisolated static func anhangArt(fuer url: URL) -> AnhangArt {
        let typ = UTType(filenameExtension: url.pathExtension) ?? .data
        return AnhangArt.art(fuer: typ)
    }

    /// The MIME of a voice note that is AAC in an MP4 container, as the recorder writes it: Matrix clients expect
    /// `audio/mp4` for it; `UTType.preferredMIMEType` reports `audio/x-m4a`, which some clients show as unknown.
    /// Where the service takes Ogg/Opus the note is converted and names `Sprachformat.mimetype` (`sendVoice`).
    nonisolated static let voiceMimetype = "audio/mp4"

    /// What a voice note's event declares: the length the recorder measured, the size of the uploaded file and the
    /// MIME of that file. The SDK copies duration and waveform into MSC1767 from these.
    nonisolated static func sprachInfo(fuer url: URL, dauer: TimeInterval?, size: UInt64?) -> AudioInfo {
        AudioInfo(duration: dauer ?? 0, size: size, mimetype: Sprachformat.mimetype(fuer: url))
    }

    /// "200" for 200 MB, for the refusal text.
    nonisolated static func megabytes(_ bytes: Int64) -> Int { Int(bytes / (1024 * 1024)) }

    /// A late refusal from the send queue (413 after the upload started, a timeout, a lost connection) arrives as a
    /// failed echo. It is classified once, so the outbox row and the chat text name the cause.
    private func meldeSendeausgangFehler(_ rows: [TimelineRow]) {
        for eintrag in ausgang.offene(roomID) where eintrag.zustand == .eingereiht {
            guard let echo = ausgang.echo(fuer: eintrag, in: rows), echo.sendState == .failed,
                  let roh = echo.sendFehler else { continue }
            let art = Sendefehler.art(fuerText: roh)
            let grenze = art == .zuGross ? letzteServerGrenze : nil
            let text = Sendefehler.meldung(dateiname: eintrag.dateiName, art: art, grenze: grenze)
            ausgang.zustand(eintrag.id, .fehler, meldung: text, art: art)
            errorMessage = text
        }
    }

    /// The last `m.upload.size` this chat used, for a "zu groß" message that arrives from the queue.
    private var letzteServerGrenze: MedienGrenze? {
        letzteServerBytes.map { MedienGrenze(bytes: $0, herkunft: .server) }
    }

    /// True only when the room is confirmed unencrypted right now. `isEncrypted()` cannot fail and answers false when
    /// the state is merely unknown, so it is not used: `latestEncryptionState()` throws, and anything but
    /// `.notEncrypted` (encrypted, unknown, an error, no session) counts as encrypted.
    private func bestaetigtUnverschluesselt() async -> Bool {
        if let verschluesselungsPruefung { return await verschluesselungsPruefung() }
        if let zustandAbfrage { return await Self.istUnverschluesselt(zustandAbfrage) }
        guard client != nil, let room else { return false }
        return await Self.istUnverschluesselt { try await room.latestEncryptionState() }
    }

    /// Only `.notEncrypted` opens the direct way; encrypted, unknown and a thrown error all keep it closed.
    static func istUnverschluesselt(_ abfrage: () async throws -> EncryptionState) async -> Bool {
        (try? await abfrage()) == .notEncrypted
    }

    /// Hands the event to the server outside the SDK queue, which never encrypts. The encryption state is asked again
    /// immediately before, because it can change while the chat is open; no confirmed plaintext room, no raw send.
    /// An unclear answer (timeout, 5xx) repeats the same transaction id, so the server cannot take it twice.
    private func sendeRohes(_ inhalt: String, transaktion: String) async -> RohErgebnis {
        guard let rohesEreignis else { return .abgelehnt }
        var ergebnis = RohErgebnis.unklar
        for versuch in 0..<3 {
            if versuch > 0 { try? await Task.sleep(for: .milliseconds(300 * versuch)) }
            // Before every single attempt: a room can switch encryption on between two tries.
            guard await bestaetigtUnverschluesselt() else {
                verschluesselt = true
                // Nothing sent yet: the SDK path may take over. After an unclear try the server may hold the event,
                // so the answer stays unclear and the caller must not upload.
                return versuch == 0 ? .abgelehnt : .unklar
            }
            verschluesselt = false
            ergebnis = await rohesEreignis(roomID, inhalt, transaktion)
            if ergebnis == .abgelehnt, versuch > 0 { ergebnis = .unklar } // an earlier try may have been taken
            if let id = ergebnis.ereignisID {
                // This device's own direct send: remember the id, so the row arriving later counts as sent here even
                // though it carries no transaction id (S4).
                eigeneEreignisse.insert(id)
            }
            if ergebnis != .unklar { break }
        }
        return ergebnis
    }

    /// A stable id per target: the outbox entry for a reused upload, the failed event for a resend.
    nonisolated static func rohTransaktion(_ praefix: String, _ schluessel: String) -> String {
        let digest = SHA256.hash(data: Data(schluessel.utf8)).map { String(format: "%02x", $0) }.joined()
        return "pling-\(praefix)-\(digest.prefix(32))"
    }

    /// Waits up to ten seconds for the echo's mxc URI and remembers it, so the next send of the same file skips the
    /// upload. It never blocks the send itself.
    private func merkeMxcSpaeter(hash: String, groesse: Int64, mimetype: String, name: String, transaktion: String?,
                                 seit: Date) {
        guard let konto = medienKonto else { return }
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !self.abgebrochen else { return }
                if let mxc = self.mxcInZeilen(name: name, groesse: groesse, transaktion: transaktion, seit: seit) {
                    self.medienIndex?.merke(konto: konto, hash: hash, size: groesse, mxc: mxc, mimetype: mimetype,
                                            verschluesselt: self.verschluesselt)
                    return
                }
            }
        }
    }

    /// The mxc of the row that belongs to this send: by transaction id; once the echo lost its transaction id, by name
    /// and declared size, but only among rows newer than this send, so an older file of the same name is never taken.
    private func mxcInZeilen(name: String, groesse: Int64, transaktion: String?, seit: Date) -> String? {
        for row in rows.reversed() {
            guard case .message(let nachricht) = row, nachricht.isOwn, let mxc = nachricht.mediaURL else { continue }
            if let transaktion, nachricht.transactionID == transaktion { return mxc }
            if nachricht.timestamp >= seit.addingTimeInterval(-5), nachricht.mediaSize == groesse,
               Self.medienName(fuer: nachricht) == name { return mxc }
        }
        return nil
    }

    /// Sends one queued entry. `quelle` nil means the copy already in the outbox (a retry). On a failure the entry
    /// keeps its row, so the user can send it again or discard it.
    ///
    /// Before anything is uploaded, app, homeserver (`m.upload.size`) and the bridge's network limit decide the file:
    /// a too-large file is refused with the real number and the service that refused it. A video over the service's
    /// video limit goes out as a document when that path takes it.
    private func sende(_ eintrag: Sendeausgang.Eintrag, mit timeline: Timeline, von quelle: URL?) async -> Bool {
        ausgang.zustand(eintrag.id, .laeuft)
        // An unclear direct send is only ever repeated as the same PUT: the server may hold the event, so no upload.
        if quelle == nil, let offen = ausgang.eintrag(eintrag.id)?.rohOffen {
            return await wiederholeRohversand(eintrag, offen)
        }
        let dienst = DienstMediengrenzen.fuer(dienstID: bridge?.protocolID)
        let server = await serverUploadGrenze?()
        letzteServerBytes = server
        var art = eintrag.art
        let url: URL
        let sendeStart = Date()
        // The state is read fresh for every send; an unknown one counts as encrypted and takes the SDK path.
        verschluesselt = !(await bestaetigtUnverschluesselt())
        // Hashing costs one streamed read and only pays off in an unencrypted room with an index.
        let hashen = !verschluesselt && medienIndex != nil && medienKonto != nil
        var hash: String?
        if let quelle {
            switch await ausgang.kopiere(eintrag.id, von: quelle, klasse: Sendeausgang.klasse(fuer: eintrag.art),
                                         server: server, dienst: dienst, hashen: hashen) {
            case .ok(let kopie, let digest):
                url = kopie
                hash = digest
            case .alsDatei(let kopie, _, let digest):
                ausgang.artSetzen(eintrag.id, .datei)
                art = .datei
                url = kopie
                hash = digest
            case .zuGross(let groesse, let grenze):
                let text = MedienGrenzen.meldung(dateiname: eintrag.dateiName, groesse: groesse, grenze: grenze)
                ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .zuGross)
                errorMessage = text
                return false
            case .keinPlatz(let groesse, let frei):
                let text = "Für die Kopie von „\(eintrag.dateiName)“ fehlt Speicherplatz: \(MedienGrenzen.groesse(groesse)) nötig, "
                    + "\(MedienGrenzen.groesse(frei)) frei."
                ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .anderer)
                errorMessage = text
                return false
            case .nichtLesbar:
                ausgang.zustand(eintrag.id, .fehler, meldung: "\(eintrag.dateiName) konnte nicht gelesen werden.")
                errorMessage = "\(eintrag.dateiName) konnte nicht gelesen werden."
                return false
            }
        } else {
            // A retry keeps our copy; the limits are checked again, because the server may have changed its own since
            // the failure (the 413 case this fixes) and a now-too-large copy must not start another long upload.
            // A copy that is missing (cancelled, no room left) is never replaced by a guess: the user picks the file again.
            guard let eigene = ausgang.datei(eintrag.id), FileManager.default.fileExists(atPath: eigene.path) else {
                let text = "Die Kopie von „\(eintrag.dateiName)“ fehlt. Bitte die Datei erneut auswählen."
                ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .anderer)
                errorMessage = text
                return false
            }
            if hashen {
                hash = await Task.detached(priority: .utility) { MedienHash.sha256(eigene) }.value
            }
            let groesse = (try? eigene.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            switch MedienGrenzen.entscheide(groesse: groesse, klasse: Sendeausgang.klasse(fuer: eintrag.art),
                                            server: server, dienst: dienst) {
            case .zuGross(let grenze):
                let text = MedienGrenzen.meldung(dateiname: eintrag.dateiName, groesse: groesse, grenze: grenze)
                ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .zuGross)
                errorMessage = text
                return false
            case .alsDatei:
                ausgang.artSetzen(eintrag.id, .datei)
                art = .datei
            case .erlaubt:
                break
            }
            url = eigene
        }
        // A picture never leaves with the place it was taken (#44). Our own copy is cleaned, on a retry too (a copy
        // stored by an older build), and decided by the file's content, not its name: a picture sent as a document
        // or under a film's extension counts as well, and a file that is no picture is not touched. Only our own
        // recording is left out. If the place cannot be removed nothing is uploaded: the row says why and keeps
        // the copy.
        if art != .sprache {
            switch await Task.detached(priority: .utility, operation: { Standortbereinigung.bereinige(url) }).value {
            case .unveraendert:
                break
            case .bereinigt:
                // The uploaded bytes changed: the hash of the original must neither find an older upload that still
                // carries the place nor be remembered for these bytes.
                hash = hashen ? await Task.detached(priority: .utility) { MedienHash.sha256(url) }.value : nil
            case .gescheitert:
                return rohFehler(eintrag, Standortbereinigung.meldung(dateiname: eintrag.dateiName))
            }
        }
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) }
        let mimetype = type.preferredMIMEType ?? "application/octet-stream"
        // A service without replies gets the quote in the caption instead of a relation it would drop (Antwortbezug).
        let bezug = Antwortbezug.beschriftung(eintrag.caption, antwort: replyingTo, weg: antwortweg)
        // The same file was uploaded before: send it again by its known mxc URI instead of uploading it a second time.
        // A video never takes this shortcut: the reused JSON carries no thumbnail_info, and every video from Pling must
        // arrive with a real preview. It uploads again through the SDK, which carries the new thumbnail.
        if art != .video, let hash, let konto = medienKonto, let groesse = size.map(Int64.init),
           let treffer = MedienWiederverwendung.treffer(index: medienIndex, konto: konto, hash: hash, groesse: groesse,
                                                        verschluesselt: verschluesselt) {
            // The file may be gone (retention, admin cleanup): the entry is then dropped and the file uploads normally.
            let vorhanden = await medienVorhanden?(treffer.mxc)
            if vorhanden == false { medienIndex?.entferne(konto: konto, hash: hash, size: groesse) }
            if vorhanden == true {
                let abmessung = await Self.abmessung(art: art, url: url, type: type, size: size)
                let inhalt = MedienEreignis.json(MedienEreignis.inhalt(
                    fuer: art, dateiName: eintrag.dateiName, mxc: treffer.mxc, mimetype: treffer.mimetype,
                    groesse: groesse, breite: abmessung.breite, hoehe: abmessung.hoehe,
                    dauer: eintrag.dauer ?? abmessung.dauer, caption: bezug.caption, antwortAuf: bezug.antwortAuf))
                if let inhalt {
                    let transaktion = Self.rohTransaktion("wv", eintrag.id.uuidString)
                    ausgang.rohOffenSetzen(eintrag.id, .init(transaktion: transaktion, inhalt: inhalt))
                    switch await sendeRohes(inhalt, transaktion: transaktion) {
                    case .gesendet:
                        ausgang.entfernen(eintrag.id)
                        sent()
                        return true
                    case .unklar:
                        // The server may hold the event already: no upload. The retry repeats the same transaction id.
                        let text = "Das Senden von „\(eintrag.dateiName)“ ist unklar. Erneut senden wiederholt es ohne zweiten Upload."
                        ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .netzwerk)
                        errorMessage = text
                        return false
                    case .abgelehnt:
                        // Refused before anything could be taken: the SDK upload below is the safe path.
                        ausgang.rohOffenSetzen(eintrag.id, nil)
                    }
                }
            }
        }
        let params = UploadParameters(source: .file(filename: url.path), caption: bezug.caption,
                                      formattedCaption: nil, mentions: nil,
                                      inReplyTo: bezug.antwortAuf)
        do {
            var handle: SendAttachmentJoinHandle?
            switch art {
            case .bild:
                handle = try timeline.sendImage(params: params, thumbnailSource: nil,
                                                imageInfo: Self.imageInfo(for: url, type: type, size: size))
            case .video:
                // The event carries a real preview: the SDK uploads it as the Matrix thumbnail and fills
                // `thumbnail_info` from it, encrypted like the film in an encrypted room. A failed still never
                // blocks the film itself.
                if let port = videoSendePort {
                    try await Self.videoSchritt(params: params, url: url, type: type, size: size, sende: port)
                } else {
                    try await Self.videoSchritt(params: params, url: url, type: type, size: size) { params, vorschau, info in
                        try await timeline.sendVideo(params: params, thumbnailSource: vorschau, videoInfo: info).join()
                    }
                }
            case .sprache:
                let info = Self.sprachInfo(fuer: url, dauer: eintrag.dauer, size: size)
                if let welle = eintrag.welle, !welle.isEmpty {
                    handle = try timeline.sendVoiceMessage(params: params, audioInfo: info, waveform: welle)
                } else {
                    handle = try timeline.sendAudio(params: params, audioInfo: info)
                }
            case .datei:
                handle = try timeline.sendFile(params: params, fileInfo: FileInfo(
                    mimetype: type.preferredMIMEType ?? "application/octet-stream", size: size,
                    thumbnailInfo: nil, thumbnailSource: nil))
            }
            try await handle?.join()
            // `join()` ends when the event stands in the send queue, not when the server has it: the echo carries the
            // final state (`.sending` with progress, `.failed` with retry and abort). The entry waits for that echo.
            ausgang.zustand(eintrag.id, .eingereiht)
            // The echo is in the timeline now. Its transaction id is the only exact link; without one, matching falls
            // back to art and time, never to a name alone.
            if let echo = ausgang.echo(fuer: eintrag, in: rows) {
                ausgang.transaktion(eintrag.id, echo.transactionID)
            }
            ausgang.abgleichen(rows, roomID: roomID)
            // Remember the URI for this file so a second send of the same bytes skips the upload.
            if let hash, let groesse = size.map(Int64.init), let aktuell = ausgang.eintrag(eintrag.id) {
                let mxc = ausgang.echo(fuer: aktuell, in: rows).flatMap { mediaSources[$0.id]?.url() }
                if let mxc, let konto = medienKonto {
                    medienIndex?.merke(konto: konto, hash: hash, size: groesse, mxc: mxc, mimetype: mimetype,
                                       verschluesselt: verschluesselt)
                } else {
                    // The echo often appears a moment after the send; its mxc is then looked up in the built rows.
                    merkeMxcSpaeter(hash: hash, groesse: groesse, mimetype: mimetype, name: eintrag.dateiName,
                                    transaktion: aktuell.transactionID, seit: sendeStart)
                }
            }
            sent()
            return true
        } catch {
            // The row stays at the entry with „Erneut senden“; the same text keeps the reason visible in the chat.
            // The reason is classified, so a timeout, a lost network and a server refusal read differently.
            let fehlerart = Sendefehler.art(fuer: error)
            let bekannteGrenze = fehlerart == .zuGross
                ? server.map { MedienGrenze(bytes: $0, herkunft: .server) } : nil
            let text = Sendefehler.meldung(dateiname: eintrag.dateiName, art: fehlerart, grenze: bekannteGrenze)
            ausgang.zustand(eintrag.id, .fehler, meldung: text, art: fehlerart)
            errorMessage = text
            // Never reached the timeline as `.sending`, so `Sendeergebnis` cannot see it: report it here.
            onSendeergebnis?(.fehlgeschlagen)
            return false
        }
    }

    private func rohFehler(_ eintrag: Sendeausgang.Eintrag, _ text: String) -> Bool {
        ausgang.zustand(eintrag.id, .fehler, meldung: text, art: .anderer)
        errorMessage = text
        return false
    }

    /// The retry of an unclear direct send: the stored PUT again, nothing else. A room that turned encrypted (or whose
    /// state cannot be confirmed) gets no plaintext; the entry says so. Existence checks are not repeated: the event
    /// may already be there, and an upload is never an option from here.
    private func wiederholeRohversand(_ eintrag: Sendeausgang.Eintrag, _ offen: Sendeausgang.RohOffen) async -> Bool {
        guard await bestaetigtUnverschluesselt() else {
            verschluesselt = true
            return rohFehler(eintrag, "Nicht zugestellt: Der Chat ist inzwischen verschlüsselt oder lässt sich nicht prüfen. "
                + "„\(eintrag.dateiName)“ wird nicht im Klartext gesendet. Bitte verwerfen und neu senden.")
        }
        switch await sendeRohes(offen.inhalt, transaktion: offen.transaktion) {
        case .gesendet:
            ausgang.entfernen(eintrag.id)
            sent()
            return true
        case .unklar, .abgelehnt:
            return rohFehler(eintrag, "Das Senden von „\(eintrag.dateiName)“ ist weiter unklar. "
                + "Erneut senden wiederholt nur dieselbe Anfrage, es wird nicht doppelt hochgeladen.")
        }
    }

    /// Sends a failed outbox entry again from our own copy — but only when it was not delivered after all. A send that
    /// finished while the chat was closed must not be uploaded twice (review 3, point 3).
    public func erneutSenden(_ id: UUID) async {
        guard let timeline, let eintrag = ausgang.eintrag(id) else { return }
        if ausgang.istZugestellt(id, rows: rows) {
            ausgang.entfernen(id)
            return
        }
        _ = await sende(eintrag, mit: timeline, von: nil)
    }

    public func sendeEintragVerwerfen(_ id: UUID) { ausgang.entfernen(id) }

    /// Sends an own attachment again whose bridge delivery failed, without uploading it again: the new event keeps the
    /// known mxc URI and the file's info. The transaction id is stable per failed event, the button is locked while it
    /// runs, and an encrypted or unconfirmed room refuses (no reusable URI there).
    @discardableResult
    public func erneutZustellen(_ message: ChatMessage) async -> Bool {
        guard let eventID = message.eventID, let mxc = message.mediaURL else {
            errorMessage = "Für diese Nachricht ist keine Datei auf dem Server bekannt."
            return false
        }
        guard !zustellungLaeuft.contains(eventID), !zugestellt.contains(eventID) else { return false }
        zustellungLaeuft.insert(eventID)
        defer { zustellungLaeuft.remove(eventID) }
        guard let art = Self.anhangArt(fuer: message.kind) else {
            errorMessage = "Diese Nachricht lässt sich nicht erneut zustellen."
            return false
        }
        guard await bestaetigtUnverschluesselt() else {
            verschluesselt = true
            errorMessage = "In diesem Chat muss die Datei neu hochgeladen werden."
            return false
        }
        if await medienVorhanden?(mxc) != true {
            errorMessage = "Die Datei ist auf dem Server nicht mehr vorhanden oder nicht erreichbar. Bitte neu senden."
            return false
        }
        let name = Self.medienName(fuer: message) ?? "anhang"
        guard let inhalt = MedienEreignis.json(MedienEreignis.inhalt(
            fuer: art, dateiName: name, mxc: mxc, mimetype: message.mediaMime ?? "application/octet-stream",
            groesse: message.mediaSize ?? 0, dauer: message.videoDuration)) else {
            errorMessage = "Diese Nachricht lässt sich nicht erneut zustellen."
            return false
        }
        switch await sendeRohes(inhalt, transaktion: Self.rohTransaktion("rd", eventID)) {
        case .gesendet:
            errorMessage = nil
            zugestellt.insert(eventID)
            return true
        case .unklar:
            errorMessage = "Das erneute Zustellen ist unklar. Ein weiterer Versuch sendet es nicht doppelt."
            return false
        case .abgelehnt:
            errorMessage = "Erneut zustellen fehlgeschlagen."
            return false
        }
    }

    /// Width, height and duration of a file for the reused event, so the receiver can place it before loading.
    static func abmessung(art: AnhangArt, url: URL, type: UTType, size: UInt64?) async -> (breite: Int?, hoehe: Int?, dauer: Double?) {
        switch art {
        case .bild:
            let info = imageInfo(for: url, type: type, size: size)
            return (info.width.map { Int($0) }, info.height.map { Int($0) }, nil)
        case .video:
            let info = await videoInfo(for: url, type: type, size: size)
            return (info.width.map { Int($0) }, info.height.map { Int($0) }, info.duration)
        default:
            return (nil, nil, nil)
        }
    }

    /// Events a bridge failure notice reports. Only the room's bridge bot counts (a member could imitate the wording),
    /// and an event with a later own message pointing at the same file counts as delivered again.
    static func bridgeAbgelehnte(in rows: [TimelineRow]) -> Set<String> {
        let nachrichten = rows.compactMap { row -> ChatMessage? in
            if case .message(let nachricht) = row { nachricht } else { nil }
        }
        let ziele = nachrichten.compactMap { nachricht -> String? in
            guard Network.isBridgeBot(nachricht.senderID, displayName: nachricht.senderName) else { return nil }
            return nachricht.bridgeFehlerFuer
        }
        return Set(ziele.filter { id in
            guard let original = nachrichten.first(where: { $0.eventID == id }), let url = original.mediaURL else { return true }
            return !nachrichten.contains { $0.isOwn && $0.mediaURL == url && $0.eventID != id && $0.timestamp > original.timestamp }
        })
    }

    /// Whether a bridge failure notice in this timeline reports the message as not bridged (and no resend followed).
    public func bridgeLehntAb(_ message: ChatMessage) -> Bool {
        guard message.isOwn, let id = message.eventID else { return false }
        return bridgeAbgelehnt.contains(id) && !zugestellt.contains(id)
    }

    /// The outbox art of an existing message, for a resend that must not upload.
    nonisolated static func anhangArt(fuer kind: MessageKind) -> AnhangArt? {
        switch kind {
        case .image: .bild
        case .video: .video
        case .audio: .sprache
        case .file, .other: .datei
        default: nil
        }
    }

    /// Sends a failed own message again. A recoverable failure disables the room's send queue, so the queue is enabled
    /// first and the parked request retried — without that the retry would never leave (review point 1).
    public func erneutSenden(_ message: ChatMessage) async {
        guard let timeline else { return }
        guard let item = Self.item(message) else { errorMessage = "Diese Nachricht lässt sich nicht erneut senden."; return }
        await client?.enableAllSendQueues(enable: true)
        do {
            _ = try await timeline.retrySend(itemId: item, target: .event)
        } catch {
            errorMessage = "Erneut senden fehlgeschlagen."
        }
    }

    /// Drops a failed own message: the local echo disappears instead of staying as a broken row. A refused abort stays
    /// visible — the row must not look dropped while it is still there. The hidden outbox entry behind the echo goes
    /// with it: otherwise the same file reappears as a fresh “Wird gesendet …” row after the discard.
    public func sendeverwerfen(_ message: ChatMessage) async {
        guard let timeline else { return }
        guard let item = Self.item(message) else { errorMessage = "Diese Nachricht lässt sich nicht verwerfen."; return }
        do {
            let abgebrochen = try await timeline.abortSend(itemId: item, target: .event)
            if abgebrochen, let transaktion = message.transactionID,
               let eintrag = ausgang.offene(roomID).first(where: { $0.transactionID == transaktion }) {
                ausgang.entfernen(eintrag.id)
            }
        } catch {
            errorMessage = "Verwerfen fehlgeschlagen."
        }
    }

    /// Retry and abort address a local echo by its transaction id, never by the opaque timeline id (review 2, point 1).
    private static func item(_ message: ChatMessage) -> EventOrTransactionId? {
        if let id = message.eventID { return .eventId(eventId: id) }
        if let id = message.transactionID { return .transactionId(transactionId: id) }
        return nil
    }

    private func sent(antwortVerbraucht: Bool = true) {
        if antwortVerbraucht { replyingTo = nil }
        if isFocused { onSentWhileFocused?() }
    }

    /// A GIF goes out as an animated m.image; the picker and a file from the Finder use the same rule.
    static func isAnimatedImage(_ type: UTType, pathExtension: String) -> Bool {
        type == .gif || pathExtension.lowercased() == "gif"
    }

    /// The image event metadata used by the attachment sender. Extracted so a test can prove the GIF flag.
    static func imageInfo(for url: URL, type: UTType, size: UInt64?) -> ImageInfo {
        let (w, h) = pixelSize(of: url)
        return ImageInfo(height: h, width: w, mimetype: type.preferredMIMEType, size: size, thumbnailInfo: nil,
                         thumbnailSource: nil, blurhash: nil,
                         isAnimated: isAnimatedImage(type, pathExtension: url.pathExtension))
    }

    /// Video metadata for the event; without it other clients cannot place the picture before the first frame.
    /// Ceiling: the natural size ignores the rotation of a portrait recording, which our own player corrects.
    static func videoInfo(for url: URL, type: UTType, size: UInt64?) async -> VideoInfo {
        let asset = AVURLAsset(url: url)
        let dauer = (try? await asset.load(.duration)).flatMap { CMTimeGetSeconds($0) }
        var breite: UInt64?, hoehe: UInt64?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natur = try? await track.load(.naturalSize) {
            breite = UInt64(abs(natur.width).rounded())
            hoehe = UInt64(abs(natur.height).rounded())
        }
        let sekunden = dauer.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return VideoInfo(duration: sekunden, height: hoehe, width: breite, mimetype: type.preferredMIMEType,
                         size: size, thumbnailInfo: nil, thumbnailSource: nil, blurhash: nil)
    }

    /// The video step of `sende`: builds the still and the event info, then hands both to the port. Extracted so a
    /// test can prove the parameters without an SDK timeline; the app binds the port to `timeline.sendVideo`.
    static func videoSchritt(params: UploadParameters, url: URL, type: UTType, size: UInt64?,
                             sende: VideoSendePort) async throws {
        let (vorschau, thumbnailInfo) = await videoVorschauUpload(fuer: url)
        let info = await videoInfo(for: url, type: type, size: size)
        let mitVorschau = VideoInfo(duration: info.duration, height: info.height, width: info.width,
                                    mimetype: info.mimetype, size: info.size, thumbnailInfo: thumbnailInfo,
                                    thumbnailSource: nil, blurhash: info.blurhash)
        try await sende(params, vorschau, mitVorschau)
    }

    /// The still that goes out with a video, ready for `sendVideo`. Decoded dimensions fill `thumbnail_info`; a
    /// failed still returns `(nil, nil)` and the film still sends, just without its own preview.
    static func videoVorschauUpload(fuer url: URL) async -> (UploadSource?, ThumbnailInfo?) {
        guard let daten = await VideoBild.vorschau(url) else { return (nil, nil) }
        let (breite, hoehe) = bildMasse(of: daten)
        let info = ThumbnailInfo(height: hoehe, width: breite, mimetype: VideoBild.vorschauMimetype,
                                 size: UInt64(daten.count))
        return (.data(bytes: daten, filename: "vorschau.jpg"), info)
    }

    /// Pixel dimensions of image bytes, without decoding the whole picture.
    static func bildMasse(of daten: Data) -> (UInt64?, UInt64?) {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(daten as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (nil, nil) }
        return ((props[kCGImagePropertyPixelWidth] as? Int).map(UInt64.init),
                (props[kCGImagePropertyPixelHeight] as? Int).map(UInt64.init))
        #else
        return (nil, nil)
        #endif
    }

    static func pixelSize(of url: URL) -> (UInt64?, UInt64?) {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (nil, nil) }
        return ((props[kCGImagePropertyPixelWidth] as? Int).map(UInt64.init), (props[kCGImagePropertyPixelHeight] as? Int).map(UInt64.init))
        #else
        return (nil, nil)
        #endif
    }

    /// Whether this chat offers recording a voice message: only where the service's bridge has a voice path
    /// (`DienstSprachregeln`). The composer shows no microphone otherwise.
    public var sprachnachrichtErlaubt: Bool { Self.sprachversand(sprachnetz) != nil }

    /// The service a voice message goes to. A chat opened before its summary arrived still knows its bridge; without
    /// either it is a Matrix room.
    private var sprachnetz: Network { summary?.network ?? Network(bridgeID: bridge?.protocolID) ?? .matrix }

    /// The file a voice message leaves as in this network, nil where the service takes none.
    nonisolated static func sprachversand(_ network: Network) -> DienstSprachregel.Versand? {
        DienstSprachregeln.versand(dienstID: network.rawValue)
    }

    /// Sends a recorded voice message in the format the chat's service takes (`DienstSprachregeln`): Ogg/Opus where
    /// the bridge accepts it as it is, the recorder's AAC where the bridge wants `audio/mp4`. The waveform (100
    /// values) is read from the recording and sent with the event, so other clients draw it. A recording that
    /// cannot be converted still goes out as it is rather than being lost.
    public func sendVoice(_ url: URL, duration: TimeInterval) async {
        guard let timeline, let versand = Self.sprachversand(sprachnetz) else { return }
        // The waveform comes from the recording: `AVAudioFile` reads its AAC, not the Ogg file written from it.
        let (welle, ogg) = await Task.detached(priority: .userInitiated) {
            (Sprachwelle.berechne(url: url), versand == .oggOpus ? try? Sprachformat.ogg(aus: url) : nil)
        }.value
        if ogg != nil { try? FileManager.default.removeItem(at: url) }
        let datei = ogg ?? url
        let eintrag = ausgang.anlegen(url: datei, roomID: roomID, art: .sprache, dauer: duration, welle: welle)
        _ = await sende(eintrag, mit: timeline, von: datei)
    }

    // MARK: - Teilen: Standort, Kontakt, Umfrage (docs/TEILEN.md)

    /// The signed-in user's MXID, so a poll card can show and change the own vote.
    public var eigeneID: String { ownUserID }

    /// Sends the current or picked point as `m.location` with the `geo:` URI and a text fallback. The SDK builds
    /// MSC3488/`org.matrix.msc3488.location` from these values; a bridge that only takes a text link (Signal)
    /// still receives the fallback body.
    @discardableResult
    public func sendLocation(_ punkt: GeoPunkt, beschreibung: String? = nil) async -> Bool {
        guard let timeline else { return false }
        let text = Fremdtext.saeubere(beschreibung ?? "", grenze: Fremdtext.standortGrenze)
        // Without replies the quote goes into the text fallback and the description (Antwortbezug).
        let bezug = Antwortbezug.beschriftung(text.isEmpty ? "Standort" : text, antwort: replyingTo, weg: antwortweg)
        let body = bezug.caption ?? "Standort"
        do {
            try await timeline.sendLocation(body: body, geoUri: punkt.geoURI,
                                            description: text.isEmpty && body == "Standort" ? nil : body, zoomLevel: 15,
                                            assetType: .sender, repliedToEventId: bezug.antwortAuf)
            stopTyping()
            sent()
            return true
        } catch {
            errorMessage = "Standort konnte nicht gesendet werden."
            return false
        }
    }

    /// Sends a contact as a vCard file (`text/vcard`), the shape WhatsApp and Signal send back as a card.
    /// The file goes through the same outbox as every attachment, so a failed send stays visible with a retry.
    @discardableResult
    public func sendContact(_ karte: Kontaktkarte) async -> Bool {
        guard !karte.istLeer else { errorMessage = "Der Kontakt hat weder Name noch Nummer."; return false }
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("messingno-kontakt-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let datei = ordner.appendingPathComponent(karte.dateiName)
        do {
            try Data(karte.vcard().utf8).write(to: datei, options: .atomic)
        } catch {
            errorMessage = "Der Kontakt konnte nicht vorbereitet werden."
            return false
        }
        defer { try? FileManager.default.removeItem(at: ordner) }
        return await sendAttachment(datei)
    }

    /// Creates an `m.poll.start`. `mehrfach` allows every answer, a single-choice poll sends `maxSelections: 1`.
    /// A bridge that cannot carry polls is stopped by the menu before this call; a refusal stays visible here.
    @discardableResult
    public func createPoll(frage: String, optionen: [String], mehrfach: Bool, verdeckt: Bool) async -> Bool {
        guard let timeline else { return false }
        // The same cleaning and cap the card uses: a longer question is cut at 300 characters, never sent raw.
        let frageSauber = Fremdtext.saeubere(frage, grenze: Fremdtext.umfrageGrenze)
        let sauber = optionen.map { Fremdtext.saeubere($0, grenze: Fremdtext.umfrageGrenze) }.filter { !$0.isEmpty }
        let maxAuswahl = mehrfach ? sauber.count : 1
        if let fehler = Umfrage.pruefe(frage: frageSauber, optionen: sauber, maxAuswahl: maxAuswahl) {
            errorMessage = fehler.rawValue
            return false
        }
        do {
            try await timeline.createPoll(question: frageSauber,
                                          answers: sauber,
                                          maxSelections: UInt8(clamping: maxAuswahl),
                                          pollKind: verdeckt ? .undisclosed : .disclosed)
            stopTyping()
            // A poll carries no reply relation on any service: the pending reply stays for the next message
            // instead of being dropped silently.
            sent(antwortVerbraucht: false)
            return true
        } catch {
            errorMessage = "Die Umfrage konnte nicht erstellt werden."
            return false
        }
    }

    /// Sends a new selection for a poll; an empty selection retracts the own vote. The SDK replaces the previous
    /// `m.poll.response` of this user, so "Stimme ändern" needs no separate path.
    public func votePoll(_ message: ChatMessage, optionID: String) async {
        guard let timeline, let umfrage = message.umfrage, let eventID = message.eventID else {
            errorMessage = "Diese Umfrage lässt sich noch nicht beantworten."
            return
        }
        switch umfrage.stimmwechsel(optionID, eigene: umfrage.eigeneStimmen(ownUserID)) {
        case .auswahl(let auswahl):
            do {
                try await timeline.sendPollResponse(pollStartEventId: eventID, answers: auswahl)
            } catch {
                errorMessage = "Die Stimme konnte nicht gesendet werden."
            }
        case .zuViele(let max):
            errorMessage = "Diese Umfrage nimmt höchstens \(max) Antworten an."
        case .beendet:
            errorMessage = "Die Umfrage ist beendet."
        }
    }

    /// Ends an own poll. Only offered where the service understands `m.poll.end` (see `TeilenKatalog`).
    public func endPoll(_ message: ChatMessage, text: String = "Umfrage beendet") async {
        guard let timeline, let eventID = message.eventID else { return }
        do {
            try await timeline.endPoll(pollStartEventId: eventID, text: text)
        } catch {
            errorMessage = "Die Umfrage konnte nicht beendet werden."
        }
    }

    /// Forwards one message of this chat into another room: a text with its marker line, an attachment as the
    /// content it arrived with (`Weiterleitungsart`). A failure stays visible as this chat's error, never silent.
    @discardableResult
    public func weiterleiten(_ message: ChatMessage, an zielRaum: String, ueber inbox: InboxModel) async -> Bool {
        let erfolg: Bool
        switch Weiterleitung.art(fuer: message) {
        case .text:
            erfolg = await inbox.forward(message.body, from: Weiterleitung.absender(fuer: message), toRoomID: zielRaum)
        case .medien:
            if let eventID = message.eventID,
               let inhalt = await bau.weiterleitInhalt(fuer: message.id, eventID: eventID) {
                erfolg = await inbox.forward(inhalt, toRoomID: zielRaum)
            } else {
                erfolg = false
            }
        case nil:
            erfolg = false
        }
        if !erfolg { errorMessage = "Die Nachricht konnte nicht weitergeleitet werden." }
        return erfolg
    }

    /// Toggles one reaction of the own user. A new pick counts locally for this device's bar; removing does not.
    /// A failed send stays visible as a message instead of looking like a reaction that arrived. `❤` and `❤️` are
    /// the same reaction: the key of the existing own reaction is toggled, not a second spelling added.
    public func toggleReaction(_ key: String, on message: ChatMessage) async {
        guard !key.isEmpty else { return }
        // The same rule the bar and picker show also decides here: no path can send a disallowed emoji.
        let regel = Reaktionsregel.regel(network: summary?.network ?? .matrix, bridge: bridge)
        guard regel.verfuegbar else {
            errorMessage = regel.hinweis ?? "Dieser Chat meldet keine Reaktionen."
            return
        }
        let eigene = message.reactions.filter(\.mine).map(\.key)
        let schluessel = Reaktionen.schluessel(fuer: key, eigene: eigene)
        let eigeneVorher = Reaktionen.istEigene(schluessel, in: eigene)
        if !eigeneVorher, !regel.erlaubt(schluessel) {
            errorMessage = regel.hinweis ?? "Dieser Dienst erlaubt dieses Emoji hier nicht."
            return
        }
        guard let timeline, let id = message.eventID else {
            errorMessage = "Diese Nachricht lässt sich noch nicht reagieren."
            return
        }
        errorMessage = await Reaktionssende.ausfuehren(
            schluessel: schluessel, eigeneVorher: eigeneVorher,
            senden: { [timeline] schluessel in
                _ = try await timeline.toggleReaction(itemId: .eventId(eventId: id), key: schluessel)
            },
            zaehlen: { Reaktionshaeufigkeit.geraet.zaehlen($0) })
    }

    /// Asks the SDK to decrypt the messages that still lack a room key, after preparing the one automatic path this
    /// build has: the server-side key backup. The pinned SDK answers no `m.room_key_request`, so no status here claims
    /// one (docs/SCHLUESSEL-BACKUP.md). A successful message arrives as a timeline diff and leaves `utdSessions`; the
    /// row keeps its id because the diff replaces the content of the same event, not the row.
    public func retryDecryption() async {
        guard let timeline, !utdSessions.isEmpty else {
            schluesselRettung = nil
            return
        }
        guard !rettungLaeuft else {
            // A trigger during the running attempt (a tap, or the answer of another device) is repeated afterwards
            // instead of starting a competing run that would overwrite the running result.
            rettungNochmal = true
            return
        }
        rettungLaeuft = true
        // Bounded: three triggers at most, so a stream of answers cannot keep this loop alive.
        var wiederholungen = 0
        repeat {
            rettungNochmal = false
            await einRettungslauf(timeline)
            wiederholungen += 1
        } while rettungNochmal && wiederholungen < 3
        rettungLaeuft = false
    }

    /// One attempt: prepare the backup, ask the own devices, let the SDK re-decrypt, and name the outcome. Only the
    /// backup hands over a key on this build; the own devices help by putting their keys into it.
    private func einRettungslauf(_ timeline: Timeline) async {
        let ids = Array(utdSessions.prefix(50))
        let vorher = utdSessions
        schluesselRettung = SchluesselRettung.Zustand(laeuft: true, text: SchluesselRettung.laufText)
        let lage = await backupVorbereiten?() ?? .unbekannt
        let angefragt = await eigeneGeraeteFragen?(ids) ?? false
        if angefragt {
            schluesselRettung = SchluesselRettung.Zustand(laeuft: true, text: SchluesselRettung.laufTextGeraete)
        }
        timeline.retryDecryption(sessionIds: ids)
        // The download and the re-decryption run inside the SDK; a bounded window keeps the row from claiming a
        // result too early without hanging on a slow network.
        let grenze = ContinuousClock.now + SchluesselRettung.frist
        while ContinuousClock.now < grenze, utdSessions == vorher {
            try? await Task.sleep(for: .milliseconds(200))
            if abgebrochen { break }
        }
        let ergebnis = SchluesselRettung.ergebnis(offen: vorher, nachher: utdSessions, lage: lage, versucht: true)
        // A success needs no line: the decrypted row replaces the notice by itself (`zustand(.geladen)` is nil).
        schluesselRettung = SchluesselRettung.zustand(ergebnis, angefragt: angefragt)
    }

    /// The view landed at the message the chat opened at, or the reader took over (`leserUebernimmt`): from now on
    /// the visible end is read as in any chat. A visible end is read at once, since landing may change no measurement.
    public func fokusGelandet() async {
        guard sprungAusstehend else { return }
        sprungAusstehend = false
        Self.log.info("focus landed")
        if isVisibleToUser() { await markRead() }
    }

    /// The reader moved the chat (`LeserGeste`) before the jump landed: the jump is given up for good, a live timeline
    /// is not swapped for the detached window any more, and from now on the visible end is read as in any chat.
    public func leserUebernimmt() async {
        markeErreicht()
        guard sprungAusstehend else { return }
        sprungAufgegeben = true
        Self.log.info("focus taken over by the reader")
        await fokusGelandet()
    }

    /// A jump that has not landed `landeFrist` after the timeline choice is given up, as if the reader took over.
    ///
    /// The view may never find the message: an unknown event the live chat opened without (`.live` without a time),
    /// one announced as on its way that never comes, or a row the view cannot match. The chat then used to send no
    /// receipt at all until the reader scrolled (review 288f7426). Giving up stops every later jump, so nothing moves
    /// the chat any more and the visible end is read as in any chat. Fail-safe either way: in the detached window
    /// `Lesebestaetigung` sends nothing, and an end not in view is not read.
    private func landungBefristen() {
        guard sprungAusstehend, !abgebrochen else { return }
        let frist = landeFrist
        Task { [weak self] in
            try? await Task.sleep(for: frist)
            guard let self, !self.abgebrochen, self.sprungAusstehend else { return }
            self.sprungAufgegeben = true
            Self.log.info("focus not reached in time, jump given up")
            await self.fokusGelandet()
        }
    }

    /// Sends the receipt of `ReadReceiptRule` when `Lesebestaetigung.erlaubt`.
    ///
    /// A chat opened at one message waits until the view landed there: before that it may stand at the end while older
    /// pages load. The detached window never sends one; the SDK can only mark its newest event, which is not the
    /// room's. In the live timeline the newest row is the room's, so the visible end is read like in any other chat.
    public func markRead(trigger: ReadReceiptTrigger = .chatVisible) async {
        let stumm = !RoomOpenPlan(focusEventID: focusEventID, silentOpen: silentOpen).sendsReceipt
        // A warm chat in the background is not on screen, whatever its hidden view measures; one that came back
        // reads once its marker is on screen.
        guard imVordergrund, !markeAusstehend else { return }
        guard Lesebestaetigung.erlaubt(stumm: stumm, fenster: isFocused, sprungAusstehend: sprungAusstehend,
                                       endeSichtbar: amEndeSichtbar),
              !abgebrochen, let timeline else { return }
        // Opening a chat sends its receipt once: the view asks again when the rows arrive and on becoming active.
        // A new message changes the newest delivered id and is announced again; the same rows are not.
        // Without a drawn message row nothing is read (`Lesebestaetigung.ohneZeile`), except in a room whose whole
        // history holds no message: there it is sent once, and the first rows that arrive only record their id instead
        // of sending again. A genuinely new message sends again.
        //
        // The guard follows the delivery order, never the display: a message the bridge stamped a little earlier is
        // sorted above the last row, yet it is the newest event and the one `markAsRead` confirms. Hanging the guard
        // on the last display row would then skip the receipt and leave the chat unread (review B1, 4.11.2026).
        let neueste = bild?.neuesteGeliefert ?? rows.last(where: { if case .message = $0 { true } else { false } })?.id
        let reaktionID = neuesteReaktionID
        let schluessel = neueste.map { ReaktionsLesestand.quittungsSchluessel(nachricht: $0, reaktion: reaktionID) }
        if let schluessel {
            if quittungLeerGesendet {
                quittiert = schluessel
                quittungLeerGesendet = false
                return
            }
            if schluessel == quittiert { return }
        } else if quittungLeerGesendet {
            return
        } else if !Lesebestaetigung.ohneZeile(amAnfang: reachedStart,
                                               nachrichtGeladen: loadedRows.contains { if case .message = $0 { true } else { false } }) {
            return
        }
        let receipt = ReadReceiptRule.type(for: summary?.network, followed: summary?.isFollowed ?? false)
        // The flags are set before the await: rows from the local store can arrive while the network answer is out,
        // and a second call must then see that a receipt is already on its way.
        let ziel = schluessel
        let altQuittiert = quittiert
        let altLeer = quittungLeerGesendet
        let warMarkiert = istMarkiertUngelesen || summary?.isMarkedUnread == true
        let aktuellerServer = max(serverUnreadStand, summary?.unreadOnServer ?? 0)
        let nachziehen = ReaktionsLesestand.brauchtServerQuittung(summary: summary, reaktionEventID: reaktionID,
                                                                  serverUngelesen: aktuellerServer > 0)
        let quellenZeilen = loadedRows.isEmpty ? rows : loadedRows
        let bekannteEreignisse = nachziehen ? Set(quellenZeilen.compactMap { row -> String? in
            if case .message(let message) = row { return message.eventID }
            return nil
        }) : []
        let signatur = ServerLesestandSignatur(server: serverUnreadStand, reaktion: reaktionID, markiert: warMarkiert)
        if let ziel { quittiert = ziel } else { quittungLeerGesendet = true }
        // No ids, no content: which rule let it through, for the lab and for a support log.
        Self.log.info("receipt trigger=\(String(describing: trigger), privacy: .public) focus=\(self.focusEventID != nil, privacy: .public)")
        do {
            try await timeline.markAsRead(receiptType: receipt)
            if receipt == .read { ReadReceiptCounter.shared.record(trigger) }
            quittierterServerStand = signatur
            istMarkiertUngelesen = false
            serverUnreadStand = 0
            onReadConfirmed?()
            if warMarkiert { try? await room?.setUnreadFlag(newValue: false) }
            if nachziehen { await onServerLesestandNachziehen?(bekannteEreignisse) }
        } catch {
            // Nothing was confirmed: allow the next call to send it, and take back a newest id that another call
            // recorded only because this empty receipt was on its way.
            if let ziel {
                if quittiert == ziel { quittiert = altQuittiert }
            } else {
                quittungLeerGesendet = altLeer
                quittiert = altQuittiert
            }
            Self.log.error("mark read failed") // the SDK's text can hold the URL, and with it the room
        }
    }

    /// Full media file of a message, written to a temporary file with a safe name. The name comes from the
    /// sender, so it goes through `MedienName` once: no path, no control characters, no active extension.
    /// The write runs off the main actor, and a file over `MedienGroesse.maxBytesLesen` is refused instead of
    /// being kept in memory. On the Mac the file counts as a download for Gatekeeper.
    public func mediaFile(for message: ChatMessage, fileName: String, maxBytes: Int64? = nil) async -> URL? {
        try? await medienDatei(for: message, fileName: fileName, maxBytes: maxBytes)
    }

    /// Same as `mediaFile`, but names why it failed so the viewer can show it and offer a retry.
    ///
    /// The pinned SDK's `getMediaFile` loads and writes the media; it does not stream and cannot be cancelled:
    /// awaiting it returns only when the Rust call is over. A closed viewer therefore stops waiting in the UI,
    /// while this task keeps the gate slot until that call really ends; only then the next medium starts. A
    /// waiting call that is cancelled leaves the queue and never starts. The handle is released at scope exit,
    /// so the SDK's temporary file disappears even for a cancelled call; the target file is only written and
    /// persisted when the call was not cancelled.
    public func medienDatei(for message: ChatMessage, fileName: String, maxBytes: Int64? = nil) async throws -> URL {
        let grenze = maxBytes ?? MedienGroesse.maxBytesLesen
        try MedienGroesse.pruefe(deklariert: message.mediaSize, maxBytes: grenze)
        guard let client, let source = mediaSources[message.id] else { throw MedienFehler.nichtVorhanden }
        let name = MedienName.dateiname(fuer: fileName)
        let ziel = Self.temporaryURL(forAttachmentNamed: name)

        // Throws when cancelled while waiting; such a call never starts a fetch.
        let platz = try await MedienTor.shared.eintreten()
        defer { Task { await MedienTor.shared.freigeben(platz) } }

        do {
            // Cancelled right after entering: free the slot without starting anything.
            try Task.checkCancellation()
            let handle = try await client.getMediaFile(mediaSource: source, filename: name,
                                                       mimeType: message.mediaMime ?? "application/octet-stream",
                                                       useCache: false,
                                                       tempDir: Self.medienTempOrdner())
            // Released at scope exit: the SDK removes its own temporary file, also for a cancelled call.
            defer { _ = handle }
            // Overholt: the result is discarded, nothing is persisted.
            try Task.checkCancellation()
            let pfad = try handle.path()
            let groesse = Int64((try? FileManager.default.attributesOfItem(atPath: pfad)[.size] as? NSNumber)?.int64Value ?? 0)
            guard groesse <= grenze else { throw MedienFehler.zuGross }
            if (try? handle.persist(path: ziel.path)) != true {
                try FileManager.default.copyItem(atPath: pfad, toPath: ziel.path)
            }
            #if os(iOS)
            do {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                      ofItemAtPath: ziel.path)
            } catch {
                // A decrypted file without protection is not kept quietly.
                try? FileManager.default.removeItem(at: ziel)
                throw MedienFehler.schreiben
            }
            #endif
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: ziel)
                throw CancellationError()
            }
            Self.markAsDownload(ziel)
            temporaereMedien.insert(ziel)
            return ziel
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: ziel)
            throw CancellationError()
        } catch {
            // A failed call is not automatically a network error: the app names only what it can tell apart.
            try? FileManager.default.removeItem(at: ziel)
            throw Self.medienFehler(fuer: error)
        }
    }

    /// A film the viewer can start while the rest is still arriving.
    ///
    /// Prefers a finished cache file: the second open needs no request at all. Otherwise the film
    /// streams through `MedienStrom`, which needs the event's declared size — without it there is
    /// neither a progress line nor an end that can be trusted, so the caller keeps the old path.
    public func videoStart(fuer message: ChatMessage) async -> VideoStart? {
        guard case .video(let dateiname) = message.kind else { return nil }
        guard let quelle = videoQuelle(fuer: message) else { return nil }
        if let datei = await standbildCache.vollstaendigeDatei(fuer: quelle.cacheSchluessel) {
            Self.markAsDownload(datei)
            return .datei(datei)
        }
        guard let groesse = quelle.groesse, groesse > 0, groesse <= MedienGroesse.maxBytesLesen,
              let sitzung = try? client?.session(),
              let homeserver = URL(string: sitzung.homeserverUrl) else { return nil }
        let abruf = MatrixMedienAbruf(homeserver: homeserver, accessToken: sitzung.accessToken)
        let name = dateiname.isEmpty ? "video.mp4" : dateiname
        let strom = await MedienStromVerwaltung.shared.strom(fuer: quelle, abruf: abruf, cache: standbildCache,
                                                             name: name)
        let mime = message.mediaMime ?? "video/mp4"
        guard let lader = VideoStromLader(strom: strom, gesamt: groesse, mime: mime) else { return nil }
        return .strom(VideoWiedergabe(asset: lader.asset, lader: lader, strom: strom))
    }

    /// The media behind a row, ready for a stream.
    ///
    /// Only from the event's own JSON: a `MediaSource` from the SDK handle carries the URI alone, and
    /// treating that as "plain" would play ciphertext for every encrypted room.
    func videoQuelle(fuer message: ChatMessage) -> MedienQuelle? {
        guard let roh = medienRoh[message.id] else { return nil }
        return roh.quelle(mime: message.mediaMime, groesse: message.mediaSize)
    }

    /// What a failed fetch may honestly say. A real network error keeps its own text, a file error is a write
    /// failure, and an unknown cause stays neutral instead of claiming a network.
    nonisolated static func medienFehler(fuer error: Error) -> MedienFehler {
        if let fehler = error as? MedienFehler { return fehler }
        if error is URLError { return .netz }
        if let fehler = error as? ClientError, case .MatrixApi(let art, _, _, _) = fehler,
           art == .connectionFailed || art == .connectionTimeout {
            return .netz
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain { return .schreiben }
        return .unbekannt
    }

    /// The SDK writes its temporary file here. On iOS this folder is created with `.completeFileProtection`,
    /// *intending* that files created inside inherit the class; whether the SDK's own write keeps it cannot be
    /// checked from outside, so the final file is checked again above and deleted on failure.
    nonisolated static func medienTempOrdner() -> String {
        #if os(iOS)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-medien", isDirectory: true)
        if (try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)) != nil {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                   ofItemAtPath: ordner.path)
            return ordner.path
        }
        #endif
        return FileManager.default.temporaryDirectory.path
    }

    /// Full picture of an image message; the row keeps showing the cached thumbnail.
    public func bildDaten(for message: ChatMessage) async throws -> Data {
        let datei = try await medienDatei(for: message, fileName: "bild.png")
        defer { entferneMediendatei(datei) }
        // Reading the bytes is file I/O; it must not run on the main actor.
        return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: datei) }.value
    }

    // MARK: - Animated pictures

    /// The file an animated row may play.
    ///
    /// An own row that is still in the outbox reads the copy the user picked, so the GIF is visible before the upload
    /// finished (the root cause of „Bild nicht verfügbar“ on the sender). Once the echo carries the server media, the
    /// same method downloads that. The static thumbnail still paints first; this is the second, heavier step.
    public func animierteDatei(fuer message: ChatMessage) async -> URL? {
        guard message.animiert else { return nil }
        if let lokal = lokaleAnimationsdatei(fuer: message) {
            // The outbox copy has a known size; an unknown or oversized file stays a static thumbnail.
            let groesse = (try? lokal.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            guard let groesse, groesse <= Int64(AnimierteGrenze.maxBytes) else { return nil }
            return lokal
        }
        guard let name = Self.medienName(fuer: message) else { return nil }
        // An unknown server size is not downloaded for an animation (the SDK could return up to 256 MB).
        guard let deklariert = message.mediaSize, deklariert <= Int64(AnimierteGrenze.maxBytes) else { return nil }
        return try? await medienDatei(for: message, fileName: name)
    }

    /// The outbox copy of an own, not-yet-confirmed attachment. This is the source of truth while the upload runs.
    private func lokaleAnimationsdatei(fuer message: ChatMessage) -> URL? {
        lokaleOutboxDatei(fuer: message, arten: [.bild, .video])
    }

    /// The outbox copy of an own video whose upload has not produced a server event yet: the sender sees its own still
    /// while the send runs instead of „Keine Vorschau“. Same link as the animated row — the transaction id, never a
    /// file name.
    private func lokaleVideodatei(fuer message: ChatMessage) -> URL? {
        lokaleOutboxDatei(fuer: message, arten: [.video])
    }

    private func lokaleOutboxDatei(fuer message: ChatMessage, arten: Set<AnhangArt>) -> URL? {
        guard message.isOwn, let transaktion = message.transactionID else { return nil }
        guard let eintrag = ausgang.eintraege.first(where: {
            $0.transactionID == transaktion && arten.contains($0.art)
        }) else { return nil }
        return ausgang.datei(eintrag.id)
    }

    /// The file name an animated row asks the media API for.
    nonisolated static func medienName(fuer message: ChatMessage) -> String? {
        switch message.kind {
        case .image(let name):
            return name.isEmpty ? "bild.gif" : name
        case .video(let name):
            return name.isEmpty ? "gif.mp4" : name
        default:
            return nil
        }
    }

    /// Room rights for redaction. Tests and previews pass a closure (often `{ nil }`); without one the real room
    /// answers, but only with a client session. Errors count as "unknown", never as an abort of `open()`.
    private func redaktionsrechte() async -> RoomPowerLevels? {
        if let rechteAbfrage { return try? await rechteAbfrage() }
        guard client != nil, let room else { return nil }
        return try? await room.getPowerLevels()
    }

    // MARK: - Redaction

    /// Whether the row offers „Für alle löschen“. Own messages follow the room's redaction power level; foreign
    /// messages need the admin right. A redacted row itself has nothing left to delete.
    public func kannLoeschen(_ message: ChatMessage) -> Bool {
        Redaktionsrechte.erlaubt(eigen: message.isOwn, kannEigene: canRedactOwn, kannFremde: canRedactOthers,
                                 bereitsGeloescht: message.kind == .redacted,
                                 wirdGesendet: message.sendState == .sending)
    }

    /// The service limit for this message, derived from its own network and age. Foreign messages are an admin
    /// action and are not limited by the sender's own window.
    public func redaktionsZustand(fuer message: ChatMessage, jetzt: Date = Date()) -> Redaktionsgrenze.Zustand {
        guard message.isOwn else { return .erlaubt }
        return Redaktionsgrenze.zustand(fuer: summary?.network ?? .matrix,
                                        alter: max(0, jetzt.timeIntervalSince(message.timestamp)))
    }

    /// Sends the Matrix redaction. The row turns into „Nachricht gelöscht“ through the SDK's own diff.
    ///
    /// The bridge forwards the redaction to the service. Matrix accepts the redaction even when the service later
    /// refuses; the bridge then posts its error in the chat, and this method never claims that the service deleted
    /// anything. Outside a documented time window the redaction is not sent at all — a pointless request would only
    /// look like a deletion.
    @discardableResult
    public func loesche(_ message: ChatMessage, jetzt: Date = Date()) async -> Bool {
        guard kannLoeschen(message) else {
            errorMessage = message.isOwn ? "Diese Nachricht lässt sich hier nicht löschen."
                                         : "Nur Moderierte dürfen fremde Nachrichten löschen."
            return false
        }
        if case .abgelaufen(let text) = redaktionsZustand(fuer: message, jetzt: jetzt) {
            errorMessage = text
            return false
        }
        guard let timeline else {
            errorMessage = "Der Chat ist nicht geöffnet."
            return false
        }
        let ziel: EventOrTransactionId? = if let id = message.eventID {
            .eventId(eventId: id)
        } else if let id = message.transactionID {
            .transactionId(transactionId: id)
        } else {
            nil
        }
        guard let ziel else {
            errorMessage = "Diese Nachricht lässt sich noch nicht löschen."
            return false
        }
        do {
            try await timeline.redactEvent(eventOrTransactionId: ziel, reason: nil)
            return true
        } catch {
            errorMessage = "Löschen fehlgeschlagen. Der Dienst hat die Nachricht nicht gelöscht."
            return false
        }
    }

    // MARK: - Edit

    /// The own message the composer is editing; nil while it writes a new one. Both apps' composers fill the field
    /// from it and send through `bearbeite` instead of `send`.
    public private(set) var bearbeitung: ChatMessage?
    @ObservationIgnored private var bearbeitungLaeuft = false

    /// The room's edit rule: its own bridge features first, the bridge source default otherwise.
    public var bearbeitungsregel: Bearbeitungsregel.Regel {
        Bearbeitungsregel.regel(netz: summary?.network ?? .matrix, features: bridge?.features)
    }

    /// Whether the menu offers „Bearbeiten“: an own text message in a service whose bridge forwards edits, inside its
    /// window. Outside it the item is not shown at all.
    public func kannBearbeiten(_ message: ChatMessage, jetzt: Date = Date()) -> Bool {
        Bearbeitungsregel.istBearbeitbar(message) && bearbeitungsZustand(fuer: message, jetzt: jetzt).istErlaubt
    }

    public func bearbeitungsZustand(fuer message: ChatMessage, jetzt: Date = Date()) -> Bearbeitungsregel.Zustand {
        Bearbeitungsregel.zustand(bearbeitungsregel, netz: summary?.network ?? .matrix,
                                  alter: max(0, jetzt.timeIntervalSince(message.timestamp)))
    }

    /// Puts the composer into edit mode. A pending reply goes: an edit keeps the relation of the original.
    public func beginneBearbeiten(_ message: ChatMessage) {
        guard kannBearbeiten(message) else { return }
        replyingTo = nil
        bearbeitung = message
    }

    public func bearbeitenAbbrechen() {
        bearbeitung = nil
    }

    /// Sends the new text as `m.replace` of the original. The row changes through the SDK's own diff and carries
    /// „bearbeitet“; the bridge forwards the edit, and a refusal arrives as its notice in the chat. Unchanged or empty
    /// text sends nothing. The window is checked again here: it can run out while the user types.
    /// The edit mode ends only after a successful edit (or unchanged text): on any failure the typed text stays in the
    /// field with the notice, instead of the field taking the draft back over it (review G1 F1).
    @discardableResult
    public func bearbeite(_ message: ChatMessage, text: String, jetzt: Date = Date()) async -> Bool {
        guard !bearbeitungLaeuft else { return false } // a second Return while the first edit is on its way
        let neu = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !neu.isEmpty else { return false }
        guard neu != message.body else { bearbeitungBeenden(message); return false }
        bearbeitungLaeuft = true
        defer { bearbeitungLaeuft = false }
        let erfolg = await bearbeiteOhneModus(message, neu: neu, jetzt: jetzt)
        if erfolg { bearbeitungBeenden(message) }
        return erfolg
    }

    /// Only the edit that just went out ends the mode; one the user started meanwhile for another row stays.
    private func bearbeitungBeenden(_ message: ChatMessage) {
        if bearbeitung?.id == message.id { bearbeitung = nil }
    }

    private func bearbeiteOhneModus(_ message: ChatMessage, neu: String, jetzt: Date) async -> Bool {
        guard Bearbeitungsregel.istBearbeitbar(message) else {
            errorMessage = "Diese Nachricht lässt sich nicht bearbeiten."
            return false
        }
        switch bearbeitungsZustand(fuer: message, jetzt: jetzt) {
        case .erlaubt: break
        case .abgelaufen(let hinweis):
            errorMessage = hinweis
            return false
        case .nichtUnterstuetzt:
            errorMessage = "\((summary?.network ?? .matrix).displayName) kennt kein Bearbeiten."
            return false
        }
        guard let timeline, let eventID = message.eventID else {
            #if DEBUG
            // Lab conversation without a room: the same row change the SDK diff makes, so the real view shows it.
            if room == nil { return laborBearbeiten(message, text: neu) }
            #endif
            errorMessage = "Der Chat ist nicht geöffnet."
            return false
        }
        do {
            try await timeline.edit(eventOrTransactionId: .eventId(eventId: eventID),
                                    newContent: .roomMessage(content: Nachrichteninhalt.fuer(neu)))
            return true
        } catch {
            errorMessage = "Bearbeiten fehlgeschlagen. Die Nachricht bleibt, wie sie war."
            return false
        }
    }

    #if DEBUG
    private func laborBearbeiten(_ message: ChatMessage, text: String) -> Bool {
        guard let index = rows.firstIndex(where: { row in
            if case .message(let m) = row { return m.id == message.id }
            return false
        }) else { return false }
        rows[index] = .message(message.bearbeitet(zu: text))
        let gebaut = Zeilenaufbau.zeilen(fuer: rows)
        zeilen = gebaut
        albumZeilen = AlbumZeile.baue(gebaut)
        return true
    }
    #endif

    /// Removes a decrypted file the viewer no longer needs. Sign-out removes the rest by its `mn-` prefix.
    public func entferneMediendatei(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        temporaereMedien.remove(url)
    }

    /// A chat switch drops every file this conversation wrote for a viewer.
    public func raeumeMedienAuf() {
        for url in temporaereMedien { try? FileManager.default.removeItem(at: url) }
        temporaereMedien.removeAll()
    }

    nonisolated static func markAsDownload(_ url: URL) {
        MedienHerkunft.alsDownloadMarkieren(url)
    }

    /// `/` is the only separator that survives `appendingPathComponent`; a `:` inside the sender's name is
    /// neutralised instead of cutting the name apart.
    nonisolated static func temporaryURL(forAttachmentNamed name: String, in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        let ohneDoppelpunkt = name.replacingOccurrences(of: ":", with: "_")
        let safe = ohneDoppelpunkt.split(separator: "/").last.map(String.init) ?? "anhang"
        return directory.appendingPathComponent("mn-\(UUID().uuidString)-\(safe)")
    }

    /// "Name: text" lines for summaries and reply suggestions (text messages only).
    public var transcriptLines: [String] {
        rows.compactMap { row in
            guard case .message(let m) = row, !m.body.isEmpty else { return nil }
            switch m.kind {
            case .text, .notice, .emote: return "\(m.angezeigtEigen ? "Ich" : m.senderName): \(m.body)"
            default: return nil
            }
        }
    }

    #if DEBUG
    /// Lab conversations carry invented dates; their overview must not drift with the real clock.
    @ObservationIgnored public var labNow: Date?
    #endif

    /// The copy the overview is built from. Cheap: rows are value types and copy on write.
    public var overviewSnapshot: OverviewSnapshot {
        #if DEBUG
        let now = labNow ?? Date()
        #else
        let now = Date()
        #endif
        return OverviewSnapshot(rows: rows, summary: summary, reachedStart: reachedStart,
                                readMarker: readMarkerDate, now: now)
    }

    /// How often a media handle newly arrived for this row. Only this row's counter changes, so a load key built
    /// from it restarts this load alone and leaves other running media loads (a film download) untouched.
    public func medienStand(fuer id: String) -> Int { medienStaende[id] ?? 0 }

    /// Image thumbnail for a message (cached per conversation). A video uses the thumbnail the event carries;
    /// without one the row keeps its placeholder instead of downloading the whole film for every row.
    public func thumbnail(for messageID: String) async -> Data? {
        if let cached = thumbnails[messageID] { return cached }
        #if DEBUG
        // Lab only: drawn pictures for invented rows, so the album grid can be inspected without a server.
        if let labBild, let daten = await labBild(messageID) { return daten }
        #endif
        guard let client else { return nil }
        // A video without its own thumbnail keeps the placeholder; the media source would decode the whole film.
        let quelle = MedienVorschau.quelle(istVideo: videoIDs.contains(messageID),
                                           hatThumbnail: thumbnailSources[messageID] != nil,
                                           hatMedien: mediaSources[messageID] != nil)
        let source: MediaSource? = switch quelle {
        case .vorschau: thumbnailSources[messageID]
        case .medien: mediaSources[messageID]
        case .keine: nil
        }
        if let source, let data = try? await client.getMediaThumbnail(mediaSource: source, width: 640, height: 640) {
            thumbnails[messageID] = data
            return data
        }
        return nil
    }

    /// A still for a video row or story, loaded only on demand.
    ///
    /// The declared size is checked against `VideoBild.maxVorschauBytes` before anything is fetched. The film is
    /// fetched through the same media path (and decrypted there), one frame is extracted, and the decrypted file is
    /// removed again. The extracted still lives once per event in the protected cache; a second row, a restart or the
    /// album grid reads it from there without another download. Logging out removes it with the cache.
    ///
    /// All rows of one event share a single run (`standbildLaeufe`): the chat bubble and the album tile of the same
    /// message never fetch the film twice, and the last row to leave stops the run.
    public func videoStandbild(fuer message: ChatMessage) async -> Data? {
        guard case .video = message.kind else { return nil }
        // The extracted still lives once per event, so the cache is keyed by the event. The remembered failure is
        // kept under the row id instead: that is the id `uebernehme` sees when a new media handle arrives, and for
        // an own row it stays `txn:…` while the process lives (F2 of the 5.11. review).
        let schluessel = message.eventID ?? message.id
        let zeile = message.id
        // The sender's own row reads its outbox copy while the upload runs. That source exists independently of the
        // server, so a remembered server failure must not hide it.
        let lokal = lokaleVideodatei(fuer: message)
        if lokal == nil, standbildFehlgeschlagen.contains(zeile) { return nil }
        if let vorhanden = await standbildCache.standbild(fuer: schluessel) {
            standbildFehlgeschlagen.remove(zeile)
            return vorhanden
        }
        let daten = await standbildLaeufe.laden(fuer: schluessel) { [weak self] in
            guard let self else { return nil }
            return await self.ladeStandbild(message, schluessel: schluessel, lokal: lokal)
        }
        if let daten {
            standbildFehlgeschlagen.remove(zeile)
            return daten
        }
        // A row that scrolled away did not fail: only a real attempt is remembered.
        if !Task.isCancelled, lokal == nil { standbildFehlgeschlagen.insert(zeile) }
        return nil
    }

    #if DEBUG
    /// Lab only: an invented film for a row without a server media source. The still still runs through
    /// `VideoBild.vorschau` and the protected cache, so the lab proves the real extraction and the layout together.
    @ObservationIgnored public var labVideoDatei: (@MainActor (ChatMessage) async -> URL?)?

    /// Lab only: a drawn still when no film exists. Used by scenes that only need the picture state.
    @ObservationIgnored public var labStandbild: (@MainActor (ChatMessage) async -> Data?)?

    /// Lab only: drawn pictures for invented image rows, so the album grid can be inspected without a server.
    @ObservationIgnored public var labBild: (@MainActor (String) async -> Data?)?

    /// Lab and test only: whether a failed still attempt is remembered for this row. A newly arrived media handle
    /// has to clear it, otherwise the retried task would answer nil again until the chat is reopened.
    func labStandbildFehlgeschlagen(_ id: String) -> Bool { standbildFehlgeschlagen.contains(id) }
    #endif

    /// The still itself; `videoStandbild` joins all rows of one event onto this single run.
    private func ladeStandbild(_ message: ChatMessage, schluessel: String, lokal: URL?) async -> Data? {
        #if DEBUG
        if let labVideoDatei, let film = await labVideoDatei(message) {
            guard let daten = await VideoBild.vorschau(film) else { return nil }
            try? await standbildCache.speichereStandbild(daten, fuer: schluessel)
            return daten
        }
        if let labStandbild, let daten = await labStandbild(message) {
            try? await standbildCache.speichereStandbild(daten, fuer: schluessel)
            return daten
        }
        #endif
        // The sender's own film, still in the outbox: its still is read from that copy, so the row shows the picture
        // while the upload runs instead of „Keine Vorschau“. The copy is the send's source and is never deleted here.
        if let lokal {
            let daten = await VideoBild.vorschau(lokal)
            guard !Task.isCancelled, let daten else { return nil }
            try? await standbildCache.speichereStandbild(daten, fuer: schluessel)
            return daten
        }
        guard case .video(let name) = message.kind else { return nil }
        guard VideoBild.standbildErlaubt(mediaSize: message.mediaSize) else { return nil }
        let daten: Data?
        if let standbildErzeuger {
            daten = await standbildErzeuger(message)
        } else {
            guard let datei = await mediaFile(for: message, fileName: name, maxBytes: VideoBild.maxVorschauBytes) else {
                return nil
            }
            // The decrypted film exists only for this still. `entferneNachGebrauch` removes it on success, failure
            // and cancellation alike; the temporary bookkeeping entry goes with it.
            daten = await VideoBild.entferneNachGebrauch(datei, { await VideoBild.vorschau(datei) })
            temporaereMedien.remove(datei)
        }
        // The row left the screen while the frame was being read: keep nothing, the next appearance may start anew.
        guard !Task.isCancelled, let daten else { return nil }
        try? await standbildCache.speichereStandbild(daten, fuer: schluessel)
        return daten
    }

    /// What a video row shows: the event's own thumbnail when the sender (or a bridge) supplied one, otherwise the
    /// still from the film. One entry point for Mac, iPhone and the album grid.
    public func videoVorschauBild(fuer message: ChatMessage) async -> Data? {
        if let eigen = await thumbnail(for: message.id) { return eigen }
        return await videoStandbild(fuer: message)
    }

    /// The old story entry point: the same still as the chat row, so a story never extracts a second film.
    public func videoFrame(for message: ChatMessage) async -> Data? {
        await videoStandbild(fuer: message)
    }

    /// Takes a typing update and schedules its expiry: a lost stop event must not leave the indicator forever.
    private func setzeTippende(_ ids: [String]) {
        let tippende = ids.filter { $0 != ownUserID }
        if tippende != typingUsers { typingUsers = tippende }
        typingAblauf?.cancel()
        typingAblauf = nil
        guard !typingUsers.isEmpty else { return }
        typingAblauf = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Tippanzeige.ablauf))
            guard !Task.isCancelled, let self else { return }
            if !self.typingUsers.isEmpty { self.typingUsers = [] }
            self.typingAblauf = nil
        }
    }

    public func typing(_ isTyping: Bool) {
        guard let room else { return }
        Task { try? await room.typingNotice(isTyping: isTyping) }
    }

    /// Announces typing at most every three seconds and clears the indicator after a short idle pause.
    public func noteTyping() {
        let now = Date()
        if now.timeIntervalSince(lastTypingSent) > 3 {
            lastTypingSent = now
            typing(true)
        }
        typingResetTask?.cancel()
        typingResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.lastTypingSent = .distantPast
            self.typing(false)
        }
    }

    /// Immediately stops the typing indicator (after sending, or when leaving the chat).
    /// Lab counter: a chat switch must stop the typing signal.
    public nonisolated(unsafe) static var typingStopps = 0

    public func stopTyping() {
        Self.typingStopps += 1
        typingResetTask?.cancel()
        typingResetTask = nil
        lastTypingSent = .distantPast
        typing(false)
    }

    /// Case-insensitive search over the loaded (decrypted) timeline window of this room.
    /// Server-side search cannot see end-to-bridge encrypted rooms, so this stays local.
    public func searchLoaded(_ term: String, limit: Int = 50) -> [ChatMessage] {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 2 else { return [] }
        var found: [ChatMessage] = []
        for row in rows.reversed() {
            if case .message(let message) = row, message.body.lowercased().contains(needle) {
                found.append(message)
                if found.count >= limit { break }
            }
        }
        return found
    }

    /// Display name for a typing user, taken from the visible timeline (falls back to the localpart).
    public func name(for userID: String) -> String {
        if let mitglied = mitglieder[userID] { return mitglied.name }
        if let name = absenderNamen[userID] { return name }
        return userID.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? userID
    }

    /// Ghosts of the user's own bridge logins (`Eigenschaft.eigeneGhosts`): their messages are the user's own.
    /// Handed in by the inbox when the chat opens and whenever the logins change; a change rebuilds the rows.
    public var eigeneGhosts: Set<String> = [] {
        // Before the first diff there is nothing to rebuild, and an empty build would replace the remembered window.
        didSet { if eigeneGhosts != oldValue, !posten.isEmpty { planeAufbau() } }
    }

    /// Bridge bots, relays and the user's own puppets: they act for the service and are no readers.
    public var dienstNutzerKennungen: Set<String> {
        Set(mitglieder.values.lazy.filter(\.istDienstnutzer).map(\.userID))
    }

    /// Reads the joined members once for names, pictures and the "Noch nicht gelesen" list. The store first; a
    /// room whose membership nobody has synced asks the server once. Both run off the interaction path.
    ///
    /// Only a real client has member data: a lab or test model without one must not reach into the SDK handle.
    public func ladeMitglieder() async {
        guard let room, client != nil, !abgebrochen else { return }
        do {
            var gefunden = try await Self.mitglieder(room: room, ausSpeicher: true)
            if gefunden.isEmpty { gefunden = try await Self.mitglieder(room: room, ausSpeicher: false) }
            guard !abgebrochen else { return }
            mitglieder = gefunden
            // The receipt filter lives in the row build: new member knowledge must reach the rows on screen.
            planeAufbau()
        } catch {
            Self.log.error("member list failed: \(String(describing: error), privacy: .private)")
        }
    }

    private nonisolated static func mitglieder(room: Room, ausSpeicher: Bool) async throws -> [String: ChatMitglied] {
        let iterator = ausSpeicher ? try await room.membersNoSync() : try await room.members()
        var gefunden: [String: ChatMitglied] = [:]
        while let teil = iterator.nextChunk(chunkSize: 100), !teil.isEmpty {
            for mitglied in teil where mitglied.membership == .join {
                let name = mitglied.displayName.flatMap { $0.isEmpty ? nil : $0 }
                    ?? mitglied.userId.drop { $0 == "@" }.split(separator: ":").first.map(String.init)
                    ?? mitglied.userId
                gefunden[mitglied.userId] = ChatMitglied(userID: mitglied.userId, name: name,
                                                         avatarURL: mitglied.avatarUrl,
                                                         istDienstnutzer: mitglied.isServiceMember)
            }
        }
        return gefunden
    }

    /// Who read one own message and who did not, for the info view. Called when the sheet opens, not per row.
    public func leseInfo(fuer message: ChatMessage) -> LeseInfo {
        // A direct chat has exactly one other person; the room's own flag alone can be missing (an imported or
        // freshly created room). The members decide as soon as they are known, the summary only before that.
        let beteiligte = mitglieder.values.filter { $0.userID != ownUserID && !$0.istDienstnutzer }.count
        let lautRaum = summary.map { !$0.isDirect && !$0.isStatusFeed } ?? false
        let istGruppe = mitglieder.isEmpty ? lautRaum : beteiligte >= 2
        return Lesequittungsregel.info(quittungen: message.readBy, mitglieder: mitglieder, eigeneKennung: ownUserID,
                                       istGruppe: istGruppe,
                                       fallbackName: { [weak self] id in self?.name(for: id) ?? id })
    }

    /// Takes the mapped rows back on the main actor, merges the media handles, records the key diagnosis and starts
    /// the row build. Internal so a test can feed a result without an SDK room.
    func uebernehme(_ ergebnis: Zeitleistenbau.Ergebnis) {
        guard !abgebrochen else { return }
        posten = ergebnis.posten
        var neueMedien: Set<String> = []
        for (id, quelle) in ergebnis.quellen {
            if mediaSources[id] == nil { neueMedien.insert(id) }
            mediaSources[id] = quelle.wert
        }
        for (id, medium) in ergebnis.roh { medienRoh[id] = medium }
        for (id, quelle) in ergebnis.vorschauen {
            if thumbnailSources[id] == nil { neueMedien.insert(id) }
            thumbnailSources[id] = quelle.wert
        }
        let bekannteVideos = videoIDs
        videoIDs.formUnion(ergebnis.videos)
        neueMedien.formUnion(videoIDs.subtracting(bekannteVideos))
        // A row that is on screen since the remembered window keeps its id; this is how its media load learns that
        // the handle is there now - and only that row restarts, no other download is touched. A still that failed
        // before this handle existed may now succeed, so its remembered failure goes too (F1 of the 5.11. review);
        // it is kept under exactly this row id, also for an own row whose id stays `txn:…` (F2).
        for id in neueMedien {
            medienStaende[id, default: 0] += 1
            standbildFehlgeschlagen.remove(id)
        }
        for fehler in ergebnis.fehler {
            diagnostics?.record(fehler.failure, eventID: "\(roomID)/\(fehler.eventID)")
        }
        planeAufbau()
    }

    /// Builds the rows away from the main actor. While a build runs, further diffs only mark it dirty: the next
    /// build starts after it, so a burst of pages costs one build instead of one per diff.
    private func planeAufbau() {
        bauGeneration += 1
        // Red probe: without batching every diff builds and publishes on its own, as the old code did.
        let ungebündelt = !Self.buendelungAktiv
        guard ungebündelt || !bauLaeuft else { bauNochmal = true; return }
        bauLaeuft = true
        let reihen = posten
        let unread = startUnread
        let bekannt = firstUnreadID
        let amAnfang = reachedStart
        let generation = bauGeneration
        let dienst = dienstNutzerKennungen
        let ghosts = eigeneGhosts
        // The newest row may show "now" (`Anzeigezeit`). Whole minutes, as the chat shows them: a receipt or decryption
        // diff within the same minute then builds the same rows and triggers no layout (review 8.11.2026, N4).
        let jetzt = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        Task.detached(priority: .userInitiated) { [weak self] in
            let gebaut = Zeilenaufbau.baue(reihen, unread: unread, ersterUngelesener: bekannt, dienstNutzer: dienst,
                                           eigeneGhosts: ghosts, reachedStart: amAnfang, jetzt: jetzt)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.bauLaeuft = false
                if !self.abgebrochen, self.bauGeneration == generation {
                    self.uebernehm(gebaut, generation: generation)
                }
                if self.bauNochmal {
                    self.bauNochmal = false
                    self.planeAufbau()
                }
                if self.uebernommeneGeneration >= self.bauGeneration, !self.bauWartende.isEmpty {
                    self.bauWartende.forEach { $0.resume() }
                    self.bauWartende = []
                }
            }
        }
    }

    /// A redacted message loses its stored transcript with it. One rule, fed by the model's own store so tests and
    /// labs never open the real account folder (H5).
    func abschriftEntfernen(_ schluessel: Set<String>) async {
        guard !schluessel.isEmpty else { return }
        for key in schluessel { await abschriftAblage.entferne(eventID: key) }
    }

    /// Waits until the build for the current rows has reached the view.
    ///
    /// A chat that was left has no build left to wait for; `abbrechen()` resumed the waiters that were already
    /// there, and a caller that arrives after it must not park a continuation nothing will ever resume.
    func warteAufAufbau() async {
        guard !abgebrochen else { return }
        guard uebernommeneGeneration < bauGeneration || bauLaeuft else { return }
        await withCheckedContinuation { fort in bauWartende.append(fort) }
    }

    private func uebernehm(_ gebaut: Zeilenbild, generation: Int) {
        let vorher = bild
        bild = gebaut
        uebernommeneGeneration = generation
        // Observation reports every write, also an equal one: the composer reads `letzteEingehende` and re-ran for
        // each receipt or decryption build of the open chat although nothing it shows had changed.
        if letzteEingehende != gebaut.letzteEingehende { letzteEingehende = gebaut.letzteEingehende }
        if absenderNamen != gebaut.absender { absenderNamen = gebaut.absender }
        if firstUnreadID == nil, let erster = gebaut.ersterUngelesener { firstUnreadID = erster }
        loadedRows = gebaut.rows
        // A redaction changes the room list preview as well („Diese Nachricht wurde gelöscht“). Only a changed set
        // of redacted rows triggers the refresh, not every build.
        let jetztRedigiert = Set(gebaut.rows.compactMap { row -> String? in
            guard case .message(let message) = row, message.kind == .redacted else { return nil }
            return message.eventID ?? message.id
        })
        if jetztRedigiert != redigierteIDs {
            // A redacted message loses its stored transcript with it.
            let neuRedigiert = jetztRedigiert.subtracting(redigierteIDs)
            redigierteIDs = jetztRedigiert
            if !neuRedigiert.isEmpty {
                Task { await self.abschriftEntfernen(neuRedigiert) }
            }
            onRedaktion?()
        }
        // An entry that just left the composer leaves as soon as its message is in the timeline.
        meldeSendeausgangFehler(gebaut.rows)
        ausgang.abgleichen(gebaut.rows, roomID: roomID)
        meldeSendeergebnis(vorher: vorher?.rows, nachher: gebaut.rows)
        if gebaut.waitEndsAt != vorher?.waitEndsAt { scheduleWaitRefresh(gebaut.waitEndsAt) }
        // A build that changes nothing visible must not trigger a layout: decryption often delivers many diffs
        // whose rows look exactly as before.
        if !Self.buendelungAktiv || !Zeilenaufbau.sichtbarGleich(vorher, gebaut) {
            planeVeroeffentlichung()
        }
        let vorherigeSitzungen = utdSessions
        utdSessions = gebaut.utdSessions
        if gebaut.utdSessions.count < vorherigeSitzungen.count { onEntschluesselt?() }
        planeEntschluesselungWiederholung(gebaut.utdSessions)
    }

    private func uebernimmInsBild(_ gebaut: Zeilenbild) {
        // Marker flag, rows and grouping become visible in one step: the view never sees a marker position that
        // does not belong to the rows on screen.
        startetAnMarke = gebaut.startetAnMarke
        rows = gebaut.rows
        geliefert = gebaut.geliefert
        zeilen = gebaut.zeilen
        albumZeilen = gebaut.albumZeilen
        let abgelehnt = Self.bridgeAbgelehnte(in: gebaut.rows)
        if abgelehnt != bridgeAbgelehnt { bridgeAbgelehnt = abgelehnt }
        // The reaction hint cache is keyed by event id; an edit or a deletion changes what that id now says. Clearing
        // the small cache on every visible build is cheaper than tracking which row was replaced or removed.
        onZeilenGeaendert?()
        if !rows.isEmpty { Chatwechselmessung.veroeffentlicht(raum: roomID, startetAnMarke: startetAnMarke) }
        if firstRowsAfter == nil, !rows.isEmpty, let openedAt {
            let elapsed = ContinuousClock.now - openedAt
            firstRowsAfter = elapsed
            Logger(subsystem: "org.example.pling", category: "perf")
                .info("conversation first rows after \(elapsed.components.attoseconds / 1_000_000_000_000_000 + elapsed.components.seconds * 1000, privacy: .public) ms, rows \(self.rows.count, privacy: .public)")
        }
    }

    /// Shows the newest build at most once per window. A burst of diffs therefore ends in one layout instead of one
    /// per diff, while the first rows still appear immediately.
    private func planeVeroeffentlichung() {
        guard !abgebrochen else { return }
        guard Self.buendelungAktiv, let letzte = letzteVeroeffentlichung,
              let rest = Self.restlicheBildpause(seit: letzte) else {
            veroeffentlicheBild()
            return
        }
        guard veroeffentlichung == nil else { return }
        veroeffentlichung = Task { [weak self] in
            do { try await Task.sleep(for: rest) } catch { return }
            guard !Task.isCancelled else { return }
            self?.veroeffentlichung = nil
            self?.veroeffentlicheBild()
        }
    }

    nonisolated static func restlicheBildpause(seit: ContinuousClock.Instant,
                                               jetzt: ContinuousClock.Instant = .now) -> Duration? {
        let rest = Duration.milliseconds(50) - (jetzt - seit)
        return rest > .zero ? rest : nil
    }

    private func zeigeAusstehendeZeilen() {
        if veroeffentlichung != nil { veroeffentlicheBild() }
    }

    private func veroeffentlicheBild() {
        veroeffentlichung?.cancel()
        veroeffentlichung = nil
        guard !abgebrochen, let bild else { return }
        uebernimmInsBild(bild)
        letzteVeroeffentlichung = .now
    }

    /// Plans the decryption retry with its own timer: it must fire even when no further build arrives, and it
    /// must not feed itself with diffs. Stages grow 20/60/180/600 s, the first attempt comes after two seconds;
    /// a new session set starts over, and after four attempts without a change it stops.
    private func planeEntschluesselungWiederholung(_ sitzungen: Set<String>) {
        if sitzungen.isEmpty {
            entschluesselungsTimer?.cancel()
            entschluesselungsTimer = nil
            utdVersuche = 0
            utdSitzungen = []
            return
        }
        if sitzungen != utdSitzungen {
            utdSitzungen = sitzungen
            utdVersuche = 0
            planeNaechstenEntschluesselungsversuch(in: 2)
            return
        }
        if entschluesselungsTimer == nil, utdVersuche < EntschluesselungsTakt.maxVersuche {
            planeNaechstenEntschluesselungsversuch(in: EntschluesselungsTakt.abstand(nach: utdVersuche))
        }
    }

    private func planeNaechstenEntschluesselungsversuch(in sekunden: Double) {
        entschluesselungsTimer?.cancel()
        entschluesselungsTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sekunden))
            guard let self, !Task.isCancelled, !self.abgebrochen else { return }
            self.entschluesselungsTimer = nil
            guard !self.utdSessions.isEmpty, self.utdVersuche < EntschluesselungsTakt.maxVersuche else { return }
            self.utdVersuche += 1
            await self.retryDecryption()
            if self.utdVersuche < EntschluesselungsTakt.maxVersuche {
                self.planeNaechstenEntschluesselungsversuch(in: EntschluesselungsTakt.abstand(nach: self.utdVersuche))
            }
        }
    }

    /// Republished when a short key wait is over, so the notice turns without waiting for the next diff.
    private func publishRows() {
        guard bild != nil else { return }
        uebernimmInsBild(bild!)
        updateOverviewLanguage()
    }

    /// Messages of others after `id`, as the jump button says them.
    public func neueNachrichten(ab id: String?) -> Int {
        bild?.neueNachrichten(ab: id) ?? 0
    }

    /// First row that is a message, taken from the rows that are on screen. `bild` runs up to one publication
    /// ahead of `rows`; a page probe that read it would see the new first message before its height exists and
    /// the reading position would jump a page.
    public var ersteNachrichtID: String? {
        rows.first { if case .message = $0 { true } else { false } }?.id
    }

    /// Re-renders once when the last short wait is over, so the row turns into the permanent "missing" text
    /// without waiting for the next timeline diff.
    private func scheduleWaitRefresh(_ end: Date?) {
        waitRefresh?.cancel()
        waitRefresh = nil
        guard let end else { return }
        let delay = max(0, end.timeIntervalSinceNow) + 0.2
        waitRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.publishRows()
        }
    }
}

/// When the first page of a chat opens in a new scroll view instead of landing above the rows on screen (the Mac
/// timeline, `Zeitleistenende.stapel`). A chat opened for the first time starts with a handful of rows; a lazy stack
/// that never filled the view built forty rows of the page from their top before the end was back (14.11.2026, one
/// block of 109 to 130 ms). A new scroll view opens at its end and builds only the rows on screen, but it also drops
/// what the reader did to the rows before. So it is only for the open itself.
public enum ErsteSeite {
    /// What the timeline showed: how many rows, and the newest of them.
    public struct Bild: Equatable, Sendable {
        public var anzahl: Int
        public var neueste: String?

        public init(anzahl: Int, neueste: String?) {
            self.anzahl = anzahl
            self.neueste = neueste
        }
    }

    /// A page that lands later belongs to a chat the reader has been in: an open menu, a sheet or a selection in a
    /// row must outlive it.
    public static let frist: Duration = .seconds(1)

    /// - Parameters:
    ///   - warGefuellt: the rows filled the visible area at some point; then the stack knows its rows and builds
    ///     only a few from the top.
    ///   - folgt: the chat follows its end (not a reader's position, a read marker or a found message).
    ///   - ruht: the reader is not scrolling.
    ///   - seitErstemBild: time since the first picture with rows; nil before it.
    public static func neueAnsicht(warGefuellt: Bool, folgt: Bool, ruht: Bool, vorher: Bild, jetzt: Bild,
                                   seitErstemBild: Duration?) -> Bool {
        guard !warGefuellt, folgt, ruht, let seitErstemBild, seitErstemBild < frist else { return false }
        // Older rows only: more rows than before, the newest one unchanged.
        return vorher.anzahl > 0 && jetzt.anzahl > vorher.anzahl && jetzt.neueste == vorher.neueste
    }
}

/// One attached timeline instance. Its generation is fixed at attachment, never read when a diff arrives: the SDK
/// keeps the listener of the instance it replaced and can still call it, and that late diff names other items (S11).
final class TimelineItemsListener: TimelineListener, @unchecked Sendable {
    private let generation: Int
    private let stufe: Zeitleistenstufe
    private let eigeneKennung: String
    private let abliefern: @Sendable (DiffPaket) -> Void

    init(generation: Int, stufe: Zeitleistenstufe, eigeneKennung: String,
         abliefern: @escaping @Sendable (DiffPaket) -> Void) {
        self.generation = generation
        self.stufe = stufe
        self.eigeneKennung = eigeneKennung
        self.abliefern = abliefern
    }

    func onUpdate(diff: [TimelineDiff]) {
        let paket = DiffPaket(diffs: diff, ownUserID: eigeneKennung, generation: generation)
        // Dropped at the source: it never reaches the items of the instance that replaced this one.
        guard stufe.nimmtAn(paket) else { return }
        abliefern(paket)
    }
}

final class TypingListener: TypingNotificationsListener, @unchecked Sendable {
    private let onChange: @Sendable ([String]) -> Void
    init(_ onChange: @escaping @Sendable ([String]) -> Void) { self.onChange = onChange }
    func call(typingUserIds: [String]) { onChange(typingUserIds) }
}
