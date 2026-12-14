import Foundation
import Testing
@testable import MNTestSupport

/// The helper is the one place that hands out suites; these tests pin the guarantees that keep the preferences
/// folder clean and that keep it away from foreign domains.
@Suite(.serialized)
struct TestsuiteTests {
    private struct Abbruch: Error {}

    /// Path of the fixed superclass name an earlier version could have created. Only its existence is checked.
    private var alteFesteAblage: String {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Preferences/mn-tests-fluechtig.plist").path
    }

    @Test func aSuiteKeepsItsValuesWithoutTouchingTheDisk() throws {
        let (name, defaults) = Testsuite.anlegen("probe")
        defaults.set("wert", forKey: "schluessel")
        #expect(defaults.string(forKey: "schluessel") == "wert")
        #expect(!FileManager.default.fileExists(atPath: try #require(Testsuite.plistURL(name)).path))
        #expect(Testsuite.entferne(name))
        #expect(defaults.string(forKey: "schluessel") == nil)
        #expect(!FileManager.default.fileExists(atPath: try #require(Testsuite.plistURL(name)).path))
    }

    @Test func aSecondInstanceSeesTheValuesOfTheSameSuite() {
        let (name, erste) = Testsuite.anlegen("geteilt")
        erste.set(7, forKey: "zahl")
        let zweite = Testsuite.defaults(name: name)
        #expect(zweite.integer(forKey: "zahl") == 7)
        #expect(Testsuite.entferne(name))
        #expect(zweite.integer(forKey: "zahl") == 0)
    }

    @Test func aThrowingBodyStillDropsItsSuite() throws {
        var entfernt = ""
        #expect(throws: Abbruch.self) {
            try Testsuite.withSuite("wurf") { name, defaults in
                defaults.set(1, forKey: "zahl")
                entfernt = name
                throw Abbruch()
            }
        }
        #expect(!entfernt.isEmpty)
        #expect(!Testsuite.offeneSuiten.contains(entfernt))
        #expect(!FileManager.default.fileExists(atPath: try #require(Testsuite.plistURL(entfernt)).path))
    }

    @Test func theOwnerObjectDropsItsSuiteWhenItGoesAway() {
        var name = ""
        var suite: FluechtigeTestsuite?
        do {
            suite = FluechtigeTestsuite("eigner")
            name = suite!.name
            suite!.defaults.set(2, forKey: "zahl")
            #expect(suite!.defaults.integer(forKey: "zahl") == 2)
        }
        suite = nil
        #expect(!name.isEmpty)
        #expect(!Testsuite.offeneSuiten.contains(name))
        #expect(Testsuite.defaults(name: name).integer(forKey: "zahl") == 0)
        Testsuite.entferne(name)
    }

    @Test func everySuiteGetsItsOwnName() {
        let (erste, _) = Testsuite.anlegen("eindeutig")
        let (zweite, _) = Testsuite.anlegen("eindeutig")
        defer {
            Testsuite.entferne(erste)
            Testsuite.entferne(zweite)
        }
        #expect(erste != zweite)
        #expect(erste.hasPrefix("mn-tests-eindeutig-"))
        #expect(zweite.hasPrefix("mn-tests-eindeutig-"))
    }

    /// Review finding 2: the bundle id, an app group name and a path are refused before anything is removed.
    @Test func foreignNamesAreRefusedAndNeverRemoved() {
        let fremd = [
            "org.example.pling",
            "group.org.example.pling",
            "com.apple.keyboard.preferences",
            "../x",
            "mn-tests-../x-\(UUID().uuidString)",
            "mn-tests-pfad/\(UUID().uuidString)",
        ]
        for name in fremd {
            #expect(!Testsuite.istEigenerName(name))
            #expect(Testsuite.entferne(name) == false)
            #expect(Testsuite.plistURL(name) == nil)
            #expect(!Testsuite.offeneSuiten.contains(name))
        }
    }

    /// A well-formed name is still not enough: only names this process handed out may be removed.
    @Test func aWellFormedNameThatWasNotHandedOutIsNotRemoved() {
        let name = "mn-tests-fremd-\(UUID().uuidString)"
        #expect(Testsuite.istEigenerName(name))
        #expect(!Testsuite.istAusgegeben(name))
        #expect(Testsuite.entferne(name) == false)
        #expect(!Testsuite.offeneSuiten.contains(name))
    }

    /// `name(_:)` issues the name; only then may `defaults(name:)` register it and `entferne` drop it.
    @Test func onlyAnIssuedNameCanBeUsedAndRemoved() {
        let name = Testsuite.name("ausgegeben")
        #expect(Testsuite.istAusgegeben(name))
        #expect(Testsuite.entferne(name) == false)
        let defaults = Testsuite.defaults(name: name)
        defaults.set(1, forKey: "zahl")
        #expect(Testsuite.offeneSuiten.contains(name))
        #expect(Testsuite.entferne(name))
        #expect(Testsuite.defaults(name: name).integer(forKey: "zahl") == 0)
        Testsuite.entferne(name)
    }

    /// Review finding 5: the URL setter is overridden, and the superclass never creates a fixed real domain.
    @Test func aURLIsStoredAsItsStringAndNoFixedDomainAppears() throws {
        let (name, defaults) = Testsuite.anlegen("url")
        defer { Testsuite.entferne(name) }
        let adresse = try #require(URL(string: "https://labor.invalid/pfad?x=1"))
        defaults.set(adresse, forKey: "adresse")
        #expect(defaults.url(forKey: "adresse") == adresse)
        #expect(defaults.string(forKey: "adresse") == adresse.absoluteString)
        #expect(!FileManager.default.fileExists(atPath: try #require(Testsuite.plistURL(name)).path))
        #expect(!FileManager.default.fileExists(atPath: alteFesteAblage))
    }

    /// `setValue`, `addSuite` and `removeSuite` must neither create a domain nor take values of another suite.
    @Test func kvcAndSuiteCallsStayInMemory() throws {
        let (name, defaults) = Testsuite.anlegen("kvc")
        defer { Testsuite.entferne(name) }
        defaults.setValue("wert", forKey: "kvc")
        #expect(defaults.string(forKey: "kvc") == "wert")
        defaults.addSuite(named: "org.example.pling")  // suiten-ok: Der Test prüft addSuite auf einer Wegwerf-Suite.
        defaults.removeSuite(named: "org.example.pling")
        #expect(!FileManager.default.fileExists(atPath: try #require(Testsuite.plistURL(name)).path))
        #expect(!FileManager.default.fileExists(atPath: alteFesteAblage))
    }

    /// Review finding 5: mutable values are copied, as the real defaults do.
    @Test func storedCollectionsAreCopies() {
        let (name, defaults) = Testsuite.anlegen("kopie")
        defer { Testsuite.entferne(name) }
        var liste = ["eins"]
        defaults.set(liste, forKey: "liste")
        liste.append("zwei")
        #expect(defaults.stringArray(forKey: "liste") == ["eins"])
    }

    @Test func registeredValuesDoNotOverwriteAndAreCopied() {
        let (name, defaults) = Testsuite.anlegen("vorgabe")
        defer { Testsuite.entferne(name) }
        var vorgabe = ["a": "eins"]
        defaults.register(defaults: vorgabe)
        vorgabe["a"] = "zwei"
        #expect(defaults.string(forKey: "a") == "eins")
        defaults.set("eigen", forKey: "a")
        #expect(defaults.string(forKey: "a") == "eigen")
    }

    /// The typed getters coerce a stored string, as the real defaults do.
    @Test func typedGettersAcceptStoredStrings() {
        let (name, defaults) = Testsuite.anlegen("typen")
        defer { Testsuite.entferne(name) }
        defaults.register(defaults: ["n": "123", "b": "YES", "k": "1.5"])
        #expect(defaults.integer(forKey: "n") == 123)
        #expect(defaults.bool(forKey: "b"))
        #expect(defaults.double(forKey: "k") == 1.5)
        #expect(defaults.string(forKey: "n") == "123")
    }

    /// A later registration replaces the earlier one, as the real defaults do.
    @Test func aSecondRegistrationReplacesTheFirst() {
        let (name, defaults) = Testsuite.anlegen("nachregistriert")
        defer { Testsuite.entferne(name) }
        defaults.register(defaults: ["a": "first", "b": "bleibt"])
        defaults.register(defaults: ["a": "second"])
        #expect(defaults.string(forKey: "a") == "second")
        #expect(defaults.string(forKey: "b") == "bleibt")
    }
}
