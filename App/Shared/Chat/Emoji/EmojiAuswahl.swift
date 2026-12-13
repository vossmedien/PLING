import MNCore
import SwiftUI

/// The one emoji selection for the reaction sheet and the composer picker. Search, catalogue, hits and order, skin
/// tones, categories, recently used, focus, arrow keys, Return and Escape all live here and come from
/// `EmojiSuche`/`EmojiKatalog` in the package, so both entry points cannot drift apart.
///
/// `erlaubt` is the service's allowed set for reactions (checked on the final form with skin tone); the composer
/// picker passes no restriction. `kennung` prefixes the accessibility identifiers (`emoji.…` or `reaktion.…`).
struct EmojiAuswahl: View {
    var titel: String
    var untertitel: String?
    var erlaubt: (String) -> Bool = { _ in true }
    var hinweis: String?
    var zeigtZuletzt = true
    var breite: CGFloat = 330
    var hoehe: CGFloat = 420
    var kennung: String = "emoji"
    let onWaehle: (String) -> Void
    let onSchliessen: () -> Void

    @State private var text: String
    @State private var hautfarbe = EmojiKatalog.hautfarben[0]
    @State private var auswahl = 0
    @State private var gruppe = EmojiKatalog.gruppen.first?.titel ?? ""
    @State private var zuletzt = EmojiZuletzt.geraet.liste(max: 12)
    @FocusState private var suchfeld: Bool
    #if os(macOS)
    @State private var fenster: NSWindow?
    @State private var monitor: Any?
    #endif

    init(titel: String, untertitel: String? = nil, erlaubt: @escaping (String) -> Bool = { _ in true },
         hinweis: String? = nil, zeigtZuletzt: Bool = true, breite: CGFloat = 330, hoehe: CGFloat = 420,
         kennung: String = "emoji", initialeSuche: String = "",
         onWaehle: @escaping (String) -> Void, onSchliessen: @escaping () -> Void) {
        self.titel = titel
        self.untertitel = untertitel
        self.erlaubt = erlaubt
        self.hinweis = hinweis
        self.zeigtZuletzt = zeigtZuletzt
        self.breite = breite
        self.hoehe = hoehe
        self.kennung = kennung
        self.onWaehle = onWaehle
        self.onSchliessen = onSchliessen
        _text = State(initialValue: initialeSuche)
    }

    private var sucht: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The base hits in the shared order. Both entry points use exactly this function.
    private var sichtbareGrundformen: [String] {
        if sucht { return EmojiSuche.treffer(fuer: text) }
        return EmojiKatalog.gruppen.first { $0.titel == gruppe }?.eintraege.map(\.zeichen) ?? []
    }

    /// The final forms with the chosen skin tone, restricted to what the service allows.
    private var sichtbareTreffer: [String] {
        sichtbareGrundformen.map(endgueltig).filter(erlaubt)
    }

    private func endgueltig(_ symbol: String) -> String {
        EmojiKatalog.mitHautfarbe(symbol, modifier: hautfarbe.modifier)
    }

    /// Eight fixed cells that exactly fill the sheet's content width (breite - 44) with 2 pt gaps: the widest emoji
    /// (🫵) then stays inside its cell instead of being cut at the right edge.
    private var rasterZelle: CGFloat { max(28, (breite - 58) / 8) }

    var body: some View {
        // One computation per render instead of mapping the whole catalogue several times.
        let grundformen = sichtbareGrundformen
        let angezeigt = sichtbareTreffer
        let zeigtHautfarben = grundformen.contains(where: EmojiKatalog.hatHautfarbe)
            || angezeigt.contains { symbol in
                EmojiKatalog.hautfarben.contains { !$0.modifier.isEmpty && symbol.contains($0.modifier) }
            }
        let zuletztAngezeigt = zuletzt.map(endgueltig).filter(erlaubt)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(titel).font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                    if let untertitel {
                        Text(untertitel)
                            .font(.system(size: 9.5)).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("\(kennung).katalog")
                    }
                }
                Spacer()
                if zeigtZuletzt, !zuletzt.isEmpty, !sucht {
                    Button("Zuletzt löschen") { EmojiZuletzt.geraet.leeren(); zuletzt = [] }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("\(kennung).zuletztLoeschen")
                }
                Button(action: onSchliessen) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityLabel("Schließen")
                .accessibilityIdentifier("\(kennung).schliessen")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                TextField("Suchen, z. B. daumen oder thumbs", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($suchfeld)
                    .accessibilityIdentifier("\(kennung).suche")
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityLabel("Suche leeren")
                        .accessibilityIdentifier("\(kennung).sucheLeeren")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.bgSurface))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.line))

            if zeigtHautfarben {
                HStack(spacing: 5) {
                    Text("Hautfarbe").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    ForEach(EmojiKatalog.hautfarben, id: \.modifier) { ton in
                        Button { hautfarbe = ton } label: {
                            Text(ton.modifier.isEmpty ? "✋" : "✋\(ton.modifier)")
                                .font(.system(size: 15))
                                .frame(width: 24, height: 22)
                                .background(Capsule().fill(hautfarbe.modifier == ton.modifier ? Theme.selection : .clear))
                                .overlay(Capsule().stroke(hautfarbe.modifier == ton.modifier ? Theme.cyan : .clear))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hautfarbe \(ton.name)")
                        .accessibilityIdentifier("\(kennung).hautfarbe.\(ton.name)")
                    }
                }
            }

            if sucht, angezeigt.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kein Emoji für „\(text.trimmingCharacters(in: .whitespacesAndNewlines))“ gefunden.")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("Versuche es auf Deutsch oder Englisch, etwa „Herz“, „lachen“ oder „thumbs“.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 10)
                .accessibilityIdentifier("\(kennung).keinTreffer")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if sucht {
                                grid(angezeigt, titel: nil, trefferKennung: true)
                            } else {
                                if zeigtZuletzt, !zuletztAngezeigt.isEmpty {
                                    zuletztZeile(zuletztAngezeigt)
                                }
                                kategorien
                                grid(angezeigt, titel: nil, trefferKennung: false)
                            }
                        }
                        // Width of the sheet minus its padding and the scroll indicator; keeps the last column
                        // inside the clip and everything flush with the search field on the left.
                        .frame(width: breite - 44, alignment: .leading)
                    }
                    .onChange(of: auswahl) { _, neu in
                        guard sucht, angezeigt.indices.contains(neu) else { return }
                        withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(angezeigt[neu], anchor: .center) }
                    }
                }
                .frame(maxHeight: .infinity)
            }

            if sucht {
                Text("\(angezeigt.count) Treffer")
                    .font(.system(size: 9.5)).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("\(kennung).trefferzahl")
            }

            if let hinweis {
                Text(hinweis)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(kennung).hinweis")
            }

            Text(sucht ? "↑↓ wählen · ⏎ einfügen · Esc schließt"
                       : "Tippe, um auf Deutsch oder Englisch zu suchen · Esc schließt")
                .font(.system(size: 9.5)).foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("\(kennung).hinweis")
        }
        .padding(10)
        .frame(width: breite, height: hoehe)
        .background(Theme.bgBase)
        .task {
            // Focus on opening; a tiny yield lets a popover finish its own focus pass first.
            await Task.yield()
            suchfeld = true
        }
        .onChange(of: text) { _, neu in
            auswahl = 0
            guard !neu.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let anzahl = EmojiSuche.treffer(fuer: neu).filter { erlaubt(endgueltig($0)) }.count
            AccessibilityNotification.Announcement(anzahl == 0 ? "Keine Treffer" : "\(anzahl) Treffer").post()
        }
        #if os(macOS)
        .background(FensterMelder { fenster = $0.window })
        .onAppear(perform: installiereMonitor)
        .onDisappear(perform: entferneMonitor)
        #else
        // iPhone: one Escape handler; the Mac reads Escape through its window monitor below.
        .onKeyPress(.escape) { onSchliessen(); return .handled }
        .onKeyPress(.downArrow) { guard sucht else { return .ignored }; bewege(1); return .handled }
        .onKeyPress(.upArrow) { guard sucht else { return .ignored }; bewege(-1); return .handled }
        .onKeyPress(.return) {
            guard sucht, sichtbareTreffer.indices.contains(auswahl) else { return .ignored }
            waehle(sichtbareTreffer[auswahl])
            return .handled
        }
        #endif
    }

    #if os(macOS)
    /// The search field keeps arrows and Return for its own editing, so the selection reads them at its window.
    /// Escape is handled here and nowhere else on the Mac.
    private func installiereMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === fenster else { return event }
            switch event.keyCode {
            case 125:
                guard sucht else { return event }
                bewege(1)
                return nil
            case 126:
                guard sucht else { return event }
                bewege(-1)
                return nil
            case 36, 76:
                guard sucht, sichtbareTreffer.indices.contains(auswahl) else { return event }
                waehle(sichtbareTreffer[auswahl])
                return nil
            case 53:
                onSchliessen()
                return nil
            default:
                return event
            }
        }
    }

    private func entferneMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
    #endif

    private var kategorien: some View {
        FlussLayout(abstand: 6) {
            ForEach(EmojiKatalog.gruppen, id: \.titel) { g in
                Button { gruppe = g.titel; auswahl = 0 } label: {
                    Text(g.titel)
                        .font(.system(size: 11, weight: gruppe == g.titel ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(gruppe == g.titel ? Theme.selection : .clear))
                        .overlay(Capsule().stroke(gruppe == g.titel ? Theme.cyan : Theme.line))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(gruppe == g.titel ? .isSelected : [])
                .accessibilityIdentifier("\(kennung).gruppe.\(g.titel)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func zuletztZeile(_ symbole: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Zuletzt").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(rasterZelle), spacing: 2), count: 8),
                      alignment: .leading, spacing: 2) {
                ForEach(symbole, id: \.self) { symbol in
                    Button { waehle(symbol) } label: {
                        Text(symbol).font(.system(size: 17))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Zuletzt verwendet \(symbol), \(EmojiKatalog.beschreibung(fuer: symbol))")
                    .accessibilityIdentifier("\(kennung).zuletzt.\(symbol)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func grid(_ symbole: [String], titel: String?, trefferKennung: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let titel {
                Text(titel).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(rasterZelle), spacing: 2), count: 8),
                      alignment: .leading, spacing: 2) {
                ForEach(Array(symbole.enumerated()), id: \.offset) { index, symbol in
                    let markiert = sucht && index == auswahl
                    Button { waehle(symbol) } label: {
                        Text(symbol).font(.system(size: 17))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(markiert ? Theme.selection : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(markiert ? Theme.cyan : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(symbol)
                    .accessibilityLabel("\(symbol), \(EmojiKatalog.beschreibung(fuer: symbol))")
                    .accessibilityAddTraits(markiert ? .isSelected : [])
                    .accessibilityIdentifier("\(kennung).\(trefferKennung ? "treffer" : "eintrag").\(symbol)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 2)
    }

    /// Selection and skin tone come from the same catalogue for both entry points. The pick records the emoji as
    /// recently used, exactly once, and the caller decides whether the sheet closes.
    private func waehle(_ symbol: String) {
        let fertig = endgueltig(symbol)
        guard erlaubt(fertig) else { return }
        EmojiZuletzt.geraet.merken(fertig)
        zuletzt = EmojiZuletzt.geraet.liste(max: 12)
        onWaehle(fertig)
    }

    private func bewege(_ schritt: Int) {
        let treffer = sichtbareTreffer
        guard !treffer.isEmpty else { return }
        auswahl = (auswahl + schritt + treffer.count) % treffer.count
        AccessibilityNotification.Announcement(
            "\(EmojiKatalog.beschreibung(fuer: treffer[auswahl])) ausgewählt").post()
    }
}

/// A true flow: each chip keeps its natural width, wraps to the next line when the sheet is full, and uses the same
/// gap in every direction. „Essen & Trinken“ therefore stays on one line instead of wrapping inside a fixed column.
private struct FlussLayout: Layout {
    var abstand: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let breite = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var zeile: CGFloat = 0
        for subview in subviews {
            let groesse = subview.sizeThatFits(.unspecified)
            if x > 0, x + groesse.width > breite {
                x = 0
                y += zeile + abstand
                zeile = 0
            }
            x += groesse.width + abstand
            zeile = max(zeile, groesse.height)
        }
        return CGSize(width: breite.isFinite ? breite : max(0, x - abstand), height: y + zeile)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var zeile: CGFloat = 0
        for subview in subviews {
            let groesse = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + groesse.width > bounds.maxX {
                x = bounds.minX
                y += zeile + abstand
                zeile = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(groesse))
            x += groesse.width + abstand
            zeile = max(zeile, groesse.height)
        }
    }
}
