#if os(iOS)
import MNCockpit
import SwiftUI

/// The navigation bar keeps only the title. A full-width connection row can wrap at large text sizes.
struct CockpitVerbindung: View {
    let model: CockpitModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let current = model.hasCurrentStatus
            let pending = model.waitingForStatus
            let problem = model.transportProblem != nil || model.refreshFailure
            let color = problem ? CockpitFarben.stopp : current ? Theme.cyan : CockpitFarben.wartet
            HStack(spacing: 10) {
                Image(systemName: problem ? "exclamationmark.circle" : current ? "checkmark.circle.fill" : "clock")
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(problem ? "Verbindung prüfen" : current ? "Verbunden" : "Warte auf den Mac")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 4)
                        if let beat = model.state.lastHeartbeat {
                            Text(stand(beat, at: context.date))
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(detail).font(.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Button {
                    Task { await model.requestStatus(force: true) }
                } label: {
                    Group {
                        if pending { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise").foregroundStyle(Theme.cyan) }
                    }.frame(width: 44, height: 44)
                }
                .disabled(pending || model.transportProblem != nil)
                .accessibilityLabel("Cockpit aktualisieren")
                .accessibilityIdentifier("cockpit.refresh")
            }
            .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
            .background(Theme.bgSurface, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Theme.line))
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .task(id: phase) {
            if phase == .active { await model.requestStatus() }
        }
    }

    private func stand(_ stamp: Date, at date: Date) -> String {
        if Calendar.current.isDate(stamp, inSameDayAs: date) {
            return "Stand " + stamp.formatted(.dateTime.hour().minute())
        }
        return stamp.formatted(.dateTime.day().month().hour().minute())
    }

    private var detail: String {
        if let message = model.transportProblem { return message }
        if model.refreshFailure { return "Abruf fehlgeschlagen. Tippe auf den Pfeil, um es erneut zu versuchen." }
        if model.state.status?.service != .running, let reason = model.statusLine, model.state.status != nil {
            return reason
        }
        if !model.hasCurrentStatus {
            return model.waitingForStatus ? "Der Mac prüft die offenen Fragen." : "Noch kein aktueller Stand. Tippe zum Aktualisieren auf den Pfeil."
        }
        let count = model.recipients.count
        let sessions = count == 1 ? "1 Session" : "\(count) Sessions"
        let details = model.statusLine ?? (model.offenAnzahl == 0 ? "Nichts offen" : "\(model.offenAnzahl) offen")
        return sessions + " · " + details
    }
}
#endif
