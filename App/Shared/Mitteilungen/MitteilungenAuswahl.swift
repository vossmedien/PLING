import MNCore
import MNMatrix
import SwiftUI

/// Die Abschnitte der Mitteilungsseite, auf Mac und iPhone dieselben. Jede Plattform setzt sie in ihr eigenes Formular.
struct MitteilungenAuswahl: View {
    let inbox: InboxModel

    var body: some View {
        if !inbox.policyHeardFromServer {
            Section {
                Text("Deine Wahl wird geladen. Ohne Verbindung zum Server lässt sich hier nichts ändern, damit sie nicht die eines anderen Geräts überschreibt.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mitteilungen.laden")
                Button("Erneut laden") { Task { await inbox.reloadNotificationPolicy() } }
            }
        }
        auswahl.disabled(!inbox.policyHeardFromServer)
        #if os(iOS)
        MitteilungsZustellung()
        #endif
    }

    @ViewBuilder private var auswahl: some View {
        Section {
            if inbox.isEverythingSilenced() { StummHinweis(inbox: inbox) }
            stummMenue(inbox: inbox, dienst: nil)
        } header: {
            Text("Ganze App")
        } footer: {
            hinweis("Stumm heißt: keine Mitteilung, kein Ton, kein Push – auf Mac und iPhone. Nach der Dauer gilt wieder deine Wahl. Ist die App zu diesem Zeitpunkt geschlossen, endet die Stummschaltung beim nächsten Start; auf dem Mac läuft sie pünktlich ab.")
        }

        Section {
            if inbox.notificationServices.isEmpty {
                Text("Noch kein Dienst verbunden.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            MitteilungenDienste(
                dienste: inbox.notificationServices,
                wahl: inbox.notificationPolicy,
                umschalten: { dienst, an in
                    var neu = inbox.notificationPolicy
                    neu.set(dienst, on: an)
                    Task { await inbox.setNotificationPolicy(neu) }
                },
                umschaltenTyp: { dienst, typ, an in
                    var neu = inbox.notificationPolicy
                    neu.set(typ, in: dienst, on: an)
                    Task { await inbox.setNotificationPolicy(neu) }
                }
            )
        } header: {
            Text("Dienste")
        } footer: {
            hinweis("Ein ausgeschalteter Dienst bleibt ganz still, auch bei Erwähnungen. Aufgeklappt wählst du je Dienst die Chat-Typen, das geht den Schaltern unten vor. Die Wahl gilt auf Mac und iPhone.")
        }

        Section {
            ForEach(MitteilungsTypen.alle, id: \.typ) { eintrag in
                Toggle(isOn: schalter(lesen: { $0.isOn(eintrag.typ) }, setzen: { $0.set(eintrag.typ, on: $1) })) {
                    beschriftung(eintrag.titel, eintrag.hinweis)
                }
                .accessibilityIdentifier("mitteilungen.typ.\(eintrag.typ.rawValue)")
            }
        } header: {
            Text("Chat-Typen")
        } footer: {
            hinweis("Stummgeschaltete Chats bleiben still, egal was hier steht.")
        }

        Section {
            Picker(selection: schalter(lesen: { $0.previewDefault }, setzen: { $0.previewDefault = $1 })) {
                ForEach(MitteilungsVorschau.allCases, id: \.self) { Text($0.titel).tag($0) }
            } label: {
                beschriftung("Alle Dienste", "„Nur Absender“ zeigt „Neue Nachricht“ statt des Textes, „Nur ‚Neue Nachricht‘“ auch keinen Namen.")
            }
            .accessibilityIdentifier("mitteilungen.vorschau")
            ForEach(inbox.notificationServices, id: \.self) { dienst in
                Picker(selection: schalter(lesen: { $0.ownPreview(for: dienst) }, setzen: { $0.setPreview($1, for: dienst) })) {
                    Text("Wie alle (\(inbox.notificationPolicy.previewDefault.titel))").tag(MitteilungsVorschau?.none)
                    ForEach(MitteilungsVorschau.allCases, id: \.self) { Text($0.titel).tag(Optional($0)) }
                } label: {
                    HStack(spacing: MitteilungsDarstellung.symbolAbstand) {
                        ServiceTile(service: ServiceCatalog.service(id: dienst.serviceID), size: MitteilungsDarstellung.symbolGroesse)
                        Text(dienst.displayName).foregroundStyle(Theme.textPrimary)
                    }
                }
                .accessibilityIdentifier("mitteilungen.vorschau.\(dienst.rawValue)")
            }
        } header: {
            Text("Nachrichtentext in Mitteilungen")
        } footer: {
            #if os(iOS)
            hinweis("Gilt auf Mac und iPhone. iOS hat zusätzlich „Vorschauen zeigen“ (Einstellungen → Mitteilungen → Pling): Bei „Wenn entsperrt“ zeigt das gesperrte iPhone weder Absender noch Text.")
            #else
            hinweis("Gilt auf Mac und iPhone. Das iPhone hat zusätzlich „Vorschauen zeigen“ in seinen Mitteilungs-Einstellungen; bei „Wenn entsperrt“ zeigt es gesperrt weder Absender noch Text.")
            #endif
        }

        Section {
            Toggle(isOn: schalter(lesen: { $0.reactionsEnabled }, setzen: { $0.reactionsEnabled = $1 })) {
                beschriftung("Reaktionen melden", "Reagiert jemand auf eine deiner Nachrichten, nennen Toast und Mitteilung Person, Emoji und die Nachricht. Der Chat bleibt, wo er ist.")
            }
            .accessibilityIdentifier("mitteilungen.reaktionen")
        } header: {
            Text("Reaktionen")
        } footer: {
            if inbox.reactionRuleFailed {
                hinweis("Die Pushregel für Reaktionen hat den Server nicht erreicht. Bei geschlossener App kommt dann kein Hinweis; bei offener App bleibt der Toast.")
            } else {
                hinweis("Der Hinweis nennt Person, Emoji und die Nachricht. Bei geschlossener App übernimmt eine Systemmitteilung; verschlüsselte Chats können dort still bleiben, weil der Server die Reaktion nicht sieht.")
            }
        }

        Section {
            Toggle(isOn: schalter(lesen: { $0.mentionsBreakThrough }, setzen: { $0.mentionsBreakThrough = $1 })) {
                beschriftung("Erwähnungen melden", "Eine Erwähnung kommt auch aus Gruppen und gefolgten Chats, die aus sind.")
            }
            .accessibilityIdentifier("mitteilungen.erwaehnungen")
        } header: {
            Text("Erwähnungen")
        } footer: {
            if inbox.roomsLoudOnPush > 0 {
                hinweis(lauteRaeume(inbox.roomsLoudOnPush))
            }
        }

        Section {
            if inbox.notificationExceptions.isEmpty {
                hinweis("Keine Ausnahmen.")
            }
            ForEach(inbox.notificationExceptions) { ausnahme in
                HStack(spacing: 10) {
                    ServiceTile(service: ausnahme.network.flatMap { ServiceCatalog.service(id: $0.serviceID) }, size: 24)
                    beschriftung(ausnahme.name, ausnahme.kind == .muted ? "Stumm" : "Immer melden")
                    Spacer(minLength: 4)
                    Button {
                        Task { await inbox.remove(ausnahme) }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(ausnahme.name): Ausnahme entfernen")
                    .accessibilityIdentifier("mitteilungen.ausnahme.\(ausnahme.id)")
                }
            }
        } header: {
            Text("Ausnahmen")
        } footer: {
            hinweis("„Stumm“ und „Immer melden“ setzt du im Menü eines Chats. „Immer melden“ gilt gegen alle Schalter hier, „Stumm“ geht auch ihm vor.")
        }

        Section {
            stand
            Button("Auf Standard zurücksetzen") { Task { await inbox.resetNotifications() } }
                .disabled(inbox.notificationPolicy.isDefault && inbox.notificationPolicy.mentionsBreakThrough)
                .accessibilityIdentifier("mitteilungen.zuruecksetzen")
        } footer: {
            hinweis("Auf dem iPhone wirkt die Wahl über Regeln deines Kontos. Sie gelten auch für andere Matrix-Apps mit diesem Konto. Zurücksetzen entfernt sie wieder.")
        }
    }

    @ViewBuilder private var stand: some View {
        if case .applying(let fertig, let gesamt) = inbox.pushRuleState {
            ProgressView(value: Double(fertig), total: Double(max(gesamt, 1))) {
                Text("Chats werden umgestellt …").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            .tint(Theme.cyan)
        } else if let meldung = inbox.pushRuleState.message {
            VStack(alignment: .leading, spacing: 6) {
                Text(meldung)
                    .font(.caption)
                    .foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mitteilungen.fehler")
                if inbox.pushRuleState != .notSaved {
                    Button("Erneut versuchen") { inbox.applyPushRules() }
                }
            }
        }
    }

    private func lauteRaeume(_ anzahl: Int) -> String {
        let wer = anzahl == 1 ? "1 verschlüsselte Gruppe meldet" : "\(anzahl) verschlüsselte Gruppen melden"
        return "\(wer) auf dem iPhone weiter jede Nachricht, weil der Server Erwähnungen dort nicht erkennen kann. Schalte „Erwähnungen melden“ aus, dann bleiben sie still."
    }

    private func schalter<Wert>(lesen: @escaping (NotificationPolicy) -> Wert,
                                setzen: @escaping (inout NotificationPolicy, Wert) -> Void) -> Binding<Wert> {
        Binding(get: { lesen(inbox.notificationPolicy) }, set: { wert in
            var neu = inbox.notificationPolicy
            setzen(&neu, wert)
            Task { await inbox.setNotificationPolicy(neu) }
        })
    }

    private func hinweis(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The service rows, on their own so the page and the visual check render the same layout.
struct MitteilungenDienste: View {
    let dienste: [Network]
    let wahl: NotificationPolicy
    let umschalten: (Network, Bool) -> Void
    let umschaltenTyp: (Network, NotificationPolicy.ChatType, Bool) -> Void

    @State private var offen: Set<Network>

    /// `offen` is only for the visual check: the page starts with every service closed.
    init(dienste: [Network], wahl: NotificationPolicy,
         umschalten: @escaping (Network, Bool) -> Void,
         umschaltenTyp: @escaping (Network, NotificationPolicy.ChatType, Bool) -> Void,
         offen: Set<Network> = []) {
        self.dienste = dienste
        self.wahl = wahl
        self.umschalten = umschalten
        self.umschaltenTyp = umschaltenTyp
        _offen = State(initialValue: offen)
    }

    var body: some View {
        ForEach(dienste, id: \.self) { dienst in
            #if os(macOS)
            DisclosureGroup(isExpanded: fein(dienst)) {
                feinZeilen(dienst)
            } label: {
                dienstSchalter(dienst)
                    .padding(.trailing, MitteilungsDarstellung.schalterVersatz)
            }
            #else
            HStack(spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { klappen(dienst) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .rotationEffect(.degrees(offen.contains(dienst) ? 90 : 0))
                        .frame(width: MitteilungsDarstellung.chevronSlot, height: 44)
                        .contentShape(Rectangle())
                        .animation(.easeInOut(duration: 0.16), value: offen.contains(dienst))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(offen.contains(dienst) ? "\(dienst.displayName) zuklappen" : "\(dienst.displayName) aufklappen")
                .accessibilityValue(offen.contains(dienst) ? "Aufgeklappt" : "Zugeklappt")
                .accessibilityIdentifier("mitteilungen.dienst.\(dienst.rawValue).aufklappen")

                dienstSchalter(dienst)
            }
            if offen.contains(dienst) { feinZeilen(dienst) }
            #endif
        }
    }

    private func dienstSchalter(_ dienst: Network) -> some View {
        Toggle(isOn: Binding(get: { wahl.isOn(dienst) }, set: { umschalten(dienst, $0) })) {
            HStack(spacing: MitteilungsDarstellung.symbolAbstand) {
                ServiceTile(service: ServiceCatalog.service(id: dienst.serviceID), size: MitteilungsDarstellung.symbolGroesse)
                dienstName(dienst)
            }
        }
        .accessibilityIdentifier("mitteilungen.dienst.\(dienst.rawValue)")
    }

    private func feinZeilen(_ dienst: Network) -> some View {
        ForEach(MitteilungsTypen.alle, id: \.typ) { eintrag in
            Toggle(isOn: Binding(get: { wahl.isOn(eintrag.typ, in: dienst) },
                                 set: { umschaltenTyp(dienst, eintrag.typ, $0) })) {
                Text(eintrag.titel)
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.leading, MitteilungsDarstellung.unterzeilenEinzug)
            }
            .accessibilityIdentifier("mitteilungen.fein.\(dienst.rawValue).\(eintrag.typ.rawValue)")
        }
        .disabled(!wahl.isOn(dienst))
    }

    private func klappen(_ dienst: Network) {
        if offen.contains(dienst) { offen.remove(dienst) } else { offen.insert(dienst) }
    }

    private func fein(_ dienst: Network) -> Binding<Bool> {
        Binding(get: { offen.contains(dienst) }, set: { istOffen in
            if istOffen { offen.insert(dienst) } else { offen.remove(dienst) }
        })
    }

    /// Names what a service does differently, so a closed row does not hide it.
    private func dienstName(_ dienst: Network) -> some View {
        let eigene = MitteilungsTypen.alle.filter { wahl.isOn($0.typ, in: dienst) != wahl.isOn($0.typ) }
            .map { "\($0.titel) \(wahl.isOn($0.typ, in: dienst) ? "an" : "aus")" }
        return Group {
            if eigene.isEmpty {
                Text(dienst.displayName).foregroundStyle(Theme.textPrimary)
            } else {
                beschriftung(dienst.displayName, eigene.joined(separator: ", "))
            }
        }
    }
}

enum MitteilungsTypen {
    static let alle: [(typ: NotificationPolicy.ChatType, titel: String, hinweis: String)] = [
        (.direct, "Direkt", "Chats mit einer Person."),
        (.group, "Gruppen", "Chats mit mehreren Personen."),
        (.followed, "Gefolgt", "Kanäle und Gruppen, in denen du nur mitliest."),
        (.status, "Status und Broadcast", "Status-Räume wie der von WhatsApp. Sie melden sich nur auf dem iPhone."),
    ]
}

private func beschriftung(_ titel: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(titel).foregroundStyle(Theme.textPrimary)
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
