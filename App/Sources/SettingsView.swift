import SwiftUI

/// Einstellungen als eigenes macOS-Fenster: Seitenleiste wie im Entwurf, je Seite ein gruppiertes Formular.
/// Die eigene Leiste hält den Akzent auf Cyan; Werkzeugleisten-Tabs folgen sonst der Systemakzentfarbe.
struct SettingsView: View {
    @GlitchFensterAktiv private var fensterAktiv

    private enum Seite: String, CaseIterable, Identifiable {
        case darstellung = "Darstellung", allgemein = "Allgemein", mitteilungen = "Mitteilungen", dienste = "Dienste", labels = "Labels", schluessel = "Schlüssel", fokus = "Fokus", konten = "Konten", mcp = "MCP", cockpit = "Cockpit"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .darstellung: "sparkles"
            case .allgemein: "gearshape"
            case .mitteilungen: "bell"
            case .dienste: "square.grid.2x2"
            case .labels: "tag"
            case .schluessel: "key.horizontal"
            case .fokus: "moon"
            case .konten: "person.2"
            case .mcp: "terminal"
            case .cockpit: "point.3.connected.trianglepath.dotted"
            }
        }
    }

    @State private var seite: Seite

    /// `startseite` lets the lab open a page directly.
    init(startseite: String? = nil) {
        _seite = State(initialValue: startseite.flatMap { name in Seite.allCases.first { $0.rawValue == name } } ?? .allgemein)
    }

    var body: some View {
        HStack(spacing: 0) {
            leiste
            VStack(spacing: 0) {
                kopf
                GlitchBruchlinie(samen: 405, teile: 22)
                inhalt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.bgBase)
        }
        .frame(width: 880, height: 620)
        .glitchWurzel()
        .themeWurzel()
        .navigationTitle(seite.rawValue)
    }

    private var leiste: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Seite.allCases) { eintrag in
                Button {
                    seite = eintrag
                    GlitchSystem.shared.chatGewechselt(fensterLebendig: fensterAktiv)
                } label: {
                    Label(eintrag.rawValue, systemImage: eintrag.symbol)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(seite == eintrag ? Theme.onAccent : Theme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(GlitchZeilenHintergrund(id: "seite.\(eintrag.rawValue)", aktiv: seite == eintrag,
                                                            fuellung: seite == eintrag ? Theme.cyan : Theme.bgElevated))
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlitchDruckStil())
                .accessibilityIdentifier("settings.nav.\(eintrag.rawValue)")
                .accessibilityAddTraits(seite == eintrag ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .frame(width: 208)
        .frame(maxHeight: .infinity)
        .background {
            ZStack(alignment: .bottomLeading) {
                Theme.bgRail
                GlitchScanlines()
                GlitchKachelebene(.leiste)
            }
            .clipped()
        }
    }

    private var kopf: some View {
        HStack {
            GlitchTitel(seite.rawValue)
                .font(.system(size: 30, weight: .bold, design: .monospaced))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .frame(height: 84)
        .background {
            ZStack(alignment: .topTrailing) {
                Theme.bgSurface
                GlitchScanlines()
                GlitchKachelebene(.kopf)
            }
            .clipped()
        }
    }

    @ViewBuilder private var inhalt: some View {
        switch seite {
        case .darstellung: AppearanceSettingsPage()
        case .allgemein: GeneralSettingsPage()
        case .mitteilungen: NotificationsSettingsPage()
        case .dienste: ServicesSettingsPage()
        case .labels: SettingsLabelsPage()
        case .schluessel: KeySettingsPage()
        case .fokus: FocusSettingsPage()
        case .konten: AccountsSettingsPage()
        case .mcp: SettingsMCPPage()
        case .cockpit: SettingsCockpitPage()
        }
    }
}
