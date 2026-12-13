import SwiftUI

/// The switch for „Ruhige Darstellung“. Shared by the macOS and iOS settings.
struct RuhigeDarstellungSchalter: View {
    var body: some View {
        @Bindable var ruhig = RuhigeDarstellung.shared
        Toggle(isOn: $ruhig.schalter) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ruhige Darstellung").foregroundStyle(Theme.textPrimary)
                Text(ruhig.istGesperrt
                     ? "Gesperrt, weil „Bewegung reduzieren“ in den Systemeinstellungen an ist."
                     : ruhig.themeOhneEffekte
                     ? "Dieses Theme zeigt keine Effekte. Deine Wahl gilt in Themes mit Effekten."
                     : "Schaltet Kacheln, Versatz, Scanlines und Animationen ab. Folgt auch „Bewegung reduzieren“ in den Systemeinstellungen.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(GlitchSchalterStil())
        .disabled(ruhig.istGesperrt)
        .accessibilityIdentifier("glitch.ruhig")
    }
}

/// The three strength levels of the Glitch theme. „Wild“ is the default; the calm switch above stops everything.
struct GlitchStaerkeAuswahl: View {
    var body: some View {
        let stand = GlitchStaerkeStand.shared
        let ruhig = RuhigeDarstellung.shared.istAktiv
        VStack(alignment: .leading, spacing: 8) {
            Text("Stärke").foregroundStyle(Theme.textPrimary)
            HStack(spacing: 8) {
                ForEach(GlitchStaerkeStand.Stufe.allCases) { stufe in
                    Button {
                        stand.setzen(stufe)
                    } label: {
                        Text(stufe.name)
                            .font(.system(size: 12, weight: stand.stufe == stufe ? .bold : .regular))
                            .foregroundStyle(stand.stufe == stufe ? Theme.onAccent : Theme.textPrimary)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(GlitchForm(stufe: 3, ruhig: ruhig)
                                .fill(stand.stufe == stufe ? Theme.cyan : Theme.bgElevated))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("glitch.staerke.\(stufe.rawValue)")
                    .accessibilityAddTraits(stand.stufe == stufe ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            Text("Wild ist der Standard. Extrem reißt ganze Abschnitte weiter auf, Ruhig bleibt nah am bisherigen Bild. „Ruhige Darstellung“ schaltet trotzdem alles ab.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(ruhig ? 0.5 : 1)
        .disabled(ruhig)
    }
}

/// Live preview with demo content. It shows the real components, so the switch acts on it at once.
struct GlitchVorschau: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlitchTitel("Demo Mira").font(.system(size: 20, weight: .bold, design: .monospaced))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .background { ZStack { Theme.bgSurface; GlitchScanlines() } }
            GlitchBruchlinie(samen: 405, teile: 22)
            VStack(alignment: .leading, spacing: 10) {
                blase("Bist du heute noch im Atelier?", eigen: false)
                blase("Bis etwa sechs.", eigen: true)
                blase("Ich bringe Kuchen mit.", eigen: false)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(GlitchRissLinien())
        }
        .background(Theme.bgBase)
        .overlay { GlitchKopfKacheln(freiLinks: 150).opacity(0.9) }
        .clipped()
        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vorschau der gewählten Darstellung")
    }

    private func blase(_ text: String, eigen: Bool) -> some View {
        HStack {
            if eigen { Spacer(minLength: 40) }
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(GlitchBlasenHintergrund(id: text, eigen: eigen))
            if !eigen { Spacer(minLength: 40) }
        }
    }
}

/// Switch of the design. The accent never follows the system accent color, also not in an inactive window.
struct GlitchSchalterStil: ToggleStyle {
    @Environment(\.isEnabled) private var aktiv

    func makeBody(configuration: Configuration) -> some View {
        let ruhig = RuhigeDarstellung.shared.istAktiv
        let form = GlitchForm(stufe: 3, ruhig: ruhig)
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    form.fill(configuration.isOn ? (aktiv ? Theme.cyan : Theme.textSecondary) : Theme.line)
                    form.stroke(Theme.textSecondary, lineWidth: configuration.isOn ? 0 : 1)
                    Rectangle()
                        .fill(configuration.isOn ? Theme.onAccent : Theme.textSecondary)
                        .frame(width: 16, height: 16)
                        .padding(3)
                }
                .frame(width: 44, height: 22)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "Ein" : "Aus")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Checkbox with the app accent. The system checkbox follows the system accent color on macOS.
struct GlitchHakenStil: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(configuration.isOn ? Theme.cyan : Theme.bgElevated)
                    RoundedRectangle(cornerRadius: 3).strokeBorder(configuration.isOn ? Theme.cyan : Theme.textSecondary.opacity(0.6))
                    if configuration.isOn {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.onAccent)
                    }
                }
                .frame(width: 15, height: 15)
                configuration.label.foregroundStyle(Theme.textPrimary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "Ein" : "Aus")
    }
}
