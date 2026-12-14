import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@MainActor @Suite(.timeLimit(.minutes(1))) struct GeraetReparaturTokenTests {
    private var alt: StoredSession {
        StoredSession(homeserverURL: "https://labor.invalid", userID: "@probe:labor.invalid",
                      deviceID: "ALT", accessToken: "erfunden-alt", refreshToken: nil)
    }
    private actor Draht {
        let antworten: [(Int, String)]
        var anfragen: [URLRequest] = []
        init(_ antworten: [(Int, String)]) { self.antworten = antworten }
        func senden(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let i = anfragen.count
            anfragen.append(request)
            guard i < antworten.count else { throw GeraetReparatur.Fehler.antwort }
            let (status, body) = antworten[i]
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                    httpVersion: nil, headerFields: nil)!)
        }
        func requests() -> [URLRequest] { anfragen }
    }
    private let token = #"{"login_token":"erfundene-freigabe","expires_in_ms":120000}"#
    private let uia = #"{"flows":[{"stages":["m.login.password"]}],"session":"erfundene-uia"}"#

    @Test func ohneUIAFragtNieNachPasswortUndMeldetNeuesGeraetAn() async throws {
        let draht = Draht([(200, token), (200, #"{"user_id":"@probe:labor.invalid","device_id":"NEU","access_token":"erfunden-neu"}"#)])
        let api = GeraetReparatur(transport: { try await draht.senden($0) })
        let freigabe = try await api.token(fuer: alt, passwort: { Issue.record("Keine UIA: keine Passwortabfrage"); return nil })
        let neu = try await api.anmelden(freigabe, fuer: alt, geraetename: "Labor")
        #expect(neu.deviceID == "NEU")
        let requests = await draht.requests()
        #expect(requests[0].url?.path == "/_matrix/client/v1/login/get_token")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer erfunden-alt")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(JSONSerialization.jsonObject(with: requests[1].httpBody!) as? [String: Any])
        #expect(body["type"] as? String == "m.login.token")
        #expect(body["device_id"] == nil)
        #expect(body["password"] == nil)
    }

    @Test func passwortNurEinmalNachExpliziterChallenge() async throws {
        let draht = Draht([(401, uia), (200, token)])
        let api = GeraetReparatur(transport: { try await draht.senden($0) })
        var fragen = 0
        _ = try await api.token(fuer: alt, passwort: { fragen += 1; return "erfundenes-passwort" })
        #expect(fragen == 1)
        let requests = await draht.requests()
        let first = try #require(JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String: Any])
        #expect(first.isEmpty)
        let second = try #require(JSONSerialization.jsonObject(with: requests[1].httpBody!) as? [String: Any])
        let auth = try #require(second["auth"] as? [String: Any])
        #expect(auth["session"] as? String == "erfundene-uia")
        #expect(auth["type"] as? String == "m.login.password")
        let identifier = try #require(auth["identifier"] as? [String: String])
        #expect(identifier["user"] == alt.userID)
    }

    @Test func falschesPasswortEndetOhneZweiteFrage() async {
        let draht = Draht([(401, uia), (401, uia)])
        var fragen = 0
        await #expect(throws: GeraetReparatur.Fehler.passwort) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(
                fuer: alt, passwort: { fragen += 1; return "erfundenes-falsches-passwort" })
        }
        #expect(fragen == 1)
        #expect(await draht.requests().count == 2)
    }

    @Test func dummyOhnePasswort() async throws {
        let draht = Draht([(401, #"{"flows":[{"stages":["m.login.dummy"]}],"session":"lab"}"#), (200, token)])
        _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(
            fuer: alt, passwort: { Issue.record("Dummy benötigt kein Passwort"); return nil })
        #expect(await draht.requests().count == 2)
    }

    @Test func abgelehnteDummyStufeNenntKeinPasswort() async {
        let dummy = #"{"flows":[{"stages":["m.login.dummy"]}],"session":"lab"}"#
        let draht = Draht([(401, dummy), (401, dummy)])
        await #expect(throws: GeraetReparatur.Fehler.uia) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(
                fuer: alt, passwort: { Issue.record("Dummy benötigt kein Passwort"); return nil })
        }
    }

    @Test func abbrechenFordertKeinTokenAn() async throws {
        let draht = Draht([(401, uia)])
        await #expect(throws: GeraetReparatur.Fehler.abgebrochen) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(fuer: alt, passwort: { nil })
        }
        #expect(await draht.requests().count == 1)
    }

    @Test(arguments: [400, 401, 403, 404, 429, 500])
    func serverfehlerOhnePasswortRatenOderRetries(status: Int) async {
        let draht = Draht([(status, #"{"error":"darf nicht als Fehlertext erscheinen"}"#)])
        await #expect(throws: (any Error).self) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(
                fuer: alt, passwort: { Issue.record("Kein angebotener Passwort-Flow"); return nil })
        }
        #expect(await draht.requests().count == 1)
    }

    @Test func abgelaufenesTokenWirdNichtGesendet() async {
        let draht = Draht([])
        let altToken = GeraetReparatur.Token(wert: "erfunden", ende: .now - .seconds(1))
        await #expect(throws: GeraetReparatur.Fehler.abgelaufen) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).anmelden(altToken, fuer: alt, geraetename: "Labor")
        }
        #expect(await draht.requests().isEmpty)
    }

    @Test(arguments: [#"{}"#, #"{"login_token":"x","expires_in_ms":0}"#,
                      #"{"login_token":"x","expires_in_ms":-1}"#, #"{"login_token":"","expires_in_ms":10}"#])
    func unbrauchbareFreigabeWirdAbgelehnt(body: String) async {
        let draht = Draht([(200, body)])
        await #expect(throws: GeraetReparatur.Fehler.antwort) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).token(fuer: alt, passwort: { nil })
        }
    }

    @Test func fremdeOderAlteGeraeteidentitaetWirdNichtUebernommen() async {
        let draht = Draht([(200, #"{"user_id":"@probe:labor.invalid","device_id":"ALT","access_token":"erfunden"}"#)])
        await #expect(throws: GeraetReparatur.Fehler.antwort) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).anmelden(
                .init(wert: "erfunden", ende: .now + .seconds(120)), fuer: alt, geraetename: "Labor") // warte-ok: Ablaufzeitpunkt eines erfundenen Tokens, es wird nicht gewartet
        }
        // Same device id as the old session: logging that token out would end the session being repaired.
        #expect(await draht.requests().count == 1)
    }

    @Test func fremdeIdentitaetMitNeuemGeraetWirdAbgemeldet() async throws {
        let draht = Draht([(200, #"{"user_id":"@fremd:labor.invalid","device_id":"NEU","access_token":"erfunden-neu"}"#),
                           (200, "{}")])
        await #expect(throws: GeraetReparatur.Fehler.antwort) {
            _ = try await GeraetReparatur(transport: { try await draht.senden($0) }).anmelden(
                .init(wert: "erfunden", ende: .now + .seconds(120)), fuer: alt, geraetename: "Labor") // warte-ok: Ablaufzeitpunkt eines erfundenen Tokens, es wird nicht gewartet
        }
        let requests = await draht.requests()
        #expect(requests.count == 2)
        #expect(requests[1].url?.path == "/_matrix/client/v3/logout")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer erfunden-neu")
    }
}
