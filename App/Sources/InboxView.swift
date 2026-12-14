import AppKit
import MNCore
import MNMatrix
import SwiftUI
import os

struct InboxView: View {
    @Environment(AppModel.self) private var model
    /// The chat just read stays in a filtered list while the user stays in the inbox; leaving it ends the hold.
    @Environment(\.scenePhase) private var phase
    /// Width of the chat list column, persisted per user; clamped to 240…500 pt.
    @AppStorage("messingno.inboxListWidth") private var storedListWidth: Double = 300
    @State private var dragWidth: Double?
    @State private var dragStartWidth: Double?
    @State private var vorwaermModell: ConversationModel?
    @State private var vorgewaermt = false
    @GlitchFensterAktiv private var fensterAktiv

    private var listWidth: Double { min(max(dragWidth ?? storedListWidth, 240), 500) }

    var body: some View {
        if model.inbox.recoveryRequired {
            RecoveryGateView().background(Theme.bgBase)
        } else {
            Group {
                switch model.inbox.state {
                case .signedOut:
                    MatrixLoginView().background(Theme.bgBase)
                case .connecting where model.inbox.rooms.isEmpty:
                    VStack(spacing: 12) { ProgressView(); Text("Verbinde mit deinem Server …").foregroundStyle(Theme.textSecondary) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.bgBase)
                default:
                    HStack(spacing: 0) {
                        ChatListView()
                            .frame(width: listWidth)
                            .overlay(alignment: .topTrailing) {
                                GlitchKantenKacheln(seite: .chat).offset(x: GlitchVorgaben.kanteBreiteChat)
                            }
                            .zIndex(1)
                        listDivider
                        if model.showingAssistant {
                            AssistantChatView(controller: model.assistant)
                                .id("assistant")
                        } else if model.showingCockpit, let conversation = model.cockpitConversation {
                            CockpitChatAnsicht(model: model.cockpit, conversation: conversation,
                                               transcribe: { url in
                                                   try await OnDeviceAI.transcribeLocally(fileURL: url)
                                               })
                                .id("cockpit")
                        } else if let chatID = model.selectedIMChatID {
                            NativeConversationDetail(chatID: chatID)
                                .id("im-\(chatID)")
                        } else if let conversation = model.inbox.conversation {
                            // No `.id` per room: header and composer stay alive across a chat switch, and the
                            // view swaps the room's state and rebuilds only the timeline (`ConversationView`).
                            ConversationView(conversation: conversation)
                        } else {
                            GlitchLeerzustand()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Theme.bgBase)
                        }
                    }
                    .onChange(of: model.inbox.selectedRoomID) { _, id in
                        if id != nil {
                            chatGewechselt(); model.showingAssistant = false; model.showingCockpit = false
                        }
                    }
                    .onChange(of: model.selectedIMChatID) { _, id in
                        if id != nil {
                            chatGewechselt(); model.showingAssistant = false; model.showingCockpit = false
                        }
                    }
                }
            }
            // Here and not on the window: the root already owns an alert, and two on one branch would hide one.
            .chatAktionenDialog(model.inbox)
            // Leaving the inbox or the app ends the hold; switching chats must not.
            .onChange(of: phase) { _, neu in
                if neu == .background { model.inbox.releaseHeldRoom() }
            }
            // AppKit also reports reactivation for a window hosted outside a SwiftUI Scene.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task {
                    await model.nativeMessages.loadChats()
                    if let id = model.selectedIMChatID { await model.nativeMessages.loadMessages(for: id) }
                }
            }
            .background {
                if let vorwaermModell {
                    // Covered and untouchable: builds the first chat's timeline and view once, so the user's first
                    // tap lands on a warm surface. Silent, no receipt, never the visible conversation.
                    ConversationView(conversation: vorwaermModell, nurZeitleiste: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(0.01).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .task { ChatwechselMesshaken.installieren(model) }
            .task(id: model.inbox.state == .ready && !model.inbox.rooms.isEmpty) {
                guard !vorgewaermt, model.inbox.state == .ready,
                      let raum = model.inbox.rooms.first(where: { !$0.isStatusFeed && !$0.isInvite }) else { return }
                vorgewaermt = true
                guard let warm = await model.inbox.vorwaermModell(fuer: raum.id) else { return }
                vorwaermModell = warm
                try? await Task.sleep(for: .milliseconds(600))
                vorwaermModell = nil
                warm.abbrechen()
            }
        }
    }

    private func chatGewechselt() { GlitchSystem.shared.chatGewechselt(fensterLebendig: fensterAktiv) }

    /// 1 pt line with a 9 pt grab area: dragging it resizes the chat list, releasing persists.
    private var listDivider: some View {
        Rectangle()
            .fill(dragWidth == nil ? Theme.line : Theme.cyan)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .frame(width: 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .background(BreitenCursor())
            .gesture(
                // Free dragging: the start width is captured once, every move applies the total
                // translation to it. (Re-reading the live width per delta doubled the movement.)
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartWidth == nil { dragStartWidth = listWidth }
                        dragWidth = min(max((dragStartWidth ?? listWidth) + value.translation.width, 240), 500)
                    }
                    .onEnded { _ in
                        storedListWidth = listWidth
                        dragStartWidth = nil
                        dragWidth = nil
                    }
            )
            .help("Breite der Chatliste ziehen")
            .accessibilityIdentifier("inbox.divider")
    }
}

/// „Wähle einen Chat“: the same effects as the rest of the app instead of a still picture. The logo takes part in
/// the shared rift, the title changes between the design's fonts and tears with the shared colour ghosts, and the
/// empty surface carries the disturbance. Only the existing building blocks are used, and calm mode or a theme
/// without effects leaves the screen still.
private struct GlitchLeerzustand: View {
    @Environment(\.glitchStill) private var still

    var body: some View {
        ZStack {
            if !RuhigeDarstellung.shared.istAktiv {
                // Behind the mark: no text sits on these strips.
                GlitchSchlieren()
                GlitchStoerEbene(orte: [.flaeche], still: still)
            }
            VStack(spacing: 10) {
                PlingMark(breite: 72)
                    .opacity(0.8)
                    .glitchBlock(id: "leerzustand.logo", anteil: 0.75)
                GlitchSchriftTitel()
            }
        }
    }
}


/// Resize cursor over the divider. A cursor rect also survives drags and fast exits, which `onHover` misses.
private struct BreitenCursor: NSViewRepresentable {
    final class Flaeche: NSView {
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    func makeNSView(context: Context) -> Flaeche { Flaeche() }
    func updateNSView(_ nsView: Flaeche, context: Context) {}
}

struct MatrixLoginView: View {
    @Environment(AppModel.self) private var model
    @State private var homeserver = "https://messingno.46.225.219.193.sslip.io"
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 16) {
            PlingMark(breite: 82)
            Text("Posteingang verbinden").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.textPrimary)
            Text("Melde dich bei deinem Pling-Server an. Danach erscheinen alle verbundenen Messenger hier.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Form {
                TextField("Server", text: $homeserver)
                TextField("Benutzer", text: $username, prompt: Text("chris")).accessibilityIdentifier("login.user")
                SecureField("Passwort", text: $password).accessibilityIdentifier("login.password")
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: 420, height: 160)
            if let error = model.inbox.errorMessage {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
            }
            Button {
                busy = true
                Task {
                    await model.inbox.login(homeserver: homeserver, username: username, password: password)
                    password = ""
                    busy = false
                }
            } label: {
                if busy { ProgressView().controlSize(.small) } else { Text("Anmelden") }
            }
            .buttonStyle(AccentButtonStyle())
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("login.submit")
            .disabled(busy || username.isEmpty || password.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// After a login on a new device: the sync waits here until the key is entered or the user skips on purpose.
struct RecoveryGateView: View {
    @Environment(AppModel.self) private var model
    @State private var eingabe = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 16) {
            PlingMark(breite: 82)
            Text("Raumschlüssel wiederherstellen").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.textPrimary)
            Text("Dieses Konto hat schon eine Schlüsselsicherung. Gib den Wiederherstellungsschlüssel ein, damit dieses Gerät deine Chats lesen kann.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            SecureField("Wiederherstellungsschlüssel", text: $eingabe)
                .textFieldStyle(.roundedBorder)
                .frame(width: 420)
                .accessibilityIdentifier("recovery.input")
            if let fehler = model.inbox.keySetupError {
                Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error)
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                    .accessibilityIdentifier("recovery.error")
                Button("Erneut prüfen") { Task { await model.inbox.retryRecoveryCheck() } }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("recovery.retry")
            }
            Button {
                busy = true
                Task {
                    await model.inbox.finishLoginRecovery(withKey: eingabe)
                    eingabe = ""
                    busy = false
                }
            } label: {
                if busy { ProgressView().controlSize(.small) } else { Text("Wiederherstellen") }
            }
            .buttonStyle(AccentButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(busy || eingabe.isEmpty)
            .accessibilityIdentifier("recovery.submit")
            Button("Ohne Wiederherstellung fortfahren") {
                Task { await model.inbox.finishLoginRecovery(withKey: nil) }
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("recovery.skip")
            Text("Ohne Schlüssel bleiben ältere Nachrichten gesperrt. Neue Nachrichten kommen an.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
