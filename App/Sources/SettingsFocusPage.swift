import MNMatrix
import SwiftUI

/// Fokus-Profile: aktives Profil wählen, Profile anlegen, umbenennen, Dienste zuweisen und löschen.
struct FocusSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var pendingDeletion: FocusProfile?
    @FocusState private var focusedProfileID: String?

    /// Dienste, die ein Profil filtern kann. Matrix selbst bleibt immer sichtbar.
    private static let offeredNetworks = Network.allCases.filter { $0 != .matrix }

    private var preferences: InboxPreferences { model.inbox.preferences }

    private var visibleProfiles: [FocusProfile] { preferences.profiles }

    var body: some View {
        Form {
            Section {
                Picker("Aktives Profil", selection: activeSelection) {
                    Text("Alle Dienste").tag("")
                    ForEach(visibleProfiles) { profile in
                        Text(profile.name.isEmpty ? "Unbenannt" : profile.name).tag(profile.id)
                    }
                }
                LabeledContent("Sichtbare Dienste", value: activeNetworkSummary)
            } header: {
                Text("Aktives Profil")
            } footer: {
                footnote("Der Posteingang zeigt nur Chats der Dienste des aktiven Profils. „Alle Dienste“ hebt den Filter auf.")
            }

            Section {
                if visibleProfiles.isEmpty {
                    Text("Noch kein Profil. Lege eines an und wähle die Dienste, die es zeigen soll.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(visibleProfiles) { profile in
                    profileRow(profile)
                }
                Button {
                    addProfile()
                } label: {
                    Label("Profil hinzufügen", systemImage: "plus")
                }
                .accessibilityIdentifier("settings.focus.addProfile")
            } header: {
                Text("Profile")
            } footer: {
                footnote("Namen direkt im Feld ändern. Ein Profil ohne gewählte Dienste zeigt keine Chats; das aktive Profil trägt die Markierung „Aktiv“.")
            }

            Section {
                Text("Systemeinstellungen › Fokus › einen Fokus auswählen › unter „Filter“ auf „Filter hinzufügen“ › Pling. Dort das Profil wählen, das bei aktivem Fokus gelten soll.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Mit dem macOS-Fokus verbinden")
            } footer: {
                footnote("Ist kein Filter eingerichtet, bleibt das hier gewählte Profil aktiv.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .alert("Profil löschen?", isPresented: deletionBinding, presenting: pendingDeletion) { profile in
            Button("Abbrechen", role: .cancel) { pendingDeletion = nil }
            Button("Löschen", role: .destructive) {
                delete(profile)
                pendingDeletion = nil
            }
        } message: { profile in
            Text("„\(profile.name)“ wird von diesem Mac entfernt. Chats und Konten bleiben erhalten.")
        }
    }

    // MARK: Zeilen

    private func profileRow(_ profile: FocusProfile) -> some View {
        let isActive = preferences.activeProfileID == profile.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isActive ? Theme.cyan : Theme.textSecondary.opacity(0.35))
                    .frame(width: 8, height: 8)
                TextField("Profilname", text: nameBinding(profile.id))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.leading)
                    .font(.system(size: 13))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focusedProfileID == profile.id ? Theme.cyan : Theme.line))
                    .frame(maxWidth: 220)
                    .focusEffectDisabled()
                    .focused($focusedProfileID, equals: profile.id)
                    .glitchEingabefeld(fokus: focusedProfileID == profile.id, text: profile.name)
                    .onSubmit { normalizeName(profile.id) }
                    .accessibilityIdentifier("settings.profile.name.\(profile.id)")
                if isActive {
                    Text("Aktiv")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.cyan)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.selection))
                        .accessibilityIdentifier("settings.profile.active")
                }
                Spacer(minLength: 8)
                if !isActive {
                    Button("Aktivieren") { preferences.activeProfileID = profile.id }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.cyan)
                        .accessibilityIdentifier("settings.profile.activate.\(profile.id)")
                }
                Button {
                    pendingDeletion = profile
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.error)
                }
                .buttonStyle(.borderless)
                .help("Profil löschen")
                .accessibilityLabel("Profil \(profile.name) löschen")
                .accessibilityIdentifier("settings.profile.delete.\(profile.id)")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 200), alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                ForEach(Self.offeredNetworks, id: \.self) { network in
                    Toggle(network.displayName, isOn: networkBinding(profile.id, network))
                        .toggleStyle(GlitchHakenStil())
                        .font(.system(size: 12))
                        .accessibilityIdentifier("settings.profile.\(profile.id).\(network.rawValue)")
                }
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: Bindungen

    private var activeSelection: Binding<String> {
        Binding(
            get: {
                guard let id = preferences.activeProfileID,
                      visibleProfiles.contains(where: { $0.id == id }) else { return "" }
                return id
            },
            set: { id in preferences.activeProfileID = id.isEmpty ? nil : id }
        )
    }

    private func nameBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { preferences.profiles.first { $0.id == id }?.name ?? "" },
            set: { name in
                guard var profile = preferences.profiles.first(where: { $0.id == id }) else { return }
                profile.name = name
                commit(profile)
            }
        )
    }

    private func networkBinding(_ id: String, _ network: Network) -> Binding<Bool> {
        Binding(
            get: { preferences.profiles.first { $0.id == id }?.networks.contains(network) ?? false },
            set: { isOn in
                guard var profile = preferences.profiles.first(where: { $0.id == id }) else { return }
                if isOn { profile.networks.insert(network) } else { profile.networks.remove(network) }
                commit(profile)
            }
        )
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
    }

    private var activeNetworkSummary: String {
        guard let active = preferences.activeProfile else { return "Alle Dienste" }
        let visible = active.networks.filter { $0 != .matrix }
        return visible.isEmpty ? "Keine" : "\(visible.count) von \(Self.offeredNetworks.count)"
    }

    // MARK: Aktionen

    private func commit(_ profile: FocusProfile) {
        preferences.updateProfile(profile)
    }

    private func addProfile() {
        let profile = FocusProfile(id: UUID().uuidString, name: newProfileName(), networks: [])
        commit(profile)
        focusedProfileID = profile.id
    }

    private func newProfileName() -> String {
        let existing = Set(preferences.profiles.map(\.name))
        var name = "Neues Profil"
        var index = 2
        while existing.contains(name) {
            name = "Neues Profil \(index)"
            index += 1
        }
        return name
    }

    private func normalizeName(_ id: String) {
        guard var profile = preferences.profiles.first(where: { $0.id == id }) else { return }
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.name = trimmed.isEmpty ? "Profil" : trimmed
        commit(profile)
    }

    private func delete(_ profile: FocusProfile) {
        preferences.removeProfile(id: profile.id)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
