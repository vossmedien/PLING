import SwiftUI

/// The assistant's own mark in the chat header and the entry button. The fixed row under the story element is gone
/// (N15, 2.11.2026): the button beside the search is the one way in.
struct AssistantAvatar: View {
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Theme.cyan.opacity(0.16))
                .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .stroke(Theme.cyan.opacity(0.45), lineWidth: 1))
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(Theme.cyan)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
