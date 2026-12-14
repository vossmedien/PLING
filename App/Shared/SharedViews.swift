import MNCore
import MNMatrix
import MNWeb
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Views and helpers shared by the macOS app and the iOS companion.

/// Service tile: tinted rounded square with the service glyph.
struct ServiceTile: View {
    let service: Service?
    var size: CGFloat = Theme.tileSize

    private var brand: Image? {
        guard let id = service?.id else { return nil }
        #if os(macOS)
        if let image = NSImage(named: id) { return Image(nsImage: image) }
        #else
        if let image = UIImage(named: id) { return Image(uiImage: image) }
        #endif
        return nil
    }

    var body: some View {
        let tint = service?.tintHex ?? "6B7280"
        GlitchForm.kachel(size)
            .fill(Color(hexString: tint))
            .frame(width: size, height: size)
            .overlay {
                if let brand {
                    brand.resizable().scaledToFit().frame(width: DienstKachel.glyphGroesse(fuer: size), height: DienstKachel.glyphGroesse(fuer: size))
                } else {
                    Image(systemName: service?.symbol ?? "globe")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(Color.glyphe(aufDienstfarbe: tint))
                }
            }
            .accessibilityHidden(true)
    }
}

/// An account tile. A self-hosted account without a catalog brand shows the icon its page names; without
/// one the neutral service tile (globe) stays.
struct AccountServiceTile: View {
    let account: Account
    var size: CGFloat = Theme.tileSize

    #if os(macOS)
    @State private var icon: NSImage?
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(GlitchForm.kachel(size))
            } else {
                ServiceTile(service: account.service, size: size)
            }
            #else
            ServiceTile(service: account.service, size: size)
            #endif
        }
        #if os(macOS)
        .task(id: account.id.uuidString + "|" + (account.url?.absoluteString ?? "")) {
            guard account.serviceID == "custom" else { return }
            icon = await ServiceIconStore.shared.icon(for: account)
        }
        #endif
        .accessibilityHidden(true)
    }
}

/// Message text without Markdown interpretation; only plain addresses (web, mail, phone) and the checked `[text](url)`
/// links of `LinkText` become links, so a link's target is always visible.
enum SafeText {
    /// Renders the on-device model's Markdown (bullets, bold) without turning foreign text into links.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    @MainActor static func attributed(_ text: String) -> AttributedString {
        guard !text.isEmpty else { return AttributedString() }
        // Reading `zustand` tracks theme/glass changes via Observation so link colors refresh immediately.
        let zustand = ThemeStand.shared.zustand
        let schluessel = "\(zustand.theme.id)|\(zustand.glassAktiv)"
        let linkFarbe = zustand.farben.cyan
        return SafeTextCache.wert(fuer: text, themeSchluessel: schluessel) {
            baueAttributed(text, linkFarbe: linkFarbe)
        }
    }

    private static func baueAttributed(_ text: String, linkFarbe: Color) -> AttributedString {
        var result = AttributedString()
        for teil in LinkText.teile(text) {
            switch teil {
            case .text(let s): result += erkannt(s, linkFarbe: linkFarbe)
            case .link(let sichtbar, let url):
                // `[text](url)` of a bridge: the text is the link; only http(s) targets become links.
                var stueck = AttributedString(sichtbar)
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    stueck.link = url
                    stueck.foregroundColor = linkFarbe
                }
                result += stueck
            }
        }
        return result
    }

    /// Web, mail and phone addresses become links by the one shared rule (`LinkText.erkannt`, #86).
    private static func erkannt(_ text: String, linkFarbe: Color) -> AttributedString {
        var result = AttributedString(text)
        for fund in LinkText.erkannt(text) {
            guard let attrRange = Range(fund.bereich, in: result) else { continue }
            result[attrRange].link = fund.url
            result[attrRange].foregroundColor = linkFarbe
        }
        return result
    }
}

/// Bounded main-actor cache for `SafeText.attributed`, invalidated immediately whenever theme or glass changes.
@MainActor
private enum SafeTextCache {
    private static var themeSchluessel = ""
    private static var eintraege: [String: AttributedString] = [:]
    private static let grenze = 1024

    static func wert(fuer text: String, themeSchluessel schluessel: String,
                     baue: () -> AttributedString) -> AttributedString {
        if themeSchluessel != schluessel {
            eintraege.removeAll(keepingCapacity: true)
            themeSchluessel = schluessel
        }
        if let gecacht = eintraege[text] { return gecacht }
        let gebaut = baue()
        if eintraege.count >= grenze { eintraege.removeAll(keepingCapacity: true) }
        eintraege[text] = gebaut
        return gebaut
    }
}

/// The list asks for the same time on every scroll frame. `Calendar` and the format style are not free, and a
/// row's minute does not change while the user scrolls. The cache is bounded and drops at midnight, when "Heute",
/// "Gestern" and the weekday labels change meaning.
@MainActor
private enum InboxLabelCache {
    private static var labels: [Date: String] = [:]
    private static var day: Date?

    static func label(for date: Date) -> String {
        let today = Calendar.current.startOfDay(for: Date())
        if day != today {
            labels.removeAll(keepingCapacity: true)
            day = today
        }
        let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
        if let cached = labels[minute] { return cached }
        let text = compute(minute)
        if labels.count > 512 { labels.removeAll(keepingCapacity: true) }
        labels[minute] = text
        return text
    }

    private static func compute(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        // A bare time for yesterday read like today: yesterday's 14:28 seemed to stand below today's 8:04 out of order
        // (report 8.11.2026). The list sorts by the full time; the label must say which day.
        if cal.isDateInYesterday(date) { return RelativerTag.text(date) }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits))
    }
}

/// "Heute" and "Gestern" in the language the weekday next to them uses: the system's relative day formatting
/// (review 8.11.2026, N3). Only asked for today and yesterday; every other day keeps its explicit format.
private enum RelativerTag {
    // DateFormatter is not Sendable but is safe to use from several threads for formatting once configured.
    private nonisolated(unsafe) static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func text(_ date: Date) -> String { formatter.string(from: date) }
}

extension Date {
    /// "14:32", "Gestern", "Mo", "12.10.26"
    @MainActor var inboxLabel: String { InboxLabelCache.label(for: self) }
}

extension Date {
    var dayLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) || cal.isDateInYesterday(self) { return RelativerTag.text(self) }
        return formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
