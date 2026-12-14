import MNMatrix
import SwiftUI
import WebKit

/// The sign-in window of a bridge login, on Mac and iPhone. The session behind it lasts as long as this view: however
/// the user leaves, its store is emptied.
struct BridgeWebLoginView: View {
    let login: BridgeLoginModel
    let request: BridgeWebLoginRequest
    /// Lab only: hands the running session to the harness that drives the invented check.
    var onSession: ((BridgeWebLoginSession?) -> Void)? = nil
    @State private var session: BridgeWebLoginSession?
    /// The person confirms they finished the check in the page. Without it no script runs and nothing is sent.
    private var needsConfirmation: Bool { request.script?.needsPerson == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(BridgeText.formatted(request.prompt))
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let session {
                if let host = session.host {
                    Label(host, systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.head)
                        .accessibilityIdentifier("login.web.host")
                }
                BridgeWebContainer(webView: session.webView)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("login.web")
                if let fremd = session.blockedHost {
                    // A sign-in with Google, Apple or a company's SSO leads off the bridge's sites; say so instead of
                    // leaving a click without an effect.
                    Text("Diese Anmeldung führt zu \(fremd). Das Fenster bleibt bei \(login.bridge.network.displayName); melde dich hier mit E-Mail an.")
                        .font(.system(size: 12)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("login.web.blocked")
                }
                if session.failedToLoad {
                    HStack {
                        Text("Die Seite ließ sich nicht laden.").font(.system(size: 12)).foregroundStyle(Theme.error)
                        Spacer()
                        Button("Neu laden") { session.reload() }
                            .font(.system(size: 12))
                            .accessibilityIdentifier("login.web.reload")
                    }
                }
                if let script = request.script, !script.runsByItself {
                    scriptFooter(session)
                } else {
                    // A script that runs by itself (Slack) reads the signed-in page on its own; it only says why not yet.
                    if let error = session.scriptError {
                        Text(error).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("login.web.status")
                    }
                    HStack {
                        Button("Werte von Hand eingeben") { login.useManualForm() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("login.web.manual")
                        Spacer()
                        if session.hasAllCookies {
                            Button("Anmeldung abschließen") { Task { await session.finishNow() } }
                                .buttonStyle(.borderedProminent).tint(Theme.lime)
                                .accessibilityIdentifier("login.web.finish")
                        }
                    }
                }
            }
        }
        .task(id: request.id) { open() }
        .onDisappear { close() }
    }

    private func open() {
        close()
        let next = BridgeWebLoginSession(request: request) { [login] values in
            Task { await login.submit(values) }
        }
        session = next
        onSession?(next)
        next.start()
    }

    /// A step whose values the bridge's script reads: the person acts in the page, confirms it, then hands it over once.
    @ViewBuilder private func scriptFooter(_ session: BridgeWebLoginSession) -> some View {
        if session.timedOut {
            HStack {
                Text("Die Prüfung hat zu lange gedauert. Es wurde nichts gesendet.")
                    .font(.system(size: 12)).foregroundStyle(Theme.error)
                Spacer()
                Button("Erneut versuchen") { Task { await login.begin() } }
                    .font(.system(size: 12))
                    .accessibilityIdentifier("login.web.timeout.retry")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if needsConfirmation {
                    // Without this confirmation the app runs no script and sends nothing, whatever the page holds.
                    Button {
                        if session.confirmed { session.withdrawConfirmation() } else { session.confirm() }
                    } label: {
                        Label("Ich habe die Prüfung im Fenster abgeschlossen",
                              systemImage: session.confirmed ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(session.confirmed ? Theme.lime : Theme.textSecondary)
                    .accessibilityIdentifier("login.web.confirm")
                }
                if let error = session.scriptError {
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Erneut versuchen") { Task { await session.runScript() } }
                            .font(.system(size: 12))
                            .disabled(!session.pageReady || (needsConfirmation && !session.confirmed))
                            .accessibilityIdentifier("login.web.script.retry")
                        Spacer()
                        Button("Abbrechen") { login.abort() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("login.web.cancel")
                    }
                } else {
                    HStack {
                        Button("Abbrechen") { login.abort() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("login.web.cancel")
                        Spacer()
                        Button("Weiter") { Task { await session.runScript() } }
                            .buttonStyle(.borderedProminent).tint(Theme.lime)
                            .disabled(!session.pageReady || (needsConfirmation && !session.confirmed))
                            .accessibilityIdentifier("login.web.script")
                    }
                }
            }
        }
    }

    private func close() {
        guard let session else { return }
        self.session = nil
        onSession?(nil)
        Task { await session.discard() }
    }
}

#if os(macOS)
private struct BridgeWebContainer: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct BridgeWebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
