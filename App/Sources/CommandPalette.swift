import MNCore
import MNMatrix
import SwiftUI

/// ⌘K: jump to any chat, web account or person, run actions, or find messages – keyboard only.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection = 0
    @State private var hits: [SearchHit] = []
    @FocusState private var focused: Bool
    /// A service the palette asks about before it disconnects it.
    @State private var trennen: Network?

    struct Item: Identifiable {
        let id: String
        let section: String
        let title: String
        let subtitle: String
        let symbol: String
        let tint: Color
        /// Stays open to show its own confirmation instead of running at once.
        var keepsOpen = false
        let run: @MainActor () -> Void
    }

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ s: String) -> Bool { q.isEmpty || s.lowercased().contains(q) || Fuzzy.matches(q, in: s.lowercased()) }
        var result: [Item] = []
        let jetzt = Date()
        let rooms = model.inbox.rooms.filter { matches($0.name) }
            .sorted { ($0.unread > 0 ? 1 : 0, $0.anzeigezeit(jetzt: jetzt) ?? .distantPast)
                > ($1.unread > 0 ? 1 : 0, $1.anzeigezeit(jetzt: jetzt) ?? .distantPast) }
        for room in rooms.prefix(q.isEmpty ? 6 : 8) {
            result.append(Item(id: "room-\(room.id)", section: "Chats", title: room.displayName,
                               subtitle: room.network.displayName + (room.unread > 0 ? " · \(room.unread) ungelesen" : ""),
                               symbol: ServiceCatalog.service(id: room.network.serviceID)?.symbol ?? "bubble.left",
                               tint: Color(hexString: ServiceCatalog.service(id: room.network.serviceID)?.tintHex ?? "6B7280")) {
                model.select(.inbox)
                model.inbox.selectRoom(id: room.id)
            })
        }
        for person in model.inbox.people.filter({ $0.rooms.count > 1 && matches($0.name) }).prefix(4) {
            result.append(Item(id: "person-\(person.key)", section: "Personen", title: person.name,
                               subtitle: person.networks.map(\.displayName).joined(separator: " · "),
                               symbol: "person.crop.circle", tint: Theme.cyan) {
                model.showingPerson = person
            })
        }
        for account in model.accounts where matches(account.displayName) {
            result.append(Item(id: "acc-\(account.id)", section: "Web-Konten", title: account.displayName,
                               subtitle: account.service?.name ?? "Web", symbol: account.service?.symbol ?? "globe",
                               tint: Color(hexString: account.service?.tintHex ?? "6B7280")) {
                model.select(.account(account.id))
            })
        }
        let actions: [(String, String, Bool, @MainActor () -> Void)] = [
            ("Suche öffnen", "magnifyingglass", false, { model.showingSearch = true }),
            ("Alle als gelesen markieren", "checkmark.circle", false, { Task { await model.inbox.markAllRead() } }),
            ("Erwähnungen anzeigen", "at", false, { model.select(.inbox); model.inbox.filter = .mentions }),
            ("Archiv anzeigen", "archivebox", false, { model.select(.inbox); model.inbox.filter = .archived }),
            ("Dienst verbinden", "plus.bubble", false, { model.showingConnectService = true }),
            ("Konto hinzufügen", "plus.square", false, { model.showingAddAccount = true }),
            ("Profil: Alle Dienste", "circle.grid.2x2", false, { model.inbox.preferences.activeProfileID = nil }),
        ]
        var allActions = actions
        for network in model.inbox.connectedNetworks {
            allActions.append(("Dienst trennen: \(network.displayName)", "minus.circle", true, { trennen = network }))
        }
        for profile in model.inbox.preferences.profiles {
            let id = profile.id
            allActions.append(("Profil: \(profile.name)", "line.3.horizontal.decrease.circle", false,
                               { model.inbox.preferences.activeProfileID = id }))
        }
        for (title, symbol, keepsOpen, run) in allActions where matches(title) {
            result.append(Item(id: "act-\(title)", section: "Aktionen", title: title, subtitle: "", symbol: symbol,
                               tint: Theme.textSecondary, keepsOpen: keepsOpen, run: run))
        }
        for hit in hits.prefix(6) {
            result.append(Item(id: "hit-\(hit.id)", section: "Nachrichten", title: hit.body.replacingOccurrences(of: "\n", with: " "),
                               subtitle: model.inbox.roomName(for: hit.roomID) + " · " + hit.timestamp.inboxLabel,
                               symbol: "text.bubble", tint: Theme.textSecondary) {
                model.select(.inbox)
                model.inbox.selectRoom(id: hit.roomID, focusEventID: hit.id)
            })
        }
        return result
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "command").foregroundStyle(Theme.cyan)
                TextField("Chat, Person, Konto, Aktion oder Nachricht …", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                    .accessibilityIdentifier("palette.field")
                    .onSubmit { run(list) }
                    .onKeyPress(.downArrow) { selection = min(selection + 1, max(list.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                    .onExitCommand { dismiss() }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            if index == 0 || list[index - 1].section != item.section {
                                Text(item.section.uppercased()).font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Theme.textSecondary).padding(.horizontal, 14).padding(.top, 8)
                            }
                            PaletteRow(item: item, isSelected: index == selection)
                                .id(item.id)
                                .onTapGesture { selection = index; run(list) }
                        }
                        if list.isEmpty {
                            Text("Nichts gefunden.").foregroundStyle(Theme.textSecondary).padding(16)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: selection) { if list.indices.contains(selection) { proxy.scrollTo(list[selection].id) } }
            }
            .frame(height: 380)
            HStack(spacing: 14) {
                Label("auswählen", systemImage: "arrow.up.arrow.down")
                Label("öffnen", systemImage: "return")
                Label("schließen", systemImage: "escape")
                Spacer()
            }
            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.bgRail)
        }
        .frame(width: 620)
        .background(Theme.bgElevated)
        .onAppear { focused = true }
        .onChange(of: query) { selection = 0 }
        .confirmationDialog(trennenTitel, isPresented: trennenBinding, titleVisibility: .visible) {
            Button("Abmelden", role: .destructive) {
                guard let network = trennen else { return }
                trennen = nil
                dismiss()
                Task { await model.inbox.disconnect(network) }
            }
            Button("Abbrechen", role: .cancel) { trennen = nil }
        } message: {
            Text("Die Chats von \(trennen?.displayName ?? "diesem Dienst") verschwinden aus dem Posteingang. Die Anmeldung bei der Bridge wird beendet; nach einer erneuten Anmeldung desselben Kontos kommen sie zurück.")
        }
        .task(id: query) {
            let term = query
            guard term.count >= 3 else { hits = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            hits = await model.inbox.searchMessages(term, limit: 10)
        }
    }

    private var trennenTitel: String {
        guard let trennen else { return "Dienst trennen?" }
        return "„\(trennen.displayName)“ trennen?"
    }

    private var trennenBinding: Binding<Bool> {
        Binding(get: { trennen != nil }, set: { if !$0 { trennen = nil } })
    }

    private func run(_ list: [Item]) {
        guard list.indices.contains(selection) else { return }
        let item = list[selection]
        if !item.keepsOpen { dismiss() }
        item.run()
    }
}

private struct PaletteRow: View {
    let item: CommandPalette.Item
    let isSelected: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7).fill(item.tint.opacity(0.9)).frame(width: 26, height: 26)
                .overlay(Image(systemName: item.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            if isSelected { Image(systemName: "return").font(.system(size: 11)).foregroundStyle(Theme.textSecondary) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Theme.selection : (hovered ? Theme.hover : .clear)))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

/// Subsequence match ("sxj" matches "sixt-jobs") for quick typing.
enum Fuzzy {
    static func matches(_ query: String, in text: String) -> Bool {
        guard query.count >= 2 else { return false }
        var it = text.makeIterator()
        for ch in query where ch != " " {
            var found = false
            while let c = it.next() { if c == ch { found = true; break } }
            if !found { return false }
        }
        return true
    }
}
