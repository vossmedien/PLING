import MNCore
import MNWeb
import SwiftUI

struct AddAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Service?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let picked {
                AccountForm(draft: Account(serviceID: picked.id, displayName: picked.name), title: "\(picked.name) hinzufügen",
                            confirmTitle: "Hinzufügen", onBack: { self.picked = nil }) { account in
                    model.add(account)
                    dismiss()
                }
            } else {
                Text("Konto hinzufügen").font(.system(size: 20, weight: .bold)).padding(.bottom, 4)
                Text("Du meldest dich danach direkt beim Dienst an. Pling speichert keine Passwörter.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 16)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 12), count: 5), spacing: 12) {
                    ForEach(ServiceCatalog.all) { service in
                        Button { picked = service } label: {
                            VStack(spacing: 8) {
                                ServiceTile(service: service, size: 36)
                                Text(service.name).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                            }
                            .frame(width: 96, height: 84)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.bgSurface))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(service.name)
                        .accessibilityIdentifier("service.\(service.id)")
                    }
                }
                HStack {
                    Spacer()
                    Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(.top, 18)
            }
        }
        .padding(24)
        .frame(width: 600)
        .background(Theme.bgBase)
    }
}

struct AccountSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: Account
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountForm(draft: account, title: "Konto-Einstellungen", confirmTitle: "Sichern", onBack: nil) { updated in
                model.update(updated)
                dismiss()
            }
            Divider().padding(.vertical, 16)
            HStack {
                Button("Konto entfernen …", role: .destructive) { confirmRemove = true }
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Theme.bgBase)
        .confirmationDialog("„\(account.displayName)“ entfernen?", isPresented: $confirmRemove) {
            Button("Entfernen", role: .destructive) { model.remove(account.id); dismiss() }
        } message: {
            Text("Die Anmeldung und alle Daten dieses Kontos werden auf diesem Mac gelöscht.")
        }
    }
}

/// Shared form for adding and editing a web account.
private struct AccountForm: View {
    @State var draft: Account
    let title: String
    let confirmTitle: String
    let onBack: (() -> Void)?
    let onConfirm: (Account) -> Void
    @State private var urlText = ""
    @State private var error: String?
    @State private var adBlockOn = true
    @State private var exceptionText = ""
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var needsURL: Bool { draft.service?.webURL == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let onBack {
                    Button(action: onBack) { Image(systemName: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Zurück")
                }
                AccountServiceTile(account: draft, size: 28)
                Text(title).font(.system(size: 20, weight: .bold))
            }
            Form {
                TextField("Name", text: $draft.displayName, prompt: Text("z. B. Slack Firma"))
                    .accessibilityIdentifier("account.name")
                if needsURL || draft.url != nil {
                    TextField("Adresse", text: $urlText, prompt: Text("https://chat.example.org"))
                        .accessibilityIdentifier("account.url")
                }
                Toggle("Mitteilungen anzeigen", isOn: $draft.notificationsEnabled)
                Picker("Schlafen nach Inaktivität", selection: $draft.sleepAfterMinutes) {
                    Text("Nie (empfohlen für Messenger)").tag(Int?.none)
                    Text("15 Minuten").tag(Int?.some(15))
                    Text("30 Minuten").tag(Int?.some(30))
                    Text("1 Stunde").tag(Int?.some(60))
                }
                Toggle("Werbung blocken", isOn: $adBlockOn)
                    .accessibilityIdentifier("account.adblock")
                TextField("Ausnahmen", text: $exceptionText, prompt: Text("z. B. eigene-firma.de, kundenportal.de"))
                    .accessibilityIdentifier("account.adblock.exceptions")
                Text("Seiten dieser Domains bleiben ungefiltert, falls der Dienst mit Blockade nicht lädt.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .tint(Theme.cyan)
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: confirm).keyboardShortcut(.defaultAction).buttonStyle(AccentButtonStyle())
                    .accessibilityIdentifier("account.confirm")
            }
        }
        .onAppear {
            urlText = draft.url?.absoluteString ?? ""
            adBlockOn = WebAdBlockSettings.shared.isEnabled(forService: draft.serviceID)
            exceptionText = WebAdBlockSettings.shared.exceptions(forService: draft.serviceID).joined(separator: ", ")
        }
    }

    private func confirm() {
        var account = draft
        if needsURL || !urlText.isEmpty {
            account.url = Account.normalizedURL(from: urlText)
        }
        do {
            let valid = try account.validated()
            let serviceID = draft.serviceID
            WebAdBlockSettings.shared.setEnabled(adBlockOn, forService: serviceID)
            WebAdBlockSettings.shared.setExceptions(
                exceptionText.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map(String.init),
                forService: serviceID)
            model.applyPrivacySettings()
            onConfirm(valid)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
