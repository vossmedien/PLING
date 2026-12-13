import MNCore
import MNMatrix
import SwiftUI
import UIKit

/// Recovery key, cross-signing and backup on the iPhone. The same words and steps as on the Mac; the key is shown
/// once, copied only when the user asks, and never logged.
struct PhoneKeySettingsView: View {
    @Environment(InboxModel.self) private var inbox
    @State private var eingabe = ""
    @State private var alterSchluessel = ""
    @State private var kontoPasswort = ""
    @State private var zeigtReset = false
    @State private var zeigtReparatur = false
    @State private var reparaturPasswort = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var bestaetigung: RecoveryResetPath?

    var body: some View {
        Form {
            Section {
                LabeledContent("Gerät") { statusValue(inbox.keyStatus?.shortDeviceID ?? "–") }
                LabeledContent("Identität") { statusValue(identityLabel) }
                LabeledContent("Cross-Signing") { statusValue(crossSigningLabel) }
                LabeledContent("Schlüsselsicherung") { statusValue(backupLabel) }
                LabeledContent("Wiederherstellungsschlüssel") { statusValue(recoveryLabel) }
            } header: {
                Text("Dieses Gerät")
            } footer: {
                Text("Nur gekürzte Kennung und Zustände. Nichts verlässt dieses iPhone.\n" + (inbox.keyStatus?.crossSigning.detail ?? ""))
            }

            if let status = inbox.keySetup, status.deviceSignatureWithoutRecovery {
                Section {
                    Text("Dieses Gerät ist nicht signiert. Für dieses Konto gibt es keine Wiederherstellung, mit der es sich signieren könnte. Richte unten eine Sicherung ein; danach signiert sich das Gerät.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("settings.keys.noRecoveryForSignature")
                } header: {
                    Text("Gerät nicht signiert")
                }
            }

            if let status = inbox.keySetup, status.canSetUpRecovery {
                Section {
                    Text("Mit einem Wiederherstellungsschlüssel bekommen neue Geräte deine Raumschlüssel. Pling zeigt ihn genau einmal; bewahre ihn in 1Password auf.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    Button("Sicherung einrichten …") {
                        Task { await inbox.beginRecoverySetup() }
                    }
                    .disabled(inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.setUp")
                    if let fortschritt = inbox.keySetupProgress {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(fortschritt).font(.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    if let fehler = inbox.keySetupError {
                        Text(fehler).font(.caption).foregroundStyle(Theme.error)
                            .accessibilityIdentifier("settings.keys.error")
                    }
                } header: {
                    Text("Einrichten")
                }
            }

            if let status = inbox.keySetup, status.needsRecoveryKeyOrSignature, !inbox.deviceKeyMismatch {
                Section {
                    Text(status.needsDeviceSignature
                         ? "Dieses Gerät ist noch nicht mit deinem Konto signiert. Öffne die Wiederherstellung mit deinem Schlüssel; danach signiert sich das Gerät selbst."
                         : "Dieses Gerät hat noch keine Raumschlüssel. Gib den Wiederherstellungsschlüssel ein, den du beim Einrichten gesichert hast.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    SecureField("Wiederherstellungsschlüssel", text: $eingabe)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings.keys.input")
                    Button(status.needsDeviceSignature ? "Gerät signieren" : "Wiederherstellen") {
                        Task {
                            if await inbox.recoverKeys(with: eingabe) { eingabe = "" }
                        }
                    }
                    .disabled(inbox.keySetupBusy || eingabe.isEmpty)
                    .accessibilityIdentifier("settings.keys.recover")
                    if let fehler = inbox.keySetupError {
                        Text(fehler).font(.caption).foregroundStyle(Theme.error)
                            .accessibilityIdentifier("settings.keys.error")
                    }
                } header: {
                    Text(status.needsDeviceSignature ? "Gerät signieren" : "Wiederherstellen")
                } footer: {
                    Text("Der Schlüssel wird nur für diese Anfrage benutzt. Pling speichert ihn nicht und zeigt ihn nicht im Protokoll.")
                }
            }

            if inbox.deviceKeyMismatch {
                Section {
                    Label(inbox.keySetupError ?? InboxModel.deviceKeyMismatchText,
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.error)
                        .accessibilityIdentifier("settings.keys.mismatch")
                    SecureField("Konto-Passwort (für das neue Gerät)", text: $reparaturPasswort)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings.keys.rebuildPassword")
                    Button("Gerät neu aufsetzen und signieren …") { zeigtReparatur = true }
                        .disabled(inbox.keySetupBusy || reparaturPasswort.isEmpty)
                        .accessibilityIdentifier("settings.keys.rebuild")
                } header: {
                    Text("Gerät lässt sich mit dem Schlüssel nicht signieren")
                } footer: {
                    Text("Pling meldet ein neues Gerät an und das alte ab. Vorher prüft die App, dass alle Raumschlüssel in der Sicherung liegen; ohne vollständige Sicherung wird nichts verändert. Die Raumschlüssel kommen mit deinem Wiederherstellungsschlüssel zurück.")
                }
            }

            if let status = inbox.keySetup, status.recovery == .enabled, status.backup == .disabled {
                Section {
                    Button("Schlüsselsicherung einschalten") { Task { await inbox.enableBackupsNow() } }
                        .disabled(inbox.keySetupBusy)
                        .accessibilityIdentifier("settings.keys.enableBackups")
                } footer: {
                    Text("Die Wiederherstellung ist vorhanden, aber dieser Server sichert noch keine Raumschlüssel.")
                }
            }

            if let warnung = inbox.deviceCleanupWarning {
                Section("Gerät nicht abgemeldet") {
                    Label(warnung, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.error)
                        .accessibilityIdentifier("settings.keys.cleanupWarning")
                }
                .listRowBackground(Theme.bgSurface)
            }

            if let warnung = inbox.resetProbeWarning {
                Section("Prüfgerät") {
                    Label(warnung, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.error)
                        .accessibilityIdentifier("settings.keys.resetProbeWarning")
                }
                .listRowBackground(Theme.bgSurface)
            }

            if inbox.keySetup != nil {
                Section {
                    SecureField("Alter Wiederherstellungsschlüssel", text: $alterSchluessel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Neuen Wiederherstellungsschlüssel erzeugen") { bestaetigung = .newKey }
                    .disabled(inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.newRecoveryKey")
                    Button("Mit altem Schlüssel erneuern") { bestaetigung = .withOldKey }
                    .disabled(alterSchluessel.isEmpty || inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.recoverAndReset")
                    SecureField("Konto-Passwort (nur für Identitäts-Reset)", text: $kontoPasswort)
                    Button("Identität zurücksetzen …", role: .destructive) { zeigtReset = true }
                        .disabled(inbox.keySetupBusy)
                        .accessibilityIdentifier("settings.keys.resetRecovery")
                } header: {
                    Text("Zurücksetzen")
                } footer: {
                    Text([RecoveryResetPath.newKey.warning, RecoveryResetPath.withOldKey.warning, RecoveryResetPath.identity.warning].joined(separator: "\n"))
                }
            }

            if let warning = inbox.duplicateKeyWarning {
                Section("Möglicher Identitätswechsel") {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.error)
                }
            }

            Section {
                LabeledContent("Ohne Schlüssel", value: "\(inbox.keyDiagnostics.total)")
                if inbox.keyDiagnostics.total > 0 {
                    ForEach(KeyFailure.allCases, id: \.self) { cause in
                        LabeledContent(cause.headline, value: "\(inbox.keyDiagnostics.counts[cause, default: 0])")
                            .font(.caption)
                    }
                    Button("Zähler zurücksetzen") { inbox.keyDiagnostics.clear() }
                        .accessibilityIdentifier("settings.keys.reset")
                }
            } header: {
                Text("Fehlende Schlüssel")
            } footer: {
                Text("Gezählt, wenn ein Chat in dieser Sitzung geöffnet war. Neue Zählung nach einem Neustart.")
            }
        }
        .listRowBackground(Theme.bgSurface)
        .scrollContentBackground(.hidden)
        .background(Theme.bgBase)
        .navigationTitle("Schlüssel")
        .navigationBarTitleDisplayMode(.inline)
        .task { await inbox.refreshKeyStatus() }
        .onDisappear {
            inbox.discardPendingRecoveryKey()
            reparaturPasswort = ""
        }
        .onChange(of: scenePhase) { _, neu in
            guard neu != .active else { return }
            inbox.discardPendingRecoveryKey()
            reparaturPasswort = ""
        }
        .alert(item: $bestaetigung) { pfad in
            Alert(title: Text(pfad.title), message: Text(pfad.warning),
                  primaryButton: .destructive(Text(pfad.title)) {
                      Task {
                          switch pfad {
                          case .newKey:
                              await inbox.resetRecoveryKey()
                          case .withOldKey:
                              if await inbox.recoverAndReset(oldKey: alterSchluessel) { alterSchluessel = "" }
                          case .identity:
                              break
                          }
                      }
                  }, secondaryButton: .cancel())
        }
        .alert("Gerätespeicher neu aufbauen?", isPresented: $zeigtReparatur) {
            Button("Abbrechen", role: .cancel) {
                inbox.discardPendingRecoveryKey()
                reparaturPasswort = ""
            }
            Button("Neu aufsetzen und signieren", role: .destructive) {
                Task {
                    _ = await inbox.repairDeviceSignature(password: reparaturPasswort)
                    reparaturPasswort = ""
                }
            }
        } message: {
            Text("Pling meldet ein neues Gerät an und meldet das alte ab. Die Raumschlüssel kommen mit deinem Wiederherstellungsschlüssel aus der Sicherung; vorher prüft die App, dass alle Raumschlüssel hochgeladen sind. Ohne vollständige Sicherung wird nichts verändert.")
        }
        .alert("Wiederherstellung neu aufsetzen?", isPresented: $zeigtReset) {
            Button("Abbrechen", role: .cancel) {}
            Button("Identität zurücksetzen", role: .destructive) {
                Task { _ = await inbox.resetIdentity(password: kontoPasswort); kontoPasswort = "" }
            }
        } message: {
            Text(RecoveryResetPath.identity.warning)
        }
        .sheet(isPresented: Binding(get: { inbox.newRecoveryKey != nil },
                                    set: { if !$0 { inbox.discardRecoveryKey() } })) {
            PhoneRecoveryKeySheet()
                .environment(inbox)
                .interactiveDismissDisabled()
        }
    }

    private var recoveryLabel: String {
        switch inbox.keySetup?.recovery {
        case .enabled: "Vorhanden"
        case .incomplete: "Vorhanden, hier nicht geöffnet"
        case .disabled: "Nicht eingerichtet"
        case .unknown, nil: "Unbekannt"
        }
    }

    private var crossSigningLabel: String {
        inbox.keyStatus?.crossSigning.label ?? KeyStatus.CrossSigning.unknown.label
    }

    private var identityLabel: String {
        inbox.keyStatus?.identity.label ?? KeyStatus.Identity.unknown.label
    }

    private var backupLabel: String {
        switch inbox.keyStatus?.backup {
        case .enabled: "Aktiv"
        case .creating: "Wird eingerichtet"
        case .downloading: "Wird geladen"
        case .disabled: "Aus"
        case .unknown, nil: "Unbekannt"
        }
    }

    /// The value column uses the theme's secondary color; the system's faint style misses 4.5:1 in light mode.
    private func statusValue(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.textSecondary)
    }
}

/// The one moment the key is visible on the iPhone.
private struct PhoneRecoveryKeySheet: View {
    @Environment(InboxModel.self) private var inbox
    @State private var gesichert = false
    @State private var rueckmeldung: String?

    private var schluessel: String { inbox.newRecoveryKey ?? "" }

    /// Expires after two minutes and stays on this device.
    private func kopiere(_ key: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": key]],
            options: [.expirationDate: Date().addingTimeInterval(120), .localOnly: true])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Dieser Schlüssel ist der einzige Weg zu deinen Raumschlüsseln auf einem neuen Gerät. Pling kann ihn nicht wiederherstellen und zeigt ihn nur jetzt.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                    Text((try? RecoveryKeyText.parse(schluessel).get().grouped) ?? schluessel)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgSurface))
                        .accessibilityIdentifier("settings.keys.value")
                    Button("Kopieren") {
                        kopiere(schluessel)
                        rueckmeldung = "Kopiert. Füge ihn in deinen Passwortmanager ein."
                    }
                    .accessibilityIdentifier("settings.keys.copy")
                    Button("1Password öffnen") {
                        kopiere(schluessel)
                        // 1Password hat keinen Weg, von außen einen Eintrag anzulegen. Der Knopf kopiert und öffnet die App.
                        guard let url = URL(string: "onepassword://") else { return }
                        UIApplication.shared.open(url) { geoeffnet in
                            rueckmeldung = geoeffnet
                                ? "Kopiert. Lege in 1Password einen Eintrag an und füge den Schlüssel ein."
                                : "1Password ließ sich nicht öffnen. Der Schlüssel ist kopiert, öffne 1Password selbst."
                        }
                    }
                    .accessibilityIdentifier("settings.keys.onePassword")
                    if let rueckmeldung {
                        Text(rueckmeldung).font(.caption).foregroundStyle(Theme.cyan)
                    }
                    Toggle("Ich habe den Schlüssel gesichert", isOn: $gesichert)
                        .accessibilityIdentifier("settings.keys.saved")
                    Button("Fertig") {
                        UIPasteboard.general.items = []
                        inbox.confirmRecoveryKeySaved()
                        gesichert = false
                        rueckmeldung = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!gesichert)
                    .accessibilityIdentifier("settings.keys.done")
                }
                .padding(20)
            }
            .background(Theme.bgBase)
            .navigationTitle("Wiederherstellungsschlüssel")
            .onDisappear { UIPasteboard.general.items = [] }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
