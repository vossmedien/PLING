import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #46: Settings › Cockpit names a failed step in plain words, the raw text only to unfold, never with a password,
/// token or user ID. The raw texts follow the shape of the real SDK, socket and service errors; all values invented.
@Suite("Cockpit #46: Klartext statt rohem SDK-Fehler")
struct CockpitFehlerMeldungTests {
    typealias M = CockpitFehlerMeldung

    static let forbidden =
        #"MatrixRustSDK.ClientError.MatrixApi(kind: MatrixRustSDK.ErrorKind.forbidden, code: "M_FORBIDDEN", msg: "Wrong username or password.", details: nil)"#

    @Test("Jede bekannte Fehlerart bekommt ihren Klartext, das Rohe steht nur im Detail",
          arguments: [
            (forbidden, M.Art.anmeldungAbgelehnt),
            (#"MatrixRustSDK.ClientError.MatrixApi(kind: MatrixRustSDK.ErrorKind.forbidden, code: "M_FORBIDDEN", msg: "You are not invited to this room.", details: nil)"#,
             .zugriffVerweigert),
            (#"MatrixRustSDK.ClientError.Generic(msg: "error sending request for url (https://matrix.labor.invalid/_matrix/client/v3/login): client error (Connect): dns error: failed to lookup address information", details: nil)"#,
             .serverNichtErreichbar),
            (#"MatrixRustSDK.ClientBuildError.ServerUnreachable(message: "connection refused")"#, .serverNichtErreichbar),
            (#"Error Domain=NSURLErrorDomain Code=-1001 "The request timed out.""#, .zeitueberschreitung),
            ("Keine Antwort vom Dienst.", .zeitueberschreitung),
            ("Der Cockpit-Dienst läuft nicht.", .dienstNichtErreichbar),
            (#"MatrixRustSDK.ClientError.MatrixApi(kind: MatrixRustSDK.ErrorKind.forbidden, code: "M_FORBIDDEN", msg: "Cannot change password: password too weak", details: nil)"#,
             .zugriffVerweigert),
            (#"MatrixRustSDK.ClientError.Generic(msg: "error sending request for url (https://matrix.labor.invalid/_matrix/client/v3/login): operation was canceled", details: nil)"#,
             .serverNichtErreichbar),
            (#"MatrixRustSDK.ClientError.MatrixApi(kind: MatrixRustSDK.ErrorKind.forbidden, code: "M_FORBIDDEN", msg: "The username or password was incorrect or the account does not exist.", details: nil)"#,
             .anmeldungAbgelehnt),
            ("Kopplung nicht abgeschlossen (cancelled).", .kopplungAbgebrochen),
            ("Keine Emojis vom Server (timeout).", .kopplungAbgebrochen),
            ("Die Emojis stimmen nicht überein; Kopplung abgebrochen.", .emojisAbweichend),
            ("Der Cockpit-Raum lässt sich nicht als Direktchat mit dem Dienst festlegen; die Kopplung startet nicht.",
             .raumNichtDirekt),
            (#"MatrixRustSDK.ClientError.Generic(msg: "User is already verified", details: nil)"#, .bereitsVerifiziert),
            (#"MatrixRustSDK.ClientError.Generic(msg: "store locked", details: nil)"#, .unbekannt),
          ] as [(String, M.Art)])
    func knownKinds(roh: String, art: M.Art) {
        let meldung = M.aus(roh: roh)
        #expect(meldung.art == art)
        #expect(meldung.text == M.text(art))
        #expect(meldung.detail == M.bereinigt(roh))
        #expect(!M.technisch(meldung.text))
    }

    @Test("Ein Satz von Pling oder dem Dienst bleibt, wie er ist, ohne Detail")
    func plainSentence() {
        let meldung = M.aus(roh: "Der Dienst ist schon angemeldet; erst abmelden.")
        #expect(meldung == M(art: .hinweis, text: "Der Dienst ist schon angemeldet; erst abmelden."))
    }

    @Test("Ein Fehler ohne eigene Beschreibung wird über seine Darstellung zugeordnet")
    func errorWithoutDescription() {
        enum SDKFehler: Error { case matrixApi(code: String, msg: String) }
        let meldung = M.aus(SDKFehler.matrixApi(code: "M_FORBIDDEN", msg: "Invalid username or password"))
        #expect(meldung.art == .anmeldungAbgelehnt)
        #expect(meldung.detail?.contains("M_FORBIDDEN") == true)
    }

    @Test("Ein Systemfehler behält seine Beschreibung als Satz, eine bekannte Art ihren Klartext")
    func systemErrors() {
        let dienst = NSError(domain: "SMAppServiceErrorDomain", code: 1,
                             userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        #expect(M.aus(dienst) == M(art: .hinweis, text: "Operation not permitted",
                                   detail: "Operation not permitted (SMAppServiceErrorDomain 1)"))
        let zeit = M.aus(URLError(.timedOut))
        #expect(zeit.art == .zeitueberschreitung)
        #expect(zeit.detail?.contains("(null)") == false)
    }

    @Test("Meldung und Detail enthalten nie Passwort, Token oder Nutzer-ID")
    func noSecrets() {
        let passwort = "Start-Geheim-4711", token = "syt_bGFib3I_QWxwaGFCZXRhR2FtbWE_1a2b3c"
        let roh = #"MatrixRustSDK.ClientError.MatrixApi(kind: forbidden, code: "M_FORBIDDEN", msg: "Wrong username or password.", "#
            + #"details: "user=@nutzer:labor.invalid service=@pling-cockpit:labor.invalid:8448 room=!cockpit:labor.invalid "#
            + #"password: \#(passwort) password=\#(passwort) access_token=\#(token) Authorization: Bearer \#(token) "#
            + #"refresh_token: "mct_LaborErneuerung123" token=\#(token) key=QWxwaGFCZXRhR2FtbWFEZWx0YUVwc2lsb25aZXRh "#
            + #"url=https://matrix.labor.invalid/_matrix/client/v3/user/%40nutzer%3Alabor.invalid/rooms/%21cockpit%3Alabor.invalid "#
            + #"body={\"access_token\":\"kurzGeheim12\"} echo=\#(passwort)")"#
        let meldung = M.aus(roh: roh, geheim: [passwort])
        let sichtbar = meldung.text + "\n" + (meldung.detail ?? "")
        #expect(meldung.art == .anmeldungAbgelehnt)
        for geheim in [passwort, token, "syt_", "mct_LaborErneuerung123", "@nutzer:labor.invalid",
                       "@pling-cockpit:labor.invalid", "!cockpit:labor.invalid", "QWxwaGFCZXRhR2FtbWFEZWx0YUVwc2lsb25aZXRh", "%40nutzer", "%21cockpit",
                       "kurzGeheim12"] {
            #expect(!sichtbar.contains(geheim), "\(geheim) bleibt sichtbar")
        }
        #expect(meldung.detail?.contains("M_FORBIDDEN") == true)
        // A plain sentence with an ID passes through cleaned as well.
        let hinweis = M.aus(roh: "Das Konto @nutzer:labor.invalid ist hier nicht angemeldet.")
        #expect(hinweis.text == "Das Konto @… ist hier nicht angemeldet.")
    }

    @Test("Bearer-Token, escapte Anführungszeichen und API-Pfade (Review #46)")
    func cleaningEdges() {
        let bearer = M.bereinigt("Authorization: Bearer abcShortTok123")
        #expect(!bearer.contains("abcShortTok123"))
        let quote = M.bereinigt(#"body {"password": "ab\"cdGeheim", "type": "m.login.password"}"#)
        #expect(!quote.contains("cdGeheim"))
        #expect(quote.contains("m.login.password"))
        let escaped = M.bereinigt(#"body={\"password\":\"ab\\\"cdGeheim\"}"#)
        #expect(!escaped.contains("cdGeheim"))
        let pfad = "error sending request for url (https://matrix.labor.invalid/_matrix/client/v3/account/password)"
        #expect(M.bereinigt(pfad) == pfad)
        #expect(M.bereinigt("failed_to_lookup_address_information_now") == "failed_to_lookup_address_information_now")
    }

    @Test("Ein sehr langes Detail wird gekürzt; ein leerer Fehler bleibt ohne Detail")
    func limits() {
        let lang = M.aus(roh: "MatrixRustSDK.ClientError.Generic(msg: \"" + String(repeating: "x y ", count: 400) + "\")")
        #expect((lang.detail?.count ?? 0) <= M.grenze + 2)
        #expect(M.aus(roh: "  ") == M(art: .unbekannt, text: M.ohneGrund))
        #expect(M.aus(roh: "Start-Geheim-4711", geheim: ["Start-Geheim-4711"]).text == M.ohneGrund)
    }

    @Test("Laborszenen #46: Klartext und Detail in der Einrichtung, Passwort nie sichtbar",
          arguments: [("fehler-forbidden", M.Art.anmeldungAbgelehnt), ("fehler-netzwerk", .serverNichtErreichbar),
                      ("fehler-zeit", .zeitueberschreitung)])
    @MainActor
    func setupScenes(variante: String, art: M.Art) async {
        let einrichtung = await CockpitEinrichtungsLabor.einrichtung(variante: variante)
        #expect(einrichtung.schritt == .anmelden)
        #expect(einrichtung.meldung?.art == art)
        #expect(einrichtung.fehler == M.text(art))
        #expect(einrichtung.fehlerDetail != nil)
        #expect(einrichtung.fehlerDetail?.contains("labor-einmal") == false)
        #expect(einrichtung.diagnose.isEmpty)
    }
}
