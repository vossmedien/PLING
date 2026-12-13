import AppKit
import CoreImage.CIFilterBuiltins
import MNCore
import MNMatrix
import SwiftUI

/// "Dienst verbinden": logs a messenger into its bridge so its chats appear in the native inbox.
struct ConnectServiceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// This sheet ended one attempt in a login: only then may a waiting "Nativ verbinden" note survive its closing.
    @State private var verbunden = false
    @State private var login: BridgeLoginModel?
    @State private var availability: [String: Bool] = [:]
    /// Lab only: a prepared login (invented steps, no bridge), so the sheet can be photographed without a session.
    var labLogin: BridgeLoginModel? = nil

    /// Off in the measurement copy, which must never take the focus of the desktop it runs on.
    static var activatesApp = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if login != nil {
                    Button { login?.cancel(); login = nil } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("Zurück")
                }
                Text(login.map { "\($0.bridge.network.displayName)\($0.reloginLoginID == nil ? "" : " neu") verbinden" } ?? "Dienst verbinden")
                    .font(.system(size: 20, weight: .bold))
            }
            if let login {
                LoginFlowView(login: login)
            } else {
                Text("Verbundene Dienste erscheinen mit allen Chats im Posteingang, auch auf dem iPhone.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                ForEach(BridgeInfo.all) { bridge in
                    let available = bridge.isAvailable && (availability[bridge.id] ?? true)
                    Button {
                        guard let client = model.inbox.provisioning(bridge: bridge.id) else { return }
                        let flow = BridgeLoginModel(bridge: bridge, client: client)
                        model.inbox.merkeVerbindungsbeginn(bridge.network)
                        login = flow
                        Task { await flow.begin() }
                    } label: {
                        HStack(spacing: 12) {
                            ServiceTile(service: ServiceCatalog.service(id: bridge.network.serviceID), size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bridge.network.displayName).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                                Text(bridge.hint).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                if !available {
                                    Text("Bridge ist auf dem Server nicht aktiv – zuerst dort einrichten (Dienst auf dem Server aktivieren).")
                                        .font(.system(size: 11)).foregroundStyle(Theme.error)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Theme.textSecondary)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgSurface))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!available)
                    .opacity(available ? 1 : 0.5)
                    .accessibilityIdentifier("bridge.\(bridge.id)")
                }
            }
            HStack(spacing: 10) {
                Button("Web-Konto hinzufügen …") {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.showingAddAccount = true }
                }
                .buttonStyle(.link).font(.system(size: 12))
                Spacer()
                Button("Schließen") { login?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            .onChange(of: login?.phase) { _, phase in
                guard case .done = phase, let network = login?.bridge.network else { return }
                model.inbox.markBridgeConnected(network)
                verbunden = true
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.bgBase)
        .onAppear { activateSheetWindow() }
        .onDisappear {
            login?.cancel()
            model.verbindungsDialogGeschlossen(erfolgreich: verbunden)
        } // also when the sheet leaves for the web account dialog
        .task {
            // Lab only: a prepared state, no probe and no network.
            if let labLogin, login == nil {
                login = labLogin
                return
            }
            await model.inbox.refreshBridgeStatusIfNeeded(force: true)
            for bridge in BridgeInfo.all {
                guard let client = model.inbox.provisioning(bridge: bridge.id) else {
                    availability[bridge.id] = false
                    continue
                }
                availability[bridge.id] = (try? await client.flows()) != nil
            }
            // "Weiteres Konto hinzufügen" in the rail names the service: go straight to its login. A named login is a
            // re-login: the bridge replaces that account's credentials and its chats stay.
            if login == nil, let wanted = model.pendingBridgeLogin,
               let bridge = BridgeInfo.all.first(where: { $0.id == wanted }),
               availability[bridge.id] == true,
               let client = model.inbox.provisioning(bridge: bridge.id) {
                model.pendingBridgeLogin = nil
                let relogin = model.pendingBridgeReloginID.flatMap { model.inbox.login(for: bridge.network, loginID: $0) }
                model.pendingBridgeReloginID = nil
                let flow = BridgeLoginModel(bridge: bridge, client: client, relogin: relogin)
                model.inbox.merkeVerbindungsbeginn(bridge.network)
                login = flow
                await flow.begin()
            }
        }
    }
}

/// The login step can appear long after the sheet was presented, and a sheet opened while MessingNo was
/// in the background never becomes key: the first click only activates the app and no text field gets the
/// keyboard. Activate the app and key the sheet before the field asks for focus.
@MainActor private func activateSheetWindow() {
    if !NSApp.isActive, ConnectServiceSheet.activatesApp { NSApp.activate() }
    DispatchQueue.main.async {
        guard let sheet = NSApp.windows.first(where: { $0.isSheet && $0.isVisible }), !sheet.isKeyWindow else { return }
        sheet.makeKey()
    }
}

private struct LoginFlowView: View {
    let login: BridgeLoginModel

    var body: some View {
        switch login.phase {
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Einen Moment …").foregroundStyle(Theme.textSecondary) }
                .frame(maxWidth: .infinity, minHeight: 120)
        case .display(let kind, let data, let instructions):
            VStack(spacing: 12) {
                if kind == "qr", let image = QRCode.image(for: data) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 240, height: 240)
                        .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                        .accessibilityLabel("QR-Code zum Verknüpfen")
                } else if !data.isEmpty {
                    Text(data).font(.system(size: 30, weight: .bold, design: .monospaced)).textSelection(.enabled)
                }
                Text(BridgeText.formatted([instructions ?? login.bridge.hint, login.displayNote(for: kind)].joined(separator: "\n\n")))
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Warte auf Bestätigung …").font(.system(size: 12)) }
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
        case .unsupported(let message), .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.error).font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = login.errorDetail {
                    // The bridge's own wording stays one click away; the main text above is the German sentence.
                    DisclosureGroup("Details") {
                        Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("login.details")
                }
                HStack(spacing: 8) {
                    Button("Erneut versuchen") { Task { await login.begin() } }.buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("login.retry")
                    if login.reloginLoginID != nil {
                        Text("Melde dich mit demselben Konto an: Die Anmeldung ersetzt nur dieses Konto, seine Chats bleiben erhalten. Ein anderes Konto ersetzt dieses und meldet es ab.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.lime).font(.system(size: 14, weight: .semibold))
        }
    }

}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
