import Foundation

/// What Return in the composer means. The iPhone asks this from `onKeyPress`, the Mac from its window monitor,
/// because the vertical field would otherwise just insert a newline. One rule for both, so they cannot drift apart.
public enum ComposerReturn {
    public enum Aktion: Sendable, Equatable {
        /// The composer sends the message.
        case senden
        /// An open `:name` list takes the highlighted suggestion instead.
        case vorschlagUebernehmen
        /// Shift+Return: the composer inserts a line break at the caret.
        case zeilenumbruch
        /// The field keeps the key: a running input-method composition, or no focus.
        case durchlassen
    }

    public static func entscheide(shift: Bool, feldFokussiert: Bool, vorschlaegeOffen: Bool,
                                  kannSenden: Bool, imMarkiertenText: Bool) -> Aktion {
        // A marked composition belongs to the input method until it commits.
        if imMarkiertenText { return .durchlassen }
        guard feldFokussiert else { return .durchlassen }
        // Shift is the line break, even with an open suggestion list. The vertical field ignores that key on its
        // own on the Mac, so the composer has to insert the break itself.
        if shift { return .zeilenumbruch }
        if vorschlaegeOffen { return .vorschlagUebernehmen }
        return kannSenden ? .senden : .durchlassen
    }

    /// A Return that the text field itself reports as its submit action. Such a report carries no modifiers, so it
    /// can never mean a line break; it takes an open suggestion or sends. It arrives only after the field committed
    /// a pending composition, so the submit itself is never part of one.
    public static func entscheideEingabe(feldFokussiert: Bool, vorschlaegeOffen: Bool,
                                         kannSenden: Bool) -> Aktion {
        entscheide(shift: false, feldFokussiert: feldFokussiert, vorschlaegeOffen: vorschlaegeOffen,
                   kannSenden: kannSenden, imMarkiertenText: false)
    }

    /// The iPhone's vertical composer field turns the software keyboard's Return into a newline in the text instead
    /// of a submit. This recognises exactly that one inserted break, so the composer can ask `entscheide` with it.
    /// A pasted block of lines changes more than one character and stays text.
    ///
    /// The break is found where the two texts first differ, not by its own value: text that already holds a break
    /// (Shift+Return, a pasted line, a draft) must still send on the next Return, and `firstIndex(of: "\n")` would
    /// pick that older break and reject the real one.
    public static func eingefuegterUmbruch(alt: String, neu: String) -> Bool {
        guard neu.count == alt.count + 1 else { return false }
        var a = alt.startIndex, n = neu.startIndex
        while a < alt.endIndex, n < neu.endIndex, alt[a] == neu[n] {
            a = alt.index(after: a)
            n = neu.index(after: n)
        }
        // The one added character has to be the break, and everything after it has to match the old text again.
        guard n < neu.endIndex, neu[n] == "\n" else { return false }
        return alt[a...] == neu[neu.index(after: n)...]
    }
}

/// The live state behind a Return monitor that is installed once per window. It reads focus and the send action at
/// the key press, never a copy from the first body: otherwise a monitor installed before the field had focus keeps
/// letting Return through, and a later chat change keeps the first send action.
public final class ComposerTasten {
    public var feldFokussiert: Bool
    public var beimSenden: (() -> Void)?

    public init(feldFokussiert: Bool = true, beimSenden: (() -> Void)? = nil) {
        self.feldFokussiert = feldFokussiert
        self.beimSenden = beimSenden
    }

    /// The decision for one Return press with the values that hold right now.
    public func returnAktion(shift: Bool, vorschlaegeOffen: Bool, imMarkiertenText: Bool) -> ComposerReturn.Aktion {
        ComposerReturn.entscheide(shift: shift, feldFokussiert: feldFokussiert, vorschlaegeOffen: vorschlaegeOffen,
                                  kannSenden: beimSenden != nil, imMarkiertenText: imMarkiertenText)
    }

    /// Sends if the current state allows it and reports whether Return was taken. The monitor swallows the key
    /// exactly when this returns `true`.
    @discardableResult
    public func returnTaste(shift: Bool, vorschlaegeOffen: Bool, imMarkiertenText: Bool) -> Bool {
        switch returnAktion(shift: shift, vorschlaegeOffen: vorschlaegeOffen, imMarkiertenText: imMarkiertenText) {
        case .senden:
            beimSenden?()
            return true
        case .vorschlagUebernehmen, .zeilenumbruch, .durchlassen:
            return false
        }
    }
}

/// The Markdown a composer shortcut inserts around the selection: bold, italic, strikethrough and inline code.
/// The Markdown conversion on send (`messageEventContentFromMarkdown`) turns exactly these markers into the HTML
/// `formatted_body`, so the shortcuts and hand-typed Markdown take the same path.
public enum ComposerFormat {
    public enum Art: String, CaseIterable, Sendable {
        case fett
        case kursiv
        case durchgestrichen
        case code

        /// The messenger markers the user also types by hand: WhatsApp, Slack and Telegram use `*fett*`,
        /// `_kursiv_`, `~durch~` and backticks. `ComposerMarkdown` turns exactly these into `formatted_body`.
        public var marke: String {
            switch self {
            case .fett: "*"
            case .kursiv: "_"
            case .durchgestrichen: "~"
            case .code: "`"
            }
        }
    }

    /// Wraps the selection in the markers; pressing the same shortcut again removes them. With an empty selection
    /// the text gets an empty pair and the caret sits between the markers, ready for typing.
    /// The ranges are UTF-16 offsets, exactly what the Mac's field editor reports.
    public static func anwenden(_ art: Art, auf text: String, auswahl: NSRange) -> (text: String, auswahl: NSRange) {
        let marke = art.marke
        let laenge = marke.utf16.count
        let zeichen = text as NSString
        let start = min(max(0, auswahl.location), zeichen.length)
        let ende = min(max(start, auswahl.location + auswahl.length), zeichen.length)
        let bereich = NSRange(location: start, length: ende - start)

        // The whole marked span is selected: strip the markers and keep the inner text selected.
        if bereich.length >= 2 * laenge,
           zeichen.substring(with: NSRange(location: bereich.location, length: laenge)) == marke,
           zeichen.substring(with: NSRange(location: bereich.upperBound - laenge, length: laenge)) == marke {
            let innen = NSRange(location: bereich.location + laenge, length: bereich.length - 2 * laenge)
            let ohne = zeichen.replacingCharacters(in: bereich, with: zeichen.substring(with: innen))
            return (ohne, NSRange(location: bereich.location, length: innen.length))
        }

        // The selection sits inside the markers: remove them, the inner text stays selected.
        if bereich.location >= laenge, zeichen.length - bereich.upperBound >= laenge,
           zeichen.substring(with: NSRange(location: bereich.location - laenge, length: laenge)) == marke,
           zeichen.substring(with: NSRange(location: bereich.upperBound, length: laenge)) == marke {
            let ohne = NSMutableString(string: text)
            ohne.replaceCharacters(in: NSRange(location: bereich.upperBound, length: laenge), with: "")
            ohne.replaceCharacters(in: NSRange(location: bereich.location - laenge, length: laenge), with: "")
            return (ohne as String, NSRange(location: bereich.location - laenge, length: bereich.length))
        }

        // Empty markers directly around the caret: the second press removes them again.
        if bereich.length == 0, bereich.location >= laenge, zeichen.length - bereich.location >= laenge,
           zeichen.substring(with: NSRange(location: bereich.location - laenge, length: laenge)) == marke,
           zeichen.substring(with: NSRange(location: bereich.location, length: laenge)) == marke {
            let ohne = NSMutableString(string: text)
            ohne.replaceCharacters(in: NSRange(location: bereich.location, length: laenge), with: "")
            ohne.replaceCharacters(in: NSRange(location: bereich.location - laenge, length: laenge), with: "")
            return (ohne as String, NSRange(location: bereich.location - laenge, length: 0))
        }

        // Everything else: wrap, and keep the text selected so the formatting is visible.
        let innen = zeichen.substring(with: bereich)
        let neu = marke + innen + marke
        let ersetzt = zeichen.replacingCharacters(in: bereich, with: neu)
        return (ersetzt, NSRange(location: bereich.location + laenge, length: bereich.length))
    }
}

/// The messenger-style formatting the composer understands: what the user types (or a shortcut wraps) becomes
/// `body` plus `formatted_body` (`org.matrix.custom.html`). WhatsApp, Slack and Telegram all use the same markers,
/// which the bridges turn back into their own service format.
///
/// Typed markers: `*fett*` (also `**fett**`), `_kursiv_`, `~durch~` (also `~~durch~~`), `` `code` ``, a fenced
/// ```` ``` ```` block, `> Zitat` and `- `/`1. ` lists. URLs, `snake_case` and `2 * 3 * 4` stay plain text.
public enum ComposerMarkdown {
    public struct Ergebnis: Equatable, Sendable {
        /// The text as typed, the fallback for clients without HTML.
        public let body: String
        /// The HTML that goes out as `formatted_body`.
        public let html: String

        public init(body: String, html: String) {
            self.body = body
            self.html = html
        }
    }

    /// nil as long as the text carries no formatting at all, so a plain message keeps the ordinary send path.
    public static func formatiere(_ text: String) -> Ergebnis? {
        let (html, formatiert) = uebersetze(text)
        guard formatiert else { return nil }
        return Ergebnis(body: text, html: html)
    }

    // MARK: - Blöcke

    private static func uebersetze(_ text: String) -> (String, Bool) {
        let zeilen = text.components(separatedBy: "\n")
        var html: [String] = []
        var formatiert = false
        var absatz: [String] = []
        var index = 0

        func absatzSchliessen() {
            guard !absatz.isEmpty else { return }
            html.append("<p>" + absatz.joined(separator: "<br>") + "</p>")
            absatz = []
        }

        func zeileUebersetzen(_ zeile: String) -> String {
            let (inhalt, hatte) = inline(zeile)
            formatiert = formatiert || hatte
            return inhalt
        }

        while index < zeilen.count {
            let zeile = zeilen[index]
            let ruhig = zeile.trimmingCharacters(in: .whitespaces)

            if ruhig.hasPrefix("```") {
                absatzSchliessen()
                formatiert = true
                var inhalt: [String] = []
                index += 1
                while index < zeilen.count,
                      !zeilen[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    inhalt.append(zeilen[index])
                    index += 1
                }
                if index < zeilen.count { index += 1 } // schließender Zaun
                html.append("<pre><code>" + escape(inhalt.joined(separator: "\n")) + "</code></pre>")
                continue
            }

            if ruhig.hasPrefix(">") {
                absatzSchliessen()
                formatiert = true
                var inhalt: [String] = []
                while index < zeilen.count {
                    let zitat = zeilen[index].trimmingCharacters(in: .whitespaces)
                    guard zitat.hasPrefix(">") else { break }
                    let rest = String(zitat.dropFirst()).trimmingCharacters(in: .whitespaces)
                    inhalt.append(zeileUebersetzen(rest))
                    index += 1
                }
                html.append("<blockquote>" + inhalt.joined(separator: "<br>") + "</blockquote>")
                continue
            }

            if listenArt(ruhig) != nil {
                absatzSchliessen()
                formatiert = true
                let art = listenArt(ruhig)!
                var eintraege: [String] = []
                while index < zeilen.count {
                    let z = zeilen[index].trimmingCharacters(in: .whitespaces)
                    guard listenArt(z) == art else { break }
                    let rest = String(z.dropFirst(art == .nummeriert ? nummerLaenge(z) : 2))
                    eintraege.append("<li>" + zeileUebersetzen(rest) + "</li>")
                    index += 1
                }
                let tag = art == .nummeriert ? "ol" : "ul"
                html.append("<\(tag)>" + eintraege.joined() + "</\(tag)>")
                continue
            }

            if ruhig.isEmpty {
                absatzSchliessen()
                index += 1
                continue
            }

            absatz.append(zeileUebersetzen(zeile))
            index += 1
        }
        absatzSchliessen()
        return (html.joined(), formatiert)
    }

    private enum ListenArt { case punkte, nummeriert }

    private static func listenArt(_ zeile: String) -> ListenArt? {
        if zeile.hasPrefix("- ") || zeile.hasPrefix("• ") { return .punkte }
        let teile = zeile.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard let erster = teile.first, erster.count <= 4, erster.hasSuffix("."),
              erster.dropLast().allSatisfy(\.isNumber), teile.count == 2 else { return nil }
        return .nummeriert
    }

    private static func nummerLaenge(_ zeile: String) -> Int {
        (zeile.firstIndex(of: " ").map { zeile.distance(from: zeile.startIndex, to: $0) } ?? 2) + 1
    }

    // MARK: - Zeile

    private static let inlineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(`[^`\\n]+`)|(https?://[^\\s]+)|(\\*\\*(?!\\s)([^*\\n]+?)(?<!\\s)\\*\\*)|(\\*(?!\\s)([^*\\n]+?)(?<!\\s)\\*)|(~~(?!\\s)([^~\\n]+?)(?<!\\s)~~)|(~(?!\\s)([^~\\n]+?)(?<!\\s)~)|(?<![\\p{L}\\p{N}])(_(?!\\s)([^_\\n]+?)(?<!\\s)_)(?![\\p{L}\\p{N}])"
    )

    /// One line: code spans and URLs stay literal; `*`, `_` and `~` become the matching HTML element.
    private static func inline(_ zeile: String) -> (String, Bool) {
        guard let regex = inlineRegex else { return (escape(zeile), false) }
        let ns = zeile as NSString
        var ergebnis = ""
        var formatiert = false
        var position = 0
        for treffer in regex.matches(in: zeile, range: NSRange(location: 0, length: ns.length)) {
            if treffer.range.location > position {
                ergebnis += escape(ns.substring(with: NSRange(location: position, length: treffer.range.location - position)))
            }
            let ganz = ns.substring(with: treffer.range)
            if treffer.range(at: 1).location != NSNotFound {
                let innen = String(ganz.dropFirst().dropLast())
                ergebnis += "<code>" + escape(innen) + "</code>"
                formatiert = true
            } else if treffer.range(at: 2).location != NSNotFound {
                ergebnis += escape(ganz)
            } else if treffer.range(at: 3).location != NSNotFound {
                ergebnis += "<strong>" + escape(ns.substring(with: treffer.range(at: 4))) + "</strong>"
                formatiert = true
            } else if treffer.range(at: 5).location != NSNotFound {
                ergebnis += "<strong>" + escape(ns.substring(with: treffer.range(at: 6))) + "</strong>"
                formatiert = true
            } else if treffer.range(at: 7).location != NSNotFound {
                ergebnis += "<del>" + escape(ns.substring(with: treffer.range(at: 8))) + "</del>"
                formatiert = true
            } else if treffer.range(at: 9).location != NSNotFound {
                ergebnis += "<del>" + escape(ns.substring(with: treffer.range(at: 10))) + "</del>"
                formatiert = true
            } else if treffer.range(at: 11).location != NSNotFound {
                ergebnis += "<em>" + escape(ns.substring(with: treffer.range(at: 12))) + "</em>"
                formatiert = true
            } else {
                ergebnis += escape(ganz)
            }
            position = treffer.range.location + treffer.range.length
        }
        if position < ns.length {
            ergebnis += escape(ns.substring(from: position))
        }
        return (ergebnis, formatiert)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
