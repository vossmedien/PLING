import MNCore
import MNMatrix
import SwiftUI

/// "Neue Nachricht" on the iPhone: service, contact autocomplete, existing or new chat.
struct PhoneNewMessageSheet: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    @State private var neu: NewMessageModel?
    @FocusState private var suchfeld: Bool
    /// Hands the room back to the list, which pushes it on its navigation path.
    let onOpen: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let neu {
                    content(neu)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Theme.bgBase)
            .navigationTitle("Neue Nachricht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    if let neu, neu.services.count > 1 {
                        Menu {
                            ForEach(neu.services) { dienst in
                                Button {
                                    Task { await neu.select(dienst) }
                                } label: {
                                    if dienst == neu.service { Label(dienst.title, systemImage: "checkmark") }
                                    else { Text(dienst.title) }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(neu.service?.title ?? "Dienst")
                                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                            }
                            .font(.system(size: 16, weight: .semibold))
                        }
                        .accessibilityIdentifier("newmessage.service")
                    }
                }
            }
        }
        .task {
            guard neu == nil else { return }
            let modell = NewMessageModel(inbox: inbox)
            neu = modell
            await modell.begin()
            suchfeld = true
        }
    }

    @ViewBuilder
    private func content(_ neu: NewMessageModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                TextField("Name oder Kontakt", text: Binding(get: { neu.query }, set: { neu.query = $0 }))
                    .textFieldStyle(.plain)
                    .focused($suchfeld)
                    .glitchEingabefeld(fokus: suchfeld, text: neu.query)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("newmessage.search")
                    .onSubmit { Task { await oeffneErsten(neu) } }
                if !neu.query.isEmpty {
                    Button { neu.query = ""; Task { await neu.search() } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Suche leeren")
                }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 12).frame(height: 38)
            .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgSurface))
            .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(suchfeld ? Theme.cyan : Theme.line))
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
            .task(id: neu.query) {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                await neu.search()
            }

            if let fehler = neu.errorMessage {
                Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 6)
                    .accessibilityIdentifier("newmessage.error")
            }

            List {
                if neu.results.isEmpty {
                    Text(neu.emptyText).font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("newmessage.empty")
                } else {
                    ForEach(neu.results) { kontakt in
                        Button { Task { await oeffne(kontakt, neu) } } label: {
                            PhoneNewMessageRow(kontakt: kontakt, dienst: neu.service)
                        }
                        .disabled(neu.opening)
                        .listRowBackground(Theme.bgSurface)
                        .accessibilityIdentifier("newmessage.row.\(kontakt.name)")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if neu.opening {
                    ProgressView("Chat wird geöffnet …")
                        .padding(14).background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func oeffneErsten(_ neu: NewMessageModel) async {
        guard let erster = neu.results.first else { return }
        await oeffne(erster, neu)
    }

    private func oeffne(_ kontakt: NewMessageContact, _ neu: NewMessageModel) async {
        guard let room = await neu.open(kontakt) else { return }
        inbox.imOnly = false
        dismiss()
        onOpen(room)
    }
}

private struct PhoneNewMessageRow: View {
    let kontakt: NewMessageContact
    let dienst: NewMessageService?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.bgElevated)
                Text(String(kontakt.name.prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.textSecondary)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(kontakt.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let dienst {
                    Text(kontakt.isExistingChat ? "Bestehender Chat · \(dienst.title)" : dienst.title)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: kontakt.isExistingChat ? "bubble.left" : "arrow.up.right")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}
