import Foundation
import Testing

/// A-43 (P9): no message text reaches the system's Siri stores. A source test, because the donation store, the
/// vocabulary and Spotlight cannot be read back: every `INSendMessageIntent` the app or its extension builds outside
/// `#if DEBUG` passes `content: nil`, every donation sits in a file that builds only such intents, and the vocabulary
/// is fed only from `SiriVokabularRegel` (chat names). Nothing indexes Spotlight yet; a new index must come through
/// here too.
@Suite struct SiriDatenschutzQuelltest {
    private static let wurzel = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // MNIntentsTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // MessingNoKit
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repository
    private static let ordner = ["App", "iOS/Sources", "NotificationService", "ShareExtension", "MCPHelper",
                                 "Packages/MessingNoKit/Sources"]

    struct Quelle { let pfad: String; let text: String }

    private static func quellen() throws -> [Quelle] {
        var ergebnis: [Quelle] = []
        for ordner in ordner {
            let basis = wurzel.appendingPathComponent(ordner)
            guard let liste = FileManager.default.enumerator(at: basis, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in liste where url.pathExtension == "swift" {
                let pfad = url.path.replacingOccurrences(of: wurzel.path + "/", with: "")
                guard !pfad.contains("/Tests/"), !pfad.contains("/Lab/") else { continue }
                ergebnis.append(Quelle(pfad: pfad, text: try String(contentsOf: url, encoding: .utf8)))
            }
        }
        return ergebnis
    }

    /// The code outside `#if DEBUG … #endif` (nested conditions counted, `#else` of a DEBUG block kept).
    static func ohneDebug(_ text: String) -> String {
        var stapel: [Bool] = [] // true = this level is DEBUG-only
        var behalten: [Substring] = []
        for zeile in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let kopf = zeile.trimmingCharacters(in: .whitespaces)
            if kopf.hasPrefix("#if") { stapel.append(kopf == "#if DEBUG"); continue }
            // The `#else` branch of `#if DEBUG` is release code; of any other condition it is kept as well.
            if kopf.hasPrefix("#else") || kopf.hasPrefix("#elseif") {
                if !stapel.isEmpty { stapel[stapel.count - 1] = kopf == "#elseif DEBUG" }
                continue
            }
            if kopf.hasPrefix("#endif") { _ = stapel.popLast(); continue }
            if !stapel.contains(true) { behalten.append(zeile) }
        }
        return behalten.joined(separator: "\n")
    }

    /// The argument list of each call `name(` …`)` with balanced parentheses.
    static func aufrufe(_ name: String, in text: String) -> [String] {
        var ergebnis: [String] = []
        var rest = text[...]
        while let treffer = rest.range(of: name + "(") {
            var tiefe = 1
            var ende = treffer.upperBound
            while ende < rest.endIndex, tiefe > 0 {
                if rest[ende] == "(" { tiefe += 1 } else if rest[ende] == ")" { tiefe -= 1 }
                ende = rest.index(after: ende)
            }
            ergebnis.append(String(rest[treffer.upperBound..<ende]))
            rest = rest[ende...]
        }
        return ergebnis
    }

    @Test func jedeNachrichtenabsichtOhneInhalt() throws {
        var gefunden = 0
        for quelle in try Self.quellen() {
            for aufruf in Self.aufrufe("INSendMessageIntent", in: Self.ohneDebug(quelle.text)) {
                gefunden += 1
                #expect(aufruf.contains("content: nil"), "\(quelle.pfad): INSendMessageIntent mit Inhalt")
            }
        }
        #expect(gefunden >= 2, "die Spende der NSE und die ausgehende Spende wurden nicht gefunden")
    }

    /// A-38: message text goes to Siri only as the answer to "read my messages" (`INSearchForMessagesIntent`), which
    /// Siri speaks on the device; every other `INMessage` (e.g. the sent message of A-35) carries no content.
    @Test func nachrichtentextNurImVorlesen() throws {
        let vorlesen = "iOS/Sources/Siri/SiriNachrichtenHandler.swift"
        var vorgelesen = 0
        for quelle in try Self.quellen() {
            for aufruf in Self.aufrufe("INMessage", in: Self.ohneDebug(quelle.text)) {
                if aufruf.contains("content: nil") { continue }
                vorgelesen += 1
                #expect(quelle.pfad == vorlesen && aufruf.contains("content: nachricht.text"),
                        "\(quelle.pfad): INMessage mit Inhalt außerhalb des Vorlesens")
            }
        }
        #expect(vorgelesen == 1, "genau eine Stelle gibt Nachrichtentext an Siri: die Vorlese-Antwort")
    }

    @Test func spendenNurAusBekanntenStellen() throws {
        let erlaubt: Set = ["NotificationService/Kommunikationsmitteilung.swift", "iOS/Sources/Siri/SiriSpende.swift"]
        for quelle in try Self.quellen() where Self.ohneDebug(quelle.text).contains(".donate(") {
            #expect(erlaubt.contains(quelle.pfad), "\(quelle.pfad) spendet an Siri; neue Spenden gehören geprüft hierher")
        }
    }

    @Test func vokabularNurAusChatnamen() throws {
        for quelle in try Self.quellen() {
            for aufruf in Self.aufrufe("setVocabularyStrings", in: quelle.text) + Self.aufrufe("setVocabulary", in: quelle.text) {
                #expect(quelle.pfad == "iOS/Sources/Siri/SiriSpende.swift", "\(quelle.pfad) setzt Siri-Vokabular")
                #expect(aufruf.contains("namen.kontakte") || aufruf.contains("namen.gruppen"),
                        "\(quelle.pfad): Vokabular nicht aus SiriVokabularRegel")
            }
            #expect(!quelle.text.contains("indexAppEntities") && !quelle.text.contains("CSSearchableItem("),
                    "\(quelle.pfad) füllt Spotlight; Inhalte dort sind nicht vorgesehen (docs/SECURITY.md)")
        }
    }

    /// `INVocabulary` raises without the Siri entitlement (unsigned simulator build): every use, also clearing,
    /// sits behind `SiriBerechtigung.vorhanden` (or in `SiriSpende`, whose entry points check it).
    @Test func vokabularKlasseNurHinterDerBerechtigung() throws {
        for quelle in try Self.quellen() where quelle.pfad != "iOS/Sources/Siri/SiriSpende.swift" {
            let code = Self.ohneDebug(quelle.text)
            for zeile in code.split(separator: "\n") where zeile.contains("INVocabulary") && !zeile.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                #expect(zeile.contains("SiriBerechtigung.vorhanden"), "\(quelle.pfad): INVocabulary ohne Berechtigungsprüfung: \(zeile)")
            }
        }
    }

    /// `INPreferences` raises the same way without the entitlement: opening the settings of an unsigned simulator build
    /// ended the app (8.11.2026). Every call checks `SiriBerechtigung.vorhanden` on its line or in the guard just above.
    @Test func einstellungenKlasseNurHinterDerBerechtigung() throws {
        var gefunden = 0
        for quelle in try Self.quellen() {
            let zeilen = Self.ohneDebug(quelle.text).split(separator: "\n", omittingEmptySubsequences: false)
            for (index, zeile) in zeilen.enumerated() where zeile.contains("INPreferences.")
                && !zeile.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                gefunden += 1
                let davor = zeilen[max(0, index - 5)...index]
                #expect(davor.contains { $0.contains("SiriBerechtigung.vorhanden") },
                        "\(quelle.pfad): INPreferences ohne Berechtigungsprüfung: \(zeile)")
            }
        }
        #expect(gefunden >= 2, "Status und Anfrage nicht gefunden: der Test prüft nichts mehr")
    }

    @Test func debugBloeckeWerdenAusgeblendet() {
        let text = "a\n#if DEBUG\nb\n#else\nc\n#endif\n#if os(iOS)\nd\n#endif\ne"
        #expect(Self.ohneDebug(text) == "a\nc\nd\ne")
        #expect(Self.aufrufe("f", in: "f(x: g(1), y: 2) f(z)") == ["x: g(1), y: 2)", "z)"])
    }
}
