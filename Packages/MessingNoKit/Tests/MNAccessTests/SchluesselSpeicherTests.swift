import Foundation
import Testing
@testable import MNAccess

/// Proves the one storage choice: only the real app bundles get the system keychain, everything else memory.
@Suite struct SchluesselSpeicherTests {
    private func umgebung(_ id: String?, argumente: [String] = [], xctest: Bool = false,
                          env: Bool = false, grund: String? = nil,
                          pfad: String? = nil) -> SchluesselSpeicher.Umgebung {
        SchluesselSpeicher.Umgebung(bundleID: id,
                                    bundlePfad: pfad ?? (id != nil ? "/Applications/Pling.app" : nil),
                                    argumente: argumente,
                                    prozessName: "Pling",
                                    ausfuehrbarerPfad: "/Applications/Pling.app/Contents/MacOS/Pling",
                                    xctestGeladen: xctest,
                                    laborUmgebung: env,
                                    laborGrund: grund)
    }

    @Test func dieEchteMacAppBekommtDenSchluesselbund() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", pfad: "/Applications/Pling.app")) == .system)
        // The name of the bundle and its executable does not decide: the bundle ID and the .app extension do.
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", pfad: "/Applications/MessingNo.app")) == .system)
    }

    @Test func dieIPhoneAppUndIhreExtensionBleibenEcht() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.ios",
                                                    pfad: "/Applications/Pling.app")) == .system)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.ios.nse",
                                                    pfad: "/Applications/Pling.app/PlugIns/MessingNoNSE.appex")) == .system)
    }

    @Test("Der Cockpit-Dienst ist nur als Helfer im App-Bundle echt")
    func derCockpitDienstNurImAppBundle() {
        func dienst(_ pfad: String, xctest: Bool = false, argumente: [String] = []) -> SchluesselSpeicher.Umgebung {
            SchluesselSpeicher.Umgebung(bundleID: nil, bundlePfad: (pfad as NSString).deletingLastPathComponent,
                                        argumente: argumente, prozessName: "PlingCockpitDienst",
                                        ausfuehrbarerPfad: pfad, xctestGeladen: xctest)
        }
        let echt = "/Applications/Pling.app/Contents/Helpers/PlingCockpitDienst"
        #expect(SchluesselSpeicher.dienstAuswahl(dienst(echt)) == .system)
        #expect(SchluesselSpeicher.dienstAuswahl(dienst(echt, xctest: true)) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.dienstAuswahl(dienst(echt, argumente: ["--labor"])) == .arbeitsspeicher)
        // The same binary from a build folder, and the lab binary, are not the service.
        #expect(SchluesselSpeicher.dienstAuswahl(dienst("/tmp/.build/debug/PlingCockpitDienst")) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.dienstAuswahl(dienst("/tmp/.build/debug/CockpitMatrixLab")) == .arbeitsspeicher)
        // The app rule does not open the keychain for the service, nor the service rule for the app.
        #expect(SchluesselSpeicher.auswahl(dienst(echt)) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.dienstAuswahl(umgebung("org.example.pling.source")) == .arbeitsspeicher)
    }

    @Test func einTestprozessBekommtImmerArbeitsspeicher() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", xctest: true)) == .arbeitsspeicher)
        // The running suite is a test process too.
        #expect(SchluesselSpeicher.auswahl == .arbeitsspeicher)
        #expect(!SchluesselSpeicher.istEcht)
    }

    @Test func einLaborbundleBekommtArbeitsspeicher() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.glitchlab")) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.glitchlab.ios")) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.perfios")) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.glitchlab.ios.uitests")) == .arbeitsspeicher)
    }

    @Test func ohneBundleOderMitUnbekannterIDGiltArbeitsspeicher() {
        #expect(SchluesselSpeicher.auswahl(umgebung(nil)) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("com.example.app")) == .arbeitsspeicher)
        // A copied bundle with a similar name is not the app.
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source.kopie")) == .arbeitsspeicher)
    }

    @Test func einLaborStartargumentSchlaegtDieBundleID() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", argumente: ["--szene", "chatverlauf"])) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", argumente: ["--assistent-labor", "eins"])) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", argumente: ["--labor"])) == .arbeitsspeicher)
    }

    @Test func laborumgebungUndGesetzterGrundVerschaerfenDieRegel() {
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", env: true)) == .arbeitsspeicher)
        #expect(SchluesselSpeicher.auswahl(umgebung("org.example.pling.source", grund: "GlitchLab")) == .arbeitsspeicher)
    }

    @Test func derTestprozessBekommtEinenEigenenSpeicher() throws {
        let speicher = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.test")
        #expect(speicher is MemorySecretStorage)
        try speicher.write(Data("erfunden".utf8), account: "probe")
        #expect(speicher.read("probe") == Data("erfunden".utf8))
    }
}
