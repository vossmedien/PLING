import MNMatrix
import SwiftUI

/// MSC2530 caption in a chat bubble, always whole: a message is never cut behind a "mehr" (#86). The text is
/// selectable and links are detected like normal text. The caller passes the media width so the caption wraps inside
/// the picture instead of stretching the bubble or truncating the link.
struct CaptionText: View {
    let text: String
    var maxWidth: CGFloat?

    var body: some View {
        Text(SafeText.attributed(text))
            .font(.system(size: 14))
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .accessibilityIdentifier("message.caption")
    }
}

/// The line under a shared reel/photo whose caption was only the link to its original post. The link itself is not
/// repeated as text; the person gets a small "open" action.
struct OriginalLinkZeile: View {
    let link: LinkText.OriginalLink
    var maxWidth: CGFloat?

    var body: some View {
        Link(destination: link.url) {
            Label(link.titel, systemImage: "arrow.up.right.square")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.cyan)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .accessibilityIdentifier("message.originalLink")
    }
}
