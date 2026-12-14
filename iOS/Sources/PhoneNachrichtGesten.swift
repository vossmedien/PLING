import MNCore
import MNMatrix
import SwiftUI
import UIKit

// The two message gestures of the iPhone chat: a long press opens the overlay with reaction bar and action menu
// over the chat, a rightward swipe starts the reply. Placement and thresholds live in MNCore (`NachrichtOverlayLayout`,
// `AntwortWisch`), which actions a message offers in MNMatrix (`Nachrichtenaktion`), so the rules are tested once.

/// Last known frame of every visible bubble in window coordinates. A plain class in `@State`: scrolling writes it on
/// every frame, and that must not re-render the chat. Read only at the moment the overlay opens.
final class BlasenRahmen {
    var werte: [String: CGRect] = [:]
}

/// What the overlay shows: the message, its place on screen when the press started and its row group.
struct NachrichtOverlayZiel: Identifiable {
    let message: ChatMessage
    let gruppe: Nachrichtengruppe
    let rahmen: CGRect
    var id: String { message.id }
}

/// One entry of the overlay menu.
struct OverlayAktion: Identifiable {
    let art: Nachrichtenaktion
    let titel: String
    var id: Nachrichtenaktion { art }
}

/// The long-press overlay. It floats over the whole chat (presented without animation of its own presentation), so the
/// chat's layout never changes; the message is drawn again at its place, the rest is dimmed and blurred.
struct PhoneNachrichtOverlay<Blase: View>: View {
    let ziel: NachrichtOverlayZiel
    let regel: Reaktionsregel
    let aktionen: [OverlayAktion]
    /// A service limit worth naming before the user picks (one reaction only, reply as quote).
    let hinweis: String?
    var namen: (ChatMessage.Reaction) -> [String] = { _ in [] }
    let onReaktion: (String) -> Void
    let onAlle: () -> Void
    let onAktion: (Nachrichtenaktion) -> Void
    let onSchliessen: () -> Void
    @ViewBuilder let blase: () -> Blase

    // Not private: a private stored property would make the memberwise initializer private to this file.
    @Environment(\.accessibilityReduceMotion) var ruhig
    @State var leiste: CGSize = .zero
    @State var menue: CGSize = .zero
    @State var offen = false

    private var gemessen: Bool { leiste != .zero && menue != .zero }

    var body: some View {
        GeometryReader { proxy in
            let ursprung = proxy.frame(in: .global).origin
            let bereich = CGRect(origin: .zero, size: proxy.size)
            let lage = NachrichtOverlayLayout.platziere(
                blase: ziel.rahmen.offsetBy(dx: -ursprung.x, dy: -ursprung.y), bereich: bereich,
                leiste: leiste, menue: menue, eigen: ziel.message.angezeigtEigen)
            ZStack(alignment: .topLeading) {
                abdunkelung
                blasenKopie(lage)
                Reaktionsleiste(message: ziel.message, regel: regel, onWaehlen: onReaktion, onAlle: onAlle)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { leiste = $0 }
                    .scaleEffect(offen || ruhig ? 1 : 0.6, anchor: ziel.message.angezeigtEigen ? .bottomTrailing : .bottomLeading)
                    .offset(x: lage.leiste.minX, y: lage.leiste.minY)
                menueAnsicht(hoehe: gemessen ? lage.menue.height : nil)
                    .scaleEffect(offen || ruhig ? 1 : 0.6, anchor: ziel.message.angezeigtEigen ? .topTrailing : .topLeading)
                    .offset(x: lage.menue.minX, y: lage.menue.minY)
            }
            .opacity(gemessen && (offen || ruhig) ? 1 : 0)
        }
        // A container of its own: an identifier on a plain stack would overwrite every child's identifier.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onSchliessen() }
        .accessibilityIdentifier("nachricht.overlay")
        .onAppear {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            // Reduce Motion: no spring and no animated blur; everything stands at once.
            guard !ruhig else { offen = true; return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { offen = true }
        }
    }

    /// Dimmed and blurred chat; a tap anywhere outside bar and menu closes the overlay.
    private var abdunkelung: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.32)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { onSchliessen() }
        .accessibilityElement()
        .accessibilityLabel("Menü schließen")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("overlay.schliessen")
    }

    /// The message itself, at its place or moved inside the screen near an edge. A message taller than the room left
    /// shows its beginning and fades out at the cut.
    private func blasenKopie(_ lage: NachrichtOverlayLayout.Ergebnis) -> some View {
        blase()
            .frame(width: lage.blase.width, alignment: ziel.message.angezeigtEigen ? .trailing : .leading)
            .frame(height: lage.gekuerzt ? lage.blase.height : nil, alignment: .top)
            .clipped()
            .mask {
                if lage.gekuerzt {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82),
                                           .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                } else {
                    Rectangle()
                }
            }
            .scaleEffect(offen && !ruhig ? 1.02 : 1)
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            .allowsHitTesting(false)
            .offset(x: lage.blase.minX, y: lage.blase.minY)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("overlay.nachricht")
    }

    /// The menu at its natural height, or scrolling inside the capped frame the layout leaves for it (large text).
    /// The content is measured inside the scroll view, so the cap never feeds back into the measured size.
    private func menueAnsicht(hoehe: CGFloat?) -> some View {
        ScrollView {
            menueInhalt
                .onGeometryChange(for: CGSize.self) { $0.size } action: { menue = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 232, height: hoehe)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.bgElevated))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private var menueInhalt: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let hinweis {
                Text(hinweis)
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .accessibilityIdentifier("overlay.hinweis")
                Divider()
            }
            if ziel.message.reactions.contains(where: { !namen($0).isEmpty }) {
                ReaktionsPersonen(reaktionen: ziel.message.reactions, namen: namen)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                Divider()
            }
            ForEach(Array(aktionen.enumerated()), id: \.element.id) { index, aktion in
                if index > 0 { Divider().padding(.leading, 14) }
                Button { onAktion(aktion.art) } label: {
                    HStack(spacing: 12) {
                        Text(aktion.titel).font(.body)
                        Spacer(minLength: 8)
                        Image(systemName: aktion.art.symbol).font(.body)
                    }
                    .foregroundStyle(aktion.art == .loeschen ? Theme.error : Theme.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("overlay.aktion.\(aktion.art.rawValue)")
            }
        }
        .frame(width: 232)
    }
}

// MARK: - Reply swipe

/// A pan that only begins for a rightward, clearly horizontal pull (`AntwortWisch.beginnt`). Everything else never
/// begins, so the chat's vertical scroll and the long press (no movement) keep their touches. A touch that starts in
/// the left screen edge never reaches this recognizer: that strip belongs to the system's interactive back swipe.
struct AntwortWischGeste: UIGestureRecognizerRepresentable {
    /// Off for a message without event ID (nothing to reply to); the recognizer then never takes a touch.
    let aktiv: Bool
    let onZug: (CGFloat) -> Void
    let onEnde: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// The chat's own scroll pan; it is cancelled once the swipe has begun so the list does not drift.
        weak var scrollPan: UIGestureRecognizer?

        /// A pull from the left edge is the system's back swipe, so this recognizer ignores such a touch from its first
        /// point on. The location is taken in window coordinates, independent of the row's inset and offset.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !AntwortWisch.imRandbereich(startX: touch.location(in: nil).x)
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let tempo = pan.velocity(in: pan.view)
            let zug = pan.translation(in: pan.view)
            return AntwortWisch.beginnt(dx: tempo.x, dy: tempo.y) || AntwortWisch.beginnt(dx: zug.x, dy: zug.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if other.view is UIScrollView, other is UIPanGestureRecognizer { scrollPan = other }
            return false
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = aktiv
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = aktiv
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began:
            if let scroll = context.coordinator.scrollPan, scroll.isEnabled {
                scroll.isEnabled = false
                scroll.isEnabled = true
            }
            onZug(dx)
        case .changed:
            onZug(dx)
        case .ended:
            onEnde(dx)
        case .cancelled, .failed:
            onEnde(0)
        default:
            break
        }
    }
}

/// The swipe on one row: the row follows the finger to the right, an arrow grows on the left, a haptic tick marks the
/// threshold and the row springs back on release (without spring under Reduce Motion). An own, right-aligned bubble
/// only moves into the free room up to the screen's edge, so it is never cut off there; its arrow stands right at the
/// bubble's leading edge instead of the screen's edge.
struct AntwortWischModifier: ViewModifier {
    let aktiv: Bool
    let onAntwort: () -> Void
    /// The row is an own message (aligned to the trailing edge): arrow and offset follow its bubble, not the row.
    var eigen = false
    /// Free room from the bubble's trailing edge to the screen's edge; an own bubble never moves further right.
    var freiraum: CGFloat = 0
    /// Distance from the row's leading edge to the bubble's leading edge (an album stretches its row; a message 0).
    var pfeilAnfang: CGFloat = 0
    /// Lab photo of an intermediate state without a finger (`MN_DEBUG_WISCH`, DEBUG builds only); nil otherwise.
    var laborVersatz: CGFloat?
    // Not private, so the memberwise initializer stays reachable from the chat view.
    @Environment(\.accessibilityReduceMotion) var ruhig
    @State var versatz: CGFloat = 0

    /// The arrow's circle and its gap to the bubble.
    private static let pfeilBreite: CGFloat = 30
    private static let pfeilAbstand: CGFloat = 6
    /// Air kept between an own bubble and the screen's edge: its glitch contour stands a few points beside the frame,
    /// and a bubble flush at the edge would look cut off.
    private static let eigenerRand: CGFloat = 6

    func body(content: Content) -> some View {
        let roh = roherVersatz
        let sichtbar = eigen ? AntwortWisch.eigenerVersatz(roh, freiraum: max(0, freiraum - Self.eigenerRand)) : roh
        content
            .offset(x: sichtbar)
            // Behind the content, so the arrow sits left of the bubble: at the row's edge for others (whose bubble
            // starts there), directly at the bubble for own ones, moving with its offset.
            .background(alignment: .leading) {
                if roh > 4 {
                    let fortschritt = AntwortWisch.fortschritt(roh)
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(AntwortWisch.ausgeloest(roh) ? Theme.onAccent : Theme.cyan)
                        .frame(width: Self.pfeilBreite, height: Self.pfeilBreite)
                        .background(Circle().fill(AntwortWisch.ausgeloest(roh) ? Theme.cyan : Theme.bgElevated))
                        .scaleEffect(0.55 + 0.45 * fortschritt)
                        .opacity(Double(fortschritt))
                        .padding(.leading, Self.pfeilAbstand)
                        .offset(x: eigen ? pfeilAnfang + sichtbar
                                          - (2 * Self.pfeilAbstand + Self.pfeilBreite) : 0)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("wisch.pfeil")
                }
            }
            // The whole row keeps the gesture, also beside a short bubble, as before the arrow moved to the bubble.
            .frame(maxWidth: .infinity, alignment: eigen ? .trailing : .leading)
            .contentShape(Rectangle())
            .gesture(AntwortWischGeste(aktiv: aktiv, onZug: zug, onEnde: ende))
    }

    private var roherVersatz: CGFloat {
        laborVersatz.map(AntwortWisch.versatz) ?? versatz
    }

    private func zug(_ dx: CGFloat) {
        let neu = AntwortWisch.versatz(dx)
        if AntwortWisch.ueberschreitet(vorher: versatz, jetzt: neu) {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
        versatz = neu
    }

    private func ende(_ dx: CGFloat) {
        let ausgeloest = AntwortWisch.ausgeloest(AntwortWisch.versatz(dx))
        if ruhig {
            versatz = 0
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) { versatz = 0 }
        }
        if ausgeloest { onAntwort() }
    }
}

// MARK: - Quote preview above the composer

/// The message being answered, above the input field, with a cancel button. A service without replies says that the
/// quote goes into the text.
struct PhoneAntwortVorschau: View {
    let message: ChatMessage
    let hinweis: String?
    let onAbbrechen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(Color.dynamisch(ChatAkzent.farbe(fuer: message.senderID)))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.angezeigtEigen ? "Antwort auf deine Nachricht" : "Antwort an \(message.senderName)")
                        .font(.caption.bold())
                        .foregroundStyle(Color.dynamisch(ChatAkzent.farbe(fuer: message.senderID)))
                    Text(Antwortbezug.zitat(message))
                        .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("composer.antwort")
                // Outside the combined element, which would swallow its identifier.
                if let hinweis {
                    Text(hinweis).font(.caption2).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("composer.antwort.hinweis")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onAbbrechen) {
                Image(systemName: "xmark.circle.fill").font(.body)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Antwort abbrechen")
            .accessibilityIdentifier("composer.antwort.abbrechen")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 10).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgElevated))
        .padding(.horizontal, 12)
    }
}
