import AppKit
import MNCore
import MNMatrix
import SwiftUI
import os

/// Per-chat actions: pin, mute, archive, snooze, mark read (also used in the menu bar and ⌘K).
struct RoomMenu: View {
    @Environment(AppModel.self) private var model
    let room: RoomSummary
    var inNew = false
    /// "Neues Label …" asks in a dialog of the main window; the menu bar's popover leaves it out.
    var neuesLabel = true

    var body: some View {
        ChatAktionMenu(inbox: model.inbox, room: room, inNew: inNew)
        Divider()
        Button(model.inbox.alwaysNotifies(room.id) ? "Nicht mehr immer melden" : "Immer melden") {
            Task { await model.inbox.setAlwaysNotifies(room.id, !model.inbox.alwaysNotifies(room.id)) }
        }
        Menu("Später erinnern") {
            ForEach(SnoozeOption.all, id: \.title) { option in
                Button(option.title) { Task { await model.inbox.snooze(room.id, until: option.date()) } }
            }
        }
        if !room.isStatusFeed, !room.isInvite {
            Button(room.isFollowed ? "Nicht als gefolgt führen" : "Als gefolgt markieren") {
                model.inbox.setFollowed(room.id, !room.isFollowed)
            }
            LabelMenue(preferences: model.inbox.preferences, roomID: room.id, neuesLabel: neuesLabel)
        }
    }
}

/// What the inbox has to tell above its list: a change that failed, or a login that has to be renewed.
struct PostfachHinweis: View {
    let text: String
    let aktion: String
    let handeln: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.error)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(aktion, action: handeln).buttonStyle(ChipStyle(isOn: true))
                .accessibilityIdentifier("inbox.hinweis.aktion")
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }
}

/// Marks a chat the user only reads along. A word, not a colour alone, so it also holds in the calm display.
private struct GefolgtMarke: View {
    var body: some View {
        Text("GEFOLGT")
            .font(.system(size: 9, weight: .heavy, design: .monospaced))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
            .fixedSize()
    }
}

struct SnoozeOption {
    let title: String
    let date: () -> Date

    static let all: [SnoozeOption] = [
        .init(title: "In 1 Stunde") { Date().addingTimeInterval(3600) },
        .init(title: "In 3 Stunden") { Date().addingTimeInterval(3 * 3600) },
        .init(title: "Heute Abend (18:00)") { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 18), matchingPolicy: .nextTime) ?? Date() },
        .init(title: "Morgen früh (9:00)") { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 9), matchingPolicy: .nextTime) ?? Date() },
        .init(title: "Nächste Woche") { Date().addingTimeInterval(7 * 86400) },
    ]
}

struct ChipStyle: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: isOn ? .semibold : .regular))
            .foregroundStyle(isOn ? Theme.onAccent : Theme.textSecondary)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(isOn ? Theme.cyan : .clear))
            .overlay(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(isOn ? .clear : Theme.line))
            .contentShape(Rectangle())
    }
}

/// Reads the typing state in its own body: read in the list's body, every typing start or stop in any of the top rooms
/// re-ran the whole list with its merge and sections. Here it re-runs one small view per built row, and the equatable
/// row below redraws only where the state changed.
/// The selection is read here for the same reason (17.11.2026): read in the list's body, every chat switch re-ran the
/// list with its merge, 8 ms of the switch in the installed app.
struct TippendeChatRow: View {
    @Environment(AppModel.self) private var model
    let room: RoomSummary
    var body: some View {
        ChatRow(room: room, isSelected: room.id == model.inbox.selectedRoomID, tippt: model.inbox.tippt(roomID: room.id),
                marken: model.inbox.preferences.labels.marken(fuer: room.id)).equatable()
    }
}

/// A row that only needs to know whether it is the chosen one, read in its own body like `TippendeChatRow`.
struct GewaehlteZeile<Zeile: View>: View {
    @Environment(AppModel.self) private var model
    private let raum: String?
    private let chat: Int64?
    private let zeile: (Bool) -> Zeile

    init(raum: String, @ViewBuilder zeile: @escaping (Bool) -> Zeile) {
        self.raum = raum; chat = nil; self.zeile = zeile
    }

    init(chat: Int64, @ViewBuilder zeile: @escaping (Bool) -> Zeile) {
        raum = nil; self.chat = chat; self.zeile = zeile
    }

    var body: some View {
        zeile(raum.map { $0 == model.inbox.selectedRoomID } ?? (chat == model.selectedIMChatID))
    }
}

/// The open chat as the list's order needs it (`InboxRowOrder`: the open chat keeps its place), kept out of the
/// list's body.
///
/// The list read the open chat in its body, so every chat switch ran the body with its merge and its sort in the
/// same turn of the main run loop as the switch. The rows show the selection themselves now. The order still needs
/// the open chat, but not in that turn: `kennung` is always the chat that is open (a body that runs for any other
/// reason sorts with it), and `stand` only tells the list after a switch that it has to sort again: two turns
/// later, behind the turn that shows the chat and the one that gives the composer the keyboard.
@MainActor
@Observable
final class OffenerChatAnker {
    private(set) var stand = 0
    @ObservationIgnored private(set) var kennung: String?
    /// Only the last switch of a quick series sorts.
    @ObservationIgnored private var folge = 0

    /// Called while the follower's body runs, so the value is there before anything sorts with it.
    func merke(_ neu: String?) { kennung = neu }

    func sortiereSpaeter() {
        folge += 1
        let meine = folge
        Task { [weak self] in
            await NaechsteRunde.warte()
            await NaechsteRunde.warte()
            guard let self, meine == self.folge else { return }
            self.stand += 1
        }
    }
}

/// Follows the open chat for `OffenerChatAnker`. Its body is all that a chat switch runs here.
struct OffenerChatFolger: View {
    @Environment(AppModel.self) private var model
    let anker: OffenerChatAnker

    var body: some View {
        let offen = model.inbox.conversation.map { "room-\($0.roomID)" } ?? model.selectedIMChatID.map { "im-\($0)" }
        let _ = anker.merke(offen)
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: offen, initial: true) { anker.sortiereSpaeter() }
    }
}

struct ChatRow: View, Equatable {
    let room: RoomSummary
    let isSelected: Bool
    /// Passed as a value, so the row can stay Equatable while the typing state still redraws it.
    var tippt = false
    /// The chat's labels as a value too: a label on another chat leaves this row alone.
    var marken: LabelMarken = .leer

    static func == (lhs: ChatRow, rhs: ChatRow) -> Bool {
        lhs.room == rhs.room && lhs.isSelected == rhs.isSelected && lhs.tippt == rhs.tippt && lhs.marken == rhs.marken
    }

    @State private var hovered = false

    /// `textSecondary` does not reach 4.5:1 on the selected row.
    private var meta: Color { isSelected ? Theme.metaOwn : Theme.textSecondary }

    var body: some View {
        #if DEBUG
        let _ = SyncLaborZaehler.zaehle("chatzeile")
        #endif
        let _ = Chatwechselmessung.koerper("chatzeile")
        let isBroadcast = room.name.localizedCaseInsensitiveContains("status broadcast")
        // One catalog lookup per row render instead of three (avatar badge, tint, fallback name).
        let service = ServiceCatalog.service(id: room.network.serviceID)
        HStack(spacing: 10) {
            RoomAvatar(roomID: room.id, name: room.displayName, size: 40)
                .overlay {
                    if room.rowUnread > 0 {
                        GlitchAvatarRing(groesse: 40, farbe: Theme.magenta.opacity(0.9))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    ServiceTile(service: service, size: 16)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.bgSurface, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    if room.isFavourite { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.cyan).accessibilityLabel("angeheftet") }
                    if isBroadcast { Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 10)).foregroundStyle(meta).accessibilityLabel("Broadcast") }
                    GlitchText(room.displayName).font(.system(size: 13.5, weight: (room.rowUnread > 0 || room.showsMentionHighlight) && !isBroadcast ? .bold : .semibold))
                        .foregroundStyle(isBroadcast ? meta : Theme.textPrimary).lineLimit(1)
                    if room.isMuted { Image(systemName: "bell.slash.fill").font(.system(size: 9)).foregroundStyle(meta).accessibilityLabel("stumm") }
                    Spacer(minLength: 4)
                    if room.isImported {
                        Text("Verlauf").font(.system(size: 11, design: .monospaced)).foregroundStyle(meta)
                    } else if let ts = room.anzeigezeit {
                        Text(ts.inboxLabel).font(.system(size: 12, design: .monospaced)).foregroundStyle(meta)
                    }
                }
                HStack(spacing: 6) {
                    // In the preview's line, not the name's: the name is what tells followed chats apart.
                    if room.isFollowed { GefolgtMarke() }
                    Text(tippt ? Tippanzeige.liste : room.rowLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(tippt ? Theme.cyan : (room.rowUnread > 0 ? Theme.textPrimary : meta))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if room.showsUnreadDot {
                        // Muted: a quiet dot, no number. A direct mention in a group adds the small @; channels not.
                        HStack(spacing: 3) {
                            if room.showsMentionHighlight {
                                Text("@").font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(Theme.magenta)
                            }
                            Circle().fill(Theme.magenta).frame(width: 7, height: 7)
                        }
                        .accessibilityLabel(room.showsMentionHighlight ? "Erwähnung, stumm" : "ungelesen, stumm")
                    } else if room.rowUnread > 0 {
                        Text("\(room.rowUnread)")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 5).frame(minHeight: 16)
                            .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.magenta))
                    }
                }
                LabelMarkenZeile(marken: marken).padding(.top, 2)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            // The active edge colours sit behind the fill, so an active row needs an opaque one.
            GlitchZeilenHintergrund(id: room.id, aktiv: isSelected || hovered, fuellung: isSelected ? Theme.bubbleOwn
                : hovered ? Theme.hover : room.isFollowed ? Theme.cyan.opacity(0.1) : Color(hexString: service?.tintHex ?? "6B7280").opacity(0.06))
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(room.displayName), \(room.isFollowed ? "gefolgt, " : "")\(room.network.displayName), \(room.isInvite ? "Einladung" : room.isMuted ? "stumm, ungelesen" : "\(room.badgeUnread) ungelesen"), \(room.showsMentionHighlight ? "Erwähnung, " : "")\(room.previewLine)\(marken.istLeer ? "" : ", Labels " + marken.alleNamen)")
        .accessibilityAddTraits(.isButton)
    }
}




/// Locally stored bookmarks; no Matrix state and no network involved.
struct BookmarksView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Gespeicherte Nachrichten").font(.system(size: 18, weight: .bold))
                Text("\(model.inbox.bookmarks.count)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if model.inbox.bookmarks.isEmpty {
                Text("Noch keine Lesezeichen. Rechtsklick auf eine Nachricht → Merken.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.inbox.bookmarks) { bookmark in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(bookmark.roomName).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                                        Text(bookmark.sender).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                        Text(bookmark.timestamp.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                    }
                                    Text(bookmark.body).font(.system(size: 13)).lineLimit(3)
                                }
                                Spacer()
                                Button { model.inbox.removeBookmark(id: bookmark.id) } label: {
                                    Image(systemName: "bookmark.slash")
                                }
                                .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                                .help("Lesezeichen entfernen")
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgSurface))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.inbox.selectRoom(id: bookmark.roomID)
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
        .padding(16).frame(width: 560, height: 480).background(Theme.bgBase)
    }
}


/// Status feeds sit above the chats, visually set apart from normal chat rows.
struct StatusRow: View {
    @Environment(AppModel.self) private var model
    let room: RoomSummary
    let isSelected: Bool

    private var preview: InboxModel.StatusPreview? { model.inbox.statusPreview(for: room.id) }

    var body: some View {
        let unseen = preview?.unseen ?? 0
        HStack(spacing: 10) {
            ZStack {
                if let data = preview?.image, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: 40, height: 40).clipShape(GlitchForm.kachel(40))
                } else {
                    RoomAvatar(roomID: room.id, name: room.displayName, size: 40)
                }
                GlitchAvatarRing(groesse: 40, abstand: 0, band: 2.5,
                                 farbe: StatusDarstellung.ring(unseen: unseen, isSelected: isSelected))
                    .frame(width: 44, height: 44)
                if preview?.isVideo == true {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white, Theme.cyan)
                        .shadow(radius: 3)
                    if let dauer = StatusDarstellung.dauer(preview?.duration) {
                        Text(dauer)
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(.black.opacity(0.65)))
                            .offset(y: 12)
                    }
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(room.displayName).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text("STATUS")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
                    Spacer(minLength: 4)
                    if let ts = room.anzeigezeit {
                        Text(ts.inboxLabel).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(room.previewLine.isEmpty ? "Status-Updates ansehen" : room.previewLine)
                        .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if unseen > 0 {
                        Text("\(unseen) neu")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundStyle(Theme.cyan)
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.cyan.opacity(isSelected ? 0.16 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(Theme.cyan.opacity(isSelected ? 0.4 : 0.18))
        )
        .padding(.horizontal, 2)
        .accessibilityLabel("\(room.displayName), Status-Feed, \(unseen) neu")
        .task {
            if preview?.needsVideoFrame == true {
                await model.inbox.loadStatusVideoFrame(roomID: room.id)
            }
        }
    }
}


/// One row of the unified inbox: a Matrix room from any bridge or a local Apple Messages chat.
enum InboxEntry: Identifiable {
    case matrix(RoomSummary)
    case imessage(IMChat)

    var id: String {
        switch self {
        case .matrix(let room): "room-\(room.id)"
        case .imessage(let chat): "im-\(chat.id)"
        }
    }

    /// What the list sorts by: never after now (`RoomSummary.anzeigezeit`), one `jetzt` per sort.
    func date(jetzt: Date) -> Date? {
        switch self {
        case .matrix(let room): room.anzeigezeit(jetzt: jetzt)
        case .imessage(let chat): chat.last
        }
    }

    /// Whether a row got something new: the uncapped time, which does not move with the clock (review 8.11.2026, M2).
    var aktivitaet: Date? {
        switch self {
        case .matrix(let room): room.timestamp
        case .imessage(let chat): chat.last
        }
    }

    var section: InboxSection {
        switch self {
        case .matrix(let room): room.section
        case .imessage: .active
        }
    }

    var isPinned: Bool {
        switch self {
        case .matrix(let room): room.isFavourite
        case .imessage: false
        }
    }

    /// "Neu" means unread, not muted, not archived and no invite, exactly as `RoomSummary.isNew`. Apple Messages has
    /// no read state in its database, so a native chat is never new.
    var isNew: Bool {
        switch self {
        case .matrix(let room): room.isNew
        case .imessage: false
        }
    }
}

/// The merged inbox rows, rebuilt only when rooms, chats, the Messages filter or the hold change.
///
/// The list body is evaluated on every keystroke, hover change and sync tick; mapping ~100 rows to
/// entries, sorting them and splitting active/history cost ~0.2 ms (release) / ~0.5 ms (debug) each
/// time. Comparing the inputs costs a few microseconds, so the rows are kept until one of them
/// really changed. Order is `InboxOrder`, except that `InboxRowOrder` keeps rows and their section
/// in place away from the top of the list.
final class InboxListCache {
    private struct Snapshot {
        let rooms: [RoomSummary]
        let chats: [IMChat]
        let imOnly: Bool
        let zeigtNeu: Bool
        let gehalten: Bool
        let pinned: String?
        let searching: Bool
        let kontext: String
        let new: [InboxEntry]
        let active: [InboxEntry]
        let noMessages: [InboxEntry]
        let imported: [InboxEntry]
    }

    /// Newest 60 Apple Messages chats are enough for the inbox; older ones stay in "Nachrichten".
    private static let chatLimit = 60
    private var snapshot: Snapshot?
    private let reihenfolge = InboxRowOrder()

    func entries(rooms: [RoomSummary], chats: [IMChat], imOnly: Bool, zeigtNeu: Bool, gehalten: Bool,
                 pinned: String?, searching: Bool, kontext: String)
        -> (new: [InboxEntry], active: [InboxEntry], noMessages: [InboxEntry], imported: [InboxEntry]) {
        if let snapshot, snapshot.imOnly == imOnly, snapshot.zeigtNeu == zeigtNeu, snapshot.gehalten == gehalten,
           snapshot.pinned == pinned, snapshot.searching == searching, snapshot.kontext == kontext,
           snapshot.rooms == rooms, snapshot.chats == chats {
            #if DEBUG
            InboxListPerf.note(merged: false)
            #endif
            return (snapshot.new, snapshot.active, snapshot.noMessages, snapshot.imported)
        }
        let jetzt = Date()
        let nachrichten = imOnly || searching ? chats[...] : chats.prefix(Self.chatLimit)
        let entries = InboxOrder.sorted(rooms.map(InboxEntry.matrix) + nachrichten.map(InboxEntry.imessage),
                                        section: { InboxSection.drawn($0.section, searching: searching) },
                                        isPinned: \.isPinned, date: { $0.date(jetzt: jetzt) }, id: \.id)
        let geordnet = reihenfolge.arranged(entries, id: \.id, held: gehalten, context: kontext, bucket: {
            Self.bucket($0, zeigtNeu: zeigtNeu, searching: searching)
        }, pinned: pinned, activity: \.aktivitaet)
        let snapshot = Snapshot(rooms: rooms, chats: chats, imOnly: imOnly, zeigtNeu: zeigtNeu, gehalten: gehalten,
                                pinned: pinned, searching: searching, kontext: kontext,
                                new: geordnet.filter { $0.bucket == 0 }.map(\.row),
                                active: geordnet.filter { $0.bucket == 1 }.map(\.row),
                                noMessages: geordnet.filter { $0.bucket == 2 }.map(\.row),
                                imported: geordnet.filter { $0.bucket == 3 }.map(\.row))
        self.snapshot = snapshot
        #if DEBUG
        InboxListPerf.note(merged: true)
        #endif
        #if LABOR
        // Lab only (Scripts/sortierung-labor.sh): the order the user sees, names of invented rooms and their label.
        if ProcessInfo.processInfo.environment["MN_LABOR_LISTE"] == "1" {
            func zeile(_ eintrag: InboxEntry) -> String {
                guard case .matrix(let room) = eintrag else { return eintrag.id }
                return "\(room.name)@\(room.anzeigezeit?.inboxLabel ?? "-")"
            }
            print("labor.liste neu=\(snapshot.new.map(zeile).joined(separator: "|")) "
                  + "aktiv=\(snapshot.active.map(zeile).joined(separator: "|"))")
        }
        #endif
        return (snapshot.new, snapshot.active, snapshot.noMessages, snapshot.imported)
    }

    /// 0 = "Neu", then the list's own sections. A chat keeps its bucket while `InboxRowOrder` holds the list, so an
    /// opened chat stays in "Neu" until it is left. A search draws a room without messages in the normal list.
    private static func bucket(_ entry: InboxEntry, zeigtNeu: Bool, searching: Bool) -> Int {
        if zeigtNeu, entry.isNew { return 0 }
        return switch InboxSection.drawn(entry.section, searching: searching) {
        case .active: 1
        case .noMessages: 2
        case .history: 3
        }
    }
}

#if DEBUG
/// Logs list-body passes against real merges while `MN_DEBUG_PERF=1` is set (inert otherwise).
enum InboxListPerf {
    static let enabled = ProcessInfo.processInfo.environment["MN_DEBUG_PERF"] == "1"
    nonisolated(unsafe) private static var passes = 0
    nonisolated(unsafe) private static var merges = 0
    private static let log = Logger(subsystem: "org.example.pling", category: "perf")

    static func note(merged: Bool) {
        guard enabled else { return }
        passes += 1
        if merged { merges += 1 }
        guard passes % 20 == 0 || merged else { return }
        log.info("inbox list: \(passes, privacy: .public) passes, \(merges, privacy: .public) merges")
        passes = 0
        merges = 0
    }
}
#endif
