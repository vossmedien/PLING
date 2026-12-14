import XCTest
import MNTestSupport

nonisolated final class RailKlappSpeicherTests: XCTestCase {
    private func frischeAblage() -> UserDefaults {
        let (suite, ablage) = Testsuite.anlegen("railklapp")
        addTeardownBlock { Testsuite.entferne(suite) }
        return ablage
    }

    @MainActor func testZustandUeberlebtEinNeuesExemplar() {
        let ablage = frischeAblage()
        let ordner: Set<UUID> = [UUID(), UUID()]
        RailKlappSpeicher(ablage: ablage).sichern(ordner)
        XCTAssertEqual(RailKlappSpeicher(ablage: ablage).laden(), ordner)
    }

    @MainActor func testOhneEintragIstNichtsZugeklappt() {
        XCTAssertEqual(RailKlappSpeicher(ablage: frischeAblage()).laden(), [])
    }

    @MainActor func testDefekteEintraegeFallenWeg() {
        let ablage = frischeAblage()
        let id = UUID()
        ablage.set(["kein-uuid", id.uuidString], forKey: RailKlappSpeicher.schluessel)
        XCTAssertEqual(RailKlappSpeicher(ablage: ablage).laden(), [id])
    }

    func testGlypheAufDienstfarbeErreichtDasMinimum() {
        let farben: [UInt32] = [0x006567, 0x07C160, 0x0A66C2, 0x0A7CFF, 0x10A37F, 0x1DBF73, 0x1E325C, 0x25D366, 0x2AABEE,
                                0x3A76F0, 0x5865F2, 0x5B5FC7, 0x5D5CDE, 0x6B7280, 0x86B817, 0x8E4FB8, 0xE1306C]
        for farbe in farben {
            let glyphe: UInt32 = GlitchKontrast.weissAufDienstfarbe(farbe) ? 0xFFFFFF : 0x000000
            XCTAssertGreaterThanOrEqual(GlitchKontrast.verhaeltnis(glyphe, farbe), GlitchKontrast.minimum, String(farbe, radix: 16))
        }
    }
}
