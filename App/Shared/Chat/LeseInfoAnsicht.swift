import MNMatrix
import SwiftUI

/// "Info" for one own message: who read it and when, and in a group who has not yet.
///
/// Mac and iPhone show the same sheet. The list is built once from the members the chat already knows; rows do not
/// look up names while scrolling. Bridge bots, the user's own puppets and the own account never appear.
struct LeseInfoAnsicht: View {
    let message: ChatMessage
    let conversation: ConversationModel
    @Environment(\.dismiss) private var dismiss

    private var info: LeseInfo { conversation.leseInfo(fuer: message) }

    private var titel: String { info.istGruppe ? "Info zur Nachricht" : "Info" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(titel).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Schließen")
                .accessibilityIdentifier("leseinfo.schliessen")
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !message.body.isEmpty {
                        Text(message.body)
                            .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            .lineLimit(3)
                            .padding(.horizontal, 16)
                    }
                    abschnitt("Gelesen von", zeilen: info.gelesen,
                              leer: "Noch von niemandem gelesen.",
                              kennung: "leseinfo.gelesen")
                    if info.istGruppe {
                        abschnitt("Noch nicht gelesen", zeilen: info.offen,
                                  leer: "Alle Mitglieder haben gelesen.",
                                  kennung: "leseinfo.offen")
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .frame(minWidth: 300, minHeight: 260)
        .background(Theme.bgBase)
        .accessibilityIdentifier("leseinfo")
        // The member list may still arrive right after opening; the computed info follows it without another tap.
        .task { await conversation.ladeMitglieder() }
    }

    @ViewBuilder
    private func abschnitt(_ ueberschrift: String, zeilen: [Lesezeile], leer: String, kennung: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(ueberschrift.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                if ueberschrift == "Noch nicht gelesen", !zeilen.isEmpty {
                    Text("\(zeilen.count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.bgSurface))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            if zeilen.isEmpty {
                Text(leer).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 16)
            } else {
                ForEach(zeilen) { zeile in
                    HStack(spacing: 10) {
                        Avatar(name: zeile.name, seed: zeile.userID, size: 28)
                        Text(zeile.name).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let zeit = zeile.zeit {
                            Text(Self.zeit(zeit))
                                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                .monospacedDigit()
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("\(kennung).zeile.\(zeile.userID)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(kennung)
    }

    /// Today only the clock, otherwise the day with it: the receipt time is what the reader wants to compare.
    static func zeit(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
