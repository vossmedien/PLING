import Foundation
import MNAccess
import MNCockpit
import MNMatrix

/// The app's sender: the cockpit event goes into the registered transport room with the user's own Matrix
/// client. The room comes from the coupling with the service; without it nothing is sent.
struct InboxCockpitSender: CockpitSender {
    let inbox: InboxModel

    func send(eventType: String, body: String, relatesTo: String?) async throws {
        try await inbox.sendCockpitEvent(type: eventType, body: body, relatesTo: relatesTo)
    }
}
