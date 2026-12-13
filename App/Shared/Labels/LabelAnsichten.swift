import MNCore
import MNMatrix
import SwiftUI

/// Label colours as SwiftUI colours: text and square on the mark's own background, light and dark from the fixed
/// pairs in `LabelFarbe` (their contrast is tested there).
extension LabelFarbe {
    var text: Color { .dynamisch(GlitchFarbwert(dunkel: dunkel.text, hell: hell.text)) }
    var grund: Color { .dynamisch(GlitchFarbwert(dunkel: dunkel.grund, hell: hell.grund)) }
}

/// One mark in a chat row.
struct LabelMarke: View {
    let label: ChatLabel
    var groesse: CGFloat = 10.5

    var body: some View {
        Text(label.name)
            .font(.system(size: groesse, weight: .semibold))
            .foregroundStyle(label.farbe.text)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(label.farbe.grund))
            .fixedSize()
    }
}

/// The row's marks: at most two, then "+N". Draws nothing for a chat without labels, so it stays as compact as before.
struct LabelMarkenZeile: View {
    let marken: LabelMarken
    var groesse: CGFloat = 10.5

    var body: some View {
        if !marken.istLeer {
            HStack(spacing: 4) {
                ForEach(marken.sichtbar) { LabelMarke(label: $0, groesse: groesse) }
                if let mehr = marken.mehrText {
                    Text(mehr)
                        .font(.system(size: groesse, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line))
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Labels: " + marken.alleNamen)
        }
    }
}

extension LabelMarken {
    /// For VoiceOver: the visible names and how many more.
    var alleNamen: String {
        (sichtbar.map(\.name) + (weitere > 0 ? ["\(weitere) weitere"] : [])).joined(separator: ", ")
    }
}

/// The iPhone's sheet: checkmarks per label and a new label, opened by the swipe action or the long press.
struct PhoneLabelBlatt: View {
    let preferences: InboxPreferences
    let roomID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { LabelAuswahlListe(preferences: preferences, roomID: roomID) }
                .scrollContentBackground(.hidden)
                .background(Theme.bgBase)
                .navigationTitle("Labels")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// What the screens say when the labels' share of the account document is used up.
enum LabelGrenze {
    static let labelsVoll = "Mehr Labels passen nicht in die Kontodaten. Lösche ein Label, um ein neues anzulegen."
    static let chatsVoll = "Mehr beschriftete Chats passen nicht in die Kontodaten. Nimm ein Label von einem anderen Chat."
}

/// The square that stands for a label's colour in chips, menus and settings.
struct LabelQuadrat: View {
    let farbe: LabelFarbe
    var kante: CGFloat = 8
    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(farbe.text).frame(width: kante, height: kante)
            .accessibilityHidden(true)
    }
}

extension InboxModel {
    /// The names of the chosen label chips, for headings and the empty state.
    var gewaehlteLabelNamen: [String] {
        preferences.labels.labels.filter { filter.containsLabel($0.id) }.map(\.name)
    }
}

/// Checkmark list of all labels for one chat plus a field for a new one. The iPhone's sheet; the Mac's context menu
/// uses `LabelMenue`.
struct LabelAuswahlListe: View {
    let preferences: InboxPreferences
    let roomID: String
    @State private var neuerName = ""
    @State private var neueFarbe: LabelFarbe = .cyan

    var body: some View {
        Section {
            if preferences.labels.istLeer {
                Text("Noch keine Labels. Lege unten eins an.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
            }
            ForEach(preferences.labels.labels) { label in
                let traegt = preferences.labels.traegt(roomID, label.id)
                Button {
                    preferences.setzeLabel(label.id, an: roomID, !traegt)
                } label: {
                    HStack(spacing: 10) {
                        LabelQuadrat(farbe: label.farbe, kante: 10)
                        Text(label.name).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if traegt { Image(systemName: "checkmark").foregroundStyle(Theme.cyan).fontWeight(.semibold) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!traegt && !preferences.labels.kannZuordnen(roomID, label.id))
                .accessibilityAddTraits(traegt ? .isSelected : [])
                .accessibilityIdentifier("labels.zuordnen.\(label.name)")
            }
        } header: {
            Text("Labels")
        } footer: {
            Text(preferences.labels.kannZuordnen(roomID) ? "Ein Chat kann mehrere Labels tragen. Labels gelten auf allen deinen Geräten."
                 : LabelGrenze.chatsVoll)
        }
        Section("Neues Label") {
            HStack(spacing: 8) {
                TextField("Name", text: $neuerName)
                    .onSubmit(anlegen)
                    .accessibilityIdentifier("labels.neu.name")
                Button("Anlegen", action: anlegen)
                    .disabled(ChatLabel.bereinigt(neuerName) == nil || !preferences.labels.kannLabelAnlegen)
                    .accessibilityIdentifier("labels.neu.anlegen")
            }
            LabelFarbWahl(farbe: $neueFarbe)
        }
    }

    /// A new label goes onto this chat at once: that is what the user came here for.
    private func anlegen() {
        guard let label = preferences.legeLabelAn(neuerName, farbe: neueFarbe) else { return }
        preferences.setzeLabel(label.id, an: roomID, true)
        neuerName = ""
    }
}

/// The seven colours as squares to tap.
struct LabelFarbWahl: View {
    @Binding var farbe: LabelFarbe

    var body: some View {
        HStack(spacing: 8) {
            ForEach(LabelFarbe.allCases, id: \.self) { kandidat in
                Button { farbe = kandidat } label: {
                    RoundedRectangle(cornerRadius: 4).fill(kandidat.text)
                        .frame(width: 20, height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(farbe == kandidat ? Theme.textPrimary : .clear,
                                                                                lineWidth: 2).padding(-4))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kandidat.name)
                .accessibilityAddTraits(farbe == kandidat ? .isSelected : [])
                .accessibilityIdentifier("labels.farbe.\(kandidat.rawValue)")
            }
        }
    }
}

/// Managing the account's labels: rename, recolour, delete after asking, create. Mac settings and iPhone settings
/// show the same form.
struct LabelVerwaltung: View {
    let preferences: InboxPreferences
    @State private var entwuerfe: [String: String] = [:]
    @State private var zuLoeschen: ChatLabel?
    @State private var neuerName = ""
    @State private var neueFarbe: LabelFarbe = .cyan
    @FocusState private var fokus: String?

    var body: some View {
        Section {
            if preferences.labels.istLeer {
                Text("Noch keine Labels.").font(.footnote).foregroundStyle(Theme.textSecondary)
            }
            ForEach(preferences.labels.labels) { label in zeile(label) }
        } header: {
            Text("Labels")
        } footer: {
            Text("Gelten auf allen deinen Geräten. Ein Chat kann mehrere Labels tragen. Umbenennen und Farbe wirken sofort.")
        }
        Section {
            HStack(spacing: 8) {
                // Hidden label: a grouped Mac form would otherwise put the title left and the name right-aligned.
                TextField("Neues Label", text: $neuerName, prompt: Text("Neues Label"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .onSubmit(anlegen)
                    .accessibilityIdentifier("settings.labels.neu.name")
                Button("Anlegen", action: anlegen)
                    .disabled(ChatLabel.bereinigt(neuerName) == nil || !preferences.labels.kannLabelAnlegen)
                    .accessibilityIdentifier("settings.labels.neu.anlegen")
            }
            LabelFarbWahl(farbe: $neueFarbe)
        } header: {
            Text("Neues Label")
        } footer: {
            Text(preferences.labels.kannLabelAnlegen
                 ? "Löschen entfernt das Label von allen Chats, nach Rückfrage. Sieben feste Farben, damit der Kontrast hell und dunkel stimmt."
                 : LabelGrenze.labelsVoll)
        }
        .alert("Label löschen?", isPresented: Binding(get: { zuLoeschen != nil }, set: { if !$0 { zuLoeschen = nil } }),
               presenting: zuLoeschen) { label in
            Button("Abbrechen", role: .cancel) { zuLoeschen = nil }
            Button("Löschen", role: .destructive) {
                preferences.loescheLabel(label.id)
                zuLoeschen = nil
            }
        } message: { label in
            Text(loeschHinweis(label))
        }
        .onChange(of: fokus) { alt, _ in if let alt { uebernehmeName(alt) } }
    }

    private func zeile(_ label: ChatLabel) -> some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(LabelFarbe.allCases, id: \.self) { farbe in
                    Button { preferences.faerbeLabel(label.id, in: farbe) } label: {
                        Label(farbe.name, systemImage: farbe == label.farbe ? "checkmark.square.fill" : "square.fill")
                    }
                }
            } label: {
                LabelQuadrat(farbe: label.farbe, kante: 14)
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Farbe von \(label.name): \(label.farbe.name)")
            .accessibilityIdentifier("settings.labels.farbe.\(label.name)")
            TextField("Name", text: Binding(get: { entwuerfe[label.id] ?? label.name }, set: { entwuerfe[label.id] = $0 }),
                      prompt: Text("Name"))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .focused($fokus, equals: label.id)
                .onSubmit { uebernehmeName(label.id) }
                .accessibilityIdentifier("settings.labels.name.\(label.name)")
            Spacer(minLength: 8)
            let anzahl = preferences.labels.anzahlChats(label.id)
            Text(anzahl == 1 ? "1 Chat" : "\(anzahl) Chats")
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                .fixedSize()
            Button { zuLoeschen = label } label: {
                Image(systemName: "trash").foregroundStyle(Theme.error)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Label \(label.name) löschen")
            .accessibilityIdentifier("settings.labels.loeschen.\(label.name)")
        }
    }

    private func loeschHinweis(_ label: ChatLabel) -> String {
        let anzahl = preferences.labels.anzahlChats(label.id)
        let chats = anzahl == 0 ? "" : anzahl == 1 ? ", auch von einem Chat" : ", auch von \(anzahl) Chats"
        return "„\(label.name)“ wird auf allen Geräten entfernt\(chats). Die Chats selbst bleiben."
    }

    /// A name is taken when the field is left or confirmed, not per keystroke: one change for the other devices. An
    /// empty field falls back to the old name.
    private func uebernehmeName(_ id: String) {
        guard let entwurf = entwuerfe.removeValue(forKey: id) else { return }
        preferences.benenneLabel(id, in: entwurf)
    }

    private func anlegen() {
        guard preferences.legeLabelAn(neuerName, farbe: neueFarbe) != nil else { return }
        neuerName = ""
    }
}

#if os(macOS)
/// The context menu's "Labels" submenu: a checkmark per label and "Neues Label …", which asks for the name.
struct LabelMenue: View {
    let preferences: InboxPreferences
    let roomID: String
    var neuesLabel = true

    var body: some View {
        Menu("Labels") {
            ForEach(preferences.labels.labels) { label in
                let traegt = preferences.labels.traegt(roomID, label.id)
                Toggle(isOn: Binding(get: { traegt }, set: { preferences.setzeLabel(label.id, an: roomID, $0) })) {
                    Text(label.name)
                }
                .disabled(!traegt && !preferences.labels.kannZuordnen(roomID, label.id))
            }
            if neuesLabel {
                if !preferences.labels.istLeer { Divider() }
                Button("Neues Label …") { LabelNeuAnfrage.shared.roomID = roomID }
            }
        }
    }
}

/// The Mac asks for a new label's name in a dialog; a menu cannot hold a text field.
@MainActor @Observable
final class LabelNeuAnfrage {
    static let shared = LabelNeuAnfrage()
    var roomID: String?
}

private struct LabelNeuDialog: ViewModifier {
    let preferences: InboxPreferences
    @State private var anfrage = LabelNeuAnfrage.shared
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert("Neues Label", isPresented: Binding(get: { anfrage.roomID != nil },
                                                          set: { if !$0 { anfrage.roomID = nil } })) {
            TextField("Name", text: $name)
                .accessibilityIdentifier("labels.neu.dialog.name")
            Button("Abbrechen", role: .cancel) { name = ""; anfrage.roomID = nil }
            Button("Anlegen") {
                if let roomID = anfrage.roomID, let label = preferences.legeLabelAn(name, farbe: naechsteFarbe) {
                    preferences.setzeLabel(label.id, an: roomID, true)
                }
                name = ""
                anfrage.roomID = nil
            }
        } message: {
            Text("Das Label kommt gleich an diesen Chat. Farbe und Name lassen sich in den Einstellungen ändern.")
        }
    }

    /// The first colour no label has yet, so new labels do not all look alike.
    private var naechsteFarbe: LabelFarbe {
        let belegt = Set(preferences.labels.labels.map(\.farbe))
        return LabelFarbe.allCases.first { !belegt.contains($0) } ?? .cyan
    }
}

extension View {
    func labelNeuDialog(_ preferences: InboxPreferences) -> some View { modifier(LabelNeuDialog(preferences: preferences)) }
}
#endif
