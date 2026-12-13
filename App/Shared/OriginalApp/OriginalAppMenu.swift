import MNMatrix
import SwiftUI

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Whether the service's own app is installed on this device. A scheme the app registers is the cheapest reliable
/// check: `NSWorkspace` on the Mac, `canOpenURL` on the iPhone (the schemes are listed in `LSApplicationQueriesSchemes`).
enum OriginalAppVerfuegbarkeit {
    static var plattform: OriginalAppPlattform {
        #if os(macOS)
        .mac
        #else
        .ios
        #endif
    }

    static func vorhanden(_ netzwerk: Network) -> Bool {
        guard let ziel = OriginalAppKatalog.ziel(netzwerk: netzwerk, kennung: nil, plattform: plattform,
                                                 aktion: .oeffnen, istGruppe: true) else { return false }
        return kannOeffnen(ziel.url)
    }

    static func kannOeffnen(_ url: URL) -> Bool {
        #if os(macOS)
        NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        #else
        UIApplication.shared.canOpenURL(url)
        #endif
    }

    @MainActor
    static func oeffnen(_ url: URL, fertig: @escaping @MainActor (Bool) -> Void) {
        #if os(macOS)
        fertig(NSWorkspace.shared.open(url))
        #else
        UIApplication.shared.open(url, options: [:]) { erfolg in
            Task { @MainActor in fertig(erfolg) }
        }
        #endif
    }
}

/// The menu entries for the service's own app. `vorschau` is only for the lab: it shows the entries with invented
/// data even when the app is not installed, so the layout can be inspected without a real account.
struct OriginalAppEintraege: View {
    let room: RoomSummary
    @Binding var hinweis: String?
    var vorschau = false

    var body: some View {
        if OriginalAppKatalog.unterstuetzt(room.network) {
            if vorschau || OriginalAppVerfuegbarkeit.vorhanden(room.network) {
                let ziele = OriginalAppKatalog.aktionen(netzwerk: room.network, kennung: room.appKennung,
                                                        plattform: OriginalAppVerfuegbarkeit.plattform,
                                                        istGruppe: room.isGroup || room.isStatusFeed || room.isInvite)
                ForEach(ziele, id: \.aktion) { ziel in
                    Button {
                        OriginalAppVerfuegbarkeit.oeffnen(ziel.url) { erfolg in
                            if erfolg {
                                hinweis = ziel.hinweis
                            } else {
                                hinweis = "\(ziel.dienst) ließ sich nicht öffnen. Ist die App installiert?"
                            }
                        }
                    } label: {
                        Label(ziel.beschriftung, systemImage: ziel.symbol)
                    }
                    .help(ziel.hinweis ?? ziel.beschriftung)
                    .accessibilityLabel(ziel.beschriftung)
                    .accessibilityHint(ziel.hinweis ?? "")
                    .accessibilityIdentifier("chat.originalapp.\(ziel.aktion.rawValue)")
                }
            }
        }
    }
}

/// The chat header's entry point. Hidden when the service has no original app on this device, so no menu opens
/// onto nothing.
struct OriginalAppMenu: View {
    let room: RoomSummary
    @Binding var hinweis: String?
    var vorschau = false

    static func sichtbar(room: RoomSummary, vorschau: Bool = false) -> Bool {
        OriginalAppKatalog.unterstuetzt(room.network)
            && (vorschau || OriginalAppVerfuegbarkeit.vorhanden(room.network))
    }

    var body: some View {
        Menu {
            OriginalAppEintraege(room: room, hinweis: $hinweis, vorschau: vorschau)
        } label: {
            Image(systemName: "arrow.up.forward.app")
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .frame(width: 34)
        .help("In der Original-App öffnen")
        #endif
        .accessibilityLabel("In der Original-App öffnen")
        .accessibilityIdentifier("chat.originalapp")
    }
}

/// The short sentence after the app comes back: what the service does not do, or what is left to tap. It stays
/// until the user closes it, so a quick app switch does not lose it.
struct OriginalAppHinweisLeiste: View {
    let text: String
    let schliessen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 11))
                .foregroundStyle(Theme.cyan)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: schliessen) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityLabel("Hinweis schließen")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgSurface)
        .accessibilityElement(children: .combine)
    }
}
