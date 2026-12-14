import MNCore
import MNMatrix
import SwiftUI

/// Menu bar extra: unread count always visible, the newest unread chats with quick reply and their actions,
/// without opening the window. Batch actions are confirmed and name what they do to the contacts.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var replyRoom: String?
    @State private var reply = ""
    @FocusState private var replyFocused: Bool
    @State private var alleGelesenBestaetigen = false
    @State private var ergebnis: String?
    @State private var ergebnisFehler = false
    @State private var auswahl: String?
    /// Remembered quick filter of the menu bar, separate from the inbox's own chips.
    @AppStorage("messingno.menubar.filter") private var gespeicherterFilter = MenueFilter.alle.rawValue

    private static let sichtbareChats = 8

    private var filter: MenueFilter { MenueFilter(rawValue: gespeicherterFilter) ?? .alle }

    /// What the menu bar offers: exactly the chats the badge counts (`badgeChats`, one rule with the Dock, the tiles,
    /// the iPhone and the extension), narrowed by the quick filter. A snoozed, profile-hidden, muted or archived chat
    /// with unread messages must not appear here while it is not part of the number.
    private var gezeigteChats: [RoomSummary] {
        model.inbox.badgeChats.filter { filter.matches($0) }
    }

    private var chats: [RoomSummary] { Array(gezeigteChats.prefix(Self.sichtbareChats)) }
    private var weitere: Int { max(0, gezeigteChats.count - chats.count) }

    /// The newest chat the keyboard acts on: the chosen one, else the first row.
    private var ausgewaehlt: RoomSummary? { chats.first { $0.id == auswahl } ?? chats.first }

    private var pausiertBis: Date? {
        guard let until = model.inbox.preferences.pausedUntil, until > Date() else { return nil }
        return until
    }

    private var sammelAnzahl: Int { model.inbox.badgeChats.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            kopf
            filterZeile
            if let pausiertBis { pausenZeile(pausiertBis) }
            if let ergebnis { ergebnisZeile(ergebnis) }
            GlitchBruchlinie()
            if model.mcp.isRunning {
                HStack(spacing: 6) {
                    Circle().fill(model.mcp.connectedClients > 0 ? Theme.lime : Theme.textSecondary)
                        .frame(width: 6, height: 6)
                    Text(model.mcp.connectedClients > 0 ? "MCP: \(model.mcp.connectedClients) verbunden" : "MCP bereit")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if model.mcp.connectedClients > 0 {
                        Button("Alle trennen") { model.mcp.disconnectAll() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.lime)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
                if !model.mcp.pendingContacts.isEmpty {
                    Text("MCP: Erster Kontakt wartet auf Bestätigung in den Einstellungen")
                        .font(.system(size: 10)).foregroundStyle(Theme.error)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                }
            }
            Group {
                if chats.isEmpty {
                    Text(leerText).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).padding(16)
                }
                ForEach(chats) { room in
                    chatZeile(room)
                    GlitchBruchlinie(samen: UInt32(truncatingIfNeeded: room.id.hashValue))
                }
                if weitere > 0 { weitereZeile }
            }
            // The shared chat action dialog belongs to the rows, not the root: the root already owns the "Alle als
            // gelesen" confirmation, and two on one branch would hide one.
            .chatAktionenDialog(model.inbox)
            fuss
            tastatur
        }
        .frame(width: 340)
        .background(Theme.bgBase)
        .glitchWurzel()
        .confirmationDialog("Alle als gelesen?", isPresented: $alleGelesenBestaetigen, titleVisibility: .visible) {
            Button("Alle als gelesen") { alleGelesen() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(bestaetigungstext)
        }
        .task {
            #if DEBUG
            // Lab only: opens the confirmation for the visual check, no shortcut has to be pressed.
            if ProcessInfo.processInfo.environment["MN_DEBUG_MENUBAR_DIALOG"] == "1" { alleGelesenBestaetigen = true }
            #endif
        }
        // The banner follows the clock: when the pause runs out while the window is open, it goes away by itself.
        .task(id: model.inbox.preferences.pausedUntil) {
            guard let until = model.inbox.preferences.pausedUntil else { return }
            let seconds = until.timeIntervalSinceNow
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let current = model.inbox.preferences.pausedUntil, current <= Date() else { return }
            model.inbox.resumeNotifications()
        }
    }

    private var kopf: some View {
        HStack(spacing: 8) {
            PlingMark(breite: 24)
            GlitchTitel("Pling").font(.system(size: 13, weight: .bold, design: .monospaced))
            if pausiertBis != nil {
                Image(systemName: "bell.slash.fill").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("Mitteilungen pausiert")
            }
            Spacer()
            Text("\(model.menuBarUnread) ungelesen").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
            Menu {
                Button {
                    alleGelesenBestaetigen = true
                } label: {
                    Label(sammelAnzahl > 0 ? "Alle als gelesen (\(sammelAnzahl))" : "Alle als gelesen", systemImage: "checkmark.circle")
                }
                .disabled(sammelAnzahl == 0)
                Divider()
                Menu("Mitteilungen pausieren") {
                    Button("1 Stunde") { pausiere(NotificationPause.inOneHour()) }
                    Button("Bis morgen 8 Uhr") { pausiere(NotificationPause.nextMorning()) }
                    if pausiertBis != nil {
                        Divider()
                        Button("Pausieren beenden") { model.inbox.resumeNotifications() }
                    }
                }
                Divider()
                Button { open(nil) } label: { Label("Pling öffnen", systemImage: "macwindow") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Alle als gelesen, Mitteilungen pausieren")
            .accessibilityLabel("Mehr")
            .accessibilityIdentifier("menubar.more")
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
        .background(GlitchScanlines())
    }

    /// Quick filter in the head, remembered on this device.
    private var filterZeile: some View {
        HStack(spacing: 6) {
            ForEach(MenueFilter.allCases, id: \.self) { wahl in
                Button(wahl.titel) { gespeicherterFilter = wahl.rawValue }
                    .buttonStyle(ChipStyle(isOn: filter == wahl))
                    .accessibilityIdentifier("menubar.filter.\(wahl.rawValue)")
                    .accessibilityAddTraits(filter == wahl ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func pausenZeile(_ until: Date) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "bell.slash").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            Text("Mitteilungen pausiert bis \(uhrzeit(until))").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 4)
            aktion("Fortsetzen") { model.inbox.resumeNotifications() }
                .accessibilityIdentifier("menubar.pause.end")
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func ergebnisZeile(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ergebnisFehler ? "exclamationmark.circle" : "checkmark.circle")
                .font(.system(size: 10)).foregroundStyle(ergebnisFehler ? Theme.error : Theme.cyan)
            Text(text).font(.system(size: 11)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 4)
            aktion("OK") { ergebnis = nil }
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func chatZeile(_ room: RoomSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoomAvatar(roomID: room.id, name: room.displayName, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    GlitchText(room.displayName).font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(room.previewLine).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                }
                Spacer()
                if room.showsUnreadDot {
                    Circle().fill(Theme.magenta).frame(width: 7, height: 7)
                        .accessibilityLabel(room.showsMentionHighlight ? "Erwähnung, stumm" : "ungelesen, stumm")
                } else {
                    UnreadBadge(count: room.badgeUnread)
                }
            }
            if replyRoom == room.id {
                HStack {
                    TextField("Antworten …", text: $reply, prompt: Text("Antworten …").foregroundStyle(Theme.textSecondary),
                              axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .foregroundStyle(Theme.textPrimary)
                        .focused($replyFocused)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(replyForm.fill(Theme.bgElevated))
                        .overlay(replyForm.stroke(replyFocused ? Theme.cyan : Theme.line))
                        .glitchEingabefeld(fokus: replyFocused, text: reply)
                        .umbruchImNachrichtenfeld(beiReturnSenden: { send(room.id) })
                    aktion("Senden", gesperrt: !kannSenden) { send(room.id) }
                }
            } else {
                HStack(spacing: 10) {
                    aktion("Antworten") { replyRoom = room.id; reply = ""; replyFocused = true }
                    aktion("Öffnen") { open(room.id) }
                    aktion("Gelesen") { Task { await model.inbox.markRead(room.id) } }
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(ausgewaehlt?.id == room.id && replyRoom == nil ? Theme.bubbleOwn : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { auswahl = room.id }
        .contextMenu { RoomMenu(room: room, neuesLabel: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(room.displayName), \(room.network.displayName), \(room.badgeUnread) ungelesen, \(room.previewLine)")
    }

    private var weitereZeile: some View {
        Button { openUnread() } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle").font(.system(size: 11)).foregroundStyle(Theme.cyan)
                Text("+ \(weitere) weitere").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.cyan)
                Spacer()
                Text("Ungelesen öffnen").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Die Inbox gefiltert auf ungelesene Chats öffnen")
        .accessibilityIdentifier("menubar.mehr")
    }

    private var fuss: some View {
        HStack(spacing: 6) {
            aktion("Pling öffnen") { open(nil) }
            Spacer(minLength: 4)
            aktion("Beenden") { NSApp.terminate(nil) }
        }
        .font(.system(size: 12)).padding(12)
    }

    private var leerText: String {
        switch filter {
        case .alle: "Alles gelesen. 🎉"
        case .direkt: "Keine ungelesenen Direktchats."
        case .gruppen: "Keine ungelesenen Gruppen."
        }
    }

    /// What the confirmation says: how many chats it takes, and what contacts see, per service.
    private var bestaetigungstext: String {
        let anzahl = sammelAnzahl
        let chats = anzahl == 1 ? "1 Chat wird" : "\(anzahl) Chats werden"
        return [ "\(chats) als gelesen markiert.",
                 leseHinweis,
                 "Stumme und archivierte Chats bleiben außen vor. Das lässt sich nicht zurücknehmen." ]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var leseHinweis: String {
        let services = model.inbox.readReceiptServices
        var saetze: [String] = []
        let haken = services.filter { [.whatsapp, .signal, .messenger, .instagram].contains($0) }
        if !haken.isEmpty {
            saetze.append("In \(liste(haken.map(\.displayName))) sehen Kontakte die Lesebestätigung (Haken).")
        }
        if services.contains(.telegram) { saetze.append("In Telegram sieht der Kontakt den Lesestatus.") }
        if services.contains(.slack) { saetze.append("In Slack gilt die Unterhaltung als gelesen, ohne Haken am Beitrag.") }
        if services.contains(.matrix) { saetze.append("Matrix-Chats gelten nur hier als gelesen.") }
        // Every other service gets a public receipt too (`ReadReceiptRule`), so it needs its own sentence rather
        // than staying unmentioned.
        let weitere = services.filter { ![.whatsapp, .signal, .messenger, .instagram, .telegram, .slack, .matrix].contains($0) }
        if !weitere.isEmpty {
            saetze.append("In \(liste(weitere.map(\.displayName))) sehen Kontakte den Lesestatus.")
        }
        return saetze.joined(separator: " ")
    }

    private func liste(_ namen: [String]) -> String {
        guard namen.count > 1 else { return namen.first ?? "" }
        return namen.dropLast().joined(separator: ", ") + " und " + (namen.last ?? "")
    }

    private func uhrzeit(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = Calendar.current.isDateInTomorrow(date) ? "'morgen' HH:mm" : "HH:mm"
        return formatter.string(from: date)
    }

    private var replyForm: GlitchForm { GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv, rundung: 6) }

    /// Link-like action. The system's `.link` style would bring back the Mac's accent color.
    private func aktion(_ titel: String, gesperrt: Bool = false, _ handlung: @escaping () -> Void) -> some View {
        Button(action: handlung) { Text(titel).foregroundStyle(gesperrt ? Theme.textSecondary : Theme.cyan) }
            .buttonStyle(GlitchDruckStil())
            .disabled(gesperrt)
    }

    private var kannSenden: Bool { !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send(_ roomID: String) {
        guard kannSenden else { return }
        let text = reply
        reply = ""
        replyRoom = nil
        Task { await model.inbox.send(text, toRoom: roomID) }
    }

    private func alleGelesen() {
        Task {
            let result = await model.inbox.markEveryBadgeRead()
            if result.failed > 0 {
                ergebnisFehler = true
                ergebnis = "\(result.read) als gelesen markiert, \(result.failed) nicht: Der Server hat die Bestätigung nicht angenommen."
            } else {
                ergebnisFehler = false
                ergebnis = result.read == 1 ? "1 Chat als gelesen markiert." : "\(result.read) Chats als gelesen markiert."
            }
        }
    }

    private func pausiere(_ until: Date) {
        model.inbox.pauseNotifications(until: until)
        ergebnis = nil
    }

    private func open(_ roomID: String?) {
        NSApp.activate(ignoringOtherApps: true)
        model.selectedIMChatID = nil
        openWindow(id: "main")
        if let roomID { model.select(.inbox); model.inbox.selectRoom(id: roomID) }
    }

    /// "Ungelesen öffnen": the full inbox, no service or native chat narrowing the list.
    private func openUnread() {
        NSApp.activate(ignoringOtherApps: true)
        model.selectedIMChatID = nil
        openWindow(id: "main")
        model.select(.inbox)
        model.inbox.networkFilter = []
        model.inbox.imOnly = false
        model.inbox.search = ""
        model.inbox.filter = .unread
    }

    /// Arrows move the highlight, Return opens it, ⇧⌘R starts the batch. Only while this window is open.
    private var tastatur: some View {
        Group {
            Button("") { bewege(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                .accessibilityIdentifier("menubar.key.up")
            Button("") { bewege(1) }.keyboardShortcut(.downArrow, modifiers: [])
                .accessibilityIdentifier("menubar.key.down")
            if replyRoom == nil {
                Button("") { if let room = ausgewaehlt { open(room.id) } }.keyboardShortcut(.return, modifiers: [])
                    .accessibilityIdentifier("menubar.key.open")
            }
            Button("") { alleGelesenBestaetigen = sammelAnzahl > 0 }.keyboardShortcut("r", modifiers: [.command, .shift])
                .accessibilityIdentifier("menubar.key.allRead")
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func bewege(_ richtung: Int) {
        guard !chats.isEmpty else { return }
        let current = ausgewaehlt.flatMap { room in chats.firstIndex { $0.id == room.id } } ?? 0
        let next = min(max(current + richtung, 0), chats.count - 1)
        auswahl = chats[next].id
    }
}

/// The menu bar's quick filter. "Alle" matches every chat, like the inbox chip. Raw values stay lowercase, so the
/// remembered value does not change when a label does.
enum MenueFilter: String, CaseIterable {
    case alle, direkt, gruppen

    var titel: String {
        switch self {
        case .alle: "Alle"
        case .direkt: "Direkt"
        case .gruppen: "Gruppen"
        }
    }

    func matches(_ room: RoomSummary) -> Bool {
        switch self {
        case .alle: true
        case .direkt: room.isDirect
        case .gruppen: room.isGroup
        }
    }
}

/// Menu bar icon: glitch logo with the unread count.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        // The stored copy: reading `totalUnread` here would set the status item anew on every room update.
        let count = model.menuBarUnread
        Image(systemName: count > 0 ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.bubble.right")
        if count > 0 { Text("\(count)") }
    }
}
