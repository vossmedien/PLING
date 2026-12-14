import CoreImage.CIFilterBuiltins
import MNCore
import MNMatrix
import MNWeb
import SwiftUI

/// iOS settings: focus profile, bridge connections, account and local features.
struct PhoneSettingsView: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var availability: [String: Bool] = [:]
    @State private var siriAktiv = SiriGrundlage.aktiv
    @State private var siriStatus = SiriGrundlage.status
    @State private var orphanCandidates: [RoomSummary] = []
    @State private var showCleanupSheet = false
    @State private var cleanupResult: String?
    @State private var scanningOrphans = false
    @State private var abmelden = false
    /// A login the user picked for "Neu verbinden": its credentials are replaced, its chats stay.
    @State private var relogin: BridgeLogin?
    @State private var reloginBridge: BridgeInfo?
    /// A login or a logged-out service waiting for its confirmation: logging out only hides, deleting is named apart.
    @State private var dienstEnde: PhoneDienstEnde?
    #if DEBUG
    @State private var debugNotifications = ProcessInfo.processInfo.environment["MN_DEBUG_NOTIFICATIONS"] == "1"
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section("Erscheinungsbild") {
                    ThemeAuswahl()
                    GlassSchalter()
                    RuhigeDarstellungSchalter()
                    GlitchStaerkeAuswahl()
                    AppToeneSchalter()
                    SendetonSchalter()
                    GlitchVorschau()
                        .frame(height: 230)
                        .listRowInsets(EdgeInsets())
                }
                .listRowBackground(Theme.bgSurface)

                Section("Eingabe") {
                    Toggle("Smileys automatisch umwandeln", isOn: Binding(
                        get: { UserDefaults.standard.object(forKey: SmileyWandler.einstellungSchluessel) as? Bool ?? true },
                        set: { UserDefaults.standard.set($0, forKey: SmileyWandler.einstellungSchluessel) }))
                        .accessibilityIdentifier("einstellungen.smileys")
                    Text("Aus Kürzeln wie (y), :) oder :heart: werden beim Tippen Emojis. Ein Backspace direkt danach oder ⌘Z stellt das Kürzel wieder her.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)

                Section("Webseiten") {
                    Toggle("Werbung blocken", isOn: Binding(
                        get: { WebAdBlockSettings.shared.globalEnabled },
                        set: { WebAdBlockSettings.shared.globalEnabled = $0 }))
                        .accessibilityIdentifier("einstellungen.werbeblocker")
                    Text("Gilt für die Anmeldefenster der Dienste. Anmeldung und Captcha bleiben frei.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)

                Section("Posteingang") {
                    Toggle("Ungelesene Chats im Abschnitt „Neu“ oben zeigen", isOn: Binding(
                        get: { inbox.preferences.unreadSection },
                        set: { inbox.preferences.unreadSection = $0 }))
                        .accessibilityIdentifier("einstellungen.neuAbschnitt")
                    Text("Der Abschnitt lässt sich in der Chatliste einklappen; stumme und archivierte Chats zählen nicht als neu.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    NavigationLink {
                        Form { LabelVerwaltung(preferences: inbox.preferences) }
                            .scrollContentBackground(.hidden)
                            .background(Theme.bgBase)
                            .navigationTitle("Labels")
                    } label: {
                        LabeledContent("Labels", value: inbox.preferences.labels.istLeer ? "Keine"
                                       : "\(inbox.preferences.labels.labels.count)")
                    }
                    .accessibilityIdentifier("einstellungen.labels")
                }
                .listRowBackground(Theme.bgSurface)

                Section("Fokus-Profil") {
                    Picker("Aktives Profil", selection: Binding(get: { inbox.preferences.activeProfileID ?? "" },
                                                                set: { inbox.preferences.activeProfileID = $0.isEmpty ? nil : $0 })) {
                        Text("Alle Dienste").tag("")
                        ForEach(inbox.preferences.profiles) { Text($0.name).tag($0.id) }
                    }
                    Text("Der Posteingang zeigt nur Chats der Dienste des aktiven Profils.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)

                Section("Was gilt wo") {
                    LabeledContent("Alle Geräte", value: "Stumm, Anheften, Archiv, gelesen")
                    Text("Dazu Schlummern, Lesezeichen, Personen-Verknüpfungen, Folgen-Entscheidungen, Fokusprofile, Filter-Reihenfolge, Reaktions-Favoriten und geplante Nachrichten. Gesendet wird eine geplante Nachricht nur von dem Gerät, das sie geplant hat.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    LabeledContent("Nur dieses Gerät", value: "Mitteilungspause, Entwürfe")
                    Text("Dazu Darstellung, Sprachtempo und GIF-Verlauf. Einstellungen reisen als Kontodaten über deinen Matrix-Server; Nachrichtentexte sind nie dabei.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)

                Section("Mitteilungen") {
                    NavigationLink("Dienste, Chat-Typen und Nachrichtentext") { PhoneNotificationsView() }
                        .accessibilityIdentifier("einstellungen.mitteilungen")
                }
                .listRowBackground(Theme.bgSurface)

                Section("Siri") {
                    Toggle("Siri verwenden", isOn: Binding(
                        get: { siriAktiv },
                        set: { neu in
                            siriAktiv = neu
                            SiriGrundlage.aktiv = neu
                            // The one place the app asks: turning the switch on. An already granted permission needs
                            // no second prompt; otherwise the system asks now. Off only stops the app's use.
                            if neu, SiriGrundlage.status == .authorized {
                                siriStatus = .authorized
                            } else if neu {
                                SiriGrundlage.frageAutorisierung { status in
                                    siriStatus = status
                                    if status != .authorized {
                                        siriAktiv = false
                                        SiriGrundlage.aktiv = false
                                    }
                                }
                            }
                        }))
                        .accessibilityIdentifier("einstellungen.siri")
                    LabeledContent("Status") {
                        statusValue(SiriGrundlage.statusText(siriStatus))
                            .accessibilityIdentifier("einstellungen.siri.status")
                    }
                    Text("Erst mit diesem Schalter fragt Pling nach der Siri-Erlaubnis. Apple verarbeitet deine Äußerung zur Spracherkennung, soweit sie nicht auf dem Gerät erfolgt; bei einer diktierten Nachricht gehört der Nachrichtentext dazu. Pling erhält den erkannten Text und sendet ihn erst über deinen Matrix-Server. Einen bestehenden Chatverlauf liest Siri dabei nicht.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    #if DEBUG
                    // Lab only: the invented intent of `MN_DEBUG_SIRI_PROBE` runs through the delegate hook once.
                    LabeledContent("Labor: Handler-Aufrufe") {
                        statusValue("\(SiriZaehler.stand)")
                            .accessibilityIdentifier("einstellungen.siri.zaehler")
                    }
                    LabeledContent("Labor: abgewiesen") {
                        statusValue("\(SiriZaehler.abgewiesen)")
                            .accessibilityIdentifier("einstellungen.siri.abgewiesen")
                    }
                    #endif
                }
                .listRowBackground(Theme.bgSurface)

                Section {
                    ForEach(BridgeInfo.all) { bridge in
                        let available = availability[bridge.id] ?? bridge.isAvailable
                        if available, let client = inbox.provisioning(bridge: bridge.id) {
                            NavigationLink {
                                // A logged-out login is gone at the bridge (`login_id` would answer 404), so this
                                // is a fresh login; the same account gets its login ID and its hidden chats back.
                                PhoneBridgeLoginView(bridge: bridge, client: client)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bridge.network.displayName).font(.body.weight(.semibold))
                                    if inbox.disconnectedNetworks.contains(bridge.network) {
                                        Text(Self.getrenntHinweis).font(.caption).foregroundStyle(Theme.error)
                                    } else if inbox.verbindungGestoert(bridge.network) {
                                        Text(Self.gestoertHinweis).font(.caption).foregroundStyle(Theme.error)
                                    } else {
                                        Text(bridge.hint).font(.caption).foregroundStyle(Theme.textSecondary)
                                    }
                                }
                            }
                            .contextMenu {
                                Button("Alles als gelesen markieren") {
                                    Task { await inbox.markAllRead(for: bridge.network) }
                                }
                                ForEach(inbox.logins(for: bridge.network), id: \.loginID) { login in
                                    Button("„\(login.shortName)“ neu verbinden …") {
                                        reloginBridge = bridge
                                        relogin = login
                                    }
                                }
                                endeMenue(bridge.network)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bridge.network.displayName).font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                                Text(bridge.hint).font(.caption).foregroundStyle(Theme.textSecondary)
                                if inbox.disconnectedNetworks.contains(bridge.network) {
                                    Text(Self.getrenntHinweis).font(.caption).foregroundStyle(Theme.error)
                                } else if inbox.verbindungGestoert(bridge.network) {
                                    Text(Self.gestoertHinweis).font(.caption).foregroundStyle(Theme.error)
                                }
                                Text("Bridge ist auf dem Server nicht aktiv.").font(.caption2).foregroundStyle(Theme.error)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("dienst.\(bridge.network.rawValue)")
                            // Ending a login or deleting stays reachable; the bridge itself answers when it runs.
                            .contextMenu { endeMenue(bridge.network) }
                        }
                    }
                } header: {
                    Text("Dienste verbinden")
                } footer: {
                    Text("Das iPhone zeigt die Chat-Ansicht. Web-Konten und die Standardansicht je Dienst stellst du auf dem Mac ein; ein Dienst mit beiden Seiten bleibt dort eine Kachel.")
                }
                .listRowBackground(Theme.bgSurface)

                Section("Konto") {
                    LabeledContent("Angemeldet als", value: inbox.userID ?? "–")
                    Button("Abmelden …", role: .destructive) { abmelden = true }
                        .accessibilityIdentifier("einstellungen.abmelden")
                }
                .listRowBackground(Theme.bgSurface)

                Section("Lokal") {
                    LabeledContent("Gespeicherte Nachrichten", value: "\(inbox.bookmarks.count)")
                    Button("Filter-Reihenfolge zurücksetzen") { inbox.preferences.resetFilterOrder() }
                        .disabled(inbox.preferences.filterOrder.istStandard)
                        .accessibilityIdentifier("einstellungen.filterReihenfolge")
                    Button(scanningOrphans ? "Bridge-Chats werden geprüft …" : "Leere bzw. verwaiste Bridge-Chats aufräumen …") {
                        Task {
                            scanningOrphans = true
                            orphanCandidates = await inbox.findOrphanedBridgeChats()
                            scanningOrphans = false
                            cleanupResult = orphanCandidates.isEmpty ? "Keine verwaisten Bridge-Chats gefunden." : nil
                            showCleanupSheet = !orphanCandidates.isEmpty
                        }
                    }
                    .disabled(scanningOrphans)
                    .accessibilityIdentifier("einstellungen.verwaisteChats")
                    if let cleanupResult {
                        Text(cleanupResult)
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("einstellungen.verwaisteChats.ergebnis")
                    }
                    Text("Nur Bridge-Chats, die du bereits verlassen hast und die Pling als beigetreten kannte. Du wählst jeden Chat einzeln aus; entfernt wird nur nach Bestätigung.")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)

                Section("Schlüssel") {
                    if let warning = inbox.duplicateKeyWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(Theme.error)
                    }
                    LabeledContent("Identität") { statusValue(identityLabel) }
                    LabeledContent("Cross-Signing") { statusValue(crossSigningLabel) }
                    LabeledContent("Schlüsselsicherung") { statusValue(backupLabel) }
                    LabeledContent("Wiederherstellungsschlüssel") { statusValue(recoveryShortLabel) }
                    NavigationLink("Schlüssel und Sicherung") { PhoneKeySettingsView() }
                        .accessibilityIdentifier("einstellungen.schluessel")
                    Text("Nur gekürzte Kennung und Zustände. Nichts verlässt dieses iPhone.")
                        .font(.caption2).foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgSurface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bgBase)
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .themeNavigationKopf()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    GlitchTitel("Einstellungen").font(.system(size: 17, weight: .bold, design: .monospaced))
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { dismiss() } }
            }
            .task {
                for bridge in BridgeInfo.all {
                    guard let client = inbox.provisioning(bridge: bridge.id) else { availability[bridge.id] = false; continue }
                    availability[bridge.id] = (try? await client.flows()) != nil
                }
                await inbox.refreshKeyStatus()
                // The user may have answered or changed the permission in the iOS settings meanwhile.
                siriStatus = SiriGrundlage.status
                siriAktiv = SiriGrundlage.aktiv
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    siriStatus = SiriGrundlage.status
                    siriAktiv = SiriGrundlage.aktiv
                }
            }
            .alert("Vom Posteingang abmelden?", isPresented: $abmelden) {
                Button("Abbrechen", role: .cancel) {}
                Button("Abmelden", role: .destructive) {
                    Task { await inbox.logout(); dismiss() }
                }
            } message: {
                Text("Die Sitzung wird beendet; lokal gespeicherte Chats dieses Geräts werden gelöscht.")
            }
            #if DEBUG
            .navigationDestination(isPresented: $debugNotifications) { PhoneNotificationsView() }
            #endif
        }
        .glitchWurzel()
        .themeWurzel()
        .sheet(isPresented: $showCleanupSheet) {
            ChatCleanupSheet(candidates: orphanCandidates) { ids in
                await inbox.removeOrphanedBridgeChats(ids)
            }
        }
        .confirmationDialog(dienstEnde?.titel ?? "", isPresented: endeBinding, titleVisibility: .visible,
                            presenting: dienstEnde) { ende in
            if let login = ende.login {
                // Only the deletion is red: logging out hides the chats and the same account brings them back.
                Button("Abmelden (Chats ausblenden)") { Task { await inbox.logout(login) } }
            }
            Button("Chats entfernen und Daten löschen", role: .destructive) {
                Task {
                    if let login = ende.login {
                        await inbox.removeAndDelete(login)
                    } else {
                        // Asks the bridge first: a login made meanwhile on another device stays untouched.
                        await inbox.removeLoggedOutService(ende.network)
                    }
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { ende in
            Text(ende.hinweis)
        }
        .sheet(item: $relogin) { login in
            NavigationStack {
                if let reloginBridge, let client = inbox.provisioning(bridge: reloginBridge.id) {
                    PhoneBridgeLoginView(bridge: reloginBridge, client: client, relogin: login)
                }
            }
        }
    }

    private static let getrenntHinweis = "Abgemeldet – die Chats sind ausgeblendet. „Neu verbinden“ holt sie zurück; lange drücken für „Entfernen und Daten löschen“."
    /// The bridge stopped listing a login, but nothing proves a logout: the chats stay visible.
    private static let gestoertHinweis = "Verbindung gestört – neu verbinden. Die Chats bleiben sichtbar."

    /// The end choices of one service: each login on its own, or the whole service once it is logged out.
    @ViewBuilder
    private func endeMenue(_ network: Network) -> some View {
        let logins = inbox.logins(for: network)
        if !logins.isEmpty {
            Divider()
            ForEach(logins, id: \.loginID) { login in
                Button("„\(login.shortName)“ abmelden oder entfernen …", role: .destructive) {
                    dienstEnde = PhoneDienstEnde(network: network, login: login,
                                                 name: "\(network.displayName) \(login.shortName)")
                }
            }
        }
        // A kept login the bridge cannot load ends locally (`InboxModel.endLogin`); the whole service is offered too,
        // but only while the bridge names no login of it (`dienstEntfernbar`), otherwise the removal ends nothing.
        if inbox.dienstEntfernbar(network) {
            Divider()
            Button("Entfernen und Daten löschen …", role: .destructive) {
                dienstEnde = PhoneDienstEnde(network: network, login: nil, name: network.displayName)
            }
        }
    }

    private var endeBinding: Binding<Bool> {
        Binding(get: { dienstEnde != nil }, set: { if !$0 { dienstEnde = nil } })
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

    private var recoveryShortLabel: String {
        switch inbox.keySetup?.recovery {
        case .enabled: "Vorhanden"
        case .incomplete: "Nicht geöffnet"
        case .disabled: "Nicht eingerichtet"
        case .unknown, nil: "Unbekannt"
        }
    }

    /// The value column uses the theme's secondary color; the system's faint style misses 4.5:1 in light mode.
    private func statusValue(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.textSecondary)
    }
}

/// Wofür MessingNo sich meldet, je Dienst und Chat-Typ.
private struct PhoneNotificationsView: View {
    @Environment(InboxModel.self) private var inbox

    var body: some View {
        Form {
            MitteilungenAuswahl(inbox: inbox)
                .listRowBackground(Theme.bgSurface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bgBase)
        .navigationTitle("Mitteilungen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                GlitchTitel("Mitteilungen").font(.system(size: 17, weight: .bold, design: .monospaced))
            }
        }
        .task { await inbox.reloadNotificationPolicy() }
    }
}

struct PhoneBridgeLoginView: View {
    /// Held in state: the navigation destination is built anew with every update of the list behind it,
    /// and a new model would fall back to the first step while the user is typing.
    @State private var login: BridgeLoginModel
    @Environment(InboxModel.self) private var inbox
    @State private var values: [String: String] = [:]
    @State private var missingLabel: String?
    @FocusState private var focusedField: String?

    private var isInWebLogin: Bool {
        if case .webLogin = login.phase { true } else { false }
    }

    init(bridge: BridgeInfo, client: BridgeProvisioningClient, relogin: BridgeLogin? = nil,
         labLogin: BridgeLoginModel? = nil) {
        _login = State(initialValue: labLogin ?? BridgeLoginModel(bridge: bridge, client: client, relogin: relogin))
        labPrepared = labLogin != nil
    }

    /// Lab only: the state was prepared (invented), so the view must not start a login or cancel one.
    private var labPrepared = false

    var body: some View {
        Group {
            switch login.phase {
            case .loading:
                ProgressView("Einen Moment …").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .chooseFlow(let flows):
                List(flows, id: \.id) { flow in
                    Button {
                        Task { await login.choose(flow) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(login.title(of: flow)).font(.body.weight(.semibold))
                            if let d = login.detail(of: flow) { Text(d).font(.caption).foregroundStyle(Theme.textSecondary) }
                        }
                    }
                }
            case .input(let prompt, let fields):
                Form {
                    if let prompt {
                        Text(BridgeText.formatted(prompt)).font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(fields) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(field.label).font(.footnote.weight(.medium))
                            Group {
                                if !field.options.isEmpty {
                                    Picker(field.label, selection: binding(field.id, default: field.defaultValue)) {
                                        ForEach(field.options, id: \.self) { Text($0).tag($0) }
                                    }
                                    .labelsHidden()
                                } else if field.isSecret {
                                    SecureField("", text: binding(field.id), prompt: Text(field.placeholder ?? "Wert einfügen"))
                                } else {
                                    TextField("", text: binding(field.id), prompt: Text(field.placeholder ?? "Wert einfügen"))
                                }
                            }
                            .keyboardType(field.isPhoneNumber ? .phonePad : .default)
                            .focused($focusedField, equals: field.id)
                            .glitchEingabefeld(fokus: focusedField == field.id, text: values[field.id] ?? "")
                            .onSubmit { submit(fields) }
                            .submitLabel(.go)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel(field.label)
                            .accessibilityIdentifier("login.field.\(field.id)")
                            if let help = field.help {
                                Text(help).font(.caption2).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    if let missingLabel {
                        Text("Bitte \(missingLabel) ausfüllen.").font(.footnote).foregroundStyle(Theme.error)
                    }
                    Button("Weiter") { submit(fields) }
                        .accessibilityIdentifier("login.submit")
                }
                .onAppear { focusFirst(in: fields) }
                .onChange(of: fields) { _, new in focusFirst(in: new) }
            case .webLogin(let request):
                BridgeWebLoginView(login: login, request: request)
                    .padding(.horizontal, 12).padding(.top, 8)
            case .display(let kind, let data, let instructions):
                VStack(spacing: 14) {
                    if kind == "qr", let image = Self.qr(data) {
                        Image(uiImage: image).interpolation(.none).resizable().frame(width: 240, height: 240)
                            .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                    } else if !data.isEmpty {
                        Text(data).font(.system(size: 26, weight: .bold, design: .monospaced)).multilineTextAlignment(.center)
                    }
                    Text(BridgeText.formatted([instructions ?? login.bridge.hint, login.displayNote(for: kind)].joined(separator: "\n\n")))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                    ProgressView("Warte auf Bestätigung …")
                }
                .padding()
            case .unsupported(let message), .failed(let message):
                VStack(spacing: 12) {
                    Text(message).font(.footnote).foregroundStyle(Theme.error).multilineTextAlignment(.center)
                    if let detail = login.errorDetail {
                        DisclosureGroup("Details") {
                            Text(detail).font(.caption2.monospaced()).foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                        }
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("login.details")
                    }
                    Button("Erneut versuchen") { Task { await login.begin() } }
                        .accessibilityIdentifier("login.retry")
                    if login.reloginLoginID != nil {
                        Text("Melde dich mit demselben Konto an: Die Anmeldung ersetzt nur dieses Konto, seine Chats bleiben erhalten. Ein anderes Konto ersetzt dieses und meldet es ab.")
                            .font(.caption2).foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding()
            case .done(let message):
                Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.lime)
                    .padding()
            }
        }
        .navigationTitle(login.bridge.network.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isInWebLogin) // a swipe on the page must not end a sign-in halfway
        .task {
            guard !labPrepared else { return }
            // The login this flow brings shows up at once ("Chats folgen"), also when the bridge answers late.
            inbox.merkeVerbindungsbeginn(login.bridge.network)
            await login.begin()
        }
        .onChange(of: login.phase) { _, phase in
            if case .done = phase { inbox.markBridgeConnected(login.bridge.network) }
        }
        .onDisappear { if !labPrepared { login.cancel() } }
    }

    private func submit(_ fields: [BridgeLoginModel.Field]) {
        if let empty = fields.first(where: {
            $0.isRequired && $0.defaultValue == nil && (values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            missingLabel = empty.label
            focusedField = empty.id
            return
        }
        missingLabel = nil
        Task { await login.submit(values) }
    }

    /// Ask for the first (or still empty required) field once the new step is on screen.
    private func focusFirst(in fields: [BridgeLoginModel.Field]) {
        let next = fields.first {
            $0.isRequired && (values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? fields.first
        guard let id = next?.id else { return }
        missingLabel = nil
        DispatchQueue.main.async { focusedField = id }
    }

    private func binding(_ id: String, default fallback: String? = nil) -> Binding<String> {
        Binding(get: { values[id] ?? fallback ?? "" }, set: { values[id] = $0 })
    }

    private static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// One login, or a logged-out service, between its menu entry and the confirmation. The dialog names exactly what
/// each choice does: "Abmelden" hides the chats until the same account returns, the deletion leaves them.
private struct PhoneDienstEnde: Identifiable {
    let network: Network
    let login: BridgeLogin?
    let name: String

    var id: String { "\(network.rawValue)/\(login?.loginID ?? "")" }

    var titel: String {
        login == nil ? "„\(name)“ – Chats entfernen und Daten löschen?" : "„\(name)“ abmelden oder entfernen?"
    }

    var hinweis: String {
        let web = " Ein Web-Konto auf dem Mac bleibt unberührt."
        guard login != nil else {
            return "Die ausgeblendeten Chats von \(network.displayName) werden verlassen und mit den Daten dieses Geräts gelöscht. Das lässt sich nicht rückgängig machen." + web
        }
        return "„Abmelden“ beendet die Anmeldung und blendet die Chats dieses Kontos aus; sie kommen zurück, wenn du dasselbe Konto neu verbindest. „Chats entfernen und Daten löschen“ verlässt sie und löscht ihre Daten auf diesem Gerät." + web
    }
}
