import MNCore
import MNMatrix
import SwiftUI

/// "Neue Nachricht": pick a service, find a person by typing, open the existing chat or create the direct one.
struct NewMessageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var neu: NewMessageModel?
    @FocusState private var suchfeld: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.cyan)
                Text("Neue Nachricht").font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("Schließen").keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)

            if let neu {
                content(neu)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 520, height: 560)
        .background(Theme.bgBase)
        .task {
            guard neu == nil else { return }
            let modell = NewMessageModel(inbox: model.inbox)
            neu = modell
            await modell.begin()
            if let suche = ProcessInfo.processInfo.environment["MN_DEBUG_NEWMESSAGE_QUERY"] {
                modell.query = suche
                await modell.search()
            }
            suchfeld = true
        }
        .onChange(of: neu?.errorMessage) { _, _ in }
    }

    @ViewBuilder
    private func content(_ neu: NewMessageModel) -> some View {
        // The service row is a picker, not a second list: one tap changes the service, the search stays.
        if neu.services.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(neu.services) { dienst in
                        Button { Task { await neu.select(dienst) } } label: {
                            HStack(spacing: 6) {
                                ServiceTile(service: ServiceCatalog.service(id: dienst.network.serviceID), size: 18)
                                Text(dienst.title).font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9).frame(height: 30)
                            .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv)
                                .fill(dienst == neu.service ? Theme.selection : Theme.bgBase))
                            .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv)
                                .stroke(dienst == neu.service ? Theme.cyan : Theme.line))
                            .foregroundStyle(dienst == neu.service ? Theme.textPrimary : Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("newmessage.service.\(dienst.network.rawValue)")
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 10)
        }

        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
            TextField("Name oder Kontakt", text: Binding(
                get: { neu.query },
                set: { neu.query = $0 }
            ))
            .textFieldStyle(.plain)
            .focused($suchfeld)
            .glitchEingabefeld(fokus: suchfeld, text: neu.query)
            .accessibilityIdentifier("newmessage.search")
            .onSubmit { Task { await oeffneErsten(neu) } }
            if !neu.query.isEmpty {
                Button { neu.query = ""; Task { await neu.search() } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain).accessibilityLabel("Suche leeren")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 32)
        .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgSurface))
        .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(suchfeld ? Theme.cyan : Theme.line))
        .padding(.horizontal, 20)
        .task(id: neu.query) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await neu.search()
        }

        if let fehler = neu.errorMessage {
            Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error)
                .padding(.horizontal, 20).padding(.top, 8)
                .accessibilityIdentifier("newmessage.error")
        }

        ScrollView {
            LazyVStack(spacing: 2) {
                if neu.results.isEmpty {
                    Text(neu.emptyText).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center).padding(24)
                        .accessibilityIdentifier("newmessage.empty")
                } else {
                    ForEach(neu.results) { kontakt in
                        Button { Task { await oeffne(kontakt, neu) } } label: {
                            NewMessageRow(kontakt: kontakt, dienst: neu.service)
                        }
                        .buttonStyle(.plain)
                        .disabled(neu.opening)
                        .accessibilityIdentifier("newmessage.row.\(kontakt.name)")
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
        }
        if neu.opening {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Chat wird geöffnet …").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
        } else {
            Text("Bestehende Chats stehen zuerst. Enter öffnet den ersten Treffer.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 20).padding(.bottom, 12)
        }
    }

    private func oeffneErsten(_ neu: NewMessageModel) async {
        guard let erster = neu.results.first else { return }
        await oeffne(erster, neu)
    }

    private func oeffne(_ kontakt: NewMessageContact, _ neu: NewMessageModel) async {
        guard let room = await neu.open(kontakt) else { return }
        model.selectedIMChatID = nil
        model.showingAssistant = false
        model.inbox.imOnly = false
        model.inbox.selectRoom(id: room)
        dismiss()
    }
}

private struct NewMessageRow: View {
    let kontakt: NewMessageContact
    let dienst: NewMessageService?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.bgElevated)
                Text(String(kontakt.name.prefix(1)).uppercased())
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.textSecondary)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(kontakt.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let dienst {
                    Text(kontakt.isExistingChat ? "Bestehender Chat · \(dienst.title)" : dienst.title)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: kontakt.isExistingChat ? "bubble.left" : "arrow.up.right")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgSurface))
        .contentShape(Rectangle())
    }
}
