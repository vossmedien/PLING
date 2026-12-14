import CryptoKit
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #62: a coupling without emojis while Pling holds the service as verified. The three dead ends of #39 end in a
/// stored coupling on one click; every counter-check refuses and changes nothing. Invented IDs only.
@MainActor
@Suite("Cockpit-Chat #62: Koppeln ohne Emojis")
struct CockpitKopplungOhneSASTests {
    static let neu = CockpitSocketPin(deviceID: "DIENSTGERAETNEU", curve25519Key: "schluessel-dienst-neu")
    static let dienstgeraet = CockpitGeraeteSchluessel(
        deviceID: FakeDienst.dienstPin.deviceID, curve25519Key: FakeDienst.dienstPin.curve25519Key,
        ed25519Key: FakeDienst.dienstFingerabdruck)

    @MainActor struct Aufbau {
        let dienst = FakeDienst()
        let konto = FakeKonto()
        let ort = (FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-62-\(UUID().uuidString)"),
                   MemorySecretStorage())

        func einrichtung() -> CockpitEinrichtung {
            let dienst = dienst
            return CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto, schalter: FakeSchalter(),
                                      ablage: CockpitEinrichtungTests.ablage(ort))
        }

        func gespeichert() async -> CockpitKopplungsStand? {
            await CockpitEinrichtungTests.ablage(ort).load().kopplung
        }

        func ohneSAS() async -> [CockpitSocketRequest] { await dienst.anfragen.filter { $0.op == .koppelnOhneSAS } }

        /// (c): the SAS went through at both ends, but Pling kept no coupling.
        func sasOhneGespeicherteKopplung() async -> CockpitEinrichtung {
            let erste = einrichtung()
            await erste.aktualisieren()
            await erste.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
            await erste.koppeln()
            await erste.bestaetigen()
            await CockpitEinrichtungTests.ablage(ort).mutate { $0.kopplung = nil }
            let zweite = einrichtung()
            await zweite.aktualisieren()
            return zweite
        }
    }

    @Test("(c) SAS durch, Kopplung nicht gespeichert: ein Klick speichert sie ohne neue SAS, dann Übernehmen")
    func unsavedCouplingIsStoredWithoutSAS() async throws {
        let aufbau = Aufbau()
        let einrichtung = await aufbau.sasOhneGespeicherteKopplung()
        #expect(einrichtung.schritt == .koppeln)
        #expect(!einrichtung.koppelnMoeglich)
        #expect(einrichtung.ohneEmojisMoeglich)
        let startsVorher = await aufbau.dienst.anfragen.filter { $0.op == .koppelnStart }.count
        aufbau.konto.nachweis = .belegt
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.schritt == .geraete)
        #expect(!einrichtung.ohneEmojisMoeglich)
        #expect(await aufbau.gespeichert()?.passt(FakeDienst.dienstPin) == true)
        #expect(await aufbau.gespeichert()?.uebernommen == false)
        // Pling checked exactly the device the socket named, and the service got exactly this Mac.
        #expect(aufbau.konto.geprueft == [Self.dienstgeraet])
        let anfrage = try #require(await aufbau.ohneSAS().first)
        #expect(anfrage.deviceID == FakeKonto.eigeneSchluessel.deviceID)
        #expect(anfrage.curve25519Key == FakeKonto.eigeneSchluessel.curve25519Key)
        #expect(anfrage.ed25519Key == FakeKonto.eigeneSchluessel.ed25519Key)
        #expect(await aufbau.dienst.anfragen.filter { $0.op == .koppelnStart }.count == startsVorher)
        #expect(aufbau.konto.erneuert.last == FakeDienst.raum)
        await einrichtung.uebernehmen()
        #expect(einrichtung.schritt == .fertig)
        #expect(aufbau.konto.registriert.last?.servicePin.deviceID == FakeDienst.dienstPin.deviceID)
    }

    @Test("(a) Neues Dienstgerät derselben Identität, angemeldet und ungekoppelt: ein Klick koppelt")
    func newServiceDeviceOfVerifiedIdentityCouples() async throws {
        let aufbau = Aufbau()
        let einrichtung = aufbau.einrichtung()
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        // The identity was verified by a SAS with the service's former device.
        aufbau.konto.dienstVerifiziert = true
        aufbau.konto.nachweis = .belegt
        await einrichtung.aktualisieren()
        #expect(einrichtung.schritt == .koppeln)
        #expect(einrichtung.status?.coupled == false)
        #expect(einrichtung.ohneEmojisMoeglich)
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.status?.coupled == true)
        #expect(einrichtung.schritt == .geraete)
        #expect(await aufbau.gespeichert()?.passt(FakeDienst.dienstPin) == true)
        #expect(aufbau.konto.beigetreten.contains(FakeDienst.raum))
    }

    @Test("(b) Dienst meldet ein anderes Gerät als gespeichert: ein Klick ersetzt die Kopplung, Übernehmen registriert es")
    func otherServiceDeviceReplacesStoredCoupling() async throws {
        let aufbau = Aufbau()
        let erste = aufbau.einrichtung()
        await erste.aktualisieren()
        await erste.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await erste.koppeln()
        await erste.bestaetigen()
        await erste.uebernehmen()
        await aufbau.dienst.wechsleGeraet(Self.neu)
        let einrichtung = aufbau.einrichtung()
        await einrichtung.aktualisieren()
        #expect(einrichtung.schritt == .fertig)
        #expect(einrichtung.dienstGeraetAbweichend)
        #expect(einrichtung.ohneEmojisMoeglich)
        aufbau.konto.nachweis = .belegt
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == nil)
        #expect(!einrichtung.dienstGeraetAbweichend)
        #expect(await aufbau.gespeichert()?.passt(Self.neu) == true)
        #expect(await aufbau.gespeichert()?.uebernommen == false)
        #expect(einrichtung.schritt == .geraete)
        await einrichtung.uebernehmen()
        #expect(einrichtung.schritt == .fertig)
        #expect(aufbau.konto.registriert.last?.servicePin.deviceID == Self.neu.deviceID)
    }

    @Test("Jeder Ablehnungsgrund der eigenen Prüfung: nichts gespeichert, der Dienst wird nicht gefragt",
          arguments: CockpitGeraeteNachweis.Grund.allCases)
    func everyRefusalOfPlingsCheckChangesNothing(grund: CockpitGeraeteNachweis.Grund) async {
        let aufbau = Aufbau()
        let einrichtung = await aufbau.sasOhneGespeicherteKopplung()
        aufbau.konto.nachweis = .abgelehnt(grund)
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == CockpitGeraeteNachweis.text(grund, .dienstgeraet))
        #expect(einrichtung.diagnose == ["Pling ohne_emojis_abgelehnt grund=\(grund.rawValue)"])
        #expect(await aufbau.ohneSAS().isEmpty)
        #expect(await aufbau.gespeichert() == nil)
        #expect(aufbau.konto.registriert.isEmpty)
        #expect(einrichtung.schritt == .koppeln)
    }

    @Test("#39 Nr. 2: nach einem Identitäts-Reset bietet die Seite nur die SAS an; der neue Weg lehnt ab und ändert nichts")
    func identityResetLeavesOnlyTheSAS() async throws {
        let aufbau = Aufbau()
        let erste = aufbau.einrichtung()
        await erste.aktualisieren()
        await erste.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await erste.koppeln()
        await erste.bestaetigen()
        await erste.uebernehmen()
        let vorher = try #require(await aufbau.gespeichert())
        // The reset: Pling no longer holds the service as verified, and the check says so.
        aufbau.konto.dienstVerifiziert = false
        aufbau.konto.nachweis = .abgelehnt(.nichtVerifiziert)
        await aufbau.dienst.wechsleGeraet(Self.neu)
        let einrichtung = aufbau.einrichtung()
        await einrichtung.aktualisieren()
        #expect(einrichtung.koppelnMoeglich)
        #expect(!einrichtung.ohneEmojisMoeglich)
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == CockpitGeraeteNachweis.text(.nichtVerifiziert, .dienstgeraet))
        #expect(await aufbau.ohneSAS().isEmpty)
        #expect(await aufbau.gespeichert() == vorher)
        #expect(aufbau.konto.registriert.count == 1)
        #expect(einrichtung.koppelnMoeglich)
    }

    @Test("Lehnt der Dienst bei seiner eigenen Prüfung ab, wird nichts gespeichert")
    func refusalOfTheServiceStoresNothing() async {
        let aufbau = Aufbau()
        let einrichtung = await aufbau.sasOhneGespeicherteKopplung()
        aufbau.konto.nachweis = .belegt
        let satz = CockpitGeraeteNachweis.text(.identitaetGeaendert, .plingMac)
        await aufbau.dienst.lehneOhneSASAb(satz)
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == satz)
        #expect(await aufbau.ohneSAS().count == 1)
        #expect(await aufbau.gespeichert() == nil)
        #expect(einrichtung.schritt == .koppeln)
    }

    @Test("Antwortet der Dienst mit einem anderen Gerät als dem geprüften, wird nichts gespeichert")
    func deviceChangedDuringTheCallStoresNothing() async {
        let aufbau = Aufbau()
        let einrichtung = await aufbau.sasOhneGespeicherteKopplung()
        aufbau.konto.nachweis = .belegt
        await aufbau.dienst.wechsleBeiOhneSAS(Self.neu)
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler == CockpitEinrichtung.dienstGeraetGeaendert)
        #expect(await aufbau.gespeichert() == nil)
    }

    @Test("Ohne gemeldeten Fingerabdruck oder mit unsigniertem eigenem Gerät prüft und sendet Pling nichts")
    func missingFingerprintOrUnsignedOwnDeviceStopsEarly() async {
        let ohne = Aufbau()
        let alt = await ohne.sasOhneGespeicherteKopplung()
        ohne.konto.nachweis = .belegt
        await ohne.dienst.vergissFingerabdruck()
        await alt.koppelnOhneEmojis()
        #expect(alt.fehler == "Der Dienst meldet kein Gerät.")
        #expect(ohne.konto.geprueft.isEmpty)
        #expect(await ohne.ohneSAS().isEmpty)

        let unsigniert = Aufbau()
        let einrichtung = await unsigniert.sasOhneGespeicherteKopplung()
        unsigniert.konto.nachweis = .belegt
        unsigniert.konto.geraeteFehler = CockpitKopplungsFehler(FakeKonto.AnfrageScheitert(), verlauf: [])
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler != nil)
        #expect(unsigniert.konto.geprueft.isEmpty)
        #expect(await unsigniert.ohneSAS().isEmpty)
        #expect(await unsigniert.gespeichert() == nil)
    }

    @Test("Vor der ersten Kopplung, im fertigen Zustand und bei offener SAS gibt es den Knopf nicht")
    func notOfferedWhereNoCouplingIsNeeded() async {
        let aufbau = Aufbau()
        let einrichtung = aufbau.einrichtung()
        await einrichtung.aktualisieren()
        #expect(!einrichtung.ohneEmojisMoeglich)
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        // Never verified: only the SAS.
        #expect(einrichtung.koppelnMoeglich)
        #expect(!einrichtung.ohneEmojisMoeglich)
        await einrichtung.koppeln()
        #expect(!einrichtung.ohneEmojisMoeglich)
        aufbau.konto.nachweis = .belegt
        await einrichtung.koppelnOhneEmojis()
        #expect(einrichtung.fehler != nil)
        #expect(await aufbau.ohneSAS().isEmpty)
        await einrichtung.bestaetigen()
        await einrichtung.uebernehmen()
        #expect(einrichtung.schritt == .fertig)
        #expect(!einrichtung.ohneEmojisMoeglich)
    }
}

/// #62: the chain from the verified master key to the device, on answers of `/keys/query` signed with keys made up
/// for the test.
@Suite("Cockpit-Chat #62: Gerätenachweis")
struct CockpitGeraeteNachweisTests {
    static let nutzer = "@pling-cockpit:labor.invalid"
    static let geraeteID = "DIENSTGERAET"

    /// One invented account as its server publishes it: master key, self-signing key, one device.
    struct Konto {
        let master = Curve25519.Signing.PrivateKey()
        let selbst = Curve25519.Signing.PrivateKey()
        let geraet = Curve25519.Signing.PrivateKey()
        let curve = Curve25519.KeyAgreement.PrivateKey()

        static func b64(_ daten: Data) -> String { daten.base64EncodedString().replacingOccurrences(of: "=", with: "") }
        var masterKey: String { Self.b64(master.publicKey.rawRepresentation) }
        var selbstKey: String { Self.b64(selbst.publicKey.rawRepresentation) }
        var schluessel: CockpitGeraeteSchluessel {
            CockpitGeraeteSchluessel(deviceID: geraeteID, curve25519Key: Self.b64(curve.publicKey.rawRepresentation),
                                     ed25519Key: Self.b64(geraet.publicKey.rawRepresentation))
        }

        static func signiere(_ objekt: [String: Any], mit schluessel: [(String, Curve25519.Signing.PrivateKey)]) throws
            -> [String: Any] {
            let text = try #require(CockpitGeraeteNachweis.kanonisch(objekt))
            var signiert = objekt
            var signaturen: [String: String] = [:]
            for (kennung, privat) in schluessel {
                signaturen[kennung] = b64(try privat.signature(for: Data(text.utf8)))
            }
            signiert["signatures"] = [nutzer: signaturen]
            return signiert
        }

        func geraeteEintrag(quersigniert: Bool = true, selbstSigniert: Bool = true, id: String = geraeteID) throws
            -> [String: Any] {
            let eintrag: [String: Any] = [
                "user_id": nutzer, "device_id": id, "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
                "keys": ["curve25519:\(id)": schluessel.curve25519Key, "ed25519:\(id)": schluessel.ed25519Key],
            ]
            var mit: [(String, Curve25519.Signing.PrivateKey)] = []
            if selbstSigniert { mit.append(("ed25519:\(id)", geraet)) }
            if quersigniert { mit.append(("ed25519:\(selbstKey)", selbst)) }
            var signiert = try Self.signiere(eintrag, mit: mit)
            signiert["unsigned"] = ["device_display_name": "Pling Cockpit-Dienst"]
            return signiert
        }

        /// The answer of `/keys/query`. `selbstVon` signs the self-signing key (the master key by default).
        func antwort(geraet eintrag: [String: Any]?, selbstVon: Curve25519.Signing.PrivateKey? = nil,
                     verwendung: String = "self_signing") throws -> Data {
            let unterzeichner = selbstVon ?? master
            let selbstEintrag = try Self.signiere(
                ["user_id": nutzer, "usage": [verwendung], "keys": ["ed25519:\(selbstKey)": selbstKey]],
                mit: [("ed25519:\(Self.b64(unterzeichner.publicKey.rawRepresentation))", unterzeichner)])
            let wurzel: [String: Any] = [
                "master_keys": [nutzer: ["user_id": nutzer, "usage": ["master"], "keys": ["ed25519:\(masterKey)": masterKey]]],
                "self_signing_keys": [nutzer: selbstEintrag],
                "device_keys": [nutzer: eintrag.map { [geraeteID: $0] } ?? [:]],
            ]
            return try JSONSerialization.data(withJSONObject: wurzel)
        }
    }

    private func pruefe(_ daten: Data, _ konto: Konto, status: Int = 200, master: String? = nil,
                        geraet: CockpitGeraeteSchluessel? = nil) -> CockpitGeraeteNachweis.Ergebnis {
        CockpitGeraeteNachweis.pruefe(antwort: daten, status: status, nutzer: Self.nutzer,
                                      geraet: geraet ?? konto.schluessel, master: master ?? konto.masterKey)
    }

    @Test("Quersigniertes Gerät der verifizierten Identität mit den gemeldeten Schlüsseln ist belegt")
    func signedDeviceOfVerifiedIdentityIsProven() throws {
        let konto = Konto()
        #expect(pruefe(try konto.antwort(geraet: try konto.geraeteEintrag()), konto) == .belegt)
    }

    @Test("Gerät ohne Quersignatur wird abgelehnt, auch wenn es sich selbst signiert hat")
    func deviceWithoutCrossSignatureIsRefused() throws {
        let konto = Konto()
        let daten = try konto.antwort(geraet: try konto.geraeteEintrag(quersigniert: false))
        #expect(pruefe(daten, konto) == .abgelehnt(.nichtSigniert))
        let ohneEigene = try konto.antwort(geraet: try konto.geraeteEintrag(selbstSigniert: false))
        #expect(pruefe(ohneEigene, konto) == .abgelehnt(.nichtSigniert))
    }

    @Test("Identität nach Reset: der Server nennt einen anderen Master als den verifizierten")
    func resetIdentityIsRefused() throws {
        let vorher = Konto()
        let nachher = Konto()
        // The server publishes the new identity completely and correctly; the SDK still holds the old master.
        let daten = try nachher.antwort(geraet: try nachher.geraeteEintrag())
        #expect(pruefe(daten, nachher, master: vorher.masterKey) == .abgelehnt(.identitaetGeaendert))
    }

    @Test("Self-Signing-Schlüssel, den der verifizierte Master nicht signiert hat, belegt nichts")
    func selfSigningKeyOfAnotherMasterIsRefused() throws {
        let konto = Konto()
        let fremd = Curve25519.Signing.PrivateKey()
        let daten = try konto.antwort(geraet: try konto.geraeteEintrag(), selbstVon: fremd)
        #expect(pruefe(daten, konto) == .abgelehnt(.nichtSigniert))
    }

    @Test("Ein vom Master signierter Schlüssel mit anderer Verwendung zählt nicht als Self-Signing-Schlüssel")
    func keyWithAnotherUsageIsNoSelfSigningKey() throws {
        let konto = Konto()
        let daten = try konto.antwort(geraet: try konto.geraeteEintrag(), verwendung: "user_signing")
        #expect(pruefe(daten, konto) != .belegt)
    }

    @Test("Abweichender Schlüssel am Socket wird abgelehnt: Ed25519 wie Curve25519")
    func otherKeyAtTheSocketIsRefused() throws {
        let konto = Konto()
        let daten = try konto.antwort(geraet: try konto.geraeteEintrag())
        var andererFingerabdruck = konto.schluessel
        andererFingerabdruck.ed25519Key = Konto.b64(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        #expect(pruefe(daten, konto, geraet: andererFingerabdruck) == .abgelehnt(.schluesselAbweichend))
        var andererSchluessel = konto.schluessel
        andererSchluessel.curve25519Key = Konto.b64(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        #expect(pruefe(daten, konto, geraet: andererSchluessel) == .abgelehnt(.schluesselAbweichend))
    }

    @Test("Nachträglich geänderte Geräteschlüssel am Server brechen die Signatur")
    func tamperedDeviceKeysAreRefused() throws {
        let konto = Konto()
        var eintrag = try konto.geraeteEintrag()
        let fremd = Konto.b64(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        eintrag["keys"] = ["curve25519:\(Self.geraeteID)": fremd, "ed25519:\(Self.geraeteID)": konto.schluessel.ed25519Key]
        var gemeldet = konto.schluessel
        gemeldet.curve25519Key = fremd
        #expect(pruefe(try konto.antwort(geraet: eintrag), konto, geraet: gemeldet) == .abgelehnt(.nichtSigniert))
    }

    @Test("Ein Gerät, das der Server unter fremder Geräte-ID ausgibt, belegt nichts")
    func deviceUnderAnotherIDIsRefused() throws {
        let konto = Konto()
        // The signed entry of device ANDERES, handed out as DIENSTGERAET.
        let daten = try konto.antwort(geraet: try konto.geraeteEintrag(id: "ANDERES"))
        #expect(pruefe(daten, konto) == .abgelehnt(.unklar))
    }

    @Test("Unbekanntes Gerät, Fehlerstatus, unlesbare oder unvollständige Antwort und fehlender Master belegen nichts")
    func unknownStatesProveNothing() throws {
        let konto = Konto()
        let gut = try konto.antwort(geraet: try konto.geraeteEintrag())
        #expect(pruefe(try konto.antwort(geraet: nil), konto) == .abgelehnt(.geraetUnbekannt))
        #expect(pruefe(gut, konto, status: 500) == .abgelehnt(.unklar))
        #expect(pruefe(gut, konto, status: 0) == .abgelehnt(.unklar))
        #expect(pruefe(Data("kein json".utf8), konto) == .abgelehnt(.unklar))
        #expect(pruefe(Data("{}".utf8), konto) == .abgelehnt(.unklar))
        #expect(pruefe(gut, konto, master: "") == .abgelehnt(.unklar))
        var wurzel = try #require(try JSONSerialization.jsonObject(with: gut) as? [String: Any])
        wurzel["self_signing_keys"] = nil
        #expect(pruefe(try JSONSerialization.data(withJSONObject: wurzel), konto) == .abgelehnt(.unklar))
        wurzel = try #require(try JSONSerialization.jsonObject(with: gut) as? [String: Any])
        wurzel["device_keys"] = nil
        #expect(pruefe(try JSONSerialization.data(withJSONObject: wurzel), konto) == .abgelehnt(.unklar))
    }

    @Test("Die Anfrage geht frisch an den Server, mit Sitzung und genau diesem Nutzer")
    func requestAsksTheServerForThisUser() throws {
        let anfrage = try CockpitGeraeteNachweis.anfrage(homeserver: "https://labor.invalid/", nutzer: Self.nutzer,
                                                        token: "labor-sitzung")
        #expect(anfrage.url?.absoluteString == "https://labor.invalid/_matrix/client/v3/keys/query")
        #expect(anfrage.httpMethod == "POST")
        #expect(anfrage.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(anfrage.value(forHTTPHeaderField: "Authorization") == "Bearer labor-sitzung")
        let koerper = try #require(anfrage.httpBody)
        let inhalt = try #require(try JSONSerialization.jsonObject(with: koerper) as? [String: Any])
        #expect((inhalt["device_keys"] as? [String: [String]])?[Self.nutzer] == [])
    }

    @Test("Kanonisches JSON wie in der Matrix-Spezifikation; Kommazahlen haben keine kanonische Form")
    func canonicalJSONFollowsTheSpec() throws {
        let objekt = try JSONSerialization.jsonObject(with: Data(#"{"b":"2","a":1,"c":{"z":true,"y":null,"x":["ä","\n"]}}"#.utf8))
        #expect(CockpitGeraeteNachweis.kanonisch(objekt) == #"{"a":1,"b":"2","c":{"x":["ä","\n"],"y":null,"z":true}}"#)
        #expect(CockpitGeraeteNachweis.kanonisch(["a": 1.5]) == nil)
    }

    @Test("Jeder Grund hat für beide Seiten einen eigenen Satz, und jeder sagt, dass nichts gekoppelt wurde")
    func everyReasonHasItsSentence() {
        var saetze: Set<String> = []
        for grund in CockpitGeraeteNachweis.Grund.allCases {
            for seite in [CockpitGeraeteNachweis.Seite.dienstgeraet, .plingMac] {
                let satz = CockpitGeraeteNachweis.text(grund, seite)
                #expect(satz.contains("nichts gekoppelt"))
                // The page shows the service's sentence as it is; it must not read as another known error (#46).
                #expect(CockpitFehlerMeldung.aus(roh: satz).text == satz)
                saetze.insert(satz)
            }
        }
        #expect(saetze.count == CockpitGeraeteNachweis.Grund.allCases.count * 2)
    }
}
