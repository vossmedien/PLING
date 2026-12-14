import Foundation
import MatrixRustSDK
import MNCockpit

/// The SDK side of `CockpitGeraeteNachweis` (#62). Pling runs it for the service's device, the service for
/// Pling-Mac; both with their own client, so each end judges by the identity it verified itself in a SAS.
public enum CockpitGeraetePruefung {
    public typealias Abruf = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Whether `geraet` of `nutzer` belongs to the identity `client` holds as verified. The keys are read from the
    /// server with this call, never from the SDK's cache; the SDK only names the trust anchor. An identity that is
    /// missing, not loaded yet, in violation or not verified proves nothing, and neither does a failed read.
    public static func nachweis(client: Client, nutzer: String, geraet: CockpitGeraeteSchluessel,
                                abruf: Abruf = { try await URLSession.shared.data(for: $0) }) async
        -> CockpitGeraeteNachweis.Ergebnis {
        let master: String
        switch await anker(client: client, nutzer: nutzer) {
        case .abgelehnt(let grund): return .abgelehnt(grund)
        case .master(let schluessel): master = schluessel
        }
        let ergebnis: CockpitGeraeteNachweis.Ergebnis
        do {
            let sitzung = try client.session()
            let (daten, antwort) = try await abruf(CockpitGeraeteNachweis.anfrage(
                homeserver: sitzung.homeserverUrl, nutzer: nutzer, token: sitzung.accessToken))
            ergebnis = CockpitGeraeteNachweis.pruefe(antwort: daten, status: (antwort as? HTTPURLResponse)?.statusCode ?? 0,
                                                     nutzer: nutzer, geraet: geraet, master: master)
        } catch {
            return .abgelehnt(.unklar)
        }
        guard ergebnis == .belegt else { return ergebnis }
        // The anchor must still hold after the read: an identity that changed meanwhile proves nothing.
        switch await anker(client: client, nutzer: nutzer) {
        case .abgelehnt(let grund): return .abgelehnt(grund)
        case .master(let danach): return danach == master ? .belegt : .abgelehnt(.identitaetGeaendert)
        }
    }

    /// The master key of `nutzer`'s identity, only while this client holds that identity as verified. `isVerified()`
    /// of another user's identity also needs the own identity verified (FFI 26.10.27). The own state is `unknown`
    /// until the first sync fetched the own identity; that is "not loaded", not "not verified". Ceiling: 15 s polling.
    static func anker(client: Client, nutzer: String) async -> Anker {
        let encryption = client.encryption()
        guard await CockpitSAS.geraeteZustand(encryption) != .unknown,
              let identity = try? await encryption.userIdentity(userId: nutzer, fallbackToServer: true) else {
            return .abgelehnt(.unklar)
        }
        guard !identity.hasVerificationViolation(), identity.isVerified() else { return .abgelehnt(.nichtVerifiziert) }
        guard let master = identity.masterKey(), !master.isEmpty else { return .abgelehnt(.unklar) }
        return .master(master)
    }

    enum Anker {
        case master(String)
        case abgelehnt(CockpitGeraeteNachweis.Grund)
    }
}
