import MNCockpit
import MNMatrix

/// Connects the inbox's cockpit room to the chat model, on the Mac and on the iPhone alike: the registration in the
/// account data selects the mirror once the inbox trusts it, the room's events go into it, orders go out through the user's own client.
@MainActor
enum CockpitAnbindung {
    static func verbinde(_ cockpit: CockpitModel, mit inbox: InboxModel) {
        cockpit.attachSender(InboxCockpitSender(inbox: inbox))
        inbox.onCockpitRegistration = { [weak cockpit, weak inbox] registration in
            cockpit?.attachMirror(userID: inbox?.userID, registration: registration)
        }
        inbox.onCockpitProblem = { [weak cockpit] problem in cockpit?.noteTransportProblem(problem) }
        inbox.onCockpitEvent = { [weak cockpit] facts in await cockpit?.ingest(facts) }
        // Only a registration the inbox checked (room, service identity, taken over on this device) reaches the chat.
        cockpit.noteTransportProblem(inbox.cockpitProblem)
        if let registration = inbox.trustedCockpitRegistration {
            cockpit.attachMirror(userID: inbox.userID, registration: registration)
        }
    }
}
