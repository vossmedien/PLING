import AppKit
import MNCore
import MNMatrix
import SwiftUI

/// Read-only view of Apple's Messages (iMessage/SMS) in the same layout as the other services:
/// chat list on the left, conversation on the right, no composer.
///
/// The database is only read locally; nothing is sent and no message is marked as read.
struct NativeMessagesView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var filter: NativeMessagesFilter = .all
    @FocusState private var queryFocused: Bool
    @GlitchFensterAktiv private var fensterAktiv

    private var store: NativeMessagesModel { app.nativeMessages }

    private var filteredChats: [IMChat] {
        var chats = store.chats
        if filter == .groups { chats = chats.filter(\.isGroup) }
        let term = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !term.isEmpty else { return chats }
        // `searchText` is precomputed per chat, so typing does not lowercase every row.
        return chats.filter { $0.searchText.contains(term) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 380)
            Rectangle().fill(Theme.line).frame(width: 1).frame(maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
            detail
        }
        .background(Theme.bgBase)
        .task { if store.chats.isEmpty { await store.loadChats() } }
        .onChange(of: store.selected) { _, id in
            if id != nil { GlitchSystem.shared.chatGewechselt(fensterLebendig: fensterAktiv) }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "message.fill").font(.system(size: 15)).foregroundStyle(Theme.lime)
                GlitchTitel("Nachrichten").font(.system(size: 24, weight: .bold, design: .monospaced))
                Spacer()
                Button { Task { await store.loadChats() } } label: { Image(systemName: "arrow.clockwise").font(.system(size: 13)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                    .help("Neu laden")
                    .accessibilityIdentifier("messages.reload")
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)

            GlitchBruchlinie(samen: 78, teile: 16).padding(.bottom, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                TextField("Suchen", text: $query).textFieldStyle(.plain)
                    .focused($queryFocused)
                    .glitchEingabefeld(fokus: queryFocused, text: query)
                    .accessibilityIdentifier("messages.search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary) }
                        .buttonStyle(.plain)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 30)
            .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgBase))
            .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(queryFocused ? Theme.cyan : Theme.line))
            .padding(.horizontal, 12).padding(.bottom, 8)

            HStack(spacing: 6) {
                ForEach(NativeMessagesFilter.allCases, id: \.self) { option in
                    Button { filter = option } label: { Text(option.rawValue) }
                        .buttonStyle(ChipStyle(isOn: filter == option))
                        .accessibilityIdentifier("messages.filter.\(option.rawValue)")
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.bottom, 8)

            if let error = store.error {
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield").font(.title2).foregroundStyle(Theme.textSecondary)
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                    Button("Datenschutz-Einstellungen öffnen") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Nachrichten öffnen") { NativeMessagesModel.openMessagesApp() }
                }
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredChats) { chat in
                            Button { queryFocused = false; store.selected = chat.id } label: {
                                IMChatRow(chat: chat, isSelected: chat.id == store.selected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("imchat.\(chat.id)")
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
            }
        }
        .background(Theme.bgSurface)
    }

    @ViewBuilder private var detail: some View {
        if let selected = store.selected {
            NativeConversationDetail(chatID: selected).id("im-\(selected)")
        } else {
            ContentUnavailableView("Unterhaltung wählen", systemImage: "message",
                                   description: Text("Nachrichten werden nur gelesen, nie verändert."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension NativeMessagesModel {
    static func openMessagesApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct IMChatRow: View {
    let chat: IMChat
    let isSelected: Bool
    @State private var hovered = false

    /// `textSecondary` does not reach 4.5:1 on the selected row.
    private var meta: Color { isSelected ? Theme.metaOwn : Theme.textSecondary }

    var body: some View {
        HStack(spacing: 10) {
            IMAvatar(name: chat.name, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Theme.lime)
                        .frame(width: 16, height: 16)
                        .overlay(Image(systemName: "message.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.onAccent))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.bgSurface, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    GlitchText(chat.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer(minLength: 4)
                    if let last = chat.last {
                        Text(last.inboxLabel).font(.system(size: 12, design: .monospaced)).foregroundStyle(meta)
                    }
                }
                Text(chat.preview).font(.system(size: 12.5)).foregroundStyle(meta).lineLimit(1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(GlitchZeilenHintergrund(id: "im-\(chat.id)", aktiv: isSelected || hovered,
                                            fuellung: isSelected ? Theme.bubbleOwn : hovered ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityLabel("\(chat.name), \(chat.preview)")
    }
}

struct IMAvatar: View {
    let name: String
    let size: CGFloat

    var body: some View { Avatar(name: name, seed: name, size: size) }
}

struct IMMessageBubble: View {
    let message: IMMessage
    let chatName: String

    /// Attachments arrive as a bare U+FFFC object placeholder (or empty text): show what it is
    /// instead of an empty green bubble.
    private var displayText: String {
        let visible = message.text
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard visible.isEmpty else { return message.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return message.attachmentCount > 1 ? "📎 \(message.attachmentCount) Anhänge" : "📎 Anhang"
    }

    var body: some View {
        HStack {
            if message.fromMe { Spacer(minLength: 80) }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 2) {
                if !message.fromMe {
                    Text(chatName).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                        .glitchTextGrund()
                        .padding(.leading, 2)
                }
                Text(displayText)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(GlitchBlasenHintergrund(id: "im-\(message.id)", eigen: message.fromMe))
                Text(message.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    .glitchTextGrund()
                    .padding(.horizontal, 2)
            }
            if !message.fromMe { Spacer(minLength: 80) }
        }
        .frame(maxWidth: .infinity, alignment: message.fromMe ? .trailing : .leading)
    }
}


/// Same filter row as the Matrix inbox; Apple Messages only exposes all chats and groups.
enum NativeMessagesFilter: String, CaseIterable {
    case all = "Alle"
    case groups = "Gruppen"
}

/// iMessage conversation rendered in the same frame as a Matrix chat (header, timeline, bubbles).
struct NativeConversationDetail: View {
    @Environment(AppModel.self) private var app
    let chatID: Int64
    /// The same rule as every other chat (`ChatEnde`): follow while the end is in sight, count what arrives while
    /// it is not. The chat opens at its end. A sentinel that only reported its own appearance could not tell a
    /// reader a few rows up from one at the end.
    @State private var ende: ChatEnde = {
        var ende = ChatEnde()
        ende.ansEnde()
        return ende
    }()
    @State private var inhaltUnten: CGFloat = 0
    @State private var knopfSichtbar = false
    @State private var nutzerRollt = false
    @State private var sprung = 0

    private var store: NativeMessagesModel { app.nativeMessages }
    private var chat: IMChat? { store.chat(id: chatID) }

    /// Stays empty until this chat's messages are loaded: the previous chat's rows never show here.
    private var rows: [IMTimelineRow] { store.loadedChat == chatID ? store.timelineRows : [] }

    /// Messages that arrived after `marke`; own messages are not news of others.
    private func neueNachrichten(ab marke: String?) -> Int {
        guard let marke, let start = rows.firstIndex(where: { $0.id == marke }) else { return 0 }
        return rows[(start + 1)...].reduce(0) { count, row in
            if case .message(let message) = row.kind, !message.fromMe { return count + 1 }
            return count
        }
    }

    /// Back to the end and following again, the same route `ChatAmEndeHalten` takes when a chat opens there.
    private func springeAnsEnde() {
        nutzerRollt = false
        ende.ansEnde()
        sprung += 1
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
              ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(rows) { row in
                        switch row.kind {
                        case .day(let label):
                            dayLabel(label)
                        case .message(let message):
                            IMMessageBubble(message: message, chatName: chat?.name ?? "")
                        }
                    }
                    Color.clear.frame(height: 1).id("im-bottom")
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .verlaufUnten()
              }
              // Opens and grows at its end; a short chat stands at the bottom by layout (`verlaufUnten`), never through
              // an alignment anchor.
              .defaultScrollAnchor(.bottom, for: .initialOffset)
              .defaultScrollAnchor(.bottom, for: .sizeChanges)
              .onScrollGeometryChange(for: ChatFolgen.Lage.self) { ChatFolgen.Lage($0) } action: { _, lage in
                  inhaltUnten = lage.unten
                  // New rows grow the content below a following chat; a reader who moved away is never pulled back.
                  if ende.lage(lage, neueste: rows.last?.id) { proxy.scrollTo("im-bottom", anchor: .bottom) }
              }
              .glitchScrollwaechter()
              .background { ChatZeitleisteGrund() }
              .modifier(ChatAmEndeHalten(aktiv: true, zeilen: rows.count, proxy: proxy, ziel: "im-bottom",
                                         sprung: sprung,
                                         amEnde: .constant(ChatSichtbarkeit.neuesteSichtbar(unten: inhaltUnten)),
                                         nutzerRollt: $nutzerRollt))
              .overlay(alignment: .bottom) {
                  if knopfSichtbar {
                      SprungZurNeuesten(neue: ende.neue { neueNachrichten(ab: $0) }) { springeAnsEnde() }
                          .padding(.bottom, 10)
                          .shadow(radius: 6)
                          .transition(.opacity)
                  }
              }
              .task(id: ende.knopfZeigen(unten: inhaltUnten, nutzerRollt: nutzerRollt)) {
                  // Same timing as the other chats: a short nudge up or a growing row must not flash the button.
                  let zeigen = ende.knopfZeigen(unten: inhaltUnten, nutzerRollt: nutzerRollt)
                  if zeigen {
                      try? await Task.sleep(for: ChatSichtbarkeit.knopfVerzoegerung)
                      if Task.isCancelled { return }
                  }
                  withAnimation(.easeOut(duration: 0.18)) { knopfSichtbar = zeigen }
              }
            }
            footer
        }
        .background(Theme.bgBase)
        .task { await store.loadMessages(for: chatID) }
    }

    private func dayLabel(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Theme.bgSurface))
            .frame(maxWidth: .infinity).padding(.vertical, 8)
    }

    private var header: some View {
        HStack(spacing: 10) {
            IMAvatar(name: chat?.name ?? "?", size: 34)
            VStack(alignment: .leading, spacing: 1) {
                GlitchTitel(chat?.name ?? "Nachrichten").font(.system(size: 18, weight: .bold, design: .monospaced)).lineLimit(1)
                Text("Apple Nachrichten · Nur Ansicht").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button { NativeMessagesModel.openMessagesApp() } label: {
                Label("In Nachrichten antworten", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(PillButtonStyle())
            // The tile mass runs behind the button; this plate keeps its label readable on it.
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgSurface))
        }
        .padding(.horizontal, 16).frame(height: 62)
        .background { ZStack { Theme.bgSurface; GlitchScanlines(); GlitchKopfKacheln(freiLinks: 320) } }
        .clipped()
        .overlay(alignment: .bottom) { GlitchBruchlinie(samen: 405, teile: 22) }
    }

    private var footer: some View {
        HStack {
            Text("Nur Ansicht – Antworten in Nachrichten.app").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.bgSurface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// One row of the iMessage timeline: a day separator or a message.
///
/// A flat list (instead of `ForEach` inside `ForEach`) keeps ids unique and lets the scroll
/// position reach the newest row in a lazy stack.
nonisolated struct IMTimelineRow: Identifiable, Sendable {
    enum Kind: Sendable {
        case day(String)
        case message(IMMessage)
    }

    let id: String
    let kind: Kind

    /// Day sections for the timeline; long conversations make this too slow for the main thread.
    static func rows(for messages: [IMMessage]) -> [IMTimelineRow] {
        let grouped = Dictionary(grouping: messages) { Calendar.current.startOfDay(for: $0.date) }
        var result: [IMTimelineRow] = []
        result.reserveCapacity(messages.count + grouped.count)
        for day in grouped.keys.sorted() {
            let label = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            result.append(IMTimelineRow(id: "day-\(day.timeIntervalSince1970)", kind: .day(label)))
            for message in grouped[day]!.sorted(by: { $0.date < $1.date }) {
                result.append(IMTimelineRow(id: "msg-\(message.id)", kind: .message(message)))
            }
        }
        return result
    }
}

