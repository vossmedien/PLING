import Foundation

/// Entscheidet an einer Stelle, ob ein Prozess den System-Schlüsselbund des Nutzers verwenden darf.
///
/// Echt ist nur die signierte App (Mac, iPhone) und ihre Notification-Extension. Alles andere — GlitchLab, die
/// Labore, Unit- und UI-Tests, Mess- und Hilfsprogramme — bekommt einen Speicher im Arbeitsspeicher. Die Regel ist
/// absichtlich streng: Was nicht eindeutig als echte App erkannt wird, gilt als Labor. Ein Labor, das trotzdem den
/// System-Schlüsselbund anfordert, bricht mit einer klaren Meldung ab, statt einen Systemdialog auszulösen.
///
/// Erkannt wird das am Bundle (Ziel) und zusätzlich zur Laufzeit an XCTest im Prozess oder einem Labor-Startargument.
/// Umgebungsvariablen können die Laborerkennung nur verschärfen, nie abschalten.
public enum SchluesselSpeicher {
    /// Die echten App-Bundles. Gleiche Liste wie `Scripts/check-keychain-zugriff.sh`.
    public static let appBundleIDs: Set<String> = [
        "org.example.pling",          // Mac-App
        "org.example.pling.ios",      // iPhone-App
        "org.example.pling.ios.nse",  // Notification-Extension der iPhone-App
    ]

    /// Die Startargumente, mit denen ein Labor- oder Messprozess erkennbar ist (auch ohne eigenes Bundle).
    public static let laborArgumente: Set<String> = [
        "--szene", "--assistent-labor", "--transkript", "--pcc-modell",
        "--messen", "--bild", "--bildschirm", "--saat", "--seite", "--reise", "--labor",
    ]

    public enum Auswahl: Sendable, Equatable {
        case system
        case arbeitsspeicher
    }

    /// Die Tatsachen, aus denen die Wahl folgt. Als Wert, damit die Entscheidung ohne echtes Bundle prüfbar ist.
    public struct Umgebung: Sendable, Equatable {
        public var bundleID: String?
        public var bundlePfad: String?
        public var argumente: [String]
        public var prozessName: String
        public var ausfuehrbarerPfad: String
        public var xctestGeladen: Bool
        public var laborUmgebung: Bool
        public var laborGrund: String?

        public init(bundleID: String?, bundlePfad: String? = nil, argumente: [String] = [],
                    prozessName: String = "", ausfuehrbarerPfad: String = "",
                    xctestGeladen: Bool = false, laborUmgebung: Bool = false, laborGrund: String? = nil) {
            self.bundleID = bundleID
            self.bundlePfad = bundlePfad
            self.argumente = argumente
            self.prozessName = prozessName
            self.ausfuehrbarerPfad = ausfuehrbarerPfad
            self.xctestGeladen = xctestGeladen
            self.laborUmgebung = laborUmgebung
            self.laborGrund = laborGrund
        }

        public static var aktuell: Umgebung {
            let prozess = ProcessInfo.processInfo
            let bundle = Bundle.main
            let xctest = NSClassFromString("XCTestCase") != nil
                || prozess.environment["XCTestConfigurationFilePath"] != nil
                || prozess.environment["XCTestBundlePath"] != nil
                || Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
                || prozess.processName.contains("xctest")
                || prozess.processName.contains("swiftpm-testing-helper")
                || prozess.arguments.first?.contains(".xctest") == true
            let laborUmgebung = prozess.environment.keys.contains { $0.hasPrefix("MN_LABOR") }
            return Umgebung(bundleID: bundle.bundleIdentifier,
                            bundlePfad: bundle.bundleURL.path,
                            argumente: prozess.arguments,
                            prozessName: prozess.processName,
                            ausfuehrbarerPfad: bundle.executablePath ?? prozess.arguments.first ?? "",
                            xctestGeladen: xctest,
                            laborUmgebung: laborUmgebung,
                            laborGrund: SchluesselSpeicher.laborGrund)
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var gesetzterLaborGrund: String?

    /// Ein Labor- oder Messprogramm setzt das in seinem Einstieg, bevor es Modelle baut. Zusätzlich zur Erkennung
    /// über Bundle-ID und Startargumente, damit ein umbenanntes Labor nicht versehentlich echt wird.
    public static func setzeLaborGrund(_ grund: String) {
        lock.withLock { gesetzterLaborGrund = grund }
    }

    public static var laborGrund: String? { lock.withLock { gesetzterLaborGrund } }

    /// Die Wahl. Im Zweifel Arbeitsspeicher; `system` nur für die Bundles aus `appBundleIDs`.
    public static func auswahl(_ umgebung: Umgebung) -> Auswahl {
        if umgebung.xctestGeladen || umgebung.laborUmgebung || umgebung.laborGrund != nil { return .arbeitsspeicher }
        if umgebung.argumente.contains(where: { laborArgumente.contains($0) }) { return .arbeitsspeicher }
        guard let id = umgebung.bundleID, appBundleIDs.contains(id) else { return .arbeitsspeicher }
        // Ein Laborbundle mit App-Endung bleibt trotzdem sicher: nur die exakten IDs oben sind echt.
        guard let pfad = umgebung.bundlePfad, ["app", "appex"].contains((pfad as NSString).pathExtension) else {
            return .arbeitsspeicher
        }
        return .system
    }

    public static var auswahl: Auswahl { auswahl(.aktuell) }
    public static var istEcht: Bool { auswahl(.aktuell) == .system }

    /// Der Cockpit-Dienst ist kein eigenes Bundle, sondern ein Helfer der Mac-App (LaunchAgent). Echt ist er nur als
    /// genau dieses Programm in einem `.app`-Bundle; derselbe Code im Labor, im Test oder als lose Datei bekommt den
    /// Arbeitsspeicher. Gleiche Verschärfungen wie bei der App.
    public static let dienstProgramm = "Contents/Helpers/PlingCockpitDienst"

    public static func dienstAuswahl(_ umgebung: Umgebung) -> Auswahl {
        if umgebung.xctestGeladen || umgebung.laborUmgebung || umgebung.laborGrund != nil { return .arbeitsspeicher }
        if umgebung.argumente.contains(where: { laborArgumente.contains($0) }) { return .arbeitsspeicher }
        return umgebung.ausfuehrbarerPfad.hasSuffix(".app/" + dienstProgramm) ? .system : .arbeitsspeicher
    }

    /// Bricht einen Labor- oder Testprozess ab, der den System-Schlüsselbund anfordert. Die Ausgabe nennt die
    /// Reparatur; sie enthält keine Geheimnisse.
    public static func verlangeSystemSchluesselbund(_ ort: String) {
        let umgebung = Umgebung.aktuell
        guard auswahl(umgebung) == .system || dienstAuswahl(umgebung) == .system else {
            let grund = laborGrund ?? "Labor-, Test- oder Skriptprozess"
            let text = "Pling: \(ort) darf den System-Schlüsselbund nicht verwenden (\(grund)). "
                + "Bitte SchluesselSpeicher.sitzung(), SchluesselSpeicher.erweiterung() oder "
                + "SchluesselSpeicher.geheimerSpeicher() bzw. die übergebene Laborablage verwenden.\n"
            FileHandle.standardError.write(Data(text.utf8))
            exit(78) // EX_CONFIG: die Anwendung ist falsch eingerichtet, kein Absturz der echten App.
        }
    }

    /// Ob die Reparatur-Tokens den Data-Protection-Schlüsselbund nutzen. Auf dem Mac fehlt der App das
    /// Provisioning-Profil; dort antwortet er mit errSecMissingEntitlement, deshalb nutzt macOS dieselbe
    /// dateibasierte Schlüsselbund-Art wie die übrigen App-Geheimnisse. iOS ist davon unberührt.
    public static let reparaturTokenDataProtection = false

    /// Die Ablage für Geheimnisse, die nicht die Matrix-Sitzung sind (MCP-Grants, Assistent, Journal). Die echte App
    /// bekommt den Schlüsselbund, jeder Labor- und Testprozess einen eigenen Speicher im Arbeitsspeicher.
    public static func geheimerSpeicher(service: String = "org.example.pling.mcp",
                                        dataProtectionKeychain: Bool = false) -> any SecretStorage {
        if auswahl(.aktuell) == .system {
            return KeychainSecretStorage(service: service, dataProtectionKeychain: dataProtectionKeychain)
        }
        // Lab only: a named file in the lab home lets a deliberate restart read what the previous start sealed.
        // The real app never gets here (the keychain branch above), and the file holds invented data only. The whole
        // branch is Debug-only because the shared file store below is; a Release build keeps the memory store, so the
        // delivery archive compiles (review F1).
        #if DEBUG
        if let wert = ProcessInfo.processInfo.environment["MN_LAB_SECRETS"], !wert.isEmpty,
           Self.laborSchalterErlaubt(.aktuell) {
            let pfad = wert.contains("/") ? wert : Self.laborSchluesseldatei
            return Self.geteilteDateiablage(pfad)
        }
        #endif
        return MemorySecretStorage()
    }

    #if DEBUG
    private static let dateiablageLock = NSLock()
    nonisolated(unsafe) private static var dateiablagen: [String: DateiSecretStorage] = [:]

    /// One file-backed store per path. Two instances would each keep their own snapshot and overwrite each other's
    /// keys on the next write (review P2); the lab needs exactly one process-wide store per file.
    private static func geteilteDateiablage(_ pfad: String) -> DateiSecretStorage {
        dateiablageLock.withLock {
            if let vorhanden = dateiablagen[pfad] { return vorhanden }
            let neu = DateiSecretStorage(pfad: pfad)
            dateiablagen[pfad] = neu
            return neu
        }
    }
    #endif

    /// Whether `MN_LAB_SECRETS` may pick the file-backed store (H3). The switch alone is not enough: the process has
    /// to be a deliberate lab run, so an ordinary `swift test` with the real home never gets the file. Only a Debug
    /// build reaches this at all.
    public static func laborSchalterErlaubt(_ umgebung: Umgebung) -> Bool {
        #if DEBUG
        istLaborprozess(umgebung)
        #else
        false
        #endif
    }

    /// A deliberate lab run: a lab argument (`--szene`, `--bild`, …), a reason its entry point set, or one of the lab
    /// scene switches. `MN_LAB_SECRETS` alone does not count.
    private static func istLaborprozess(_ umgebung: Umgebung) -> Bool {
        if umgebung.laborUmgebung || umgebung.laborGrund != nil { return true }
        if umgebung.argumente.contains(where: laborArgumente.contains) { return true }
        let env = ProcessInfo.processInfo.environment
        return env["MN_SZENE"] != nil || env["MN_RUHIG"] != nil
    }

    /// `MN_LAB_SECRETS=1`: where the lab keeps its invented secrets so a second start reads the same ones. Inside the
    /// app's own container/folder, never the user's keychain.
    public static var laborSchluesseldatei: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MessingNo/assistant/lab-secrets.json").path
    }

    /// Die Ablage des Cockpit-Dienstes (Sitzung, Store-Passphrase, Wiederherstellung, Steuertoken).
    public static func dienstSpeicher(service: String) -> any SecretStorage {
        dienstAuswahl(.aktuell) == .system ? KeychainSecretStorage(service: service) : MemorySecretStorage()
    }

    /// N17: the Bedrock key may travel through iCloud Keychain. In a lab or test this is memory again; the system
    /// keychain is never opened outside the real app bundles. The synchronizable type is built only here, so the
    /// keychain-access check has one allowed construction site.
    public static func synchronisierbarerGeheimerSpeicher(
        service: String = "org.example.pling.assistant",
        accessGroup: String? = nil
    ) -> any SecretStorage {
        auswahl(.aktuell) == .system
            ? SynchronizableKeychainSecretStorage(service: service, accessGroup: accessGroup)
            : MemorySecretStorage()
    }
}
