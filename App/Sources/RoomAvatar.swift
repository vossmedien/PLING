import SwiftUI
import MNCore
import MNMatrix

/// Room avatar using the bridge-provided picture. Images stay in memory (no disk cache);
/// until one arrives (or when the room has none) the initials avatar is shown.
struct RoomAvatar: View {
    @Environment(AppModel.self) private var model
    let roomID: String
    let name: String
    var size: CGFloat = 40
    var enlargeable = false
    @State private var data: Data?
    @State private var showFull = false

    var body: some View {
        if enlargeable {
            Button { showFull = true } label: { avatar }
                .buttonStyle(.plain)
                .accessibilityIdentifier("room.avatar")
                .accessibilityLabel("Profilbild groß anzeigen")
                .sheet(isPresented: $showFull) { largeView }
        } else {
            avatar
        }
    }

    @ViewBuilder private var avatar: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(GlitchForm.kachel(size))
            } else {
                Avatar(name: name, seed: roomID, size: size)
            }
        }
        .task(id: roomID) { data = await model.inbox.avatarData(for: roomID) }
    }

    @ViewBuilder private var largeView: some View {
        VStack(spacing: 12) {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 260, height: 260).clipShape(GlitchForm.kachel(260))
            } else {
                Avatar(name: name, seed: roomID, size: 200)
            }
            Text(name).font(.system(size: 15, weight: .semibold))
            Button("Schließen") { showFull = false }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(width: 340).background(Theme.bgBase)
    }
}
