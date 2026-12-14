import MNMatrix
import UserNotifications
import XCTest
import MNTestSupport

/// The in-app sounds' rules, without any audio: the player is a recorder.
nonisolated final class AppSoundsTests: XCTestCase {
    /// One own defaults domain per test; removed by the test itself.
    @MainActor private func frisch() -> (UserDefaults, String) {
        let (suite, defaults) = Testsuite.anlegen("appsounds")
        return (defaults, suite)
    }

    @MainActor private func sounds(_ defaults: UserDefaults, sprachnachricht: @escaping () -> Bool = { false })
        -> (AppSounds, () -> [AppTon]) {
        final class Protokoll { var gespielt: [AppTon] = [] }
        let protokoll = Protokoll()
        let sounds = AppSounds(defaults: defaults, sprachnachrichtAktiv: sprachnachricht) { protokoll.gespielt.append($0) }
        return (sounds, { protokoll.gespielt })
    }

    @MainActor func testDieSchalterStehenStandardmaessigAn() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        let (sounds, gespielt) = sounds(defaults)
        XCTAssertTrue(sounds.istAn)
        XCTAssertTrue(sounds.istSendetonAn)
        XCTAssertTrue(sounds.spiele(.gesendet))
        XCTAssertTrue(sounds.spiele(.empfangen))
        XCTAssertEqual(gespielt(), [.gesendet, .empfangen])
    }

    /// Also a user who already had „App-Töne“ on gets the quieter send tone (user decision 4.11.2026).
    @MainActor func testBestandsnutzerBekommtDenSendetonStandardmaessig() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        defaults.set(true, forKey: AppSounds.schluessel)
        let (sounds, gespielt) = sounds(defaults)
        XCTAssertTrue(sounds.istAn)
        XCTAssertTrue(sounds.istSendetonAn)
        XCTAssertTrue(sounds.spiele(.gesendet))
        XCTAssertTrue(sounds.spiele(.empfangen))
        XCTAssertEqual(gespielt(), [.gesendet, .empfangen])
    }

    /// The send tone's switch only moves the send tone; „App-Töne“ stays the master for all four.
    @MainActor func testDerSendetonSchalterSteuertNurDenSendeton() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        defaults.set(true, forKey: AppSounds.sendetonSchluessel)
        let (mit, mitGespielt) = sounds(defaults)
        for ton in AppTon.allCases { XCTAssertTrue(mit.spiele(ton), "\(ton)") }
        XCTAssertEqual(Set(mitGespielt()), Set(AppTon.allCases))
        defaults.set(false, forKey: AppSounds.sendetonSchluessel)
        let (ohne, ohneGespielt) = sounds(defaults)
        XCTAssertTrue(ohne.spiele(.empfangen))
        XCTAssertFalse(ohne.spiele(.gesendet))
        XCTAssertEqual(ohneGespielt(), [.empfangen])
    }

    @MainActor func testAppTonRegelMatrix() {
        XCTAssertTrue(AppTonRegel.darfSpielen(.gesendet, appToeneAn: true, sendetonAn: true, sprachnachrichtAktiv: false))
        XCTAssertFalse(AppTonRegel.darfSpielen(.gesendet, appToeneAn: true, sendetonAn: false, sprachnachrichtAktiv: false))
        for ton in [AppTon.empfangen, .fehler, .assistent] {
            XCTAssertTrue(AppTonRegel.darfSpielen(ton, appToeneAn: true, sendetonAn: false, sprachnachrichtAktiv: false))
        }
        XCTAssertFalse(AppTonRegel.darfSpielen(.gesendet, appToeneAn: false, sendetonAn: true, sprachnachrichtAktiv: false))
        XCTAssertFalse(AppTonRegel.darfSpielen(.empfangen, appToeneAn: true, sendetonAn: true, sprachnachrichtAktiv: true))
    }

    @MainActor func testAusgeschaltetSpieltKeinerDerVierToene() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        defaults.set(false, forKey: AppSounds.schluessel)
        defaults.set(true, forKey: AppSounds.sendetonSchluessel)
        let (sounds, gespielt) = sounds(defaults)
        for ton in AppTon.allCases { XCTAssertFalse(sounds.spiele(ton)) }
        XCTAssertEqual(gespielt(), [])
    }

    @MainActor func testRuhigeDarstellungSchaltetKeinenTonAb() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        defaults.set(true, forKey: RuhigeDarstellung.schluessel)
        let (sounds, gespielt) = sounds(defaults)
        XCTAssertTrue(sounds.spiele(.empfangen))
        XCTAssertEqual(gespielt(), [.empfangen])
    }

    @MainActor func testWaehrendEinerSprachnachrichtKeinUITon() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        var aktiv = true
        let (sounds, gespielt) = sounds(defaults) { aktiv }
        for ton in AppTon.allCases { XCTAssertFalse(sounds.spiele(ton)) }
        XCTAssertEqual(gespielt(), [])
        aktiv = false
        XCTAssertTrue(sounds.spiele(.assistent))
        XCTAssertEqual(gespielt(), [.assistent])
    }

    @MainActor func testDerselbeTonKurzHintereinanderSpieltEinmal() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        defaults.set(true, forKey: AppSounds.sendetonSchluessel)
        let (sounds, gespielt) = sounds(defaults)
        let jetzt = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(sounds.spiele(.empfangen, jetzt: jetzt))
        XCTAssertFalse(sounds.spiele(.empfangen, jetzt: jetzt.addingTimeInterval(0.3)))
        XCTAssertTrue(sounds.spiele(.gesendet, jetzt: jetzt.addingTimeInterval(0.3)), "ein anderer Ton ist frei")
        XCTAssertTrue(sounds.spiele(.empfangen, jetzt: jetzt.addingTimeInterval(1.1)))
        XCTAssertEqual(gespielt(), [.empfangen, .gesendet, .empfangen])
    }

    /// Never both: a push for the chat on screen keeps banner and list, but not its sound.
    @MainActor func testImOffenenChatOhneMitteilungston() {
        XCTAssertFalse(AppTonRegel.mitteilungsOptionen(appSpieltEmpfangen: true).contains(.sound))
        XCTAssertTrue(AppTonRegel.mitteilungsOptionen(appSpieltEmpfangen: false).contains(.sound))
        XCTAssertTrue(AppTonRegel.mitteilungsOptionen(appSpieltEmpfangen: true).contains(.banner))
    }

    /// The push keeps its sound when the app would stay quiet: switch off or a voice note running.
    @MainActor func testOhneAppTonBehaeltDerPushSeinenTon() {
        let (defaults, suite) = frisch()
        defer { Testsuite.entferne(suite) }
        XCTAssertTrue(sounds(defaults).0.darfJetztSpielen(.empfangen))
        XCTAssertFalse(sounds(defaults) { true }.0.darfJetztSpielen(.empfangen))
        defaults.set(false, forKey: AppSounds.schluessel)
        XCTAssertFalse(sounds(defaults).0.darfJetztSpielen(.empfangen))
    }

    @MainActor func testSendeergebnisseWerdenZuTonen() {
        XCTAssertEqual(AppTonRegel.ton(fuer: .gesendet), .gesendet)
        XCTAssertEqual(AppTonRegel.ton(fuer: .fehlgeschlagen), .fehler)
    }

    @MainActor func testDieDateinamenLiegenImRepo() throws {
        let ordner = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sounds").standardized
        for name in AppTon.allCases.map(\.datei) + ["pling"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: ordner.appendingPathComponent("\(name).caf").path), name)
        }
    }
}
