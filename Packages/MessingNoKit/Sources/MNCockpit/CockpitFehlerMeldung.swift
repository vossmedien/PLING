import Foundation

/// What Settings › Cockpit shows for a failed step (#46): a plain sentence per known error, the technical detail only
/// to unfold. The one place that maps errors of the service, the socket and the SDK. The SDK's text arrives as a
/// string (the service answers with `localizedDescription`; uniffi errors describe themselves as
/// `MatrixRustSDK.ClientError.MatrixApi(kind: …, code: "M_FORBIDDEN", …)`), so the mapping reads text, never types
/// of modules this kit does not link. Neither sentence nor detail ever carries a password, token or user ID.
public struct CockpitFehlerMeldung: Equatable, Sendable {
    public enum Art: String, Sendable, CaseIterable {
        /// M_FORBIDDEN at sign-in: the service account is missing or the start password is wrong.
        case anmeldungAbgelehnt
        /// M_FORBIDDEN elsewhere.
        case zugriffVerweigert
        case serverNichtErreichbar
        case zeitueberschreitung
        /// Pling reaches the local service socket not at all.
        case dienstNichtErreichbar
        case kopplungAbgebrochen
        case emojisAbweichend
        /// `CockpitSAS.RequestError.roomNotDirect` (a416327d).
        case raumNichtDirekt
        /// The SDK refuses to verify a verified user again (#39).
        case bereitsVerifiziert
        /// A sentence of Pling or the service that already says what happened.
        case hinweis
        /// Anything technical without a known meaning.
        case unbekannt
    }

    public let art: Art
    public let text: String
    /// The cleaned technical text, only for unfolding; nil when there is nothing beyond `text`.
    public let detail: String?

    public init(art: Art, text: String, detail: String? = nil) {
        self.art = art
        self.text = text
        self.detail = detail
    }

    /// Maps the raw text of a failed step. `geheim` are values that must never appear (the start password, a token
    /// just sent); they are cut out of the detail as well as every token- or ID-shaped part.
    public static func aus(roh: String, geheim: [String] = []) -> CockpitFehlerMeldung {
        let detail = bereinigt(roh, geheim: geheim)
        guard detail.contains(where: \.isLetter) else { return CockpitFehlerMeldung(art: .unbekannt, text: ohneGrund) }
        let art = art(von: roh)
        guard art != .hinweis else { return CockpitFehlerMeldung(art: .hinweis, text: detail) }
        return CockpitFehlerMeldung(art: art, text: text(art), detail: detail)
    }

    /// The text of an error: its own description when it has one, else what Swift tells about it. A system error
    /// (an `NSError` with a description, e.g. from `SMAppService` or `URLSession`) is read with its description, and
    /// without a known meaning keeps that description as its sentence.
    public static func aus(_ error: any Error, geheim: [String] = []) -> CockpitFehlerMeldung {
        if let beschreibung = (error as? LocalizedError)?.errorDescription { return aus(roh: beschreibung, geheim: geheim) }
        let ns = error as NSError
        guard let beschreibung = ns.userInfo[NSLocalizedDescriptionKey] as? String else {
            // A bridged error without a stored description (`URLError(.timedOut)`) still has the system's sentence.
            let roh = String(reflecting: error).replacingOccurrences(of: #" "(null)""#, with: "")
            return aus(roh: "\(roh) \(error.localizedDescription)", geheim: geheim)
        }
        let roh = "\(beschreibung) (\(ns.domain) \(ns.code))"
        let meldung = aus(roh: roh, geheim: geheim)
        guard meldung.art == .unbekannt || meldung.art == .hinweis else { return meldung }
        let satz = bereinigt(beschreibung, geheim: geheim)
        return CockpitFehlerMeldung(art: .hinweis, text: satz.isEmpty ? ohneGrund : satz,
                                    detail: bereinigt(roh, geheim: geheim))
    }

    static let ohneGrund = "Der Schritt ist fehlgeschlagen, ohne Angabe eines Grundes. Bitte erneut versuchen."

    // MARK: - Mapping

    static func art(von roh: String) -> Art {
        let t = roh.lowercased()
        func eins(_ muster: [String]) -> Bool { muster.contains { t.contains($0) } }
        if eins(["m_forbidden", "forbidden"]) {
            // Only the login's own answer; a later M_FORBIDDEN (another step, another room) is no wrong password.
            return eins(["username or password", "invalid password", "invalid login"]) ? .anmeldungAbgelehnt : .zugriffVerweigert
        }
        if eins(["already verified"]) { return .bereitsVerifiziert }
        if eins(["emojis stimmen nicht"]) { return .emojisAbweichend }
        if eins(["direktchat", "roomnotdirect"]) { return .raumNichtDirekt }
        // Before the timeout: the service names the SAS phase it ended in, "Keine Emojis vom Server (timeout)".
        if eins(["kopplung nicht abgeschlossen", "kopplung wurde nicht abgeschlossen", "keine emojis", "abgebrochen"]) {
            return .kopplungAbgebrochen
        }
        // Before the network: a timed-out request also says "error sending request".
        if eins(["timed out", "timeout", "time out", "zeitüberschreitung", "keine antwort vom dienst", "etimedout",
                 "nsurlerrordomain code=-1001", "nsurlerrordomain error -1001", "nsurlerrordomain -1001"]) {
            return .zeitueberschreitung
        }
        if eins(["error sending request", "dns error", "failed to lookup", "connection refused", "connecterror",
                 "could not connect", "network is unreachable", "serverunreachable", "server_unreachable",
                 "not connected to the internet", "could not be found", "cannot find host", "nsurlerrordomain",
                 "internet connection appears to be offline", "well-known", "failed to discover", "no route to host"]) {
            return .serverNichtErreichbar
        }
        if eins(["der cockpit-dienst läuft nicht", "senden an den dienst fehlgeschlagen", "socket konnte nicht"]) {
            return .dienstNichtErreichbar
        }
        return technisch(roh) ? .unbekannt : .hinweis
    }

    public static func text(_ art: Art) -> String {
        switch art {
        case .anmeldungAbgelehnt:
            "Anmeldung abgelehnt: Das Dienstkonto fehlt am Server oder das Startpasswort ist falsch. Prüfe beides und melde den Dienst erneut an."
        case .zugriffVerweigert:
            "Der Server hat diesen Schritt nicht erlaubt. Das technische Detail nennt seinen Grund."
        case .serverNichtErreichbar:
            "Der Server ist nicht erreichbar. Prüfe die Serveradresse und die Internetverbindung, dann erneut versuchen."
        case .zeitueberschreitung:
            "Keine Antwort in der vorgesehenen Zeit. Bitte erneut versuchen; bleibt es so, prüfe die Internetverbindung und schalte den Dienst aus und wieder ein."
        case .dienstNichtErreichbar:
            "Pling erreicht den Cockpit-Dienst auf diesem Mac nicht. Schalte den Dienst aus und wieder ein."
        case .kopplungAbgebrochen:
            "Die Kopplung wurde abgebrochen oder nicht abgeschlossen. Bitte erneut koppeln."
        case .emojisAbweichend:
            "Die Emojis stimmen nicht überein; die Kopplung wurde abgebrochen. Bitte erneut koppeln."
        case .raumNichtDirekt:
            "Pling konnte den Cockpit-Raum nicht als Direktchat mit dem Dienst festlegen, deshalb startet die Kopplung nicht. Bitte in einer Minute erneut koppeln."
        case .bereitsVerifiziert:
            CockpitEinrichtung.koppelnNichtMoeglich
        case .hinweis, .unbekannt:
            "Der Schritt ist fehlgeschlagen. Das technische Detail steht darunter."
        }
    }

    /// Code names, error types, Matrix codes or structures: nothing a user is meant to read as a sentence.
    static func technisch(_ roh: String) -> Bool {
        roh.range(of: #"[A-Za-z]+(Error|Exception)\b|::|\bM_[A-Z_]+|[{}]|\w+\(\w+:|kind:|Domain="#,
                  options: .regularExpression) != nil
    }

    // MARK: - Cleaning

    /// Longest detail shown; the rest is cut.
    static let grenze = 600

    /// Cuts every secret out: the given values, `key: value` pairs of passwords and tokens, token-shaped strings,
    /// Matrix user and room IDs, and long opaque strings.
    public static func bereinigt(_ roh: String, geheim: [String] = []) -> String {
        var text = roh
        for wert in geheim where wert.count >= 4 {
            text = text.replacingOccurrences(of: wert, with: "…")
        }
        let ersetzungen: [(String, String)] = [
            // First, so "Authorization: Bearer <token>" loses the token, not only the word "Bearer".
            (#"(?i)\bbearer\s+\S+"#, "Bearer …"),
            // A quoted value ends at its closing quote before a delimiter, so an escaped quote inside does not end it;
            // the same for a value in escaped JSON (\"…\").
            (#"(?i)\b(password|passwort|access_token|refresh_token|token|secret|authorization)(\\?"?\s*[:=]\s*)(\\?"(?:\\.|[^"\\])*?\\?"(?=[\s,;)}\]]|$)|'[^']*'|[^\s,;)}\]]+)"#,
             "$1$2…"),
            (#"\b(syt|syr|mat|mct)_[A-Za-z0-9_\-]+"#, "…"),
            (#"@[A-Za-z0-9._=\-/+]+:[A-Za-z0-9.\-]+(:[0-9]+)?"#, "@…"),
            // The same IDs inside a URL path, as the SDK names the request that failed.
            (#"(?i)%40[A-Za-z0-9._=\-/+%]+?%3A[A-Za-z0-9.\-]+(%3A[0-9]+)?"#, "%40…"),
            (#"(?i)%21[A-Za-z0-9._=\-/+%]+?%3A[A-Za-z0-9.\-]+(%3A[0-9]+)?"#, "%21…"),
            (#"![A-Za-z0-9._=\-/+]+:[A-Za-z0-9.\-]+(:[0-9]+)?"#, "!…"),
            // Long opaque strings with a digit; without "/", so a Matrix API path such as
            // /_matrix/client/v3/account/password stays readable.
            (#"(?=[A-Za-z0-9+_\-]*[0-9])[A-Za-z0-9+_\-]{24,}"#, "…"),
        ]
        for (muster, ersatz) in ersetzungen {
            text = text.replacingOccurrences(of: muster, with: ersatz, options: .regularExpression)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > grenze ? String(text.prefix(grenze)) + " …" : text
    }
}
