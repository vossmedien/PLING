import Foundation

/// How a newly arriving message builds up in the glitch design: the real text "decrypts" from left to right.
///
/// Plain arithmetic, so Mac, iPhone and the tests agree: 300 ms for a short line, 700 ms at most; a long paragraph
/// never holds the reader longer. Only a really new incoming message uses it, never history, scrolling or own text.
public enum EntschluesselungsTakt {
    public static let mindestdauer: Duration = .milliseconds(300)
    public static let hoechstdauer: Duration = .milliseconds(700)
    /// Milliseconds per character before the cap. A two-letter answer is quick, a sentence readable.
    public static let taktProZeichen = 22

    public static func millisekunden(zeichen: Int) -> Int {
        guard zeichen > 0 else { return 300 }
        return min(700, max(300, zeichen * taktProZeichen))
    }

    public static func dauer(zeichen: Int) -> Duration {
        .milliseconds(millisekunden(zeichen: zeichen))
    }

    /// Revealed characters at `anteil` (0…1). The end is always the whole text, never one character short.
    public static func sichtbar(zeichen: Int, anteil: Double) -> Int {
        guard zeichen > 0 else { return 0 }
        guard anteil < 1 else { return zeichen }
        return min(zeichen, max(0, Int((Double(zeichen) * max(0, anteil)).rounded(.down))))
    }

    /// Whether the build-up runs at all: only for a new incoming message, and never against a calm request.
    public static func aktiv(neu: Bool, eigen: Bool, reduziert: Bool, ruhig: Bool) -> Bool {
        neu && !eigen && !reduziert && !ruhig
    }
}
