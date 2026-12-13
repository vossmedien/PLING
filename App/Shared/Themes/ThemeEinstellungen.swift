import SwiftUI

/// The theme rows, shared by the macOS and iOS settings. The swatches show each theme as it is, whatever is chosen.
struct ThemeAuswahl: View {
    var body: some View {
        let gewaehlt = ThemeStand.shared.theme
        ForEach(ThemeKatalog.alle) { theme in
            let aktiv = theme.id == gewaehlt.id
            Button {
                ThemeStand.shared.waehlen(theme)
            } label: {
                HStack(spacing: 12) {
                    HStack(spacing: 3) {
                        Color.dynamisch(theme.farben.flaeche).overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
                            .frame(width: 14, height: 24)
                        Color.dynamisch(theme.farben.cyan).frame(width: 14, height: 24)
                        Color.dynamisch(theme.farben.magenta).frame(width: 14, height: 24)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.name).foregroundStyle(Theme.textPrimary)
                        Text(theme.beschreibung).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    if aktiv {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.cyan)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("theme.\(theme.id)")
            .accessibilityAddTraits(aktiv ? .isSelected : [])
        }
    }
}

/// The glass switch, independent of the theme.
struct GlassSchalter: View {
    var body: some View {
        let stand = ThemeStand.shared
        Toggle(isOn: Binding(get: { stand.glassAktiv }, set: { stand.glassSetzen($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Glass").foregroundStyle(Theme.textPrimary)
                Text(stand.glassGesperrt
                     ? "Gesperrt, weil „Transparenz reduzieren“ in den Systemeinstellungen an ist."
                     : "Flächen werden durchscheinend. Folgt auch „Transparenz reduzieren“ in den Systemeinstellungen.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(GlitchSchalterStil())
        .disabled(stand.glassGesperrt)
        .accessibilityIdentifier("theme.glass")
    }
}
