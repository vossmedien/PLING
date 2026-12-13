import MNMatrix
import SwiftUI

/// The deliberate cleanup of orphaned bridge chats. Shows every candidate with its own checkbox, starts with no
/// selection, and removes only what the user ticked. Names come from other accounts, so they pass `Fremdtext`.
struct ChatCleanupSheet: View {
    let candidates: [RoomSummary]
    /// Returns how many removals the server confirmed.
    let onRemove: ([String]) async -> Int

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var removing = false
    @State private var result: String?
    @State private var resultIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Leere bzw. verwaiste Bridge-Chats")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text("Nur Chats, die du bereits verlassen hast und die Pling als beigetreten kannte. Entfernt wird ausschließlich, was du auswählst; der Verlauf auf diesem Konto ist danach nicht mehr abrufbar.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if candidates.isEmpty {
                Text("Keine verwaisten Bridge-Chats gefunden.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.vertical, 20)
                    .accessibilityIdentifier("cleanup.empty")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(candidates) { room in
                            Toggle(isOn: Binding(get: { selected.contains(room.id) },
                                                 set: { on in
                                                     if on { selected.insert(room.id) } else { selected.remove(room.id) }
                                                 })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Fremdtext.saeubere(room.name, grenze: 80))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(room.network.displayName)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .toggleStyle(.switch)
                            .padding(.vertical, 6)
                            .accessibilityIdentifier("cleanup.\(room.id)")
                            Divider().overlay(Theme.line)
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: 380)
                .accessibilityIdentifier("cleanup.list")
            }

            if let result {
                Text(result)
                    .font(.system(size: 11))
                    .foregroundStyle(resultIsError ? Theme.error : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cleanup.result")
            }

            HStack(spacing: 10) {
                if !candidates.isEmpty {
                    Button("Alle auswählen") { selected = Set(candidates.map(\.id)) }
                        .disabled(removing)
                        .accessibilityIdentifier("cleanup.all")
                    Button("Auswahl aufheben") { selected = [] }
                        .disabled(removing || selected.isEmpty)
                        .accessibilityIdentifier("cleanup.none")
                }
                Spacer(minLength: 8)
                Button("Abbrechen") { dismiss() }
                    .disabled(removing)
                Button("Entfernen (\(selected.count))") { remove() }
                    .disabled(selected.isEmpty || removing)
                    .accessibilityIdentifier("cleanup.remove")
            }
            .font(.system(size: 12))
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #else
        .frame(maxWidth: .infinity)
        #endif
        .background(Theme.bgBase)
        .accessibilityIdentifier("cleanup.sheet")
    }

    private func remove() {
        let ids = Array(selected)
        removing = true
        result = nil
        Task {
            let removed = await onRemove(ids)
            removing = false
            if removed == ids.count {
                selected = []
                result = removed == 1 ? "1 Chat entfernt." : "\(removed) Chats entfernt."
                resultIsError = false
                if removed > 0 { dismiss() }
            } else {
                result = "\(removed) von \(ids.count) Chats entfernt. Der Rest bleibt erhalten; ein neuer Versuch ist möglich."
                resultIsError = true
            }
        }
    }
}
