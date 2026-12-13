import SwiftUI

/// The small typing bubble at the end of the open chat: three dots and who is typing.
///
/// Reduced motion keeps the dots still. The bubble is a normal leading row, so it scrolls with the conversation and
/// never overlays a message.
struct TippBlase: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduziert
    @Environment(\.zeitleisteRuht) private var ruht

    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }

    var body: some View {
        HStack(spacing: 8) {
            punkte
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(Theme.bubbleOther))
        .overlay(Capsule().stroke(Theme.line))
        .padding(.horizontal, 22).padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("chat.tippt")
    }

    @ViewBuilder
    private var punkte: some View {
        if reduziert || ruhig || ruht {
            dots(anteile: [0.7, 0.7, 0.7])
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { kontext in
                dots(anteile: anteile(zu: kontext.date))
            }
        }
    }

    private func anteile(zu zeit: Date) -> [Double] {
        let t: Double = zeit.timeIntervalSinceReferenceDate
        return (0..<3).map { index in
            let phase: Double = t * 4 + Double(index) * 0.7
            return 0.3 + 0.7 * (0.5 + 0.5 * sin(phase))
        }
    }

    private func dots(anteile: [Double]) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.textSecondary)
                    .frame(width: 5, height: 5)
                    .opacity(anteile[index])
            }
        }
        .accessibilityHidden(true)
    }
}
