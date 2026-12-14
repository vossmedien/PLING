import Testing
@testable import MNMatrix

@Suite struct SchluesselRettungTests {
    @Test(arguments: [
        (KeyRecoveryState.enabled, KeyStatus.Backup.disabled, true, SchluesselRettung.BackupLage.eingeschaltet),
        (.enabled, .unknown, false, .eingeschaltet),
        (.enabled, .enabled, true, .entsperrt),
        (.enabled, .creating, false, .entsperrt),
        (.enabled, .downloading, false, .entsperrt),
        (.disabled, .disabled, true, .nichtEntsperrt),
        (.incomplete, .disabled, true, .nichtEntsperrt),
        (.unknown, .unknown, true, .nichtEntsperrt),
        (.disabled, .disabled, false, .keine),
        (.unknown, .unknown, false, .keine),
    ])
    func backupRuleReadsTheThreeStates(recovery: KeyRecoveryState, backup: KeyStatus.Backup,
                                      onServer: Bool, expected: SchluesselRettung.BackupLage) {
        #expect(SchluesselRettung.backupLage(recovery: recovery, backup: backup, onServer: onServer) == expected)
    }

    @Test func aRunWithoutOpenSessionsClaimsNothing() {
        let ergebnis = SchluesselRettung.ergebnis(offen: [], nachher: [], lage: .entsperrt, versucht: false)
        #expect(ergebnis == .nichtsZuTun)
        #expect(ergebnis.text == nil)
    }

    @Test func oneDecryptedSessionCountsAsLoaded() {
        let ergebnis = SchluesselRettung.ergebnis(offen: ["a", "b"], nachher: ["b"], lage: .entsperrt, versucht: true)
        #expect(ergebnis == .geladen)
        #expect(ergebnis.text == nil)
    }

    @Test func aClosedBackupIsNamedInsteadOfASilentFailure() {
        let ergebnis = SchluesselRettung.ergebnis(offen: ["a"], nachher: ["a"], lage: .nichtEntsperrt, versucht: true)
        #expect(ergebnis == .backupNichtEntsperrt)
        #expect(ergebnis.text?.contains("Wiederherstellungsschlüssel") == true)
    }

    @Test func anOpenBackupWithoutTheKeySaysSo() {
        let ergebnis = SchluesselRettung.ergebnis(offen: ["a"], nachher: ["a"], lage: .entsperrt, versucht: true)
        #expect(ergebnis == .weiterOffen)
        #expect(ergebnis.text?.contains("enthält ihn noch nicht") == true)
    }

    @Test func aFinishedRunCarriesItsTextAndNoLongerRuns() {
        let zustand = SchluesselRettung.zustand(.weiterOffen, angefragt: false)
        #expect(zustand?.laeuft == false)
        #expect(zustand?.text != nil)
        #expect(SchluesselRettung.zustand(.geladen) == nil)
    }

    @Test func theOutcomeNamesTheDeviceQuestionOnlyWhenItWentOut() {
        let ohne = SchluesselRettung.zustand(.weiterOffen, angefragt: false)?.text ?? ""
        let mit = SchluesselRettung.zustand(.weiterOffen, angefragt: true)?.text ?? ""
        #expect(!ohne.contains("lieferten"))
        #expect(mit.contains("noch nicht geliefert"))
        #expect(mit.contains("Sicherung"))
    }

    /// The row keeps room for `laengsterText`: a longer line would move the text a reader has below it (#107).
    @Test func noLineOfARunIsLongerThanTheReservedOne() {
        let zeilen = [SchluesselRettung.laufText, SchluesselRettung.laufTextGeraete]
            + [.weiterOffen, .backupNichtEntsperrt].flatMap { ergebnis in
                [false, true].compactMap { SchluesselRettung.zustand(ergebnis, angefragt: $0)?.text }
            }
        #expect(zeilen.allSatisfy { $0.count <= SchluesselRettung.laengsterText.count })
    }

    @Test func theWireTypesCarryOnlySessionAndDeviceFacts() throws {
        let anfrage = SchluesselRettung.Anfrage(sessions: ["sitzung-a", "sitzung-b"])
        let json = try #require(anfrage.json())
        #expect(SchluesselRettung.Anfrage.parse(json) == anfrage)
        #expect(!json.contains("!")) // no room id
        let antwort = SchluesselRettung.Antwort(bereit: true)
        let antwortJSON = try #require(antwort.json())
        #expect(SchluesselRettung.Antwort.parse(antwortJSON) == antwort)
        #expect(!antwortJSON.lowercased().contains("schlüssel"))
    }

    @Test func theRunningLineNamesOnlyWhatReallyRuns() {
        // The backup is prepared in every run; the device question only after it went out.
        #expect(SchluesselRettung.laufText.contains("Sicherung"))
        #expect(!SchluesselRettung.laufText.contains("Geräten"))
        #expect(SchluesselRettung.laufTextGeraete.contains("Sicherung"))
        #expect(SchluesselRettung.laufTextGeraete.contains("Geräte"))
        // It asks for the backup, not for a key: this build cannot send one.
        #expect(!SchluesselRettung.laufTextGeraete.contains("angefragt"))
    }
}
