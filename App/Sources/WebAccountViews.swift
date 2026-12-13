import AppKit
import MNCore
import MNWeb
import SwiftUI
import WebKit

/// Hosts every awake web view in one AppKit container. Inactive views stay attached with alpha 0 so WebKit
/// keeps their pages running (messages, notifications); only the selected one is visible and interactive.
struct WebAccountsHost: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let selected: UUID?

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let awake: [(UUID, WKWebView)] = model.accounts.compactMap { account in
            guard let view = model.session(for: account.id)?.webView else { return nil }
            return (account.id, view)
        }
        let awakeViews = Set(awake.map { ObjectIdentifier($0.1) })
        for sub in container.subviews where !awakeViews.contains(ObjectIdentifier(sub)) { sub.removeFromSuperview() }
        for (id, view) in awake {
            if view.superview !== container {
                view.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(view)
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    view.topAnchor.constraint(equalTo: container.topAnchor),
                    view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                ])
            }
            let isSelected = id == selected
            view.alphaValue = isSelected ? 1 : 0
            if isSelected {
                // Keep the visible view on top and focused.
                container.addSubview(view, positioned: .above, relativeTo: nil)
                if view.window?.firstResponder == nil || !(view.window?.firstResponder is WKWebView) {
                    view.window?.makeFirstResponder(view)
                }
            }
        }
    }
}

struct WebAccountHeader: View {
    static let height: CGFloat = 44
    @Environment(AppModel.self) private var model
    let session: WebAccountSession

    var body: some View {
        HStack(spacing: 10) {
            Text(session.account.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            status
            Spacer()
            if let kachel = model.kachel(fuerKonto: session.account.id), kachel.hatNativ, kachel.network != nil {
                // One tile, two views: the head reaches the chats of the same account and remembers the choice.
                Picker("Ansicht", selection: Binding(
                    get: { DienstAnsicht.web },
                    set: { neu in
                        if neu == .chat { model.wechsleAnsicht(.chat, fuer: kachel) }
                    })) {
                    Text("Chat").tag(DienstAnsicht.chat)
                    Text("Web").tag(DienstAnsicht.web)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)
                .help("Zwischen Chats und Web-Ansicht wechseln")
                .accessibilityIdentifier("web.ansicht")
            } else if let back = model.webReturnFilter,
                      back.serviceID == session.account.serviceID {
                Button { model.showChats(for: back) } label: {
                    Label("Chats", systemImage: "chevron.backward")
                }
                .buttonStyle(PillButtonStyle())
                .help("Zurück zu den \(back.displayName)-Chats")
                .accessibilityIdentifier("web.backToChats")
            }
            Button { session.goHome() } label: { Image(systemName: "house") }
                .buttonStyle(PillButtonStyle())
                .disabled(session.isAtStartPage)
                .opacity(session.isAtStartPage ? 0.4 : 1)
                .help("Startseite")
                .accessibilityLabel("Startseite")
                .accessibilityIdentifier("web.home")
            Button { session.reload() } label: { Label("Neu laden", systemImage: "arrow.clockwise") }
                .buttonStyle(PillButtonStyle())
                .help("Neu laden (⌘R)")
                .accessibilityIdentifier("web.reload")
            Button { session.sleep() } label: { Label("Schlafen", systemImage: "moon") }
                .buttonStyle(PillButtonStyle())
                .help("Seite entladen, Anmeldung bleibt erhalten")
                .accessibilityIdentifier("web.sleep")
            Button { model.editingAccount = session.account } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(PillButtonStyle())
                .help("Konto-Einstellungen")
                .accessibilityLabel("Konto-Einstellungen")
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(Theme.bgSurface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    @ViewBuilder private var status: some View {
        switch session.state {
        case .ready where session.anmeldung == .abgemeldet:
            StatusDot(color: Theme.error, text: "abgemeldet")
        case .ready:
            StatusDot(color: Theme.lime, text: "aktiv")
        case .loading:
            HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("lädt …").font(.system(size: 11)).foregroundStyle(Theme.textSecondary) }
        case .sleeping:
            StatusDot(color: Theme.textSecondary, text: "schläft")
        case .failed(let message):
            StatusDot(color: Theme.error, text: message).lineLimit(1)
        }
    }

}

/// Shown when a page's login cannot run in the app. Passkeys need a relying party that is the app's associated
/// domain, and Google refuses its OAuth in embedded web views; the system browser is the way the platform leaves.
/// Its session stays there — the text says so instead of hiding it.
struct BrowserHinweis: View {
    static let height: CGFloat = 38
    let session: WebAccountSession

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.horizontal.fill").font(.system(size: 12)).foregroundStyle(Theme.cyan)
            Text(session.browserHint ?? "")
                .font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Im Browser öffnen") { session.openCurrentPageInBrowser() }
                .buttonStyle(PillButtonStyle())
                .accessibilityIdentifier("web.passkeyBrowser")
            Button("Ausblenden") { session.dismissBrowserHint() }
                .buttonStyle(PillButtonStyle())
                .accessibilityIdentifier("web.passkeyDismiss")
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(Theme.bgElevated)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// Shown while the account's page sits on the service's sign-in (`WebAnmeldeRegel`): the service ended the session
/// or the account never signed in. The way back is the service's own sign-in, opened here.
struct AnmeldeHinweis: View {
    static let height: CGFloat = 38
    @Environment(AppModel.self) private var model
    let session: WebAccountSession

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 12)).foregroundStyle(Theme.error)
            Text(AnmeldeText.hinweis(session.account))
                .font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Neu anmelden") { model.neuAnmelden(session.account.id) }
                .buttonStyle(PillButtonStyle())
                .accessibilityIdentifier("web.neuAnmelden")
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(Theme.bgElevated)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("web.anmeldeHinweis")
    }
}

/// The words for a web account's sign-in state, one place for the head, the rail and the settings.
enum AnmeldeText {
    static func hinweis(_ konto: Account) -> String {
        "Bei \(konto.service?.name ?? konto.displayName) abgemeldet – die Seite zeigt die Anmeldung."
    }

    /// The web side of a service row: what the page last showed, not merely that an account exists. `konto` names
    /// the account when the row speaks for a bridge login, so its state cannot be read as that row's own.
    static func webSeite(_ stand: WebAnmeldeStand?, konto: String? = nil) -> String {
        guard stand != nil else { return "kein Web-Konto" }
        let kopf = konto.map { "Web-Konto „\($0)“" } ?? "Web-Konto"
        switch stand {
        case .angemeldet?: return "\(kopf) angemeldet"
        case .abgemeldet?: return "\(kopf) abgemeldet – neu anmelden"
        case .unbekannt?, nil: return "\(kopf), Anmeldung ungeprüft"
        }
    }
}

struct SleepingAccountView: View {
    let session: WebAccountSession

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "moon.zzz.fill").font(.system(size: 34)).foregroundStyle(Theme.textSecondary)
            Text("\(session.account.displayName) schläft.").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text(session.anmeldung == .abgemeldet ? "Zuletzt war das Konto abgemeldet." : "Deine Anmeldung bleibt erhalten.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            Button("Aufwecken") { session.wake() }.buttonStyle(AccentButtonStyle()).accessibilityIdentifier("web.wake")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgBase)
    }
}

struct StatusDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11)).foregroundStyle(color)
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverPill(configuration: configuration)
    }
}

private struct HoverPill: View {
    let configuration: ButtonStyle.Configuration
    @State private var hovered = false
    var body: some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(hovered ? Theme.textPrimary : Theme.textSecondary)
            .background(RoundedRectangle(cornerRadius: 8).fill(configuration.isPressed ? Theme.bgElevated : (hovered ? Theme.hover : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovered ? Theme.cyan.opacity(0.5) : Theme.line))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}
