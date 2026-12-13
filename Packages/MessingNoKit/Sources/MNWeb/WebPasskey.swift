import Foundation

/// The outcome of a WebAuthn call, as reported by `WebScripts.passkeyHook`.
///
/// A passkey cannot work inside this web view for a service the app is not associated with: Apple only allows
/// WebAuthn for relying parties that are the app's associated domains. The app therefore cannot repair the
/// request — it can only name the way the platform provides (the system browser). The report distinguishes the
/// error names so the note can stay honest: a platform refusal names the limit, a plain cancel stays a cancel.
public struct PasskeyReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case succeeded
        case failed(String)
    }

    public let outcome: Outcome

    /// Parses a `{kind: "passkey"}` message. Only the account's own page may report; a frame hint keeps an
    /// embedded third-party page from raising the note.
    public init?(message: Any, isMainFrame: Bool) {
        guard isMainFrame,
              let dict = message as? [String: Any],
              dict["kind"] as? String == "passkey" else { return nil }
        switch dict["outcome"] as? String {
        case "ok":
            outcome = .succeeded
        case "failed":
            let name = (dict["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            outcome = .failed(name.isEmpty ? "unbekannt" : name)
        default:
            return nil
        }
    }

    public init(outcome: Outcome) {
        self.outcome = outcome
    }

    /// Names the platform's refusal. `SecurityError`/`NotSupportedError` mean the request could not run at all;
    /// `NotAllowedError` is what WebKit reports both for a refusal and for a cancel, so its text stays neutral.
    /// `AbortError` is a discarded request (a page restarting its conditional UI while loading) and says nothing
    /// about the platform — it must not raise a note at all.
    public var hint: String? {
        switch outcome {
        case .succeeded:
            return nil
        case .failed(let name):
            if name == "AbortError" { return nil }
            if name == "SecurityError" || name == "NotSupportedError" {
                return "Passkeys kann diese App nur für eigene Domains. Im Browser funktioniert der Passkey."
            }
            return "Passkey nicht abgeschlossen. Falls er in der App nicht startet: im Browser anmelden."
        }
    }
}
