import MNCore
import SwiftUI

/// The crop frame over the whole turned picture: dimmed surroundings, thirds while dragging, four corner handles,
/// and the frame itself can be moved. VoiceOver adjusts the four edges in steps of five percent.
struct BildEditorZuschnittRahmen: View {
    @Bindable var modell: BildEditorModell
    let lage: CGRect

    @State private var start: CGRect?

    private var rahmen: CGRect { modell.zuschnitt?.zuschnitt ?? BildBearbeitung.einheit }

    private var sicht: CGRect {
        CGRect(x: lage.minX + rahmen.minX * lage.width, y: lage.minY + rahmen.minY * lage.height,
               width: rahmen.width * lage.width, height: rahmen.height * lage.height)
    }

    /// The chosen ratio in normalised units of the turned picture; nil = free.
    private var verhaeltnis: Double? {
        let gedreht = modell.gedrehteGroesse
        guard let wert = modell.seitenverhaeltnis.wert(gedreht: gedreht), gedreht.width > 0, gedreht.height > 0 else {
            return nil
        }
        return wert / (gedreht.width / gedreht.height)
    }

    var body: some View {
        let sicht = sicht
        ZStack(alignment: .topLeading) {
            Path { pfad in
                pfad.addRect(lage)
                pfad.addRect(sicht)
            }
            .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            if start != nil {
                Path { pfad in
                    for teil in [1.0, 2.0] {
                        pfad.move(to: CGPoint(x: sicht.minX + sicht.width * teil / 3, y: sicht.minY))
                        pfad.addLine(to: CGPoint(x: sicht.minX + sicht.width * teil / 3, y: sicht.maxY))
                        pfad.move(to: CGPoint(x: sicht.minX, y: sicht.minY + sicht.height * teil / 3))
                        pfad.addLine(to: CGPoint(x: sicht.maxX, y: sicht.minY + sicht.height * teil / 3))
                    }
                }
                .stroke(.white.opacity(0.5), lineWidth: 0.5)
                .allowsHitTesting(false)
            }
            Rectangle()
                .stroke(.white, lineWidth: 1.5)
                .contentShape(Rectangle())
                .frame(width: sicht.width, height: sicht.height)
                .offset(x: sicht.minX, y: sicht.minY)
                .gesture(ziehen { anfang, dx, dy in
                    BildBearbeitung.begrenzt(anfang.offsetBy(dx: dx, dy: dy))
                })
                .accessibilityHidden(true)
            ecke(rechts: false, unten: false, bei: CGPoint(x: sicht.minX, y: sicht.minY))
            ecke(rechts: true, unten: false, bei: CGPoint(x: sicht.maxX, y: sicht.minY))
            ecke(rechts: false, unten: true, bei: CGPoint(x: sicht.minX, y: sicht.maxY))
            ecke(rechts: true, unten: true, bei: CGPoint(x: sicht.maxX, y: sicht.maxY))
            rand("Rand links", wert: rahmen.minX, bei: CGPoint(x: sicht.minX, y: sicht.midY)) { schritt in
                setze(CGRect(x: rahmen.minX + schritt, y: rahmen.minY, width: rahmen.width - schritt, height: rahmen.height))
            }
            rand("Rand rechts", wert: 1 - rahmen.maxX, bei: CGPoint(x: sicht.maxX, y: sicht.midY)) { schritt in
                setze(CGRect(x: rahmen.minX, y: rahmen.minY, width: rahmen.width - schritt, height: rahmen.height))
            }
            rand("Rand oben", wert: rahmen.minY, bei: CGPoint(x: sicht.midX, y: sicht.minY)) { schritt in
                setze(CGRect(x: rahmen.minX, y: rahmen.minY + schritt, width: rahmen.width, height: rahmen.height - schritt))
            }
            rand("Rand unten", wert: 1 - rahmen.maxY, bei: CGPoint(x: sicht.midX, y: sicht.maxY)) { schritt in
                setze(CGRect(x: rahmen.minX, y: rahmen.minY, width: rahmen.width, height: rahmen.height - schritt))
            }
        }
    }

    private func setze(_ neu: CGRect) {
        guard neu.width >= 0.05, neu.height >= 0.05 else { return }
        modell.seitenverhaeltnis = .frei
        modell.zuschnitt?.zuschnitt = BildBearbeitung.begrenzt(neu)
    }

    private func ziehen(_ neu: @escaping (CGRect, Double, Double) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(BildEditorLeinwand.raum))
            .onChanged { wert in
                if start == nil { start = rahmen }
                guard let anfang = start, lage.width > 0, lage.height > 0 else { return }
                modell.zuschnitt?.zuschnitt = neu(anfang, wert.translation.width / lage.width,
                                                  wert.translation.height / lage.height)
            }
            .onEnded { _ in start = nil }
    }

    private func ecke(rechts: Bool, unten: Bool, bei punkt: CGPoint) -> some View {
        let verhaeltnis = verhaeltnis
        return Circle()
            .fill(.white)
            .frame(width: 16, height: 16)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(punkt)
            .gesture(ziehen { anfang, dx, dy in
                Self.eckzug(anfang, rechts: rechts, unten: unten, dx: dx, dy: dy, verhaeltnis: verhaeltnis)
            })
            .accessibilityHidden(true)
    }

    /// Moves one corner; the opposite corner stays. With a fixed ratio the height follows the width.
    static func eckzug(_ anfang: CGRect, rechts: Bool, unten: Bool, dx: Double, dy: Double,
                       verhaeltnis: Double?, minimum: Double = 0.05) -> CGRect {
        var minX = anfang.minX, maxX = anfang.maxX, minY = anfang.minY, maxY = anfang.maxY
        if rechts { maxX = min(1, max(minX + minimum, maxX + dx)) } else { minX = max(0, min(maxX - minimum, minX + dx)) }
        if unten { maxY = min(1, max(minY + minimum, maxY + dy)) } else { minY = max(0, min(maxY - minimum, minY + dy)) }
        if let verhaeltnis, verhaeltnis > 0 {
            var breite = maxX - minX
            var hoehe = breite / verhaeltnis
            let platz = unten ? 1 - anfang.minY : anfang.maxY
            if hoehe > platz {
                hoehe = platz
                breite = hoehe * verhaeltnis
            }
            if rechts { maxX = minX + breite } else { minX = maxX - breite }
            if unten { maxY = anfang.minY + hoehe } else { minY = anfang.maxY - hoehe }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func rand(_ name: String, wert: Double, bei punkt: CGPoint,
                      aendern: @escaping (Double) -> Void) -> some View {
        Color.clear
            .frame(width: 44, height: 44)
            .position(punkt)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue("\(Int((wert * 100).rounded())) Prozent abgeschnitten")
            .accessibilityAdjustableAction { richtung in
                switch richtung {
                case .increment: aendern(0.05)
                case .decrement: aendern(-0.05)
                @unknown default: break
                }
            }
    }
}
