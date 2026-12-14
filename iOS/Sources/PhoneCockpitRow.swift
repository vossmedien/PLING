import MNCockpit
import SwiftUI

/// Same geometry as PhoneChatRow. The badge shows the Mac connection, the count only open questions.
struct PhoneCockpitRow: View {
    let model: CockpitModel
    let conversation: CockpitConversation

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            let problem = model.transportProblem != nil || model.refreshFailure
            let connected = model.hasCurrentStatus && !problem
            let status = problem ? "Verbindung prüfen" : connected ? "Verbunden" : "Warte auf den Mac"
            let count = model.offenAnzahl
            let preview = model.listenZeile
            let line = connected ? (preview.isEmpty ? "Noch keine Nachricht" : preview) : status
            let calm = RuhigeDarstellung.shared.istAktiv
            HStack(spacing: 12) {
                Text(">_").font(.system(size: 21, weight: .heavy, design: .monospaced))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 46, height: 46)
                    .background(GlitchForm(stufe: 5, ruhig: calm).fill(Theme.cyan))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: problem ? "exclamationmark.circle.fill" : connected ? "checkmark.circle.fill" : "clock.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(problem ? CockpitFarben.stopp : connected ? Theme.cyan : CockpitFarben.wartet)
                            .frame(width: 20, height: 20).background(Theme.bgSurface, in: Circle())
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(conversation.title)
                            .font(.body.weight(count > 0 || conversation.unread ? .semibold : .regular))
                            .foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Spacer()
                        if let time = conversation.displayTime {
                            Text(time.inboxLabel).font(.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(line).font(.subheadline).foregroundStyle(problem ? CockpitFarben.stopp : Theme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        if count > 0 {
                            Text("\(count)").font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundStyle(CockpitFarben.aufWartet).padding(.horizontal, 6).frame(minHeight: 18)
                                .background(GlitchForm(stufe: 3, ruhig: calm).fill(CockpitFarben.wartet))
                                .fixedSize()
                        } else if conversation.unread {
                            Circle().fill(Theme.magenta).frame(width: 7, height: 7)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel([conversation.title, status, connected ? line : "",
                                 count > 0 ? "\(count) offen" : conversation.unread ? "ungelesen" : ""]
                .filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }
}
