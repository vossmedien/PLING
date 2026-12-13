import MNCore
import MNMatrix
import SwiftUI

/// ⇧⌘F: full-text search over all bridged chats with filters, grouped results and jump-to-message.
struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var network: Network?
    @State private var roomID: String?
    @State private var sender = ""
    @State private var period: Period = .all
    @State private var results: [SearchHit] = []
    @State private var searching = false
    @State private var elapsed: Int?
    @State private var selection = 0
    @FocusState private var focused: Bool
    @FocusState private var senderFocused: Bool

    enum Period: String, CaseIterable {
        case all = "Jederzeit", week = "Letzte 7 Tage", month = "Letzte 30 Tage", year = "Letztes Jahr"
        var since: Date? {
            switch self {
            case .all: nil
            case .week: Date().addingTimeInterval(-7 * 86400)
            case .month: Date().addingTimeInterval(-30 * 86400)
            case .year: Date().addingTimeInterval(-365 * 86400)
            }
        }
    }

    private var networks: [Network] { Array(Set(model.inbox.rooms.map(\.network))).sorted { $0.displayName < $1.displayName } }
    private var roomsForFilter: [RoomSummary] {
        model.inbox.rooms.filter { network == nil || $0.network == network }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
    private var grouped: [(room: String, hits: [SearchHit])] {
        var order: [String] = []
        var map: [String: [SearchHit]] = [:]
        for hit in results {
            if map[hit.roomID] == nil { order.append(hit.roomID) }
            map[hit.roomID, default: []].append(hit)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.cyan)
                TextField("In allen Chats suchen …", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 18)).focused($focused)
                    .glitchEingabefeld(fokus: focused, text: query)
                    .accessibilityIdentifier("search.field")
                    .onSubmit { open(selection) }
                    .onKeyPress(.downArrow) { selection = min(selection + 1, max(results.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                    .onExitCommand { dismiss() }
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(16)

            HStack(spacing: 8) {
                Picker("Dienst", selection: $network) {
                    Text("Alle Dienste").tag(Network?.none)
                    ForEach(networks, id: \.self) { Text($0.displayName).tag(Network?.some($0)) }
                }
                .frame(width: 150)
                Picker("Chat", selection: $roomID) {
                    Text("Alle Chats").tag(String?.none)
                    ForEach(roomsForFilter) { Text($0.name).tag(String?.some($0.id)) }
                }
                .frame(width: 200)
                Picker("Zeitraum", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 150)
                TextField("Von (Person)", text: $sender).textFieldStyle(.roundedBorder).frame(width: 130)
                    .focused($senderFocused)
                    .glitchEingabefeld(fokus: senderFocused, text: sender)
            }
            .labelsHidden()
            .padding(.horizontal, 16).padding(.bottom, 10)
            GlitchBruchlinie(samen: 91, teile: 18)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if results.isEmpty {
                            Text(query.count < 2 ? "Mindestens zwei Zeichen eingeben." : (searching ? "Suche …" : "Keine Treffer."))
                                .foregroundStyle(Theme.textSecondary).padding(16)
                        }
                        ForEach(grouped, id: \.room) { group in
                            HStack {
                                Text(model.inbox.roomName(for: group.room)).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.textPrimary)
                                Text("\(group.hits.count)").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.horizontal, 16).padding(.top, 10)
                            ForEach(group.hits) { hit in
                                let index = results.firstIndex(of: hit) ?? 0
                                SearchResultRow(hit: hit, query: query, isSelected: index == selection)
                                    .id(hit.id)
                                    .onTapGesture { open(index) }
                                    .accessibilityIdentifier("search.hit.\(index)")
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: selection) { if results.indices.contains(selection) { proxy.scrollTo(results[selection].id) } }
            }
            .frame(height: 420)

            HStack {
                if let elapsed { Text("\(results.count) Treffer · \(elapsed) ms") }
                Spacer()
                Text("↑↓ auswählen · ↩ zur Nachricht springen · esc schließen")
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 16).padding(.vertical, 8)
            .background(Theme.bgRail)
        }
        .frame(width: 720)
        .background(Theme.bgElevated)
        .onAppear { focused = true }
        .task(id: "\(query)|\(network?.rawValue ?? "")|\(roomID ?? "")|\(sender)|\(period.rawValue)") { await run() }
    }

    private func run() async {
        let term = query
        guard term.trimmingCharacters(in: .whitespaces).count >= 2 else { results = []; elapsed = nil; return }
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        searching = true
        let start = ContinuousClock.now
        let found = await model.inbox.searchMessages(term, networks: network.map { [$0] }, roomIDs: roomID.map { [$0] },
                                                     sender: sender, since: period.since, limit: 80)
        guard !Task.isCancelled else { return }
        let d = (ContinuousClock.now - start).components
        elapsed = Int(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000)
        results = found
        selection = 0
        searching = false
    }

    private func open(_ index: Int) {
        guard results.indices.contains(index) else { return }
        let hit = results[index]
        dismiss()
        model.select(.inbox)
        model.inbox.selectRoom(id: hit.roomID, focusEventID: hit.id)
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit
    let query: String
    let isSelected: Bool
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(hit.senderName)
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.cyan)
                Spacer()
                Text(hit.timestamp.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            Text(highlight).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(3)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(GlitchZeilenHintergrund(id: hit.id, aktiv: isSelected, fuellung: isSelected ? Theme.selection : (hovered ? Theme.hover : .clear)))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var highlight: AttributedString {
        var text = AttributedString(hit.body)
        for word in query.split(separator: " ").map(String.init) where word.count >= 2 {
            var searchRange = text.startIndex..<text.endIndex
            while let r = text[searchRange].range(of: word, options: .caseInsensitive) {
                text[r].foregroundColor = Theme.textPrimary
                text[r].backgroundColor = Theme.cyan.opacity(0.25)
                searchRange = r.upperBound..<text.endIndex
            }
        }
        return text
    }
}

/// One person across networks: their chats side by side.
struct PersonSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let person: Person

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Avatar(name: person.name, seed: person.key, size: 48)
                VStack(alignment: .leading) {
                    Text(person.name).font(.system(size: 20, weight: .bold))
                    Text(person.networks.map(\.displayName).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }
            ForEach(person.rooms) { room in
                Button {
                    dismiss()
                    model.select(.inbox)
                    model.inbox.selectRoom(id: room.id)
                } label: {
                    ChatRow(room: room, isSelected: false)
                }
                .buttonStyle(.plain)
            }
            HStack { Spacer(); Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(22)
        .frame(width: 440)
        .background(Theme.bgBase)
    }
}
