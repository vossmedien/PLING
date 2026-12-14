import MNCockpit
import SwiftUI

/// An incoming card: an answer (calm, no extra), a completion (check and word below the text) or any other line a
/// session or the orchestrator said (Entscheidung 4).
struct CockpitEingangsKarte: View {
    let message: CockpitMessage
    let kopf: CockpitKartenkopf
    let zeit: Date?

    var body: some View {
        CockpitKartenRahmen {
            CockpitKartenKopfZeile(kopf: kopf, zeit: zeit)
            cockpitAuswahlText(message.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHint(message.kind == .answer ? "Antwort, keine Anweisung" : "")
            if message.kind == .completion {
                CockpitArtZeile(symbol: "checkmark.circle", text: "Fertig", farbe: Theme.cyan)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// An open question: the amber frame and "wartet auf dich", the options side by side and at least 44 pt high,
/// "Eigene Antwort …" for free text (Entscheidung 5).
struct CockpitFrageKarte: View {
    let question: CockpitQuestionState
    let kopf: CockpitKartenkopf
    let zeit: Date?
    /// An answer to this question is on its way: no second one until it finishes.
    let gesperrt: Bool
    let onOption: (String) -> Void
    let onEigene: () -> Void

    var body: some View {
        CockpitKartenRahmen(rahmen: CockpitFarben.wartetRahmen, breite: 1.5) {
            CockpitKartenKopfZeile(kopf: kopf, zeit: zeit)
            CockpitArtZeile(symbol: "questionmark.circle", text: "Rückfrage · wartet auf dich", farbe: CockpitFarben.wartet)
            cockpitAuswahlText(question.text)
                .fixedSize(horizontal: false, vertical: true)
            if gesperrt {
                Text("Antwort unterwegs").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("cockpit.answer.locked")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { optionen(gleich: false); eigene }
                VStack(alignment: .leading, spacing: 4) { HStack(spacing: 8) { optionen(gleich: true) }; eigene }
                VStack(alignment: .leading, spacing: 8) { optionen(gleich: true); eigene }
            }
            .disabled(gesperrt)
        }
    }

    /// `gleich`: every option takes an equal share of the width, as on the iPhone.
    private func optionen(gleich: Bool) -> some View {
        ForEach(question.info.options, id: \.self) { option in
            Button { onOption(option) } label: {
                Text(option).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: !gleich, vertical: true)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: gleich ? .infinity : nil, minHeight: CockpitMass.tippHoehe)
                    .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CockpitFarben.knopfRand))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cockpit.option")
        }
    }

    private var eigene: some View {
        Button(action: onEigene) {
            Text("Eigene Antwort …").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.cyan)
                .fixedSize().padding(.horizontal, 6).frame(minHeight: CockpitMass.tippHoehe).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cockpit.answer")
    }
}

/// A confirmation: the deadline in its line, two buttons (Entscheidung 4). Stop in rose, an order in turquoise.
struct CockpitBestaetigungsKarte: View {
    let action: CockpitPendingAction
    let kopf: CockpitKartenkopf
    let zeit: Date
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    private var stopp: Bool { action.intent == .stop }

    var body: some View {
        let farbe = stopp ? CockpitFarben.stopp : Theme.cyan
        CockpitKartenRahmen(rahmen: farbe, breite: 1.5) {
            CockpitKartenKopfZeile(kopf: kopf, zeit: zeit)
            CockpitArtZeile(symbol: "exclamationmark.shield",
                            text: "Bestätigung · gilt bis \(action.expiresAt.formatted(.dateTime.hour().minute())), "
                                + "genau einmal", farbe: farbe)
            // The head names project and session already; the service's summary repeats them for a stop.
            Text(stopp ? "Diese Session stoppen?" : action.summary).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(action: onConfirm) {
                    Text(stopp ? "Stoppen" : "Bestätigen").font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(stopp ? CockpitFarben.aufStopp : Theme.onAccent)
                        .padding(.horizontal, 18).frame(minHeight: CockpitMass.tippHoehe)
                        .background(farbe, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cockpit.confirm")
                Button(action: onDismiss) {
                    Text(stopp ? "Weiterlaufen lassen" : "Nicht senden").font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 16).frame(minHeight: CockpitMass.tippHoehe)
                        .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CockpitFarben.knopfRand))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cockpit.dismiss")
            }
        }
    }
}

/// A failure: rose sign and word, the reason, its time and "Erneut senden" (Entscheidung 4). Under its own message it
/// hangs on the bubble; alone (an order whose message the chat does not show) it carries the card head.
struct CockpitFehlerBlock: View {
    /// The smallest tap height: 44 pt on the iPhone (Apple's minimum), the former 32 pt on the Mac.
    #if os(iOS)
    static let tippHoehe: CGFloat = 44
    #else
    static let tippHoehe: CGFloat = 32
    #endif

    let text: String
    let zeit: Date?
    var kopf: CockpitKartenkopf?
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The button stays its own element: combined, VoiceOver and UI tests would lose it.
            VStack(alignment: .leading, spacing: 6) {
                if let kopf { CockpitKartenKopfZeile(kopf: kopf, zeit: zeit) }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    CockpitArtZeile(symbol: "exclamationmark.circle", text: "Fehler", farbe: CockpitFarben.stopp)
                    if kopf == nil, let zeit { CockpitUhrzeit(zeit: zeit) }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cockpit.fehler")
            cockpitAuswahlText(text, fontSize: 12.5)
                .fixedSize(horizontal: false, vertical: true)
            if let onRetry {
                Button(action: onRetry) {
                    Label("Erneut senden", systemImage: "arrow.clockwise").font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.cyan).frame(minHeight: Self.tippHoehe).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cockpit.retry")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: kopf == nil ? 420 : CockpitMass.kartenBreite, alignment: .leading)
        .background(Theme.bubbleOther, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CockpitFarben.stopp, lineWidth: 1.5))
    }
}

/// The user's own message: one step with its time; a tap unfolds every step (Entscheidung 6). A failure hangs on
/// the message.
struct CockpitEigeneNachricht: View {
    let message: CockpitMessage
    let record: CockpitRequestRecord?
    let unaccepted: Bool
    let fehler: CockpitMessage?
    let onRetry: (() -> Void)?

    @State private var offen = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack {
                Spacer(minLength: 48)
                cockpitAuswahlText(message.text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.bubbleOwn, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if let record {
                if record.detail == CockpitModel.nichtBestaetigt {
                    // The user set the confirmation aside: the order never runs, the steps would stop at "angenommen".
                    Text(CockpitModel.nichtBestaetigt).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else if CockpitAntwortStatus(record, now: .now).art == .schonBeantwortet {
                    // Never delivered: the question had an answer already (P5). Not "erledigt".
                    Text(CockpitAntwortStatus(record, now: .now).text).font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    stufen(record)
                }
            }
            if unaccepted || fehler != nil {
                CockpitFehlerBlock(text: fehler?.text ?? "Nicht angenommen", zeit: fehler?.date ?? record?.sentAt,
                                   onRetry: onRetry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func stufen(_ record: CockpitRequestRecord) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { offen.toggle() } } label: {
            if offen {
                VStack(alignment: .trailing, spacing: 3) {
                    ForEach(record.schritte) { schritt in
                        HStack(spacing: 10) {
                            Text(schritt.label).fontWeight(schritt.id == record.aktuellerSchritt.id ? .semibold : .regular)
                            Spacer(minLength: 12)
                            Text(schritt.time.map { $0.formatted(.dateTime.hour().minute()) }
                                 ?? (schritt.reached ? "" : "offen")).monospacedDigit()
                        }
                        .foregroundStyle(schritt.reached ? Theme.textSecondary : Theme.textSecondary.opacity(0.7))
                    }
                }
                .frame(width: 190)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.bubbleOther, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                let schritt = record.aktuellerSchritt
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.cyan)
                    Text(schritt.time.map { "\(schritt.label) · \($0.formatted(.dateTime.hour().minute()))" }
                         ?? schritt.label).monospacedDigit()
                }
                .foregroundStyle(Theme.textSecondary)
            }
        }
        .tippflaeche()
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .accessibilityLabel(record.schritte.filter(\.reached).map(\.label).joined(separator: ", "))
        .accessibilityHint("Alle Stufen zeigen")
        .accessibilityIdentifier("cockpit.stufen")
    }
}

/// An answered question in one line: the question, "Du: …", the time (Entscheidung 5). While the answer is on its way
/// or failed, the line says so and offers "Erneut senden" where it applies.
struct CockpitAntwortZeile: View {
    let kopf: CockpitKartenkopf
    let frage: String?
    let record: CockpitRequestRecord
    let status: CockpitAntwortStatus
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // The line and its status are one element that names the project; the button stays its own.
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 8) {
                    CockpitProjektKachel(kopf: kopf)
                    Text(frage ?? kopf.name).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Text("Du: \(record.text ?? "Antwort")").font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 8)
                    CockpitUhrzeit(zeit: record.sentAt)
                }
                if status.art != .erledigt {
                    Text(status.text).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(status.art == .fehler || status.art == .nichtAngenommen
                                         ? CockpitFarben.stopp : Theme.textSecondary)
                        .padding(.leading, 28)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(beschriftung)
            .accessibilityIdentifier("cockpit.answer.receipt")
            if let onRetry {
                Button(action: onRetry) { Text("Erneut senden").tippflaeche() }
                .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.cyan)
                    .padding(.leading, 28)
                    .accessibilityIdentifier("cockpit.answer.resend")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: CockpitMass.kartenBreite, alignment: .leading)
        .background(Theme.bubbleOther.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
    }

    /// Project, question, the answer and, while it is not done, its status.
    private var beschriftung: String {
        [kopf.name, frage, "Du: \(record.text ?? "Antwort")", status.art == .erledigt ? nil : status.text,
         record.sentAt.formatted(.dateTime.hour().minute())].compactMap { $0 }.joined(separator: ", ")
    }
}

extension View {
    /// Widens a small text control's tap area to the minimum height without moving the layout: the hit shape grows
    /// by padding that is taken back again (review #65 B).
    func tippflaeche() -> some View {
        let rand = max(0, (CockpitFehlerBlock.tippHoehe - 16) / 2)
        return padding(.vertical, rand).contentShape(Rectangle()).padding(.vertical, -rand)
    }
}

/// Keep the text selectable independently of the card actions.
@ViewBuilder
private func cockpitAuswahlText(_ text: String, fontSize: CGFloat = 13.5) -> some View {
    #if os(iOS)
    CockpitSelectableText(text: text, fontSize: fontSize, color: Theme.textPrimary)
    #else
    Text(text).font(.system(size: fontSize)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
    #endif
}
