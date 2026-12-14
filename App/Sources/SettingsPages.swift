import AppKit
import MNCore
import MNMatrix
import MNWeb
import SwiftUI
import UserNotifications

// MARK: - Darstellung

/// Theme, Glass und „Ruhige Darstellung“ mit Live-Vorschau der echten Bausteine.
struct AppearanceSettingsPage: View {
    var body: some View {
        Form {
            Section {
                ThemeAuswahl()
            } header: {
                Text("Erscheinungsbild")
            }

            Section {
                GlassSchalter()
                RuhigeDarstellungSchalter()
                GlitchStaerkeAuswahl()
                AppToeneSchalter()
                SendetonSchalter()
            }

            Section {
                GlitchVorschau()
                    .frame(height: 250)
            } header: {
                Text("Vorschau")
            } footer: {
                Text("Nachrichtentext bewegt sich nie, auch nicht während eines Effekts.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Allgemein

/// Überblick über den Posteingang, Mitteilungsstatus und App-Info.
struct GeneralSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var notificationStatusLoaded = false
    @State private var showConnect = false
    @State private var showCleanupSheet = false
    @State private var orphanCandidates: [RoomSummary] = []
    @State private var scanningOrphans = false
    @State private var cleanupResult: String?
    @AppStorage(SmileyWandler.einstellungSchluessel) private var smileysAn = true

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Circle().fill(stateColor).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stateTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text(stateDetail).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if !model.inbox.isConfigured {
                        Button("Verbinden …") { showConnect = true }
                    }
                }
                LabeledContent("Chats", value: "\(model.inbox.rooms.count)")
                LabeledContent("Ungelesen", value: "\(model.inbox.totalUnread)")
                LabeledContent("Verbundene Dienste", value: "\(model.inbox.connectedNetworks.count)")
                LabeledContent("Aktives Profil", value: model.inbox.preferences.activeProfile?.name ?? "Alle Dienste")
                Button("Filter-Reihenfolge zurücksetzen") { model.inbox.preferences.resetFilterOrder() }
                    .disabled(model.inbox.preferences.filterOrder.istStandard)
                    .accessibilityIdentifier("einstellungen.filterReihenfolge")
                Toggle("Ungelesene Chats im Abschnitt „Neu“ oben zeigen", isOn: Binding(
                    get: { model.inbox.preferences.unreadSection },
                    set: { model.inbox.preferences.unreadSection = $0 }))
                    .accessibilityIdentifier("einstellungen.neuAbschnitt")
            } header: {
                Text("Posteingang")
            } footer: {
                footnote("Der Posteingang bündelt alle Chats in einem Fenster. Dienste verbindest du auf der Seite „Dienste“, weitere Web-Konten auf der Seite „Konten“.")
            }

            Section {
                Toggle("Smileys automatisch umwandeln", isOn: $smileysAn)
                    .accessibilityIdentifier("einstellungen.smileys")
                Text("Aus Kürzeln wie (y), :) oder :heart: werden beim Tippen Emojis. Ein Backspace direkt danach oder ⌘Z stellt das Kürzel wieder her.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Eingabe")
            } footer: {
                footnote("Gilt für neue Nachrichten, Antworten und Bearbeiten – nicht für Suchfelder. In Adressen, Code und Uhrzeiten bleibt alles, wie du es tippst.")
            }

            Section {
                LabeledContent("Alle Geräte", value: "Stumm, Anheften, Archiv, gelesen")
                Text("Schlummern, Lesezeichen, Personen, Folgen, Fokusprofile, Filter- und Leisten-Reihenfolge, Reaktions-Favoriten, geplante Nachrichten (gesendet vom planenden Gerät).")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Nur dieses Gerät", value: "Mitteilungspause, Entwürfe")
                Text("Darstellung, Listenbreite, Filter-Auswahl, „Neu“-Abschnitt, Sprachtempo, GIF-Verlauf, Menüleistenfilter.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Was gilt wo")
            } footer: {
                footnote("Einstellungen reisen als Kontodaten über deinen Matrix-Server. Nachrichtentexte sind nie dabei.")
            }

            Section {
                LabeledContent("Status", value: notificationLabel)
                if notificationStatusLoaded, notificationStatus == .notDetermined {
                    Button("Mitteilungen erlauben") { Task { await requestNotifications() } }
                }
            } header: {
                Text("Mitteilungen")
            } footer: {
                footnote(notificationStatus == .denied
                         ? "Mitteilungen sind für Pling ausgeschaltet. Erlaube sie in den Systemeinstellungen unter „Mitteilungen › Pling“."
                         : "Pling meldet neue Nachrichten auch dann, wenn das Hauptfenster geschlossen ist.")
            }

            Section {
                Button(scanningOrphans ? "Bridge-Chats werden geprüft …" : "Leere bzw. verwaiste Bridge-Chats aufräumen …") {
                    Task {
                        scanningOrphans = true
                        orphanCandidates = await model.inbox.findOrphanedBridgeChats()
                        scanningOrphans = false
                        cleanupResult = orphanCandidates.isEmpty ? "Keine verwaisten Bridge-Chats gefunden." : nil
                        showCleanupSheet = !orphanCandidates.isEmpty
                    }
                }
                .disabled(scanningOrphans)
                .accessibilityIdentifier("einstellungen.verwaisteChats")
                if let cleanupResult {
                    Text(cleanupResult)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("einstellungen.verwaisteChats.ergebnis")
                }
            } header: {
                Text("Aufräumen")
            } footer: {
                footnote("Nur Bridge-Chats, die du bereits verlassen hast und die Pling als beigetreten kannte. Du wählst jeden Chat einzeln aus; entfernt wird nur nach Bestätigung, und der Verlauf auf diesem Konto ist danach nicht mehr abrufbar.")
            }

            PlingUeberSektion(version: Self.version)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await refreshNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshNotifications() }
        }
        .sheet(isPresented: $showConnect) { ConnectServiceSheet() }
        .sheet(isPresented: $showCleanupSheet) {
            ChatCleanupSheet(candidates: orphanCandidates) { ids in
                await model.inbox.removeOrphanedBridgeChats(ids)
            }
        }
    }

    private var stateTitle: String {
        switch model.inbox.state {
        case .signedOut: "Posteingang nicht verbunden"
        case .connecting: "Verbindung wird aufgebaut"
        case .ready: "Posteingang verbunden"
        case .offline: "Posteingang offline"
        }
    }

    private var stateDetail: String {
        switch model.inbox.state {
        case .signedOut: "Verbinde einen Dienst, um seine Chats nativ in Pling zu lesen."
        case .connecting: "Einen Moment …"
        case .ready: model.inbox.userID.map { "Angemeldet als \($0)" } ?? "Bereit"
        case .offline(let message): message
        }
    }

    private var stateColor: Color {
        switch model.inbox.state {
        case .signedOut: Theme.textSecondary.opacity(0.5)
        case .connecting: Theme.cyan
        case .ready: Theme.lime
        case .offline: Theme.error
        }
    }

    private var notificationLabel: String {
        guard notificationStatusLoaded else { return "Wird geprüft …" }
        switch notificationStatus {
        case .authorized: return "Erlaubt"
        case .provisional: return "Eingeschränkt erlaubt"
        case .denied: return "Nicht erlaubt"
        case .notDetermined: return "Noch nicht gefragt"
        default: return "Unbekannt"
        }
    }

    private func refreshNotifications() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
        notificationStatusLoaded = true
    }

    private func requestNotifications() async {
        _ = await model.notifications.requestAuthorization()
        await refreshNotifications()
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Mitteilungen

/// Wofür MessingNo sich meldet, je Dienst und Chat-Typ.
struct NotificationsSettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            MitteilungenAuswahl(inbox: model.inbox)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await model.inbox.reloadNotificationPolicy() }
    }
}

// MARK: - Dienste

/// Verbundene Dienste trennen, noch nicht verbundene Dienste einrichten.
struct ServicesSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var pendingDisconnect: Network?
    @State private var pendingDelete: Network?
    @State private var showConnect = false

    private var connected: [Network] { model.inbox.connectedServices }
    private var disconnected: [Network] { model.inbox.disconnectedNetworks }
    private var available: [Network] {
        Network.allCases.filter { $0 != .matrix && !connected.contains($0) && !disconnected.contains($0) }
    }

    var body: some View {
        Form {
            Section {
                if model.dienstKacheln.isEmpty {
                    Text("Noch kein Dienst da. Verbinde unten einen Dienst oder füge unter „Konten“ ein Web-Konto hinzu.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.dienstKacheln) { kachel in
                    HStack(spacing: 10) {
                        ServiceTile(service: kachel.network.flatMap { ServiceCatalog.service(id: $0.serviceID) }
                                        ?? kachel.konto?.service,
                                    size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(dienstName(kachel))
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            Text(dienstDetail(kachel))
                                .font(.system(size: 11))
                                .foregroundStyle(webAbgemeldet(kachel) ? Theme.error : Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("dienst.detail.\(kachel.dienstSchluessel)")
                        }
                        Spacer(minLength: 8)
                        if let konto = kachel.konto, webAbgemeldet(kachel) {
                            Button("Neu anmelden") { model.neuAnmelden(konto.id) }
                                .accessibilityIdentifier("dienst.neuAnmelden.\(kachel.dienstSchluessel)")
                        }
                        if kachel.hatBeideSeiten {
                            Picker("Standardansicht", selection: ansichtBindung(kachel)) {
                                Text("Chat").tag(DienstAnsicht.chat)
                                Text("Web").tag(DienstAnsicht.web)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 118)
                            .accessibilityIdentifier("dienst.ansicht.\(kachel.dienstSchluessel)")
                        } else {
                            Text(kachel.hatNativ ? "Nur Chat" : "Nur Web")
                                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            } header: {
                Text("Standardansicht")
            } footer: {
                footnote("Antippen öffnet die gewählte Ansicht; der Umschalter im Kopf erreicht die andere. Ohne Web-Konto bzw. ohne native Verbindung gibt es nur eine Ansicht, und die Kachel bietet das Ergänzen der fehlenden Seite an.")
            }

            Section {
                if connected.isEmpty {
                    Text("Noch kein Dienst verbunden. Wähle unten einen Dienst aus, um seine Chats in den Posteingang zu holen.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(connected, id: \.self) { network in
                    HStack(spacing: 10) {
                        ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(network.displayName)
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            // A login the bridge stopped listing without a proven logout: the chats stay, the row says
                            // what is wrong and "Verwalten" holds the way back.
                            if model.inbox.verbindungGestoert(network) {
                                Text("Verbindung gestört – neu verbinden. Die Chats bleiben sichtbar (\(chatCountText(network))).")
                                    .font(.system(size: 11)).foregroundStyle(Theme.error)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("gestoert.\(network.rawValue)")
                            } else {
                                Text(chatCountText(network))
                                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Menu {
                            ForEach(model.inbox.logins(for: network), id: \.loginID) { login in
                                Button("„\(login.shortName)“ neu verbinden …") {
                                    model.connectService(bridgeID: bridgeID(for: network), reloginID: login.loginID)
                                }
                            }
                            if model.inbox.logins(for: network).isEmpty {
                                Button("Neu verbinden …") { showConnect = true }
                            }
                            Divider()
                            Button("Abmelden (Chats ausblenden)") { pendingDisconnect = network }
                            Button("Entfernen und Daten löschen", role: .destructive) { pendingDelete = network }
                        } label: {
                            Text("Verwalten")
                        }
                        .fixedSize()
                        .accessibilityIdentifier("manage.\(network.rawValue)")
                    }
                }
            } header: {
                Text("Verbunden")
            } footer: {
                footnote("Abmelden beendet die Anmeldung bei der Bridge; die Chats bleiben auf dem Server und kommen nach einer erneuten Anmeldung desselben Kontos zurück. „Entfernen und Daten löschen“ verlässt die Chats zusätzlich und entfernt sie mit den Daten auf diesem Gerät.")
            }

            if !disconnected.isEmpty {
                Section {
                    ForEach(disconnected, id: \.self) { network in
                        HStack(spacing: 10) {
                            ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: 24)
                                .opacity(0.55)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(network.displayName)
                                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                                Text("Abgemeldet. Die Chats sind ausgeblendet; „Neu verbinden“ holt sie zurück, „Entfernen und Daten löschen“ verlässt sie und löscht ihre Daten auf diesem Gerät.")
                                    .font(.system(size: 11)).foregroundStyle(Theme.error)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            // A logged-out login is gone at the bridge, so this is a fresh login. The same account
                            // gets the same login ID back, and its hidden chats return with it.
                            Button("Neu verbinden …") { model.connectService(bridgeID: bridgeID(for: network)) }
                                .accessibilityIdentifier("reconnect.\(network.rawValue)")
                            // The hidden chats stay on the server until this explicit, separately named choice.
                            Button("Entfernen und Daten löschen …", role: .destructive) { pendingDelete = network }
                                .accessibilityIdentifier("delete.\(network.rawValue)")
                        }
                    }
                } header: {
                    Text("Getrennt")
                } footer: {
                    footnote("Der letzte bestätigte Stand bleibt bei einem Aussetzer erhalten. Erst eine belegte Abmeldung führt hierher.")
                }
            }

            Section {
                if available.isEmpty {
                    Text("Alle Dienste sind verbunden.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                ForEach(available, id: \.self) { network in
                    HStack(spacing: 10) {
                        ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: 24)
                            .opacity(0.55)
                        Text(network.displayName)
                            .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: 8)
                        Button("Verbinden …") { showConnect = true }
                            .accessibilityIdentifier("connect.\(network.rawValue)")
                    }
                }
            } header: {
                Text("Noch nicht verbunden")
            } footer: {
                footnote("Verbinden richtet den Dienst über die Pling-Bridge ein. Danach erscheinen seine Chats nativ im Posteingang – alternativ bleibt die Web-Ansicht unter „Konten“.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .sheet(isPresented: $showConnect) { ConnectServiceSheet() }
        .alert(disconnectTitle, isPresented: disconnectBinding, presenting: pendingDisconnect) { network in
            Button("Abbrechen", role: .cancel) { pendingDisconnect = nil }
            Button("Abmelden", role: .destructive) {
                Task { await model.inbox.disconnect(network) }
                pendingDisconnect = nil
            }
        } message: { network in
            Text("Die Chats von \(network.displayName) verschwinden aus dem Posteingang. Die Anmeldung bei der Bridge wird beendet; nach einer erneuten Anmeldung desselben Kontos kommen sie zurück.")
        }
        .alert(deleteTitle, isPresented: deleteBinding, presenting: pendingDelete) { network in
            Button("Abbrechen", role: .cancel) { pendingDelete = nil }
            Button("Native Chats entfernen und Daten löschen", role: .destructive) {
                // A logged-out service asks the bridge first: a login from another device is never ended here.
                let getrennt = disconnected.contains(network)
                Task {
                    if getrennt {
                        await model.inbox.removeLoggedOutService(network)
                    } else {
                        await model.inbox.removeAndDelete(network)
                    }
                }
                pendingDelete = nil
            }
        } message: { network in
            Text(deleteMessage(network))
        }
    }

    private func bridgeID(for network: Network) -> String? {
        BridgeInfo.all.first { $0.network == network }?.id
    }

    private var deleteTitle: String {
        guard let network = pendingDelete else { return "Dienst entfernen?" }
        return "„\(network.displayName)“ – native Chats entfernen?"
    }

    /// Names the side this removes: only the native one. A web account of the service is left alone.
    private func deleteMessage(_ network: Network) -> String {
        let web = " Ein Web-Konto dieses Dienstes bleibt unberührt. Das lässt sich nicht rückgängig machen."
        if disconnected.contains(network) {
            return "Die ausgeblendeten Chats von \(network.displayName) werden verlassen und mit den Daten auf diesem Gerät gelöscht." + web
        }
        return "Die Anmeldung bei \(network.displayName) wird beendet; die Chats werden verlassen und mit den Daten auf diesem Gerät gelöscht." + web
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var disconnectTitle: String {
        guard let network = pendingDisconnect else { return "Dienst abmelden?" }
        return "„\(network.displayName)“ abmelden?"
    }

    private func dienstName(_ kachel: DienstEintrag) -> String {
        // A web-only tile of a service with several tiles names its account, never the service: two rows "Slack"
        // (one of them the web account "Amyla") were indistinguishable, and the state of the Backseed row's web
        // account read as if it belonged to the other row (build 1824, #73).
        guard let network = kachel.network else { return kachel.konto?.displayName ?? "Web-Konto" }
        let mehrere = model.dienstKacheln.filter { $0.dienstSchluessel == kachel.dienstSchluessel }.count > 1
        return DienstKachelRegeln.zeilenName(
            dienst: network.displayName, mehrere: mehrere,
            nativ: kachel.nativ.map { model.inbox.displayName(for: $0) },
            web: kachel.konto.map { DienstKacheln.webName($0) })
    }

    private func dienstDetail(_ kachel: DienstEintrag) -> String {
        var teile: [String] = []
        if let network = kachel.network {
            if !kachel.hatNativ {
                teile.append("keine native Verbindung")
            } else if model.inbox.verbindungGestoert(network) {
                teile.append("Bridge-Verbindung gestört")
            } else {
                teile.append("\(chatCountText(network)) nativ")
            }
        }
        // What the web page last showed (#73): an existing account is not proof of a sign-in. A row that names a
        // bridge login says which web account it speaks of — otherwise its state read as the row's own ("Slack Web"
        // on the Backseed row) while the service's other web account showed the opposite (build 1824).
        if let konto = kachel.konto {
            let name = DienstKacheln.webName(konto)
            teile.append(AnmeldeText.webSeite(webStand(konto.id), konto: name == dienstName(kachel) ? nil : name))
        } else {
            teile.append(AnmeldeText.webSeite(nil))
        }
        return teile.joined(separator: " · ")
    }

    private func webStand(_ id: UUID) -> WebAnmeldeStand {
        model.session(for: id)?.anmeldung ?? .unbekannt
    }

    private func webAbgemeldet(_ kachel: DienstEintrag) -> Bool {
        kachel.konto.map { webStand($0.id) == .abgemeldet } ?? false
    }

    private func ansichtBindung(_ kachel: DienstEintrag) -> Binding<DienstAnsicht> {
        Binding(get: { model.ansicht(fuer: kachel) }, set: { model.setzeAnsicht($0, fuer: kachel) })
    }

    private var disconnectBinding: Binding<Bool> {
        Binding(get: { pendingDisconnect != nil }, set: { if !$0 { pendingDisconnect = nil } })
    }

    private func chatCountText(_ network: Network) -> String {
        let count = model.inbox.rooms.filter { $0.network == network && !$0.isArchived }.count
        return count == 1 ? "1 Chat" : "\(count) Chats"
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Konten

/// Web-Konten und der native Matrix-Posteingang.
struct AccountsSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Account?
    @State private var showAddAccount = false
    @State private var confirmLogout = false

    private var awakeCount: Int {
        model.accounts.filter { model.session(for: $0.id)?.webView != nil }.count
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Konten", value: "\(model.accounts.count)")
                LabeledContent("Davon wach", value: "\(awakeCount)")
            } header: {
                Text("Web-Konten")
            } footer: {
                footnote("Web-Konten laufen in einer eigenen Webansicht und bleiben getrennt voneinander. „Wach“ bedeutet, dass die Seite gerade geladen ist.")
            }

            Section {
                Toggle("Werbung blocken", isOn: Binding(
                    get: { WebAdBlockSettings.shared.globalEnabled },
                    set: { value in
                        WebAdBlockSettings.shared.globalEnabled = value
                        model.applyPrivacySettings()
                    }))
                    .accessibilityIdentifier("settings.accounts.adblock")
                Text("Gilt für alle Web-Konten und die Anmeldefenster. Anmeldung und Captcha bleiben frei; je Dienst lässt sich die Blockade abschalten und um eigene Ausnahmen ergänzen.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Werbung")
            }

            Section {
                if model.accounts.isEmpty {
                    Text("Noch kein Web-Konto. Füge eines hinzu, wenn ein Dienst keine Bridge hat oder du die volle Webseite brauchst.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.accounts) { account in
                    HStack(spacing: 10) {
                        AccountServiceTile(account: account, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(account.displayName)
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            Text(accountDetail(account))
                                .font(.system(size: 11))
                                .foregroundStyle(model.session(for: account.id)?.anmeldung == .abgemeldet
                                                 ? Theme.error : Theme.textSecondary)
                                .accessibilityIdentifier("konto.detail.\(account.id.uuidString)")
                        }
                        Spacer(minLength: 8)
                        if model.session(for: account.id)?.anmeldung == .abgemeldet {
                            Button("Neu anmelden") { model.neuAnmelden(account.id) }
                                .accessibilityIdentifier("konto.neuAnmelden.\(account.id.uuidString)")
                        }
                        Button {
                            editing = account
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.cyan)
                        }
                        .buttonStyle(.borderless)
                        .help("Konto-Einstellungen")
                        .accessibilityLabel("Einstellungen für \(account.displayName)")
                    }
                }
                Button {
                    showAddAccount = true
                } label: {
                    Label("Konto hinzufügen …", systemImage: "plus")
                }
                .accessibilityIdentifier("settings.accounts.add")
            } header: {
                Text("Konten")
            }

            Section {
                HStack(spacing: 10) {
                    Circle().fill(inboxColor).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(inboxTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text(inboxDetail).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if model.inbox.isConfigured {
                        Button("Abmelden …", role: .destructive) { confirmLogout = true }
                            .accessibilityIdentifier("settings.inbox.logout")
                    }
                }
            } header: {
                Text("Posteingang (Matrix)")
            } footer: {
                footnote("Abmelden entfernt die Sitzung und die lokal gespeicherten Chats dieses Macs. Fokus-Profile und Einstellungen bleiben erhalten.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .sheet(item: $editing) { account in AccountSettingsSheet(account: account) }
        .sheet(isPresented: $showAddAccount) { AddAccountSheet() }
        .alert("Vom Posteingang abmelden?", isPresented: $confirmLogout) {
            Button("Abbrechen", role: .cancel) {}
            Button("Abmelden", role: .destructive) { Task { await model.inbox.logout() } }
        } message: {
            Text("Die Sitzung wird beendet und die lokal gespeicherten Chats werden gelöscht.")
        }
    }

    private var inboxTitle: String {
        switch model.inbox.state {
        case .signedOut: "Nicht verbunden"
        case .connecting: "Verbinde …"
        case .ready: "Verbunden"
        case .offline: "Offline"
        }
    }

    private var inboxDetail: String {
        switch model.inbox.state {
        case .signedOut: "Die Anmeldung startest du im Posteingang."
        case .connecting: "Einen Moment …"
        case .ready: model.inbox.userID ?? "Angemeldet"
        case .offline(let message): message
        }
    }

    private var inboxColor: Color {
        switch model.inbox.state {
        case .signedOut: Theme.textSecondary.opacity(0.5)
        case .connecting: Theme.cyan
        case .ready: Theme.lime
        case .offline: Theme.error
        }
    }

    private func accountDetail(_ account: Account) -> String {
        guard let session = model.session(for: account.id) else { return "Schläft" }
        var parts = [stateLabel(session.state)]
        switch session.anmeldung {
        case .angemeldet: parts.append("angemeldet")
        case .abgemeldet: parts.append("abgemeldet")
        case .unbekannt: break
        }
        if session.unreadCount > 0 { parts.append("\(session.unreadCount) neu") }
        return parts.joined(separator: " · ")
    }

    private func stateLabel(_ state: WebAccountSession.State) -> String {
        switch state {
        case .sleeping: "Schläft"
        case .loading: "Lädt …"
        case .ready: "Wach"
        case .failed: "Fehler"
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Schlüssel

/// Recovery key, cross-signing and backup in one clear flow, followed by the local diagnosis for missing room keys.
/// The key is shown once, never logged or written, and only leaves this Mac when the user copies it.
struct KeySettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var eingabe = ""
    @State private var alterSchluessel = ""
    @State private var kontoPasswort = ""
    @State private var zeigtReset = false
    @State private var reparaturWert = ""
    @State private var zeigtCockpit = false
    @State private var bestaetigung: RecoveryResetPath?

    var body: some View {
        Form {
            Section {
                if model.inbox.keyStatus?.crossSigning == .verified {
                    Label("Eingerichtet und bestätigt", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(Theme.lime)
                        .accessibilityIdentifier("settings.keys.confirmed")
                    Button("Cockpit koppeln …") { zeigtCockpit = true }
                        .accessibilityIdentifier("settings.keys.couple")
                } else if model.inbox.keySetup?.needsDeviceSignature == true {
                    // Only an unsigned device of an account with recovery: a loading account, or one without a
                    // recovery key, has nothing to confirm the device with, so the repair would only churn devices.
                    HStack {
                        Text("Dieser Mac ist nicht bestätigt")
                        Spacer()
                        Button("Reparieren") { Task { await model.inbox.repariereGeraet() } }
                            .disabled(model.inbox.keySetupBusy || model.inbox.reparaturKnopfLaeuft)
                            .accessibilityIdentifier("settings.keys.repair")
                    }
                }
                if model.inbox.keySetupBusy {
                    ProgressView("Gerät wird eingerichtet …")
                }
                if let fehler = model.inbox.keySetupError {
                    Text(fehler).font(.system(size: 11)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.keys.repairError")
                }
            } footer: {
                if model.inbox.keySetup?.needsDeviceSignature == true {
                    footnote("Pling fragt einmal deinen Wiederherstellungsschlüssel. Weichen die Geräteschlüssel ab, meldet Pling über diese Sitzung ein neues Gerät an; dein bisheriger Stand bleibt erhalten, bis es bestätigt ist.")
                }
            }

            Section {
                LabeledContent("Gerät") { statusValue(model.inbox.keyStatus?.shortDeviceID ?? "–") }
                LabeledContent("Identität") { statusValue(identityLabel) }
                LabeledContent("Cross-Signing") { statusValue(crossSigningLabel) }
                LabeledContent("Schlüsselsicherung") { statusValue(backupLabel) }
                LabeledContent("Wiederherstellungsschlüssel") { statusValue(recoveryLabel) }
            } header: {
                Text("Dieses Gerät")
            } footer: {
                footnote("Nur die gekürzte Geräte-Kennung und Zustände. Keine Schlüssel, keine Raumnamen, keine Nachrichteninhalte. Alles bleibt auf diesem Mac.\n" + (model.inbox.keyStatus?.crossSigning.detail ?? ""))
            }

            if let status = model.inbox.keySetup, status.deviceSignatureWithoutRecovery {
                Section {
                    Text("Dieses Gerät ist nicht signiert. Für dieses Konto gibt es keine Wiederherstellung, mit der es sich signieren könnte. Richte unten eine Sicherung ein; danach signiert sich das Gerät.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.keys.noRecoveryForSignature")
                } header: {
                    Text("Gerät nicht signiert")
                }
            }

            if let status = model.inbox.keySetup, status.canSetUpRecovery {
                Section {
                    Text("Mit einem Wiederherstellungsschlüssel bekommen neue Geräte deine Raumschlüssel. Pling zeigt ihn genau einmal; bewahre ihn in 1Password auf.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Sicherung einrichten …") {
                        Task { await model.inbox.beginRecoverySetup() }
                    }
                    .disabled(model.inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.setUp")
                    if let fortschritt = model.inbox.keySetupProgress {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(fortschritt).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    if let fehler = model.inbox.keySetupError {
                        Text(fehler).font(.system(size: 11)).foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.keys.error")
                    }
                } header: {
                    Text("Einrichten")
                } footer: {
                    footnote("Danach sichern neue Nachrichten sich von selbst. Der Schlüssel ersetzt keine Anmeldung.")
                }
            }

            if let status = model.inbox.keySetup, status.needsRecoveryKeyOrSignature, !status.needsDeviceSignature, !model.inbox.deviceKeyMismatch {
                Section {
                    Text(status.needsDeviceSignature
                         ? "Dieses Gerät ist noch nicht mit deinem Konto signiert. Öffne die Wiederherstellung mit deinem Schlüssel; danach signiert sich das Gerät selbst."
                         : "Dieses Gerät hat noch keine Raumschlüssel. Gib den Wiederherstellungsschlüssel ein, den du beim Einrichten gesichert hast.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField("Wiederherstellungsschlüssel", text: $eingabe)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("settings.keys.input")
                    Button(status.needsDeviceSignature ? "Gerät signieren" : "Wiederherstellen") {
                        Task {
                            if await model.inbox.recoverKeys(with: eingabe) { eingabe = "" }
                        }
                    }
                    .disabled(model.inbox.keySetupBusy || eingabe.isEmpty)
                    .accessibilityIdentifier("settings.keys.recover")
                    if let fehler = model.inbox.keySetupError {
                        Text(fehler).font(.system(size: 11)).foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.keys.error")
                    }
                } header: {
                    Text(status.needsDeviceSignature ? "Gerät signieren" : "Wiederherstellen")
                } footer: {
                    footnote("Der Schlüssel wird nur für diese Anfrage benutzt. Pling speichert ihn nicht und zeigt ihn nicht im Protokoll.")
                }
            }

            if let status = model.inbox.keySetup, status.recovery == .enabled, status.backup == .disabled {
                Section {
                    Button("Schlüsselsicherung einschalten") { Task { await model.inbox.enableBackupsNow() } }
                        .disabled(model.inbox.keySetupBusy)
                        .accessibilityIdentifier("settings.keys.enableBackups")
                } footer: {
                    footnote("Die Wiederherstellung ist vorhanden, aber dieser Server sichert noch keine Raumschlüssel.")
                }
            }

            if let warnung = model.inbox.deviceCleanupWarning {
                Section("Gerät nicht abgemeldet") {
                    Label(warnung, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.keys.cleanupWarning")
                }
            }

            if let warnung = model.inbox.resetProbeWarning {
                Section("Prüfgerät") {
                    Label(warnung, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.keys.resetProbeWarning")
                }
            }

            if model.inbox.keySetup != nil {
                Section {
                    SecureField("Alter Wiederherstellungsschlüssel", text: $alterSchluessel)
                        .textFieldStyle(.roundedBorder)
                    Button("Neuen Wiederherstellungsschlüssel erzeugen") { bestaetigung = .newKey }
                    .disabled(model.inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.newRecoveryKey")
                    Button("Mit altem Schlüssel erneuern") { bestaetigung = .withOldKey }
                    .disabled(alterSchluessel.isEmpty || model.inbox.keySetupBusy)
                    .accessibilityIdentifier("settings.keys.recoverAndReset")
                    SecureField("Konto-Passwort (nur für Identitäts-Reset)", text: $kontoPasswort)
                        .textFieldStyle(.roundedBorder)
                    Button("Identität zurücksetzen …", role: .destructive) { zeigtReset = true }
                        .disabled(model.inbox.keySetupBusy)
                        .accessibilityIdentifier("settings.keys.resetRecovery")
                } header: {
                    Text("Zurücksetzen")
                } footer: {
                    footnote(RecoveryResetPath.newKey.warning + "\n" + RecoveryResetPath.withOldKey.warning + "\n" + RecoveryResetPath.identity.warning)
                }
            }

            if let warning = model.inbox.duplicateKeyWarning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.keys.identityWarning")
                    Text("Der Hinweis bleibt, bis du Pling neu startest oder dich neu anmeldest.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } header: {
                    Text("Möglicher Identitätswechsel")
                }
            }

            Section {
                if model.inbox.keyDiagnostics.total == 0 {
                    Text("In dieser Sitzung ist keine Nachricht ohne Schlüssel aufgetaucht.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(KeyFailure.allCases, id: \.self) { cause in
                        LabeledContent(cause.headline, value: "\(model.inbox.keyDiagnostics.counts[cause, default: 0])")
                    }
                    LabeledContent("Gesamt", value: "\(model.inbox.keyDiagnostics.total)")
                        .fontWeight(.semibold)
                }
            } header: {
                Text("Fehlende Schlüssel")
            } footer: {
                footnote("Gezählt, wenn ein Chat in dieser Sitzung geöffnet war. Neue Zählung nach einem Neustart. Die Zähler helfen beim Einordnen, ob ein Schlüssel fehlt oder nur kurz aussteht.")
            }

            Section {
                Button("Zähler zurücksetzen") { model.inbox.keyDiagnostics.clear() }
                    .disabled(model.inbox.keyDiagnostics.total == 0)
                    .accessibilityIdentifier("settings.keys.reset")
            } footer: {
                footnote("Zurücksetzen betrifft nur die Zähler auf diesem Mac.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await model.inbox.refreshKeyStatus() }
        .onDisappear {
            model.inbox.reparaturAbbrechen()
            model.inbox.discardPendingRecoveryKey()
            reparaturWert = ""
        }
        // Fetching the password from 1Password deactivates Pling; dropping the key at once left only the message (#54).
        // The key now stays for a fixed deadline, the typed password with it.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.inbox.pendingRecoveryKeyLaeuftAb()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.inbox.pendingRecoveryKeyBleibt()
        }
        .onChange(of: model.inbox.deviceKeyMismatch) { _, offen in
            if !offen { reparaturWert = "" }
            // The mismatch can arrive while Pling is already in the background (the user switched away during
            // „Gerät signieren“); the deadline must run from then on, not only from the next resign.
            if offen && !NSApplication.shared.isActive { model.inbox.pendingRecoveryKeyLaeuftAb() }
        }
        .sheet(isPresented: Binding(get: { model.inbox.newRecoveryKey != nil },
                                    set: { if !$0 { model.inbox.discardRecoveryKey() } })) {
            WiederherstellungsschluesselBlatt()
                .environment(model)
                .interactiveDismissDisabled()
        }
        .alert(item: $bestaetigung) { pfad in
            Alert(title: Text(pfad.title), message: Text(pfad.warning),
                  primaryButton: .destructive(Text(pfad.title)) {
                      Task {
                          switch pfad {
                          case .newKey:
                              await model.inbox.resetRecoveryKey()
                          case .withOldKey:
                              if await model.inbox.recoverAndReset(oldKey: alterSchluessel) { alterSchluessel = "" }
                          case .identity:
                              break
                          }
                      }
                  }, secondaryButton: .cancel())
        }
        .sheet(isPresented: $zeigtCockpit) {
            SettingsCockpitPage().environment(model).frame(width: 650, height: 580)
        }
        .sheet(item: Binding(get: { model.inbox.reparaturEingabe }, set: { wert in
            if wert == nil { model.inbox.reparaturAntworten(nil); reparaturWert = "" }
        })) { eingabe in
            VStack(alignment: .leading, spacing: 16) {
                Text(eingabe == .passwort ? "Matrix-Konto bestätigen" : "Gerät bestätigen")
                    .font(.title2.bold())
                Text(eingabe == .passwort
                     ? "Dein Server verlangt das Matrix-Konto-Passwort für \(model.inbox.userID ?? "dieses Konto"). Es gibt nur die Anmeldung des neuen Geräts frei."
                     : "Gib den Wiederherstellungsschlüssel ein, den du beim Einrichten gesichert hast. Pling verwendet ihn einmal, um dieses Gerät zu bestätigen.")
                    .fixedSize(horizontal: false, vertical: true)
                SecureField(eingabe == .passwort ? "Passwort deines Pling-/Matrix-Kontos" : "Wiederherstellungsschlüssel", text: $reparaturWert)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("settings.keys.repairInput")
                    .onSubmit { reparaturWeiter() }
                HStack {
                    Button("Abbrechen", role: .cancel) { reparaturWert = ""; model.inbox.reparaturAntworten(nil) }
                    Spacer()
                    Button("Weiter") { reparaturWeiter() }
                        .disabled(reparaturWert.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24).frame(width: 460)
            .interactiveDismissDisabled()
        }
        .alert("Wiederherstellung neu aufsetzen?", isPresented: $zeigtReset) {
            Button("Abbrechen", role: .cancel) {}
            Button("Identität zurücksetzen", role: .destructive) {
                Task { _ = await model.inbox.resetIdentity(password: kontoPasswort); kontoPasswort = "" }
            }
        } message: {
            Text(RecoveryResetPath.identity.warning)
        }
    }

    private func reparaturWeiter() {
        guard !reparaturWert.isEmpty else { return }
        let wert = reparaturWert
        reparaturWert = ""
        model.inbox.reparaturAntworten(wert)
    }

    private var recoveryLabel: String {
        switch model.inbox.keySetup?.recovery {
        case .enabled: "Vorhanden"
        case .incomplete: "Vorhanden, auf diesem Gerät nicht geöffnet"
        case .disabled: "Nicht eingerichtet"
        case .unknown, nil: "Unbekannt"
        }
    }

    private var crossSigningLabel: String {
        model.inbox.keyStatus?.crossSigning.label ?? KeyStatus.CrossSigning.unknown.label
    }

    private var identityLabel: String {
        model.inbox.keyStatus?.identity.label ?? KeyStatus.Identity.unknown.label
    }

    private var backupLabel: String {
        switch model.inbox.keyStatus?.backup {
        case .enabled: "Aktiv"
        case .creating: "Wird eingerichtet"
        case .downloading: "Wird geladen"
        case .disabled: "Aus"
        case .unknown, nil: "Unbekannt"
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The value column uses the theme's secondary color; the system's faint style misses 4.5:1 in light mode.
    private func statusValue(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.textSecondary)
    }
}

/// The one moment the recovery key is visible. It is copied only when the user asks, and it is dropped as soon as
/// the confirmation closes. No logging, no file, no assistant.
struct WiederherstellungsschluesselBlatt: View {
    @Environment(AppModel.self) private var model
    @State private var gesichert = false
    @State private var rueckmeldung: String?
    @State private var clearTask: Task<Void, Never>?

    private var schluessel: String { model.inbox.newRecoveryKey ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Wiederherstellungsschlüssel", systemImage: "key.horizontal.fill")
                .font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.textPrimary)
            Text("Dieser Schlüssel ist der einzige Weg zu deinen Raumschlüsseln auf einem neuen Gerät. Pling kann ihn nicht wiederherstellen und zeigt ihn nur jetzt.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text((try? RecoveryKeyText.parse(schluessel).get().grouped) ?? schluessel)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgSurface))
                .accessibilityIdentifier("settings.keys.value")
            HStack(spacing: 10) {
                Button("Kopieren") {
                    kopiere(schluessel)
                    rueckmeldung = "Kopiert. Füge ihn in deinen Passwortmanager ein."
                }
                .accessibilityIdentifier("settings.keys.copy")
                Button("1Password öffnen") {
                    kopiere(schluessel)
                    // 1Password hat keinen Weg, von außen einen Eintrag anzulegen. Der Knopf kopiert und öffnet die App.
                    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.1password.1password") else {
                        rueckmeldung = "1Password ist hier nicht installiert. Der Schlüssel ist kopiert, füge ihn in deinen Passwortmanager ein."
                        return
                    }
                    let konfiguration = NSWorkspace.OpenConfiguration()
                    konfiguration.activates = true
                    NSWorkspace.shared.openApplication(at: app, configuration: konfiguration) { _, fehler in
                        Task { @MainActor in
                            rueckmeldung = fehler == nil
                                ? "Kopiert. Lege in 1Password einen Eintrag an und füge den Schlüssel ein."
                                : "1Password ließ sich nicht öffnen. Der Schlüssel ist kopiert, öffne 1Password selbst."
                        }
                    }
                }
                .accessibilityIdentifier("settings.keys.onePassword")
            }
            if let rueckmeldung {
                Text(rueckmeldung).font(.system(size: 11)).foregroundStyle(Theme.cyan)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Ich habe den Schlüssel gesichert", isOn: $gesichert)
                .accessibilityIdentifier("settings.keys.saved")
            HStack {
                Spacer()
                Button("Fertig") {
                    clearClipboard()
                    model.inbox.confirmRecoveryKeySaved()
                    gesichert = false
                    rueckmeldung = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!gesichert)
                .accessibilityIdentifier("settings.keys.done")
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.bgBase)
        .onDisappear { clearClipboard() }
    }

    /// Copies with the conventional "concealed" and "local only" markers and clears after two minutes. The key is
    /// never left in the general pasteboard.
    private func kopiere(_ key: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.string,
                         NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                         NSPasteboard.PasteboardType("org.nspasteboard.localOnly")], owner: nil)
        pb.setString(key, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.localOnly"))
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if NSPasteboard.general.string(forType: .string) == key { NSPasteboard.general.clearContents() }
            }
        }
    }

    private func clearClipboard() {
        clearTask?.cancel()
        clearTask = nil
        if NSPasteboard.general.string(forType: .string) == schluessel { NSPasteboard.general.clearContents() }
    }
}

// MARK: - Über Pling

/// The "Über Pling" block of the settings page. Shared with the lab, so the visible about page and its proof
/// are the same view.
struct PlingUeberSektion: View {
    var version: String

    var body: some View {
        Section {
            HStack(spacing: 14) {
                PlingMark(breite: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pling").font(.system(size: 17, weight: .bold, design: .monospaced))
                    Text("Alle Messenger in einem Fenster.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.vertical, 4)
            LabeledContent("Version", value: version)
            LabeledContent("Datenablage", value: "Nur auf diesem Mac")
        } header: {
            Text("Über Pling")
        } footer: {
            Text("Konten, Chats und Einstellungen bleiben lokal. Die Anmeldung läuft über deinen Matrix-Server.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }
}
