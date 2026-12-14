import MNAccess
import MNAsk
import SwiftUI

/// Setup lives inside the chat view, not in a sheet: the assistant has no panel and no separate question button.
/// N16: there is nothing to set up before the first question. This page only holds the three switches, the one
/// per-chat exception, the device sync and the history.
struct AssistantSetupView: View {
    @Bindable var controller: AssistantController
    var fertig: () -> Void
    @State private var search = ""
    @State private var confirmDelete = false
    @State private var syncCodeInput = ""
    @State private var bedrockKey = ""

    private var excludedRooms: [AssistantRoom] {
        controller.rooms.filter(\.isExcluded)
    }

    /// Only what the user typed. The page never lists the whole inbox; that is what kept the iPhone page frozen.
    private var matches: [AssistantRoom] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        return controller.rooms.filter { room in
            !room.isExcluded && (room.name.lowercased().contains(query) || room.network.lowercased().contains(query))
        }.prefix(8).map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let _ = Self.laborBlockadeFallsGewollt()
                HStack {
                    Text("Einrichtung").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Button("Fertig", action: fertig)
                        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.cyan)
                        .accessibilityIdentifier("assistant.setup.done")
                }

                if let settingsError = controller.settingsError {
                    Text(settingsError)
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.error.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.error.opacity(0.5)))
                        .accessibilityIdentifier("assistant.setup.error")
                }

                toggle("Fragen an die KI", isOn: controller.settings.enabled,
                       note: "Standard an. Der Assistent liest alle Chats, nur wenn du fragst, und nur im Vordergrund.",
                       identifier: "assistant.switch.enabled") { value in
                    await controller.setEnabled(value)
                }

                toggle("Private Cloud Compute", isOn: controller.settings.cloudEnabled,
                       note: "Standard aus. Der einzige Weg vom Gerät. Ist er an, gelten dieselben Chats.",
                       identifier: "assistant.switch.cloud") { value in
                    await controller.setCloud(value)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Externe KI (Amazon Bedrock, EU)").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Fragen und die dafür nötigen Nachrichtenausschnitte gehen verschlüsselt an Amazon Bedrock "
                        + "in der EU (Stockholm). Laut AWS werden sie nicht gespeichert und nicht zum Training verwendet. "
                        + "Bei externer KI werden auch die auf dem Gerät erkannten Sprach-Transkripte als Text gesendet.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("Externe KI verwenden", isOn: Binding(
                        get: { controller.settings.externalAI },
                        set: { value in Task { await controller.setExternalAI(value) } }))
                        .toggleStyle(.switch)
                        .font(.system(size: 13, weight: .semibold))
                        .disabled(!controller.hasBedrockKey)
                        .accessibilityIdentifier("assistant.switch.external")
                    Text("Ohne Schlüssel oder ohne Netz antwortet das Gerätemodell, sichtbar als "
                        + "„Offline-Antwort, eingeschränkt“.")
                        .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        SecureField("Bedrock-API-Schlüssel", text: $bedrockKey)
                            .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced))
                            .accessibilityIdentifier("assistant.bedrock.key")
                        Button(controller.checkingKey ? "Prüft …" : "Prüfen") {
                            let key = bedrockKey
                            bedrockKey = ""
                            Task {
                                if key.trimmingCharacters(in: .whitespaces).isEmpty {
                                    await controller.checkBedrockKey()
                                } else {
                                    await controller.saveBedrockKey(key)
                                }
                            }
                        }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                        .disabled(controller.checkingKey)
                        .accessibilityIdentifier("assistant.bedrock.check")
                        Button("Entfernen") { Task { await controller.removeBedrockKey() } }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.error)
                            .disabled(!controller.hasBedrockKey)
                            .accessibilityIdentifier("assistant.bedrock.remove")
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

                    if controller.hasBedrockKey {
                        Text("Schlüssel gespeichert: \(controller.keyModeText).")
                            .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    }
                    if let check = controller.bedrockCheck {
                        Text(check.text)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(check == .ok ? Theme.cyan : Theme.error)
                            .accessibilityIdentifier("assistant.bedrock.status")
                    }
                }

                toggle("Sprachnachrichten aus anderen Chats", isOn: controller.settings.voiceInAnswers,
                       note: "Standard an. Nur Sprachnachrichten im Zeitraum der Frage, höchstens 3 Minuten, auf diesem Gerät erkannt. Bei externer KI geht der erkannte Text als Ausschnitt mit.",
                       identifier: "assistant.switch.voice") { value in
                    await controller.setVoiceInAnswers(value)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Ausnahmen").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("Jeder Chat ist dabei. Willst du einen nicht, nimm ihn hier aus. Die Ausnahme gilt auf beiden Geräten.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if excludedRooms.isEmpty, controller.settingsError == nil {
                        Text("Kein Chat ausgenommen.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    } else if !excludedRooms.isEmpty {
                        ForEach(excludedRooms) { room in
                            exclusionRow(room)
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        TextField("Chat suchen und ausnehmen", text: $search)
                            .textFieldStyle(.plain).font(.system(size: 13))
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                    .accessibilityIdentifier("assistant.setup.search")

                    ForEach(matches) { room in
                        exclusionRow(room)
                    }
                    if !search.trimmingCharacters(in: .whitespaces).isEmpty, matches.isEmpty {
                        Text("Kein Treffer.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Abgleich mit dem anderen Gerät").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("N11: Ausnahmen liegen als verschlüsseltes Kontodatum auf dem Server. Den Schlüssel kennt nur dein Gerät; das andere bekommt ihn einmal als Code.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let code = controller.syncCode {
                        Text("Code für das andere Gerät").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                        Text(verbatim: code)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bgElevated))
                    } else if !controller.syncConfigured {
                        Button("Abgleich einrichten") { Task { await controller.prepareSync() } }
                            .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cyan)
                            .accessibilityIdentifier("assistant.sync.create")
                        Text("Auf dem zweiten Gerät denselben Code eingeben.")
                            .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    }
                    HStack(spacing: 6) {
                        TextField("Code vom anderen Gerät", text: $syncCodeInput)
                            .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced))
                        Button("Übernehmen") {
                            let code = syncCodeInput
                            syncCodeInput = ""
                            Task { _ = await controller.applySyncCode(code) }
                        }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                        .disabled(syncCodeInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
                    Button("Jetzt abgleichen") { Task { await controller.syncNow() } }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cyan)
                        .disabled(!controller.syncConfigured)
                        .accessibilityIdentifier("assistant.sync.now")
                    if let status = controller.syncStatus {
                        Text(status).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Verlauf").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("Fragen, Antworten und erkannte Sprach-Texte liegen verschlüsselt auf diesem Gerät (N12). 30 Tage, einzeln oder ganz löschbar.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Verlauf löschen", role: .destructive) { confirmDelete = true }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.error)
                        .accessibilityIdentifier("assistant.history.delete")
                }
            }
            .padding(16)
        }
        .background(Theme.bgBase)
        .confirmationDialog("Verlauf löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Verlauf löschen", role: .destructive) { Task { await controller.deleteHistory() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Fragen, Antworten und Sprach-Texte auf diesem Gerät werden gelöscht.")
        }
    }

    private func toggle(_ title: String, isOn: Bool, note: String, identifier: String,
                        change: @escaping (Bool) async -> Void) -> some View {
        AssistantSwitchRow(title: title, isOn: isOn, note: note, identifier: identifier, change: change)
    }

    private func exclusionRow(_ room: AssistantRoom) -> some View {
        AssistantExclusionRow(room: room, controller: controller)
    }
}

/// A switch row uses the same row background as the other settings and chat rows, so the hover effect is the
/// app's one implementation and not a second one.
private struct AssistantSwitchRow: View {
    let title: String
    let isOn: Bool
    let note: String
    let identifier: String
    let change: (Bool) async -> Void
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: Binding(get: { isOn }, set: { value in Task { await change(value) } }))
                .toggleStyle(.switch)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityIdentifier(identifier)
            Text(note).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(GlitchZeilenHintergrund(id: "assistent.\(identifier)", aktiv: hovered,
                                            fuellung: hovered ? Theme.hover : Theme.bgSurface))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct AssistantExclusionRow: View {
    let room: AssistantRoom
    let controller: AssistantController
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(room.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                Text(room.network).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Toggle("Vom Assistenten ausnehmen", isOn: Binding(
                get: { room.isExcluded },
                set: { value in Task { await controller.setExcluded(value, room: room) } }))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("\(room.name) vom Assistenten ausnehmen")
                .accessibilityIdentifier("assistant.exclude.\(room.name)")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(GlitchZeilenHintergrund(id: "assistent.ausnahme.\(room.id)", aktiv: hovered,
                                            fuellung: hovered ? Theme.hover : Theme.bgSurface))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

extension AssistantSetupView {
    /// Lab only: a deliberate main-thread sleep, so the page check can prove that it really catches a blocked page.
    /// Inert in a normal run and compiled out of a release build.
    static func laborBlockadeFallsGewollt() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_LABOR_FEHLER"] == "seite" {
            Thread.sleep(forTimeInterval: 20)
        }
        #endif
    }
}
