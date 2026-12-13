import MNCore
import MNMatrix
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// The visible reaction hint beside the chat. A single hint names person, emoji and the message; several that arrive
/// shortly after another become one line ("3 Reaktionen in 2 Chats"). It hides itself after four seconds, closes on a
/// close button or a swipe, and never takes the keyboard focus.
@MainActor @Observable
public final class ReaktionshinweisAnzeige {
    public private(set) var hinweise: [Reaktionshinweis] = []
    /// How long a hint stays: long enough to read, short enough not to cover the chat.
    public static let standzeit = Duration.seconds(4)
    /// Hints that arrive within this window of the first one are one hint.
    public static let sammelfenster: TimeInterval = 1.5

    /// Called when the user taps the toast: the host opens the chat at the message.
    @ObservationIgnored public var onOpen: ((Reaktionshinweis) -> Void)?

    @ObservationIgnored private var ausblenden: Task<Void, Never>?
    @ObservationIgnored private var fensterStart = Date.distantPast
    @ObservationIgnored private let standzeit: Duration
    @ObservationIgnored private let sammelfenster: TimeInterval

    /// The defaults are the product values; the lab passes a longer stand time so a picture can be taken.
    public init(standzeit: Duration = ReaktionshinweisAnzeige.standzeit,
                sammelfenster: TimeInterval = ReaktionshinweisAnzeige.sammelfenster) {
        self.standzeit = standzeit
        self.sammelfenster = sammelfenster
    }

    public var istSichtbar: Bool { !hinweise.isEmpty }
    public var neuester: Reaktionshinweis? { hinweise.last }
    public var darstellung: (titel: String, unterzeile: String) { ReaktionshinweisText.darstellung(hinweise) }

    public func zeige(_ hinweis: Reaktionshinweis) {
        let jetzt = Date()
        if !hinweise.isEmpty, jetzt.timeIntervalSince(fensterStart) < sammelfenster {
            hinweise.append(hinweis)
            if hinweise.count > 5 { hinweise.removeFirst(hinweise.count - 5) }
        } else {
            hinweise = [hinweis]
            fensterStart = jetzt
        }
        ausblenden?.cancel()
        let dauer = standzeit
        ausblenden = Task { [weak self] in
            try? await Task.sleep(for: dauer)
            guard !Task.isCancelled else { return }
            self?.verbergen()
        }
    }

    public func verbergen() {
        ausblenden?.cancel()
        ausblenden = nil
        hinweise = []
    }

    /// The tap opens the newest hint. For a collection that is where the last reaction happened; the earlier ones
    /// stay in their chats.
    public func oeffnen() {
        guard let ziel = neuester else { return }
        onOpen?(ziel)
    }
}

/// The toast itself. On the Mac it sits at the top right of the window, on the iPhone at the top edge.
struct ReaktionshinweisToast: View {
    @Bindable var anzeige: ReaktionshinweisAnzeige
    @Environment(\.accessibilityReduceMotion) private var reduzierteBewegung
    @Environment(\.colorScheme) private var farbschema

    var body: some View {
        if let neuester = anzeige.neuester {
            let text = anzeige.darstellung
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle().fill(Theme.bgElevated)
                    Text(Self.monogramm(neuester.person))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                }
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(text.titel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(text.unterzeile)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    anzeige.verbergen()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hinweis schließen")
                .accessibilityIdentifier("reaktionshinweis.schliessen")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 360)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Theme.line, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(farbschema == .dark ? 0.45 : 0.18), radius: 14, y: 5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture {
                anzeige.oeffnen()
                anzeige.verbergen()
            }
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { wert in
                        if wert.translation.height < -24 || abs(wert.translation.width) > 90 { anzeige.verbergen() }
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(text.titel). \(text.unterzeile)")
            .accessibilityHint("Öffnet den Chat an der Nachricht.")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("reaktionshinweis")
            .transition(reduzierteBewegung ? .opacity : .move(edge: .top).combined(with: .opacity))
            .animation(reduzierteBewegung ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86),
                       value: anzeige.hinweise)
            .onAppear { announce(text.titel + ". " + text.unterzeile) }
            .onChange(of: anzeige.hinweise) { _, _ in
                guard anzeige.istSichtbar else { return }
                let neu = anzeige.darstellung
                announce(neu.titel + ". " + neu.unterzeile)
            }
        }
    }

    /// A person's initial instead of repeating the emoji that already stands beside the name.
    private static func monogramm(_ person: String) -> String {
        let sauber = Fremdtext.saeubere(person, grenze: Fremdtext.reaktionNameGrenze)
        guard let erstes = sauber.first else { return "?" }
        return String(erstes).uppercased()
    }

    private func announce(_ text: String) {
        #if os(iOS)
        UIAccessibility.post(notification: .announcement, argument: text)
        #elseif os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #endif
    }
}

/// Placement differs per platform: the phone shows the toast at the top edge of the screen, the Mac at the top right of
/// the window. Both use the same toast and the same wording.
struct ReaktionshinweisHost: View {
    let anzeige: ReaktionshinweisAnzeige

    var body: some View {
        #if os(iOS)
        // Below the status bar / Dynamic Island: an overlay on the stack starts at the screen edge.
        GeometryReader { geo in
            ReaktionshinweisToast(anzeige: anzeige)
                .padding(.horizontal, 12)
                .padding(.top, geo.safeAreaInsets.top + 8)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        #else
        ReaktionshinweisToast(anzeige: anzeige)
            .padding(.top, 12)
            .padding(.trailing, 12)
        #endif
    }
}
