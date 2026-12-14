import Foundation
import Testing
@testable import MNTestSupport

/// The guard keeps a test away from the cache of the machine running it. It compares against the real home from the
/// password database, so an isolated `HOME` cannot make a real cache path look harmless.
@Suite struct TestcacheTests {
    /// The exact path the product would use for the real account: `<home>/Library/Caches/MessingNo/medien-cache`.
    private var echterStandardcache: URL {
        Testcache.echtesHeim()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("MessingNo", isDirectory: true)
            .appendingPathComponent("medien-cache", isDirectory: true)
    }

    @Test func derGuardWeistDenStandardcacheImEchtenBenutzerordnerAb() {
        #expect(throws: Testcache.Fehler.self) { try Testcache.pruefe(echterStandardcache) }
    }

    /// The guard also refuses a folder that only *looks* different because of a `..` or a symlink alias.
    @Test func derGuardLoestPfadAliaseVorDemVergleichAuf() {
        let alias = Testcache.echtesHeim()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("..", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("MessingNo", isDirectory: true)
            .appendingPathComponent("medien-cache", isDirectory: true)
        #expect(throws: Testcache.Fehler.self) { try Testcache.pruefe(alias) }
    }

    @Test func derGuardNimmtEinenTemporaerenOrdnerAn() throws {
        let ordner = Testcache.ordner("guard")
        #expect(FileManager.default.fileExists(atPath: ordner.path))
        #expect(throws: Never.self) { try Testcache.pruefe(ordner) }
        #expect(Testcache.offeneOrdner.contains(ordner))
    }

    /// The guard test of this process: the standard cache may never resolve into the real home. With an isolated
    /// `CFFIXED_USER_HOME` the standard path lies elsewhere and the guard accepts it.
    @Test func derStandardpfadDiesesProzessesWirdGenauDannAbgewiesenWennErImEchtenHeimLiegt() throws {
        let standard = Testcache.standardPfad()
        let heim = Testcache.echtesHeim().standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let ziel = standard.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let imEchtenHeim = ziel.path == heim.path || ziel.path.hasPrefix(heim.path + "/")
        if imEchtenHeim {
            #expect(throws: Testcache.Fehler.self) { try Testcache.pruefe(standard) }
        } else {
            #expect(throws: Never.self) { try Testcache.pruefe(standard) }
        }
    }

    @Test func zweiAufrufeBekommenGetrennteOrdner() {
        let erster = Testcache.ordner("getrennt")
        let zweiter = Testcache.ordner("getrennt")
        #expect(erster != zweiter)
        #expect(erster.deletingLastPathComponent() == zweiter.deletingLastPathComponent())
    }
}
