import Foundation

/// Lab only: whether an environment login may replace the stored session.
///
/// The address the login talks to is irrelevant: only the **stored** session tells whether the app would replace a
/// real account. A fresh install or a session on a loopback homeserver may be replaced; a real session never.
public enum LaborAnmeldungRegel {
    public static func istLoopback(_ adresse: String) -> Bool {
        adresse.contains("127.0.0.1") || adresse.contains("localhost") || adresse.contains("[::1]")
    }

    /// Lab drivers (the DEBUG Siri run) act only for the lab login on a loopback server, never for a real account.
    public static func istLaborkonto(laborAktiv: Bool, gespeicherterServer: String?) -> Bool {
        laborAktiv && istLoopback(gespeicherterServer ?? "")
    }

    public static func darfErsetzen(signedOut: Bool, gespeicherterServer: String?) -> Bool {
        signedOut || istLoopback(gespeicherterServer ?? "")
    }
}
