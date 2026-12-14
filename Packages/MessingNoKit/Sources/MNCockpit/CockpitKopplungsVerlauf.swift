import CryptoKit
import Foundation

/// Keeps the last reached steps when a request cannot return its SAS object.
public struct CockpitKopplungsFehler: Error, LocalizedError {
    public let ursache: any Error
    public let verlauf: [String]

    public init(_ ursache: any Error, verlauf: [String]) {
        self.ursache = ursache
        self.verlauf = verlauf
    }

    public var errorDescription: String? {
        if let text = (ursache as? LocalizedError)?.errorDescription { return text }
        if let text = (ursache as NSError).userInfo[NSLocalizedDescriptionKey] as? String { return text }
        return String(reflecting: ursache)
    }
}

/// The neutral record of one coupling (product 10.11.: Pling-Mac waited 60 s for emojis, and nobody could tell which
/// step was missing). A line names a step, at most a device ID, and the time; never an emoji, a key, a user, a room
/// or any content. The service reports its lines in its status; Pling shows both sides under a failed coupling.
public struct CockpitKopplungsVerlauf: Sendable, Equatable {
    public enum Schritt: String, Sendable, CaseIterable {
        // Service: the window and the request it saw.
        case fensterOffen = "fenster_offen"
        case fensterZu = "fenster_zu"
        case anfrageAngenommen = "anfrage_angenommen"
        case anfrageOhneFenster = "anfrage_abgelehnt_fenster"
        case anfrageFremderNutzer = "anfrage_abgelehnt_nutzer"
        case anfrageFremdesGeraet = "anfrage_abgelehnt_geraet"
        case bereitGesendet = "bereit_gesendet"
        case fehlerAnnehmen = "fehler_annehmen"
        // Pling: where the request goes, and that it went.
        case raumDirekt = "raum_direkt"
        case raumUmgestellt = "raum_umgestellt"
        case raumNichtDirekt = "raum_nicht_direkt"
        case angefragt
        case gegenseiteBereit = "gegenseite_bereit"
        case fehlerSasStart = "fehler_sas_start"
        case fehlerAnfrage = "fehler_anfrage"
        /// Pling-Mac is not signed by the own identity; the service could not decrypt its request (product 10.11.).
        case geraetNichtSigniert = "geraet_nicht_signiert"
        /// The SDK did not know yet whether Pling-Mac is signed; nothing was sent.
        case geraetUnbekannt = "geraet_zustand_unbekannt"
        // Both.
        case sasLaeuft = "sas_laeuft"
        case emojis
        case nurZahlen = "fehler_nur_zahlen"
        case bestaetigt
        case fertig
        case abgebrochen
        case fehler
    }

    /// Enough for one coupling with a retry; older lines fall out.
    public static let grenze = 24
    public private(set) var zeilen: [String] = []

    public init() {}

    public mutating func notiere(_ schritt: Schritt, geraet: String? = nil, am zeit: Date = Date()) {
        var zeile = "\(zeit.formatted(.iso8601)) \(schritt.rawValue)"
        if let geraet = geraet.map(Self.neutral), !geraet.isEmpty { zeile += " geraet=\(geraet)" }
        zeilen.append(zeile)
        if zeilen.count > Self.grenze { zeilen.removeFirst(zeilen.count - Self.grenze) }
    }

    /// A device ID is letters and digits; anything else from the other end never reaches the status.
    static func neutral(_ geraet: String) -> String {
        String(geraet.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
            .prefix(32).map(Character.init))
    }
}

/// Which room Pling's verification request lands in. The SDK sends a user verification into
/// `Client::get_dm_room(user)`, the first joined room whose `m.direct` targets are exactly that user, and creates a
/// new DM when there is none (matrix-sdk `UserIdentity::request_verification_impl`, FFI 26.10.27). The service sits
/// in the transport room only and never joins another one, so a request anywhere else is never answered (product
/// 10.11.: "Die Kopplung hat keine Emojis geliefert"). `m.direct` must therefore name the transport room, and only it,
/// for the service account before Pling asks.
public enum CockpitDirektRaum {
    /// Reads the server's copy before replacing account data, then waits for the SDK's DM selection. Nil means that
    /// freshness, readable data or the echo was missing; no stale local copy is ever written. The SDK adapter
    /// supplies the server read (`serverAnfrage`); tests exercise this same sequence without a homeserver.
    public static func festlegen(
        dienst: String, raum: String,
        frisch: @escaping @Sendable () async throws -> String?,
        schreiben: @Sendable (String) async throws -> Void,
        gewaehlt: @Sendable () -> Bool,
        frist: Duration = .seconds(15),
        warten: @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) async throws -> CockpitKopplungsVerlauf.Schritt? {
        if gewaehlt() { return .raumDirekt }
        // UniFFI 26.10.27 does not cancel a Rust future on Swift task cancellation. A task group would wait past
        // the ceiling. This stream stops waiting after 15 s; a late answer is dropped and never written.
        let daten = AsyncThrowingStream<String?, any Error> { continuation in
            let sync = Task {
                do {
                    continuation.yield(try await frisch())
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            let timer = Task {
                do {
                    try await Task.sleep(for: frist)
                    continuation.yield(nil)
                    continuation.finish()
                } catch {}
            }
            continuation.onTermination = { _ in sync.cancel(); timer.cancel() }
        }
        var iterator = daten.makeAsyncIterator()
        let roh = try await iterator.next() ?? nil
        switch ergebnis(roh: roh, dienst: dienst, raum: raum) {
        case .unbekannt: return nil
        case .unveraendert: break
        case .neu(let text): try await schreiben(text)
        }
        for _ in 0..<60 {
            if gewaehlt() { return .raumUmgestellt }
            try await warten()
        }
        return nil
    }

    /// The server's own copy, `GET /_matrix/client/v3/user/{userId}/account_data/m.direct`. FFI 26.10.27 exports no
    /// such read (`Client.accountData` reads the store), and a second sync loop next to Pling's sliding sync would
    /// pull the whole account and its to-device events (review #49/#51). Ceiling: 15 s, the same as `festlegen`.
    public static func serverAnfrage(homeserver: String, nutzer: String, token: String) throws -> URLRequest {
        let segment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~@:"))
        let basis = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let pfad = nutzer.addingPercentEncoding(withAllowedCharacters: segment),
              let url = URL(string: "\(basis)/_matrix/client/v3/user/\(pfad)/account_data/m.direct") else {
            throw ServerFehler.adresse
        }
        var anfrage = URLRequest(url: url)
        anfrage.httpMethod = "GET"
        anfrage.timeoutInterval = 15
        anfrage.cachePolicy = .reloadIgnoringLocalCacheData
        anfrage.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return anfrage
    }

    /// The answer as `festlegen` reads it. `M_NOT_FOUND` means the account has no `m.direct` yet, which is an empty
    /// object; every other failure throws, so nothing is written.
    public static func serverInhalt(daten: Data, status: Int) throws -> String {
        if (200..<300).contains(status) { return String(decoding: daten, as: UTF8.self) }
        if status == 404, let fehler = (try? JSONSerialization.jsonObject(with: daten)) as? [String: Any],
           fehler["errcode"] as? String == "M_NOT_FOUND" {
            return "{}"
        }
        throw ServerFehler.status(status)
    }

    public enum ServerFehler: Error, Equatable {
        case adresse
        case status(Int)
    }

    public enum Ergebnis: Equatable, Sendable {
        case unveraendert
        case neu(String)
        /// No readable `m.direct` here (not synced yet, or not an object): writing would drop every other DM on
        /// every device, so nothing is written.
        case unbekannt
    }

    /// The account data as the SDK keeps it (`Client.accountData`), in; what to write, out.
    public static func ergebnis(roh: String?, dienst: String, raum: String) -> Ergebnis {
        guard let roh, let inhalt = (try? JSONSerialization.jsonObject(with: Data(roh.utf8))) as? [String: Any] else {
            return .unbekannt
        }
        guard let neu = angepasst(inhalt, dienst: dienst, raum: raum) else { return .unveraendert }
        guard let daten = try? JSONSerialization.data(withJSONObject: neu, options: .sortedKeys) else { return .unbekannt }
        return .neu(String(decoding: daten, as: UTF8.self))
    }

    /// The `m.direct` content with the transport room as the service's one DM and as no other user's DM; nil when it
    /// already is. Every other entry stays as it was.
    public static func angepasst(_ inhalt: [String: Any], dienst: String, raum: String) -> [String: Any]? {
        var neu = inhalt
        var geaendert = (inhalt[dienst] as? [String]) != [raum]
        for (nutzer, wert) in inhalt where nutzer != dienst {
            guard let raeume = wert as? [String], raeume.contains(raum) else { continue }
            let rest = raeume.filter { $0 != raum }
            neu[nutzer] = rest.isEmpty ? nil : rest
            geaendert = true
        }
        neu[dienst] = [raum]
        return geaendert ? neu : nil
    }
}

/// The coupling's ceilings. Every SAS message the SDK makes by itself (`m.key.verification.key`, `.mac`, `.done`)
/// goes out with the next turn of that client's sync loop, and an idle loop waits up to 30 s for the server (lab
/// log 10.11., FFI 26.10.27: such a message left 0, 5 or 30 s after its trigger). The service account is quiet, so
/// its loop idles: the emojis took about 30 s in passing lab runs and over 60 s in a failing one, and Pling's old
/// 60 s gave up (product 10.11., "Die Kopplung hat keine Emojis geliefert"). Each ceiling covers four such turns.
public enum CockpitKopplungsFrist {
    /// Pling waits this long for the emojis of its own SAS.
    public static let emojis: Duration = .seconds(150)
    /// Pling waits this long for its SAS to finish after the service confirmed.
    public static let abschluss: Duration = .seconds(150)
    /// The service waits this long for each step (its emojis, its SAS to finish); its window is three steps.
    public static let dienstSchritt: Duration = .seconds(150)
    /// A socket call that waits for a SAS step in the service: `koppeln_emojis` for its emojis,
    /// `koppeln_bestaetigen` for the finish, the verified identity (60 s) and a restart.
    public static let socket: TimeInterval = 330

    /// Every other call keeps the caller's short limit, so a hanging service is noticed as before.
    public static func socket(_ op: CockpitSocketOperation, standard: TimeInterval) -> TimeInterval {
        switch op {
        case .koppelnEmojis, .koppelnBestaetigen: max(standard, socket)
        default: standard
        }
    }
}

/// A device as both ends name it: its ID, its Curve25519 identity key and its Ed25519 fingerprint. Public material.
public struct CockpitGeraeteSchluessel: Equatable, Sendable {
    public var deviceID: String
    public var curve25519Key: String
    public var ed25519Key: String

    public init(deviceID: String, curve25519Key: String, ed25519Key: String) {
        self.deviceID = deviceID
        self.curve25519Key = curve25519Key
        self.ed25519Key = ed25519Key
    }
}

/// The proof a coupling without emojis rests on (#62): the device belongs to the identity an earlier SAS verified.
/// FFI 26.10.27 hands out no other user's devices, so the keys come from the server (`POST /keys/query`, never a
/// cache) and the chain is checked here: the server's master key is the one the SDK holds as verified
/// (`UserIdentity.masterKey()` of an identity with `isVerified()`), that key signed the self-signing key (named so
/// by its signed `usage`), the self-signing key and the device itself signed the device, and the device's keys are
/// the ones named over the local socket. The server's answer alone never decides. Anything missing or unreadable is
/// `unklar`, never a proof.
public enum CockpitGeraeteNachweis {
    public enum Grund: String, Sendable, CaseIterable {
        /// The identity is not (or no longer) held as verified: only a SAS helps.
        case nichtVerifiziert = "nicht_verifiziert"
        /// The server names another master key than the verified one (a reset the SDK may not know yet).
        case identitaetGeaendert = "identitaet_geaendert"
        case geraetUnbekannt = "geraet_unbekannt"
        /// The chain from the verified master key to the device does not hold.
        case nichtSigniert = "nicht_signiert"
        /// The signed device has other keys than the ones named over the socket.
        case schluesselAbweichend = "schluessel_abweichend"
        /// Not loaded, not readable, not reachable.
        case unklar
    }

    public enum Ergebnis: Equatable, Sendable {
        case belegt
        case abgelehnt(Grund)
    }

    /// Whose device was checked: the service's by Pling, or Pling-Mac's by the service.
    public enum Seite: Sendable {
        case dienstgeraet
        case plingMac
    }

    /// The reason in plain words. Nothing was coupled in any of these cases.
    public static func text(_ grund: Grund, _ seite: Seite) -> String {
        let satz: String
        switch (grund, seite) {
        case (.nichtVerifiziert, .dienstgeraet): satz = "Pling führt das Dienstkonto nicht mehr als mit Emojis bestätigt."
        case (.nichtVerifiziert, .plingMac): satz = "Der Dienst führt dein Konto nicht mehr als mit Emojis bestätigt."
        case (.identitaetGeaendert, .dienstgeraet): satz = "Das Dienstkonto hat am Server andere Schlüssel als bei deiner Bestätigung."
        case (.identitaetGeaendert, .plingMac): satz = "Dein Konto hat am Server andere Schlüssel als bei der Bestätigung."
        case (.geraetUnbekannt, .dienstgeraet): satz = "Der Server kennt das Gerät des Dienstes nicht."
        case (.geraetUnbekannt, .plingMac): satz = "Der Server kennt diesen Mac nicht als dein Gerät."
        case (.nichtSigniert, .dienstgeraet): satz = "Das Gerät des Dienstes ist nicht von dem bestätigten Dienstkonto signiert."
        case (.nichtSigniert, .plingMac): satz = "Dieser Mac ist nicht von deinem bestätigten Konto signiert."
        case (.schluesselAbweichend, .dienstgeraet): satz = "Der Dienst meldet andere Geräteschlüssel, als der Server für ihn führt."
        case (.schluesselAbweichend, .plingMac): satz = "Pling meldet andere Geräteschlüssel, als der Server für diesen Mac führt."
        case (.unklar, .dienstgeraet): satz = "Pling konnte das Gerät des Dienstes gerade nicht prüfen."
        case (.unklar, .plingMac): satz = "Der Dienst konnte diesen Mac gerade nicht prüfen."
        }
        switch grund {
        case .nichtVerifiziert: return satz + " Es wurde nichts gekoppelt; koppeln geht jetzt nur mit Emojis."
        case .unklar: return satz + " Es wurde nichts gekoppelt. Bitte in einer Minute erneut versuchen."
        default: return satz + " Es wurde nichts gekoppelt."
        }
    }

    /// `POST /_matrix/client/v3/keys/query` for one user. Ceiling: 15 s.
    public static func anfrage(homeserver: String, nutzer: String, token: String) throws -> URLRequest {
        let basis = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(basis)/_matrix/client/v3/keys/query") else {
            throw CockpitDirektRaum.ServerFehler.adresse
        }
        var anfrage = URLRequest(url: url)
        anfrage.httpMethod = "POST"
        anfrage.timeoutInterval = 15
        anfrage.cachePolicy = .reloadIgnoringLocalCacheData
        anfrage.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        anfrage.setValue("application/json", forHTTPHeaderField: "Content-Type")
        anfrage.httpBody = try JSONSerialization.data(withJSONObject: ["device_keys": [nutzer: [String]()]])
        return anfrage
    }

    /// Checks the server's answer against `master`, the master key of the identity the caller's SDK holds as
    /// verified, and against `geraet` as the other end named it over the socket.
    public static func pruefe(antwort: Data, status: Int, nutzer: String, geraet: CockpitGeraeteSchluessel,
                              master: String) -> Ergebnis {
        guard (200..<300).contains(status), let verifiziert = base64(master), !verifiziert.isEmpty,
              let wurzel = (try? JSONSerialization.jsonObject(with: antwort)) as? [String: Any],
              let serverMaster = (wurzel["master_keys"] as? [String: Any])?[nutzer] as? [String: Any],
              serverMaster["user_id"] as? String == nutzer,
              let masterSchluessel = serverMaster["keys"] as? [String: String], masterSchluessel.count == 1,
              let masterEintrag = masterSchluessel.first, let amServer = base64(masterEintrag.value) else {
            return .abgelehnt(.unklar)
        }
        guard amServer == verifiziert else { return .abgelehnt(.identitaetGeaendert) }
        guard let selbst = (wurzel["self_signing_keys"] as? [String: Any])?[nutzer] as? [String: Any],
              selbst["user_id"] as? String == nutzer, (selbst["usage"] as? [String])?.contains("self_signing") == true,
              let selbstSchluessel = selbst["keys"] as? [String: String], selbstSchluessel.count == 1,
              let geraete = (wurzel["device_keys"] as? [String: Any])?[nutzer] as? [String: Any] else {
            return .abgelehnt(.unklar)
        }
        guard signiert(selbst, von: nutzer, mit: [masterEintrag.key: master]) else { return .abgelehnt(.nichtSigniert) }
        guard let eintrag = geraete[geraet.deviceID] as? [String: Any] else { return .abgelehnt(.geraetUnbekannt) }
        guard eintrag["user_id"] as? String == nutzer, eintrag["device_id"] as? String == geraet.deviceID,
              let schluessel = eintrag["keys"] as? [String: String],
              let ed = schluessel["ed25519:\(geraet.deviceID)"], let curve = schluessel["curve25519:\(geraet.deviceID)"],
              let edDaten = base64(ed), let curveDaten = base64(curve) else {
            return .abgelehnt(.unklar)
        }
        // The identity's signature, and the device's own over the same object (it holds the key it names).
        guard signiert(eintrag, von: nutzer, mit: selbstSchluessel),
              signiert(eintrag, von: nutzer, mit: ["ed25519:\(geraet.deviceID)": ed]) else {
            return .abgelehnt(.nichtSigniert)
        }
        guard edDaten == base64(geraet.ed25519Key), curveDaten == base64(geraet.curve25519Key) else {
            return .abgelehnt(.schluesselAbweichend)
        }
        return .belegt
    }

    /// One valid Ed25519 signature of `nutzer` over the canonical object by one of `schluessel` (key ID → key).
    static func signiert(_ objekt: [String: Any], von nutzer: String, mit schluessel: [String: String]) -> Bool {
        guard let signaturen = (objekt["signatures"] as? [String: Any])?[nutzer] as? [String: String],
              let text = kanonisch(objekt.filter { $0.key != "signatures" && $0.key != "unsigned" }) else { return false }
        return schluessel.contains { kennung, oeffentlich in
            guard let signatur = signaturen[kennung].flatMap(base64), let roh = base64(oeffentlich),
                  let pruefer = try? Curve25519.Signing.PublicKey(rawRepresentation: roh) else { return false }
            return pruefer.isValidSignature(signatur, for: Data(text.utf8))
        }
    }

    /// Canonical JSON of the Matrix spec: sorted keys, no whitespace, shortest escapes. Key objects hold strings,
    /// arrays and objects; a float has no canonical form and fails the signature.
    static func kanonisch(_ wert: Any) -> String? {
        if let objekt = wert as? [String: Any] {
            var teile: [String] = []
            for name in objekt.keys.sorted() {
                guard let inhalt = kanonisch(objekt[name] as Any) else { return nil }
                teile.append(zeichenkette(name) + ":" + inhalt)
            }
            return "{" + teile.joined(separator: ",") + "}"
        }
        if let liste = wert as? [Any] {
            var teile: [String] = []
            for element in liste {
                guard let inhalt = kanonisch(element) else { return nil }
                teile.append(inhalt)
            }
            return "[" + teile.joined(separator: ",") + "]"
        }
        if let text = wert as? String { return zeichenkette(text) }
        if wert is NSNull { return "null" }
        if let zahl = wert as? NSNumber {
            if CFGetTypeID(zahl) == CFBooleanGetTypeID() { return zahl.boolValue ? "true" : "false" }
            return CFNumberIsFloatType(zahl) ? nil : zahl.stringValue
        }
        return nil
    }

    static func zeichenkette(_ text: String) -> String {
        var aus = "\""
        for zeichen in text.unicodeScalars {
            switch zeichen {
            case "\"": aus += "\\\""
            case "\\": aus += "\\\\"
            case "\u{08}": aus += "\\b"
            case "\u{0C}": aus += "\\f"
            case "\u{0A}": aus += "\\n"
            case "\u{0D}": aus += "\\r"
            case "\u{09}": aus += "\\t"
            default:
                if zeichen.value < 0x20 { aus += String(format: "\\u%04x", zeichen.value) } else { aus.unicodeScalars.append(zeichen) }
            }
        }
        return aus + "\""
    }

    /// Matrix keys and signatures are unpadded base64; the URL-safe alphabet is read as well.
    static func base64(_ text: String) -> Data? {
        var voll = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        voll += String(repeating: "=", count: (4 - voll.count % 4) % 4)
        return Data(base64Encoded: voll)
    }
}
