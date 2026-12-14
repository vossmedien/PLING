import MNCockpit
import SwiftUI

/// The cockpit chat's own colors (#65 B, Entscheidung 7). The accent stays the theme's turquoise (`Theme.cyan`).
/// Amber only for "wartet auf dich", rose only for stop and failure; project tiles from blue, violet, green and rose,
/// never amber. Every text pair reaches 4.5:1 on the card and list surfaces of all themes, dark and light
/// (values and ratios: handoffs/2026-11-12-cockpit-chat-gestaltung/README.md).
enum CockpitFarben {
    static let wartet = Color.dynamisch(GlitchFarbwert(dunkel: 0xF2B55C, hell: 0x8A5A00))
    static let wartetRahmen = Color.dynamisch(GlitchFarbwert(dunkel: 0xF2B55C, hell: 0xB77A0A))
    static let aufWartet = Color.dynamisch(GlitchFarbwert(dunkel: 0x1B1405, hell: 0xFFFFFF))
    static let stopp = Color.dynamisch(GlitchFarbwert(dunkel: 0xF0648C, hell: 0xB0244F))
    static let aufStopp = Color.dynamisch(GlitchFarbwert(dunkel: 0x2B0613, hell: 0xFFFFFF))
    /// The edge of a secondary button on a card; `Theme.line` vanishes there in the dark.
    static let knopfRand = Color.dynamisch(GlitchFarbwert(dunkel: 0x3A4150, hell: 0xC9CFD9))

    /// Tile and letter of the four project colors, in `CockpitKartenkopf.colorIndex` order.
    private static let projekte: [(GlitchFarbwert, GlitchFarbwert)] = [
        (GlitchFarbwert(dunkel: 0x7FB2FF, hell: 0x2F6FD6), GlitchFarbwert(dunkel: 0x0B1730, hell: 0xFFFFFF)),
        (GlitchFarbwert(dunkel: 0xC9A2FF, hell: 0x7448C9), GlitchFarbwert(dunkel: 0x23113F, hell: 0xFFFFFF)),
        (GlitchFarbwert(dunkel: 0x7FD69A, hell: 0x1E7A43), GlitchFarbwert(dunkel: 0x0B2614, hell: 0xFFFFFF)),
        (GlitchFarbwert(dunkel: 0xF59AC0, hell: 0xB8326E), GlitchFarbwert(dunkel: 0x2B0613, hell: 0xFFFFFF)),
    ]

    static func kachel(_ index: Int?) -> (grund: Color, zeichen: Color) {
        guard let index, projekte.indices.contains(index) else { return (Theme.bgElevated, Theme.textSecondary) }
        return (.dynamisch(projekte[index].0), .dynamisch(projekte[index].1))
    }
}

/// The project tile: the first letter on the project's fixed color. The orchestrator has its own sign.
struct CockpitProjektKachel: View {
    let kopf: CockpitKartenkopf
    var groesse: CGFloat = 20

    var body: some View {
        let farben = CockpitFarben.kachel(kopf.colorIndex)
        ZStack {
            RoundedRectangle(cornerRadius: groesse * 0.3, style: .continuous)
                .fill(kopf.isOrchestrator ? Theme.cyan.opacity(0.16) : farben.grund)
            if kopf.isOrchestrator {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: groesse * 0.55, weight: .semibold)).foregroundStyle(Theme.cyan)
            } else {
                Text(kopf.initial).font(.system(size: groesse * 0.55, weight: .bold)).foregroundStyle(farben.zeichen)
            }
        }
        .frame(width: groesse, height: groesse)
        .overlay(RoundedRectangle(cornerRadius: groesse * 0.3, style: .continuous)
                    .stroke(kopf.colorIndex == nil && !kopf.isOrchestrator ? Theme.line : .clear))
        .accessibilityHidden(true)
    }
}

/// The head of a card: tile, project name, the session's short title, the time on the right (Entscheidung 1). On the
/// iPhone the short title takes its own line.
struct CockpitKartenKopfZeile: View {
    let kopf: CockpitKartenkopf
    let zeit: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 7) {
                CockpitProjektKachel(kopf: kopf)
                Text(kopf.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).layoutPriority(1)
                #if os(macOS)
                if let detail = kopf.detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                #endif
                Spacer(minLength: 8)
                if let zeit { CockpitUhrzeit(zeit: zeit) }
            }
            #if os(iOS)
            if let detail = kopf.detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            #endif
        }
        .accessibilityElement(children: .combine)
    }
}

/// The time of a card's event, in table figures (Entscheidung 1).
struct CockpitUhrzeit: View {
    let zeit: Date

    var body: some View {
        Text(zeit, format: .dateTime.hour().minute())
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.textSecondary).fixedSize()
            .accessibilityIdentifier("cockpit.zeit")
    }
}

/// The card's kind as sign and word, not only as color (Entscheidung 4).
struct CockpitArtZeile: View {
    let symbol: String
    let text: String
    let farbe: Color

    var body: some View {
        Label {
            Text(text).font(.system(size: 12, weight: .semibold))
        } icon: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(farbe)
    }
}

/// The frame every incoming card shares: the surface, a line or the frame of its kind, the width the chat allows.
struct CockpitKartenRahmen<Inhalt: View>: View {
    var rahmen: Color = Theme.line
    var breite: CGFloat = 1
    @ViewBuilder let inhalt: Inhalt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { inhalt }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .frame(maxWidth: CockpitMass.kartenBreite, alignment: .leading)
            .background(Theme.bubbleOther, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(rahmen, lineWidth: breite))
    }
}

enum CockpitMass {
    static let kartenBreite: CGFloat = 560
    /// The least height of a tap target (Entscheidung 5).
    static let tippHoehe: CGFloat = 44
}

/// A day separator: "Heute", "Gestern", else weekday and date (Entscheidung 2). One label and one capsule on both
/// platforms; `Date.dayLabel` is the label of the other chats.
struct CockpitTagestrenner: View {
    let tag: Date

    var body: some View {
        Text(tag.dayLabel).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(Capsule().fill(Theme.bgElevated))
            .overlay(Capsule().stroke(Theme.line))
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .accessibilityIdentifier("cockpit.tag")
    }
}

/// The one connection state: a turquoise dot while all is well, a rose dot with the reason otherwise.
struct CockpitStatusZeile: View {
    let model: CockpitModel

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(model.statusLine == nil ? Theme.cyan : CockpitFarben.stopp).frame(width: 6, height: 6)
            #if os(iOS)
            Text(model.transportProblem != nil ? "Verbindung prüfen" : model.hasCurrentStatus ? "Details im Chat" : "Warte auf den Mac")
                .font(.caption).textCase(nil).foregroundStyle(Theme.textSecondary)
            #else
            Text(model.statusLine ?? "verbunden").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cockpit.status")
    }
}

/// The amber mark of what waits for the user (Entscheidung 8).
struct CockpitOffenMarke: View {
    let anzahl: Int

    var body: some View {
        Text("\(anzahl) offen").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
            .foregroundStyle(CockpitFarben.aufWartet)
            .padding(.horizontal, 7).padding(.vertical, 1.5)
            .background(CockpitFarben.wartet, in: Capsule())
            .fixedSize()
            .accessibilityIdentifier("cockpit.offen")
    }
}

/// Why the composer is locked (§4 Zustandstabelle, review 2b B1/N2): a changed coupling, a refused room, an unverified
/// service, or no trusted status yet. On the Mac it leads to the setup; the iPhone is set up from the Mac.
struct CockpitSperre: View {
    let grund: String
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(CockpitFarben.stopp)
                .padding(.top, 2)
            Text(grund).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            #if os(macOS)
            Button("Einrichtung öffnen") { openSettings() }
                .font(.system(size: 12, weight: .semibold))
                .buttonStyle(.borderedProminent).tint(Theme.magenta)
                .accessibilityIdentifier("cockpit.sperre.einrichtung")
            #else
            Text("Einrichtung am Mac").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            #endif
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.magenta.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.magenta.opacity(0.45)))
        .padding(.horizontal, 12).padding(.top, 9)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cockpit.sperre")
    }
}
