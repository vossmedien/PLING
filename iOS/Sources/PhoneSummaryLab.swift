#if DEBUG
import MNAccess
import MNSummary
import MNMatrix
import SwiftUI

/// iPhone lab: the real chat view with the real overview button and sheet. Invented data only.
/// There is no model in this path, so the lab needs no model double.
struct PhoneSummaryLab: View {
    static var isEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MN_DEBUG_SUMMARY"] == "1"
        #else
        false
        #endif
    }

    @State private var inbox: InboxModel

    init() {
        // Laufzeit-Laborgrund: Diese Ansicht läuft im echten App-Bundle, aber nur im Debug-Labor.
        SchluesselSpeicher.setzeLaborGrund("PhoneSummaryLab")
        let model = InboxModel()
        #if DEBUG
        model.labSeed(rooms: [RoomSummary(id: Self.roomID, name: "Mira Sönmez", network: .matrix, preview: "")])
        #endif
        _inbox = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            PhoneConversationView(roomID: Self.roomID)
        }
        .environment(inbox)
    }

    static let roomID = "!summary-lab:labor"

    static let labChat = SummaryChat(
        name: "Mira Sönmez", isGroup: false, participants: ["Mira Sönmez"],
        messages: [
            SummaryMessage(id: "1", timestamp: labDate(-60), sender: "Mira Sönmez", isOwn: false,
                           text: "Treffen am 12.11. um 18 Uhr im Italiener."),
            SummaryMessage(id: "2", timestamp: labDate(-50), sender: "Du", isOwn: true,
                           text: "Klingt gut!"),
            SummaryMessage(id: "3", timestamp: labDate(-30), sender: "Mira Sönmez", isOwn: false,
                           text: "Sorry, ich muss leider absagen."),
            SummaryMessage(id: "4", timestamp: labDate(0), sender: "Mira Sönmez", isOwn: false,
                           text: "Kommst du heute um 19 Uhr trotzdem?"),
        ],
        now: labDate(600), timeZone: TimeZone(identifier: "Europe/Berlin") ?? .current)

    static func labDate(_ minutes: Int) -> Date {
        let base = ISO8601DateFormatter().date(from: "2026-11-02T09:00:00+01:00") ?? Date()
        return base.addingTimeInterval(TimeInterval(minutes * 60))
    }
}
#endif
