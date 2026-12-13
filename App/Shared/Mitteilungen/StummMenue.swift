import MNMatrix
import SwiftUI

/// The four durations a silence can have, named the same on Mac and iPhone.
enum StummDauer: CaseIterable, Identifiable {
    case stunde, achtStunden, morgenFrueh, offen

    var id: Self { self }

    var titel: String {
        switch self {
        case .stunde: "1 Stunde"
        case .achtStunden: "8 Stunden"
        case .morgenFrueh: "Bis morgen früh"
        case .offen: "Bis ich es wieder einschalte"
        }
    }

    /// Nil means: until the user switches it on again.
    func ende(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .stunde: now.addingTimeInterval(3600)
        case .achtStunden: now.addingTimeInterval(8 * 3600)
        case .morgenFrueh: NotificationPause.nextMorning(now: now, calendar: calendar)
        case .offen: nil
        }
    }
}

/// The silence entries of one tile, menu or settings row. One builder, so Mac and iPhone cannot drift apart.
/// `dienst` nil is the whole app.
@ViewBuilder
func stummMenue(inbox: InboxModel, dienst: Network?) -> some View {
    if let laufend = dienst.map({ inbox.silence($0) }) ?? inbox.appSilence() {
        Button("Stummschaltung aufheben") {
            Task {
                if let dienst { await inbox.unsilence(dienst) } else { await inbox.unsilenceEverything() }
            }
        }
        Text(StummText.rest(laufend))
    } else {
        Menu("Stummschalten") {
            ForEach(StummDauer.allCases) { dauer in
                Button(dauer.titel) {
                    Task {
                        if let dienst {
                            await inbox.silence(dienst, until: dauer.ende())
                        } else {
                            await inbox.silenceEverything(until: dauer.ende())
                        }
                    }
                }
            }
        }
    }
}

enum StummText {
    /// "Stumm, noch 42 Min." or "Stumm bis 18:30" or the open-ended choice.
    static func rest(_ mute: NotificationPolicy.Mute, now: Date = Date()) -> String {
        guard let ende = mute.endsAt else { return "Stumm, bis du es wieder einschaltest" }
        let sekunden = ende.timeIntervalSince(now)
        guard sekunden > 0 else { return "Stumm" }
        if sekunden < 3600 {
            return "Stumm, noch \(max(1, Int((sekunden / 60).rounded(.up)))) Min."
        }
        let uhr = DateFormatter()
        uhr.locale = Locale(identifier: "de_DE")
        uhr.dateFormat = "HH:mm"
        if Calendar.current.isDateInTomorrow(ende) { return "Stumm bis morgen \(uhr.string(from: ende))" }
        return "Stumm bis \(uhr.string(from: ende))"
    }
}

/// The small, quiet mark on a silenced tile. A system symbol, no foreign asset.
struct StummZeichen: View {
    var body: some View {
        Image(systemName: "bell.slash.fill")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(Theme.textSecondary)
            .padding(2.5)
            .background(Circle().fill(Theme.bgRail))
            .overlay(Circle().stroke(Theme.line, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// The visible notice while the whole app is silent, with the remaining time and one way back.
struct StummHinweis: View {
    let inbox: InboxModel
    var kompakt = false

    var body: some View {
        if let mute = inbox.appSilence() {
            HStack(spacing: 8) {
                Image(systemName: "bell.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text(StummText.rest(mute))
                    .font(.system(size: kompakt ? 11 : 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Aufheben") { Task { await inbox.unsilenceEverything() } }
                    .buttonStyle(.plain)
                    .font(.system(size: kompakt ? 11 : 12, weight: .semibold))
                    .foregroundStyle(Theme.cyan)
                    .accessibilityIdentifier("stumm.aufheben")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, kompakt ? 4 : 7)
            .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv, rundung: 8).fill(Theme.bgElevated))
            .overlay(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv, rundung: 8).stroke(Theme.line))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("stumm.hinweis")
        }
    }
}
