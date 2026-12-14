import MNCockpit

extension InboxModel {
    /// The service device of the registration this device took over and that passed its check; the setup on the Mac
    /// carries a coupling from before C2 over with it (review #24).
    public var cockpitAcceptedServicePin: CockpitDevicePin? {
        guard let trusted = trustedCockpitRegistration, trusted.roomID == registeredCockpitRoomID else { return nil }
        return trusted.servicePin
    }
}
