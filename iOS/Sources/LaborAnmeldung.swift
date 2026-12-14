import Foundation
import MNMatrix

/// Lab only: signs in an invented account named by the environment variables `MN_DEBUG_USER`/`MN_DEBUG_PASSWORD`.
///
/// It never replaces the real account: only a fresh install (signed out) or a session on a loopback homeserver is
/// replaced. A stored session pointing at a real server is left alone, even in a DEBUG build. The one call site is
/// the iPhone app; the Mac app has no such path (the lab uses its own home and app).
enum LaborAnmeldung {
    /// Whether the environment asks for a lab run at all (also used for lab-only UI switches).
    static var laborAktiv: Bool {
        ProcessInfo.processInfo.environment["MN_DEBUG_USER"] != nil
    }

    @MainActor
    static func anmelden(wennNoetig inbox: InboxModel, standardServer: String) async {
        let env = ProcessInfo.processInfo.environment
        guard let user = env["MN_DEBUG_USER"], let password = env["MN_DEBUG_PASSWORD"] else { return }
        let server = env["MN_DEBUG_SERVER"] ?? standardServer
        // Only the stored session decides: a real account is never replaced, even when the login target is loopback.
        guard LaborAnmeldungRegel.darfErsetzen(signedOut: inbox.state == .signedOut,
                                               gespeicherterServer: inbox.storedHomeserver) else { return }
        await inbox.login(homeserver: server, username: user, password: password)
        let line = "state=\(inbox.state) error=\(inbox.errorMessage ?? "nil") raw=\(inbox.debugError ?? "nil") user=\(user)\n"
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("debug-login.log")
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}
