#if os(iOS)
import SwiftUI
import UIKit

/// A visually neutral cockpit text view whose selection and copy interaction stays entirely in UIKit.
struct CockpitSelectableText: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let color: Color

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textAlignment = .natural
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        // The cockpit refreshes delivery receipts on a timer. Reassigning
        // unchanged text during that refresh would collapse a selection.
        if textView.text != text { textView.text = text }
        let font = UIFont.systemFont(ofSize: fontSize)
        if textView.font != font { textView.font = font }
        let foreground = UIColor(color)
        if textView.textColor != foreground { textView.textColor = foreground }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView textView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}
#endif
