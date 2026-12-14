import MNCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    private var selectedWebAccount: UUID? {
        if case .account(let id) = model.selection { id } else { nil }
    }

    /// The hint bar sits between header and page; the page starts below it instead of being covered.
    private var browserHoehe: CGFloat {
        guard let id = selectedWebAccount, let session = model.session(for: id) else { return 0 }
        return (session.browserHint != nil ? BrowserHinweis.height : 0)
            + (session.anmeldung == .abgemeldet ? AnmeldeHinweis.height : 0)
    }

    /// Screens with their own surfaces get none here in glass: each translucent layer closes the glass further.
    private var grund: Color { ThemeStand.shared.glassAktiv ? .clear : Theme.bgBase }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            // Above the content: the rail's tile mass reaches past its edge and takes no clicks.
            AccountRail().zIndex(4)
            Rectangle().fill(Theme.line).frame(width: 1).frame(maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
            ZStack {
                // Web views stay mounted (only faded out) so background accounts keep receiving messages.
                WebAccountsHost(selected: selectedWebAccount)
                    .opacity(selectedWebAccount == nil ? 0 : 1)
                    .allowsHitTesting(selectedWebAccount != nil)
                    .padding(.top, selectedWebAccount == nil ? 0 : WebAccountHeader.height + browserHoehe)
                if let id = selectedWebAccount, let session = model.session(for: id) {
                    VStack(spacing: 0) {
                        WebAccountHeader(session: session)
                        if session.anmeldung == .abgemeldet {
                            AnmeldeHinweis(session: session)
                        }
                        if session.browserHint != nil {
                            BrowserHinweis(session: session)
                        }
                        if session.state == .sleeping {
                            SleepingAccountView(session: session)
                        } else {
                            Spacer(minLength: 0).allowsHitTesting(false)
                        }
                    }
                }
                switch model.selection {
                case .inbox:
                    InboxView().background(grund)
                case .none:
                    EmptyStateView().background(Theme.bgBase)
                case .account:
                    EmptyView()
                case .nativeMessages:
                    NativeMessagesView().background(grund)
                }
            }
        }
        .background(grund)
        // Leaving the inbox ends the hold of the just-read row; another filter or service does the same.
        .onChange(of: model.selection) { _, neu in
            if neu != .inbox {
                model.inbox.releaseHeldRoom()
                model.inbox.selectRoom(id: nil)
            }
        }
        // The detail pane no longer shows a Matrix chat: its "Neu" hold ends like a pop on the phone.
        .onChange(of: model.showingAssistant) { _, offen in
            if offen { model.inbox.selectRoom(id: nil) }
        }
        .onChange(of: model.selectedIMChatID) { _, chat in
            if chat != nil { model.inbox.selectRoom(id: nil) }
        }
        .sheet(isPresented: $model.showingAddAccount) { AddAccountSheet() }
        .sheet(isPresented: $model.showingConnectService) { ConnectServiceSheet() }
        .sheet(isPresented: $model.showingNewMessage) { NewMessageSheet() }
        .sheet(isPresented: $model.showingPalette) { CommandPalette() }
        .sheet(isPresented: $model.showingSearch) { SearchPanel() }
        .sheet(item: $model.showingPerson) { PersonSheet(person: $0) }
        .sheet(item: $model.sharingRequest) { ShareTargetSheet(request: $0) }
        .sheet(item: $model.editingAccount) { AccountSettingsSheet(account: $0) }
        .alert("Hinweis", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .topTrailing) {
            ReaktionshinweisHost(anzeige: model.reactionHinweise)
        }
        .glitchWurzel()
        .themeWurzel()
    }
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glitchStill) private var still

    var body: some View {
        VStack(spacing: 14) {
            PlingMark(breite: 150)
            Text("PLING")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textSecondary)
            GlitchTitel("Noch nichts da.")
                .font(.system(size: 26, weight: .bold, design: .monospaced))
                .padding(.top, 8)
            Text("Füge dein erstes Konto hinzu oder verbinde deinen Posteingang.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 10) {
                Button("Konto hinzufügen") { model.showingAddAccount = true }
                    .buttonStyle(AccentButtonStyle())
                    .accessibilityIdentifier("empty.addAccount")
                Button("Posteingang verbinden") { model.select(.inbox) }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("empty.connectInbox")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // A burst may take the whole empty area; the texts above it never move. In calm mode the hosts stay out.
            if !RuhigeDarstellung.shared.istAktiv {
                ZStack {
                    GlitchSchlieren()
                    GlitchStoerEbene(orte: [.flaeche], still: still)
                }
            }
        }
    }
}

struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { AccentBody(configuration: configuration) }

    private struct AccentBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(enabled ? Theme.onAccent : Theme.textSecondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(
                    GlitchForm(ruhig: RuhigeDarstellung.shared.istAktiv)
                        .fill(enabled ? (configuration.isPressed ? Theme.cyanHover : Theme.cyan) : Theme.bgElevated)
                )
                .shadow(color: hovered && enabled ? Theme.cyan.opacity(0.45) : .clear, radius: 10, y: 2)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.15), value: hovered)
        }
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { SecondaryBody(configuration: configuration) }

    private struct SecondaryBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        private var form: GlitchForm { GlitchForm(ruhig: RuhigeDarstellung.shared.istAktiv) }

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(form.fill(hovered ? Theme.fieldHover : Theme.bgElevated).opacity(configuration.isPressed ? 0.7 : 1))
                .overlay(form.stroke(hovered ? Theme.cyan.opacity(0.5) : Theme.line))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

