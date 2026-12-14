import MNCockpit

extension InboxModel {
    public func confirmCockpitChange(_ shown: CockpitRegistration) async -> Bool {
        guard cockpitProblem == CockpitTransportCheck.changed, cockpitRegistration == shown else { return false }
        let account = userID
        let facts = await (cockpitTransportFacts ?? matrixCockpitFacts)(shown)
        guard CockpitTransportCheck.refusal(room: facts.room, serviceVerified: facts.serviceVerified,
                                            registration: shown) == nil,
              account == userID, cockpitRegistration == shown, cockpitProblem == CockpitTransportCheck.changed
        else { return false }
        await adoptCockpitRegistration()
        return trustedCockpitRegistration == shown
    }
}
