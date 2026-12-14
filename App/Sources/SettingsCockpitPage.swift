import MNCockpit
import SwiftUI

/// Settings page of the cockpit chat on the Mac (package 2c, concept `docs/design/cockpit-chat-2c/`): service on,
/// sign-in, coupling with Pling's own emojis, device pins, take-over. The rules live in `CockpitEinrichtung`;
/// this page only shows its step. Without a setup (lab without a scene) it says so.
struct SettingsCockpitPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let einrichtung = model.cockpitEinrichtung {
            CockpitEinrichtungsFormular(einrichtung: einrichtung)
        } else {
            Form { Text("Die Einrichtung ist auf diesem Gerät nicht verfügbar.") }.formStyle(.grouped)
        }
    }
}

private struct CockpitEinrichtungsFormular: View {
    @Bindable var einrichtung: CockpitEinrichtung
    @State private var server = ""
    @State private var dienstkonto = "pling-cockpit"
    @State private var startpasswort = ""
    @State private var token = ""
    @State private var zeigeToken = false
    @State private var detailOffen = Self.laborDetailOffen

    /// Lab only: `MN_DEBUG_COCKPIT_DETAIL=1` opens the technical detail, for a picture of its content (#46).
    private static var laborDetailOffen: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MN_DEBUG_COCKPIT_DETAIL"] == "1"
        #else
        false
        #endif
    }

    var body: some View {
        Form {
            schritte
            // #46: right under the steps, so a failed step is seen without scrolling past the form.
            if let fehler = einrichtung.fehler {
                Section {
                    Label(fehler, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.error).font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cockpit.einrichtung.fehler")
                    if let detail = einrichtung.fehlerDetail { technischesDetail(detail) }
                    if !einrichtung.diagnose.isEmpty { diagnose }
                }
            }
            dienstSektion
            switch einrichtung.schritt {
            case .dienstAus: EmptyView()
            case .anmelden: anmeldenSektion
            case .koppeln: koppelnSektion
            case .emojis: emojiSektion
            case .geraete: geraeteSektion
            case .fertig: fertigSektion
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(einrichtung.beschaeftigt)
        .task {
            if server.isEmpty { server = einrichtung.vorgeschlagenerServer }
            await einrichtung.aktualisieren()
            // After the status read, never beside it: both write the device list.
            await einrichtung.eigeneGeraeteEintragen()
        }
        .sheet(isPresented: $zeigeToken) { tokenBlatt }
    }

    // MARK: Steps

    private var schritte: some View {
        Section {
            HStack(spacing: 8) {
                SchrittPille(nummer: 1, titel: "Anmelden", stand: stand(fuer: 1))
                SchrittPille(nummer: 2, titel: "Koppeln", stand: stand(fuer: 2))
                SchrittPille(nummer: 3, titel: "Geräte", stand: stand(fuer: 3))
                Spacer(minLength: 0)
                if einrichtung.beschaeftigt { ProgressView().controlSize(.small) }
            }
        }
    }

    private var aktuellerSchritt: Int {
        switch einrichtung.schritt {
        case .dienstAus, .anmelden: 1
        case .koppeln, .emojis: 2
        case .geraete: 3
        case .fertig: 4
        }
    }

    private func stand(fuer nummer: Int) -> SchrittPille.Stand {
        nummer < aktuellerSchritt ? .erledigt : nummer == aktuellerSchritt ? .aktiv : .offen
    }

    private var dienstSektion: some View {
        Section {
            Toggle("Cockpit-Dienst", isOn: Binding(
                get: { einrichtung.schritt != .dienstAus },
                set: { an in Task { an ? await einrichtung.einschalten() : await einrichtung.abmelden() } }))
                .accessibilityIdentifier("cockpit.einrichtung.dienst")
            LabeledContent("Status", value: statusText)
            if einrichtung.dienstBrauchtFreigabe {
                Text("macOS wartet auf deine Freigabe unter Systemeinstellungen › Allgemein › Anmeldeobjekte.")
                    .font(.system(size: 11)).foregroundStyle(Theme.magenta)
            }
        } header: {
            Text("Dienst")
        } footer: {
            Text("Der Dienst läuft auch, wenn Pling geschlossen ist. Er spricht nur über einen lokalen Socket mit Pling, nie über einen Port. Ausschalten meldet ihn ab und löscht seine Sitzung.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var statusText: String {
        if let problem = einrichtung.dienstProblem { return problem }
        guard let status = einrichtung.status else { return "Aus" }
        if !status.signedIn { return "läuft · nicht angemeldet" }
        if !status.coupled { return "angemeldet · nicht gekoppelt" }
        return status.pins == 1 ? "gekoppelt · 1 Gerät" : "gekoppelt · \(status.pins) Geräte"
    }

    private var anmeldenSektion: some View {
        Section {
            TextField("Server", text: $server).accessibilityIdentifier("cockpit.einrichtung.server")
            TextField("Dienstkonto", text: $dienstkonto).accessibilityIdentifier("cockpit.einrichtung.konto")
            SecureField("Startpasswort", text: $startpasswort).accessibilityIdentifier("cockpit.einrichtung.passwort")
            HStack {
                Spacer()
                Button("Anmelden") {
                    let passwort = startpasswort
                    startpasswort = ""
                    Task { await einrichtung.anmelden(server: server, dienstkonto: dienstkonto, startpasswort: passwort) }
                }
                .buttonStyle(.borderedProminent).tint(Theme.cyan)
                .disabled(server.isEmpty || dienstkonto.isEmpty || startpasswort.isEmpty)
                .accessibilityIdentifier("cockpit.einrichtung.anmelden")
            }
        } header: {
            Text("Anmelden")
        } footer: {
            Text("Das Startpasswort gilt einmal. Der Dienst ersetzt es sofort und speichert keins.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var koppelnSektion: some View {
        Section {
            if einrichtung.koppelnMoeglich {
                Text("Pling prüft das Dienstkonto mit sieben Emojis. Beide Enden sitzen auf diesem Mac.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack {
                    Spacer()
                    Button("Kopplung starten") { Task { await einrichtung.koppeln() } }
                        .buttonStyle(.borderedProminent).tint(Theme.cyan)
                        .accessibilityIdentifier("cockpit.einrichtung.koppeln")
                }
            } else {
                koppelnHinweis
            }
        } header: {
            Text("Koppeln")
        }
    }

    /// #39: the SDK refuses to verify a verified account again. A button that cannot work is not offered; the page
    /// says when coupling becomes possible. Pling learns of a changed identity with its next sync, so the state
    /// shown can be older than the account's; "Erneut prüfen" reads it again.
    /// #62: where a coupling is needed, the verified service can be coupled without emojis, on this button only.
    private var koppelnHinweis: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(einrichtung.ohneEmojisMoeglich ? CockpitEinrichtung.ohneEmojisHinweis : CockpitEinrichtung.koppelnNichtMoeglich,
                  systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("cockpit.einrichtung.koppelnhinweis")
            HStack {
                Spacer()
                Button("Erneut prüfen") { Task { await einrichtung.aktualisieren() } }
                    .accessibilityIdentifier("cockpit.einrichtung.koppelnpruefen")
                if einrichtung.ohneEmojisMoeglich {
                    Button("Ohne Emojis koppeln") { Task { await einrichtung.koppelnOhneEmojis() } }
                        .buttonStyle(.borderedProminent).tint(Theme.cyan)
                        .accessibilityIdentifier("cockpit.einrichtung.ohneemojis")
                }
            }
            if einrichtung.ohneEmojisMoeglich {
                Text(CockpitEinrichtung.ohneEmojisAusweg)
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// #46: the error as the service, socket or SDK reported it, cleaned of passwords, tokens and user IDs; only on
    /// request, selectable for a report.
    private func technischesDetail(_ detail: String) -> some View {
        DisclosureGroup("Technisches Detail", isExpanded: $detailOffen) {
            Text(detail)
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .accessibilityIdentifier("cockpit.einrichtung.fehlerdetail")
    }

    /// What both ends of a failed coupling reached: step, device, time, never an emoji, key or content. Selectable,
    /// so the next case can be read off without guessing (product 10.11.).
    private var diagnose: some View {
        DisclosureGroup("Diagnose der Kopplung") {
            Text(einrichtung.diagnose.joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .accessibilityIdentifier("cockpit.einrichtung.diagnose")
    }

    private var emojiSektion: some View {
        Section {
            Text("Diese Emojis zeigt Pling auf diesem Mac").font(.system(size: 12, weight: .semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8) {
                ForEach(Array(einrichtung.eigeneEmojis.enumerated()), id: \.offset) { _, emoji in
                    EmojiKachel(eintrag: emoji)
                }
            }
            .accessibilityIdentifier("cockpit.einrichtung.emojis")
            vergleich
            HStack {
                Spacer()
                Button("Abbrechen") { Task { await einrichtung.abbrechen() } }
                Button("Emojis bestätigen") { Task { await einrichtung.bestaetigen() } }
                    .buttonStyle(.borderedProminent).tint(Theme.cyan)
                    .accessibilityIdentifier("cockpit.einrichtung.bestaetigen")
            }
        } header: {
            Text("Koppeln")
        } footer: {
            Text("Pling zeigt nur die Emojis seiner eigenen Prüfung und schickt genau diese an den Dienst. Die Liste des Dienstes wird nur verglichen, nie angezeigt oder übernommen.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder private var vergleich: some View {
        switch einrichtung.dienstGleich {
        case true?:
            Label("Der Dienst ist angekommen und zeigt dieselben sieben Emojis.", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.cyan)
        case false?:
            Label("Der Dienst zeigt andere Emojis. Nicht bestätigen, sondern abbrechen.", systemImage: "xmark.octagon.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.magenta)
        case nil:
            Label("Warte auf den Dienst …", systemImage: "hourglass")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var geraeteSektion: some View {
        Group {
            if einrichtung.dienstGeraetAbweichend {
                // The stored coupling names another service device: "Übernehmen" would refuse (#62).
                Section {
                    Label(CockpitEinrichtung.dienstGeraetGeaendert, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.magenta).font(.system(size: 12))
                        .accessibilityIdentifier("cockpit.einrichtung.abweichend")
                    if einrichtung.koppelnMoeglich {
                        HStack {
                            Spacer()
                            Button("Neu koppeln") { Task { await einrichtung.koppeln() } }
                        }
                    } else {
                        koppelnHinweis
                    }
                } header: {
                    Text("Dienstgerät geändert")
                }
            }
            Section {
                ForEach(einrichtung.geraete, id: \.deviceID) { geraet in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(geraet.deviceID == einrichtung.eigenesGeraet ? "Dieser Mac" : "Eigenes Gerät")
                            Text("\(geraet.deviceID) · \(Self.kurz(geraet.curve25519Key))")
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Text(geraet.deviceID == einrichtung.eigenesGeraet ? "immer erlaubt" : "bestätigt")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                }
            } header: {
                Text("Geräte für Aufträge")
            } footer: {
                Text("Nur diese Geräte dürfen Aufträge geben. Deine bestätigten Geräte, etwa das iPhone, trägt Pling selbst ein.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            tokenSektion
            Section {
                HStack {
                    Spacer()
                    Button("Übernehmen") { Task { await einrichtung.uebernehmen() } }
                        .buttonStyle(.borderedProminent).tint(Theme.cyan)
                        .accessibilityIdentifier("cockpit.einrichtung.uebernehmen")
                }
            }
        }
    }

    private var tokenSektion: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steuertoken des Cockpits")
                    Text(einrichtung.status?.tokenSet == true ? "gesetzt" : "nicht gesetzt")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(einrichtung.status?.tokenSet == true ? "Ersetzen …" : "Token eintragen …") { zeigeToken = true }
            }
        } footer: {
            Text("Das Token erzeugst du in den Einstellungen des Terminal Cockpits. Es geht direkt in den Schlüsselbund des Dienstes und kommt nie zurück.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var tokenBlatt: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Steuertoken").font(.headline)
            SecureField("Token", text: $token).frame(width: 360)
            HStack {
                Spacer()
                Button("Abbrechen") { token = ""; zeigeToken = false }
                Button("Speichern") {
                    let wert = token
                    token = ""
                    zeigeToken = false
                    Task { await einrichtung.tokenSetzen(wert) }
                }
                .buttonStyle(.borderedProminent).tint(Theme.cyan).disabled(token.isEmpty)
            }
        }
        .padding(20)
    }

    private var fertigSektion: some View {
        Group {
            if einrichtung.aenderungWartet {
                Section {
                    Label(CockpitTransportCheck.changed, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.magenta).font(.system(size: 12))
                    HStack {
                        if einrichtung.koppelnMoeglich {
                            Button("Neu koppeln") { Task { await einrichtung.koppeln() } }
                        }
                        Spacer()
                        Button("Änderung bestätigen") { Task { await einrichtung.aenderungBestaetigen() } }
                            .accessibilityIdentifier("cockpit.einrichtung.aenderung")
                    }
                    if !einrichtung.koppelnMoeglich { koppelnHinweis }
                } header: {
                    Text("Kopplung geändert")
                }
            } else {
                Section {
                    if einrichtung.dienstGeraetAbweichend {
                        Label(CockpitEinrichtung.dienstGeraetGeaendert, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.magenta).font(.system(size: 12))
                            .accessibilityIdentifier("cockpit.einrichtung.abweichend")
                    } else {
                        Label("Eingerichtet. Der Cockpit-Bereich erscheint oben in der Chatliste.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(Theme.cyan)
                    }
                    if let problem = einrichtung.problem {
                        Text(problem).font(.system(size: 11)).foregroundStyle(Theme.magenta)
                    }
                    if einrichtung.koppelnMoeglich {
                        HStack {
                            Spacer()
                            Button("Neu koppeln") { Task { await einrichtung.koppeln() } }
                                .accessibilityIdentifier("cockpit.einrichtung.neukoppeln")
                        }
                    } else if einrichtung.dienstGeraetAbweichend {
                        // A coupling is needed and cannot start: the hint with "Erneut prüfen" belongs up here.
                        koppelnHinweis
                    }
                } header: {
                    Text(einrichtung.dienstGeraetAbweichend ? "Dienstgerät geändert" : "Fertig")
                } footer: {
                    if einrichtung.koppelnMoeglich {
                        Text("Neu koppeln prüft den Dienst noch einmal mit sieben Emojis. Die bisherige Kopplung gilt, bis du die neuen Emojis bestätigst.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    } else if !einrichtung.dienstGeraetAbweichend {
                        // The normal, finished state: nothing to do, the page only says when "Neu koppeln" exists.
                        Text(CockpitEinrichtung.koppelnNichtMoeglich)
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("cockpit.einrichtung.koppelnhinweis")
                    }
                }
            }
            tokenSektion
        }
    }

    static func kurz(_ schluessel: String) -> String {
        schluessel.count > 10 ? "\(schluessel.prefix(4))…\(schluessel.suffix(4))" : schluessel
    }
}

private struct SchrittPille: View {
    enum Stand { case offen, aktiv, erledigt }
    let nummer: Int
    let titel: String
    let stand: Stand

    var body: some View {
        Text(stand == .erledigt ? "✓ \(titel)" : "\(nummer) \(titel)")
            .font(.system(size: 11, weight: stand == .aktiv ? .semibold : .regular))
            .foregroundStyle(stand == .aktiv ? Theme.onAccent : stand == .erledigt ? Theme.cyan : Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(stand == .aktiv ? Theme.cyan : stand == .erledigt ? Theme.cyan.opacity(0.14) : Theme.bgElevated,
                        in: Capsule())
            .accessibilityLabel("Schritt \(nummer) \(titel)")
    }
}

/// One SAS emoji as the SDK names it: "🐶 Hund" → symbol and word.
private struct EmojiKachel: View {
    let eintrag: String

    var body: some View {
        let teile = eintrag.split(separator: " ", maxSplits: 1).map(String.init)
        VStack(spacing: 4) {
            Text(teile.first ?? eintrag).font(.system(size: 28))
            Text(teile.count > 1 ? teile[1] : "").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(Theme.bgBase, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}
