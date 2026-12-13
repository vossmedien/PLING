import MNCore
import MNMatrix
import SwiftUI

/// Chat picker for content shared from other apps (share extension via `messingno://share`).
struct ShareTargetSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: AppModel.ShareRequest
    @State private var query = ""
    @State private var sentTo: String?

    private var rooms: [RoomSummary] {
        model.inbox.rooms.filter { $0.network != .matrix && !$0.isArchived }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Wohin teilen?").font(.system(size: 18, weight: .bold))
            Text(request.text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(3)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgSurface))
            // The chat with oneself first: a link or text kept for later (Notizen, 26.11.2026).
            Button {
                Task {
                    guard let raum = await model.inbox.notizRaum() else { return }
                    await model.inbox.send(request.text, toRoom: raum)
                    sentTo = "Notizen"
                    try? await Task.sleep(for: .seconds(0.8))
                    dismiss()
                }
            } label: {
                Label("An Notizen senden", systemImage: "note.text")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgSurface))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("share.notizen")
            TextField("Chat suchen", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rooms) { room in
                        Button {
                            Task {
                                await model.inbox.send(request.text, toRoom: room.id)
                                sentTo = room.name
                                try? await Task.sleep(for: .seconds(0.8))
                                dismiss()
                            }
                        } label: {
                            ChatRow(room: room, isSelected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("share.room.\(room.name)")
                    }
                }
            }
            .frame(height: 320)
            HStack {
                if let sentTo { Label("An \(sentTo) gesendet", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.lime) }
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.bgBase)
    }
}
