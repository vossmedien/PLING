import AppKit
import MNAccess
import MNMatrix
import SwiftUI

/// Settings page for the read-only MCP endpoint. The switch is off by default; without it there is no socket.
struct SettingsMCPPage: View {
    @Environment(AppModel.self) private var model
    @State private var coverage: [String] = []
    @State private var audit: [AuditEntry] = []
    @State private var showCreate = false
    @State private var token: String?
    @State private var tokenName = ""
    @AppStorage("mcp.auditRetention") private var retention = 30.0
    @State private var showReset = false

    var body: some View {
        Form {
            if let reason = model.mcp.limitLockedReason {
                Section {
                    Label("Limitdaten gesperrt: \(reason)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.error)
                    Text("Lesen bleibt gesperrt, bis die Limitdatei ausdrücklich zurückgesetzt ist. Die Freigaben bleiben erhalten.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    Button("Limitdaten zurücksetzen …", role: .destructive) {
                        Task { await model.mcp.resetLimits(); await refresh() }
                    }
                } header: {
                    Text("Limits")
                }
            }
            switchSection
            setupSection
            if let locked = model.mcp.lockedReason {
                lockedSection(locked)
            } else {
                pendingContactsSection
                grantsSection
            }
            coverageSection
            auditSection
            privacySection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task {
            await model.mcp.setRetention(Int(retention))
            await refresh()
        }
        .onChange(of: retention) { _, value in
            Task { await model.mcp.setRetention(Int(value)) }
        }
        .sheet(isPresented: $showCreate) {
            MCPGrantSheet { name, capabilities, rooms, days, expiry, locked, noOtherTools in
                do {
                    let created = try await model.mcp.createGrant(name: name, capabilities: capabilities, rooms: rooms,
                                                                   maxAgeDays: days, expiresAt: expiry,
                                                                   readWhileLocked: locked, noOtherTools: noOtherTools)
                    token = created.token
                    tokenName = created.grant.name
                    showCreate = false
                    await refresh()
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        .alert("Zugangsgeheimnis für „\(tokenName)“", isPresented: Binding(get: { token != nil }, set: { if !$0 { token = nil } })) {
            Button("Kopieren") {
                if let token { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(token, forType: .string) }
            }
            Button("Fertig", role: .cancel) { token = nil }
        } message: {
            Text("Dieses Geheimnis wird nur jetzt angezeigt. Es steht in der Umgebungsvariable MESSINGNO_MCP_TOKEN des Clients. Wer es hat, kann im Rahmen der Freigabe lesen; gegen Prozesse desselben Kontos schützt es nicht.")
        }
    }

    private var switchSection: some View {
        Section {
            Toggle("MCP-Server", isOn: Binding(
                get: { model.mcp.isEnabled },
                set: { enabled in Task { await model.mcp.setEnabled(enabled); await refresh() } }))
            LabeledContent("Status", value: model.mcp.isRunning ? "Socket offen" : "Aus")
            LabeledContent("Verbundene Clients", value: "\(model.mcp.connectedClients)")
            if model.mcp.isRunning {
                Button("Alle trennen") { model.mcp.disconnectAll() }
            }
            if let error = model.mcp.lastError {
                Text(error).font(.system(size: 11)).foregroundStyle(Theme.error)
            }
        } header: {
            Text("MCP")
        } footer: {
            Text("Nur lesend, nur lokal über einen Unix-Socket. Der Socket existiert nur, solange der Schalter an ist. Kein Port, kein Fernzugriff, kein Senden.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var setupSection: some View {
        Section {
            Text(Bundle.main.bundlePath + "/Contents/Resources/Helpers/messingno-mcp")
                .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
            Text(model.mcp.paths.socket.path)
                .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
            Text("Der Client startet den Helfer und setzt MESSINGNO_MCP_TOKEN auf das Geheimnis der Freigabe. Der Helfer parst kein MCP und öffnet keine Netzverbindung.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        } header: {
            Text("Client einrichten")
        }
    }

    private func lockedSection(_ reason: String) -> some View {
        Section {
            Label("Freigaben gesperrt: \(reason)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.error)
            Text("MCP bleibt aus, bis die Datei ausdrücklich zurückgesetzt ist. Ein Widerruf lässt sich sonst durch eine ältere Kopie rückgängig machen.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
            Button("Freigaben zurücksetzen …", role: .destructive) { showReset = true }
                .confirmationDialog("Alle Freigaben und das Protokoll löschen?", isPresented: $showReset) {
                    Button("Zurücksetzen", role: .destructive) { Task { await model.mcp.reset(); await refresh() } }
                }
        } header: {
            Text("Gesperrt")
        }
    }

    /// The plan's first-contact gate: the helper reports its parent, the user confirms before any tool answer.
    private var pendingContactsSection: some View {
        Section {
            if model.mcp.pendingContacts.isEmpty {
                Text("Kein unbestätigter Kontakt.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(model.mcp.pendingContacts, id: \.grantID) { contact in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(contact.changed ? "Elternprozess geändert: \(contact.clientName)" : "Erster Kontakt: \(contact.clientName)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(contact.changed ? Theme.error : Theme.textPrimary)
                        Text(contact.parentPath ?? "Elternprozess nicht bekannt")
                            .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                        Text("PID \(contact.parentPID.map(String.init) ?? "?") · Hinweis, kein Nachweis")
                            .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                        HStack {
                            Button("Bestätigen") { Task { await model.mcp.confirmContact(contact) } }
                            Button("Nicht jetzt") { model.mcp.declineContact(contact) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Erstkontakt")
        } footer: {
            Text("Bis zur Bestätigung beantwortet die App keine Werkzeugaufrufe dieses Clients. Ein geänderter Elternprozess wird erneut bestätigt. Der Elternprozess ist die Angabe des Helfers und ein Hinweis, kein Beweis.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var grantsSection: some View {
        Section {
            if model.mcp.grants.isEmpty {
                Text("Noch kein Client freigegeben.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            ForEach(model.mcp.grants) { grant in
                grantRow(grant)
            }
            Button("Client anlegen …") { showCreate = true }
        } header: {
            Text("Freigaben")
        } footer: {
            Text("Jeder Client hat ein eigenes Geheimnis, eigene Bereiche und optional ein Ablaufdatum. Räume sind eine Positivliste; Geschäftliches und Unbekanntes bleibt gesperrt. Sperren und Raumfreigaben werden über den verschlüsselten Abgleich zwischen deinen Geräten geteilt, sobald er eingerichtet ist.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func grantRow(_ grant: Grant) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(grant.name).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(grant.clientClass.rawValue).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(grant.capabilities.map(\.rawValue).sorted().joined(separator: ", "))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
            Text("\(grant.roomIDs.count) Räume" + (grant.maxAgeDays.map { ", höchstens \($0) Tage" } ?? ", kein Alterslimit") +
                 (grant.expiresAt.map { ", gültig bis \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            HStack {
                if grant.readWhileLocked {
                    Text("liest auch bei gesperrtem Mac").font(.system(size: 11)).foregroundStyle(Theme.error)
                }
                Spacer()
                Button("Widerrufen", role: .destructive) { Task { await model.mcp.revoke(grant); await refresh() } }
            }
            GrantLimitRow(grant: grant, host: model.mcp)
        }
        .padding(.vertical, 3)
    }

    private var coverageSection: some View {
        Section {
            if coverage.isEmpty {
                Text("Noch keine Messung.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(coverage, id: \.self) { line in
                    Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                }
            }
            Button("Neu messen") { Task { await refreshCoverage() } }
        } header: {
            Text("Stufe 0: lokaler Bestand")
        } footer: {
            Text("Nur Größen und Anzahlen aus dem laufenden Store. Keine Timeline, keine Namen, keine Inhalte.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var auditSection: some View {
        Section {
            if audit.isEmpty {
                Text("Noch kein Eintrag.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(audit.suffix(8).reversed()) { entry in
                    HStack(spacing: 8) {
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                        Text("\(entry.clientName) · \(entry.tool) · \(entry.outcome.rawValue)")
                            .font(.system(size: 11, design: .monospaced))
                        Spacer()
                        Text("\(entry.messageCount) N · \(entry.byteCount) B")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            HStack {
                Text("Haltezeit").font(.system(size: 12))
                Slider(value: $retention, in: 7...90, step: 1)
                Text("\(Int(retention)) Tage").font(.system(size: 11, design: .monospaced))
            }
            Button("Protokoll löschen", role: .destructive) { Task { await model.mcp.clearAudit(); await refresh() } }
        } header: {
            Text("Protokoll")
        } footer: {
            Text("Zeit, Client, Werkzeug, Ergebnis, Raumkennung, Anzahl und Bytes. Nie Nachrichtentext, Suchbegriff oder Name. Verschlüsselt, standardmäßig 30 Tage.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var privacySection: some View {
        Section {
            Text("Der Mac läuft ohne Sandbox, der SDK-Store ohne eigene Passphrase. Der Schlüsselbund schützt gegen andere Apps, nicht gegen Prozesse, die als derselbe Benutzer laufen. MCP verschlechtert das nicht und heilt es nicht.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
            Text("Externe Clients sind in Stufe 1 gesperrt, auch für Metadaten. Geschäftliche und unbekannte Räume bleiben gesperrt. Senden, Quittungen, Tippen und Beitreten gibt es nicht. Transkripte eines Clients liegen außerhalb der App; dort gelten dessen Aufbewahrungsfristen.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        } header: {
            Text("Grenzen")
        }
    }

    private func refresh() async {
        await refreshCoverage()
        audit = await model.mcp.auditEntries()
    }

    private func refreshCoverage() async {
        coverage = await model.mcp.coverage()?.lines ?? []
    }
}

/// Creates one client. Rooms become selectable only after the user marks them private; unknown stays locked.
private struct MCPGrantSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onCreate: (String, Set<Capability>, Set<String>, Int?, Date?, Bool, Bool) async -> Void

    @State private var name = ""
    @State private var capabilities: Set<Capability> = [.status, .roomsMeta, .stats]
    @State private var selected: Set<String> = []
    @State private var search = ""
    @State private var maxAge = 30.0
    @State private var hasExpiry = false
    @State private var noOtherTools = false
    @State private var expiry = Date().addingTimeInterval(30 * 86_400)

    private var rooms: [RoomSummary] {
        model.inbox.rooms.filter { room in
            search.isEmpty || room.name.localizedCaseInsensitiveContains(search) || room.network.displayName.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Client anlegen").font(.system(size: 18, weight: .bold))
                Spacer()
                Button("Abbrechen") { dismiss() }
            }
            .padding(16)
            Form {
                Section("Name") {
                    TextField("z. B. LM Studio", text: $name)
                }
                Section {
                    capabilityToggle(.status, "Status")
                    capabilityToggle(.roomsMeta, "Räume (Metadaten)")
                    capabilityToggle(.roomsNames, "Raumnamen")
                    capabilityToggle(.stats, "Zählungen")
                    capabilityToggle(.contentRead, "Inhalte lesen")
                    if capabilities.contains(.contentRead) {
                        Toggle("Der Client läuft lokal ohne weitere MCP-Server und Web-Werkzeuge.", isOn: $noOtherTools)
                    }
                } header: {
                    Text("Bereiche")
                } footer: {
                    Text("Inhalte lesen und jede spätere Sendefähigkeit schließen sich aus. Standard ist nur Metadaten. Beim ersten Kontakt zeigt die App den Elternprozess des Helfers; das ist ein Hinweis, kein Nachweis. Transkripte des Clients liegen außerhalb der App und folgen dessen Aufbewahrungsfristen. Die Klasse „lokal“ bleibt eine Angabe des Nutzers.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Section {
                    HStack {
                        Text("Alter").font(.system(size: 12))
                        Slider(value: $maxAge, in: 1...365, step: 1)
                        Text("\(Int(maxAge)) Tage").font(.system(size: 11, design: .monospaced))
                    }
                    Toggle("Ablaufdatum", isOn: $hasExpiry)
                    if hasExpiry { DatePicker("Gültig bis", selection: $expiry, displayedComponents: .date) }
                } header: {
                    Text("Zeit")
                } footer: {
                    Text("Das Ablaufdatum sperrt den Client an diesem Tag. Das Alter begrenzt, welche Nachrichten er sehen darf; ohne Ablaufdatum gilt die Freigabe bis zum Widerruf.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Section {
                    HStack {
                        TextField("Räume suchen", text: $search)
                        Text("\(selected.count) freigegeben").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(rooms.prefix(80)) { room in
                        roomRow(room)
                    }
                    if rooms.count > 80 {
                        Text("Weitere \(rooms.count - 80) Räume: Suche eingrenzen.").font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                } header: {
                    Text("Räume")
                } footer: {
                    Text("Erst als privat markieren, dann freigeben. Geschäftlich und unbekannt bleiben gesperrt. Eine automatische Einordnung gibt es nicht.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Anlegen") {
                    let age = Int(maxAge)
                    Task {
                        await onCreate(name.isEmpty ? "Lokaler Client" : name, capabilities, selected, age,
                                        hasExpiry ? expiry : nil, false, noOtherTools)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(capabilities.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty || (capabilities.contains(.contentRead) && !noOtherTools))
            }
            .padding(16)
        }
        .frame(width: 620, height: 680)
        .background(Theme.bgBase)
    }

    private func capabilityToggle(_ capability: Capability, _ title: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { capabilities.contains(capability) },
            set: { on in
                if on { capabilities.insert(capability) } else { capabilities.remove(capability) }
            }))
    }

    private func roomRow(_ room: RoomSummary) -> some View {
        let category = model.mcp.roomCategories[room.id] ?? .unknown
        let never = model.mcp.neverRoomIDs.contains(room.id)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(room.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text("\(room.network.displayName) · \(room.isDirect ? "Direkt" : "Gruppe")")
                    .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Menu(category == .private ? "privat" : category == .business ? "geschäftlich" : "unbekannt") {
                Button("privat") { Task { await model.mcp.setCategory(.private, for: room.id) } }
                Button("geschäftlich") { Task { await model.mcp.setCategory(.business, for: room.id) } }
                Button("unbekannt") { Task { await model.mcp.setCategory(.unknown, for: room.id) } }
                Divider()
                Button(never ? "Sperre aufheben" : "Nie freigeben") {
                    Task { await model.mcp.setNever(!never, for: room.id) }
                }
            }
            .menuStyle(.borderlessButton)
            .frame(width: 110)
            Toggle("", isOn: Binding(
                get: { selected.contains(room.id) },
                set: { on in
                    if on { selected.insert(room.id) } else { selected.remove(room.id) }
                }))
                .labelsHidden()
                .disabled(category != .private || never)
        }
    }
}

/// Shows a paused client and lets the user resume it. The limits themselves live in `LimitLedger`.
private struct GrantLimitRow: View {
    let grant: Grant
    let host: MCPHost
    @State private var status: LimitStatus = LimitStatus(pausedReason: nil, usedThisHour: 0, usedToday: 0, usedThisWeek: 0,
                                            remainingThisHour: 0, remainingToday: 0, remainingThisWeek: 0)

    var body: some View {
        HStack(spacing: 8) {
            if let reason = status.pausedReason {
                Label("Pausiert: \(reason)", systemImage: "pause.circle")
                    .font(.system(size: 11)).foregroundStyle(Theme.error)
                Spacer()
                Button("Fortsetzen") {
                    Task {
                        await host.resume(grant)
                        status = await host.limitStatus(grant)
                    }
                }
            } else if status.remainingThisWeek < 50 {
                Text("Wochenbudget fast erreicht").font(.system(size: 11)).foregroundStyle(Theme.error)
                Spacer()
                Button("Nächsten Abruf bestätigen") {
                    Task {
                        await host.confirmNextCall(grant)
                        status = await host.limitStatus(grant)
                    }
                }
            } else {
                Text("Stunde \(status.usedThisHour)/\(status.usedThisHour + status.remainingThisHour) · " +
                     "Tag \(status.usedToday)/\(status.usedToday + status.remainingToday) · " +
                     "Woche \(status.usedThisWeek)/\(status.usedThisWeek + status.remainingThisWeek)")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
            }
        }
        // The row stays truthful while the client keeps reading; confirmation resets once the window rolls over.
        .task {
            while !Task.isCancelled {
                status = await host.limitStatus(grant)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
