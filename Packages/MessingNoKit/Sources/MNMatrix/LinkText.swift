import Foundation

/// Links in foreign message text. Bridges write a link as Markdown (`[text](url)`) into `body` and, when they know
/// better, as `<a href>` into `formatted_body`. mautrix-meta (`pkg/msgconv/igconv/xma.go`, `wrapXMACaption`) sends a
/// shared reel as `<a href="full link">link without query</a>`; its `body` is the Markdown of that HTML. This is the one
/// place that turns both into what a person reads: the same link once, a different link text as a link on its target.
public enum LinkText {
    public enum Teil: Equatable, Sendable {
        case text(String)
        /// `text` is what the person sees, `url` where it leads.
        case link(text: String, url: URL)
    }

    /// The link to the original post of a shared media item, shown instead of a caption that only repeats it.
    public struct OriginalLink: Equatable, Hashable, Sendable {
        public let url: URL
        public let titel: String
    }

    /// Foreign text above this size is not scanned: a message is at most ~64 KB, and the views and mappers call `teile`
    /// several times per message, on the main thread. Above the limit the Markdown stays as written.
    static let grenze = 8192
    private static let maxAnzeige = 1024
    private static let maxZiel = 2048

    /// The text in pieces: plain stretches and `[text](url)` links with an http(s) target. Anything else that looks
    /// like Markdown stays plain text. One linear scan (no backtracking): each `[` looks ahead a bounded distance.
    ///
    /// A link whose text differs from its target never shows only the text: a text that itself looks like an address
    /// (`sparkasse.de/login`) is no link at all, text and target are both visible; any other text is the link and the
    /// target host stands visible in front of it (`evil.example: hier`). Markdown inside code spans is not specially treated.
    public static func teile(_ text: String) -> [Teil] {
        roh(text).flatMap { teil -> [Teil] in
            if case .link(let anzeige, let url) = teil { return darstellung(anzeige: anzeige, url: url) }
            return [teil]
        }
    }

    /// The scan without the display rule: every `[text](url)` as it was written.
    private static func roh(_ text: String) -> [Teil] {
        let bytes = Array(text.utf8)
        guard bytes.count <= grenze, text.contains("](") else { return [.text(text)] }
        var teile: [Teil] = []
        var textStart = 0
        var i = 0
        func plain(_ von: Int, _ bis: Int) {
            if von < bis { teile.append(.text(String(decoding: bytes[von..<bis], as: UTF8.self))) }
        }
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "["), let (anzeigeEnde, zielEnde) = markdownLink(bytes, i) else { i += 1; continue }
            let anzeige = String(decoding: bytes[(i + 1)..<anzeigeEnde], as: UTF8.self)
            let ziel = String(decoding: bytes[(anzeigeEnde + 2)..<zielEnde], as: UTF8.self)
            guard let url = URL(string: ziel), url.host != nil else { i += 1; continue }
            plain(textStart, i)
            teile.append(.link(text: anzeige, url: url))
            i = zielEnde + 1
            textStart = i
        }
        plain(textStart, bytes.count)
        return teile
    }

    /// `[` at `start`: the end of the text (`]`) and of the target (`)`) when `](http(s)://…)` follows within the
    /// bounds, else nil.
    private static func markdownLink(_ b: [UInt8], _ start: Int) -> (Int, Int)? {
        var j = start + 1
        while j < b.count, j - start <= maxAnzeige, b[j] != UInt8(ascii: "]") {
            if b[j] == UInt8(ascii: "[") || b[j] == 10 { return nil }
            j += 1
        }
        guard j < b.count, j > start + 1, j + 1 < b.count, b[j] == UInt8(ascii: "]"), b[j + 1] == UInt8(ascii: "(") else { return nil }
        let zielStart = j + 2
        guard hatPraefix(b, zielStart, "http://") || hatPraefix(b, zielStart, "https://") else { return nil }
        var k = zielStart
        while k < b.count, k - zielStart <= maxZiel, b[k] != UInt8(ascii: ")") {
            if b[k] <= 32 { return nil }
            k += 1
        }
        guard k < b.count, b[k] == UInt8(ascii: ")") else { return nil }
        return (j, k)
    }

    private static func hatPraefix(_ b: [UInt8], _ ab: Int, _ praefix: String) -> Bool {
        let p = Array(praefix.utf8)
        guard ab + p.count <= b.count else { return false }
        for (n, c) in p.enumerated() where (b[ab + n] | 0x20) != c { return false }
        return true
    }

    /// What the person sees for one `[anzeige](url)`: see `teile`. The text of a foreign link loses its direction and
    /// control characters (`Fremdtext.istSteuerung`: a U+202E would mirror what follows) and sits in a bidi isolate. The
    /// target host comes first, so a long text can never push it out of sight, and a host
    /// faked inside the text (`Login (bank.de)`) always stands behind the real one.
    private static func darstellung(anzeige: String, url: URL) -> [Teil] {
        if gleich(anzeige, url.absoluteString) { return [.link(text: anzeige, url: url)] }
        let sauber = String(anzeige.unicodeScalars.filter { !Fremdtext.istSteuerung($0) })
        let isoliert = "\u{2068}\(sauber)\u{2069}"
        if schluessel(sauber) != nil { return [.text("\(isoliert) (\(url.absoluteString))")] }
        // A long host is cut from the left: the registrable domain and the TLD at its end are what matters. The host
        // sits in a left-to-right isolate, so a U+202E in the text before the link cannot mirror it.
        let voll = (url.host ?? url.absoluteString).lowercased()
        let host = voll.count > 80 ? "…" + voll.suffix(79) : voll
        return [.text("\u{2066}\(host)\u{2069}: "), .link(text: isoliert, url: url)]
    }

    /// Only the words: every link as its visible text. For room list, replies and notifications.
    public static func klar(_ text: String) -> String {
        teile(text).map { teil in
            switch teil {
            case .text(let s): s
            case .link(let s, _): s
            }
        }.joined().replacingOccurrences(of: "\u{2066}", with: "").replacingOccurrences(of: "\u{2068}", with: "")
            .replacingOccurrences(of: "\u{2069}", with: "")
    }

    /// Links whose text only repeats their target, with the same scheme written out, collapse to that text (it is a
    /// link by itself and the Data Detector links the same address). Everything else stays `[text](url)` for the view.
    /// A text without scheme or with `http://` for an https target is kept as Markdown: collapsing would downgrade it.
    public static func vereinfacht(_ text: String) -> String {
        guard text.contains("](") else { return text }
        return roh(text).map { teil in
            switch teil {
            case .text(let s): return s
            case .link(let s, let url):
                let schema = (url.scheme ?? "").lowercased() + "://"
                return gleich(s, url.absoluteString) && s.lowercased().hasPrefix(schema) ? s : "[\(s)](\(url.absoluteString))"
            }
        }.joined()
    }

    /// Whether a link text and its target are the same address: scheme, `www.`, a closing slash and tracking
    /// parameters (`igsh`, `utm_*`, `fbclid` …) do not make a difference.
    public static func gleich(_ a: String, _ b: String) -> Bool {
        guard let x = schluessel(a), let y = schluessel(b) else { return false }
        return x == y
    }

    /// Only unambiguous trackers: `ref`, `si`, `feature` can change where a link leads.
    private static let verfolgung: Set<String> = ["igsh", "igshid", "fbclid", "gclid"]

    private static func schluessel(_ text: String) -> String? {
        let roh = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !roh.isEmpty, !roh.contains(where: \.isWhitespace) else { return nil }
        let mitSchema = roh.contains("://") ? roh : "https://" + roh
        guard let teile = URLComponents(string: mitSchema), var host = teile.host?.lowercased(), host.contains("."),
              teile.user == nil, teile.password == nil else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var pfad = teile.path
        while pfad.hasSuffix("/") { pfad.removeLast() }
        let abfrage = (teile.queryItems ?? [])
            .filter { !verfolgung.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
            .map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        return "\(host):\(teile.port.map(String.init) ?? "")\(pfad)?\(abfrage)#\(teile.fragment ?? "")"
    }

    /// The words of a `formatted_body`, each `<a href>` as `[text](href)`. The reader then handles it like a Markdown
    /// body; nothing else of the HTML (bold, lists) is rebuilt. Above `grenze` only the words are taken.
    public static func markdown(html: String) -> String {
        let bytes = Array(html.utf8)
        var ersetzt = html
        if bytes.count <= grenze {
            var ergebnis: [UInt8] = []
            var i = 0
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "<"), let a = anker(bytes, i) {
                    ergebnis += Array(a.markdown.utf8)
                    i = a.ende
                } else {
                    ergebnis.append(bytes[i])
                    i += 1
                }
            }
            ersetzt = String(decoding: ergebnis, as: UTF8.self)
        }
        // `klartext` ends a line after `</p>` only. The bridge writes `<strong>Title</strong><p>…`, so a block that
        // starts right after inline text needs its own break, or title and link run together.
        ersetzt = ersetzt.replacingOccurrences(of: #"(?i)<(p|blockquote|div)\b"#, with: "\n<$1", options: .regularExpression)
        return Mitteilungsereignis.klartext(html: ersetzt)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    /// `<a … href="…">text</a>` at `start`, bounded; nil when it is no complete anchor.
    private static func anker(_ b: [UInt8], _ start: Int) -> (markdown: String, ende: Int)? {
        guard start + 2 < b.count, (b[start + 1] | 0x20) == UInt8(ascii: "a"), b[start + 2] <= 32 else { return nil }
        var tagEnde = start + 2
        while tagEnde < b.count, tagEnde - start <= maxZiel + 64, b[tagEnde] != UInt8(ascii: ">") { tagEnde += 1 }
        guard tagEnde < b.count, b[tagEnde] == UInt8(ascii: ">") else { return nil }
        let tag = String(decoding: b[start..<tagEnde], as: UTF8.self)
        guard let treffer = hrefMuster?.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let r = [1, 2].compactMap({ Range(treffer.range(at: $0), in: tag) }).first else { return nil }
        let ziel = String(tag[r])
        var k = tagEnde + 1
        while k + 3 < b.count, k - tagEnde <= maxAnzeige * 4 {
            if b[k] == UInt8(ascii: "<"), b[k + 1] == UInt8(ascii: "/"), (b[k + 2] | 0x20) == UInt8(ascii: "a") {
                var m = k + 3
                while m < b.count, b[m] <= 32 { m += 1 }
                guard m < b.count, b[m] == UInt8(ascii: ">") else { break }
                let anzeige = String(decoding: b[(tagEnde + 1)..<k], as: UTF8.self)
                let wirklich = ziel.lowercased().hasPrefix("http://") || ziel.lowercased().hasPrefix("https://")
                guard wirklich else { return (adresseSichtbar(anzeige: anzeige, ziel: ziel), m + 1) }
                // A mention or a permalink (`matrix.to`) is a name in the text, not a web link.
                guard !istMatrixTo(ziel) else { return (anzeige, m + 1) }
                // The target is decoded by the entity pass of `klartext`; the brackets of the text would end the link.
                let url = ziel.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")
                let sichtbar = anzeige.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
                return ("[\(sichtbar)](\(url))", m + 1)
            }
            k += 1
        }
        return nil
    }

    /// A `mailto:` or `tel:` anchor as visible text: the address itself, so the detector (`erkannt`) links exactly what
    /// the person reads. A text that differs from the address keeps the address behind it in brackets (the same rule
    /// as a web link: the target is always visible). Any other scheme (`javascript:`, `tg:` …) stays only its text.
    private static func adresseSichtbar(anzeige: String, ziel: String) -> String {
        let klein = ziel.lowercased()
        guard let schema = ["mailto:", "tel:"].first(where: { klein.hasPrefix($0) }) else { return anzeige }
        var adresse = String(ziel.dropFirst(schema.count))
        if let frage = adresse.firstIndex(of: "?") { adresse = String(adresse[..<frage]) }
        adresse = adresse.removingPercentEncoding ?? adresse
        guard !adresse.isEmpty, !adresse.contains(where: { $0.isWhitespace && schema == "mailto:" }) else { return anzeige }
        let sichtbar = Mitteilungsereignis.klartext(html: anzeige)
        let gleicheAdresse = schema == "tel:"
            ? asciiZiffern(sichtbar) == asciiZiffern(adresse)
            : sichtbar.trimmingCharacters(in: .whitespaces).lowercased() == adresse.lowercased()
        return gleicheAdresse || sichtbar.contains(adresse) ? anzeige : "\(anzeige) (\(adresse))"
    }

    /// The body a text, notice or emote shows (#86): `body` itself, unless its `formatted_body` links to a target the
    /// body does not name (a bot's `<a href="…">hier</a>`, a Telegram text link, a `mailto:` behind a name). Then the
    /// HTML's words with each link as `[text](href)` (`markdown(html:)`, the caption's rule), so the link stays
    /// tappable. Above `grenze` the body stays: the HTML would only be cut to its words.
    public static func text(body: String, html: String?) -> String {
        guard let roh = html, roh.utf8.count <= grenze, let muster = hrefMuster else { return body }
        // The reply quote's „In reply to“ links belong to the quoted event, not to this message.
        let html = Mitteilungsereignis.entferneAntwortzitat(roh)
        let ziele = muster.matches(in: html, range: NSRange(html.startIndex..., in: html)).prefix(maxZiele).compactMap { treffer in
            [1, 2].compactMap { Range(treffer.range(at: $0), in: html) }.first.map { Mitteilungsereignis.klartext(html: String(html[$0])) }
        }
        guard !ziele.isEmpty else { return body }
        // Worked out once, not per target: the body may be 64 KB.
        var woerter: Set<String>?
        var ziffern: String?
        var klein: String?
        let fehlt = ziele.contains { ziel in
            let schema = ziel.lowercased()
            if schema.hasPrefix("http://") || schema.hasPrefix("https://") {
                guard !istMatrixTo(ziel), !body.contains(ziel) else { return false }
                // A host without a dot (`https://intranet/x`) has no key: the body does not name it.
                guard let gesucht = schluessel(ziel) else { return true }
                if woerter == nil {
                    woerter = Set(body.split(whereSeparator: \.isWhitespace).prefix(maxWoerter).compactMap { schluessel(String($0)) })
                }
                return woerter?.contains(gesucht) == false
            }
            if schema.hasPrefix("tel:") {
                let nummer = asciiZiffern(String(ziel.dropFirst(4)))
                if ziffern == nil { ziffern = asciiZiffern(body) }
                return !nummer.isEmpty && ziffern?.contains(nummer) == false
            }
            guard schema.hasPrefix("mailto:") else { return false }
            var adresse = String(ziel.dropFirst(7))
            if let frage = adresse.firstIndex(of: "?") { adresse = String(adresse[..<frage]) }
            adresse = (adresse.removingPercentEncoding ?? adresse).lowercased()
            if klein == nil { klein = body.lowercased() }
            return !adresse.isEmpty && klein?.contains(adresse) == false
        }
        guard fehlt else { return body }
        let mitLinks = markdown(html: roh).trimmingCharacters(in: .whitespacesAndNewlines)
        return mitLinks.isEmpty ? body : mitLinks
    }

    /// Bounds for `text(body:html:)`: a bridge message names a few links, not hundreds.
    private static let maxZiele = 64
    private static let maxWoerter = 4096

    /// `https://matrix.to/#/…`: a mention, a room pill or a permalink. Its text names a person or a chat.
    private static func istMatrixTo(_ ziel: String) -> Bool {
        URLComponents(string: ziel)?.host?.lowercased() == "matrix.to"
    }

    /// Only the digits 0–9: `isNumber` would also take `½`, `²` or Roman numerals.
    private static func asciiZiffern(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && CharacterSet.decimalDigits.contains($0) }.map(Character.init))
    }

    /// One found address in plain text and what a tap opens.
    public struct Fund: Equatable, Sendable {
        public let bereich: Range<String.Index>
        public let url: URL
    }

    /// Cached UTF-16 ranges for one exact `NSString` key (`NSString` compares exact code units, so `NSRange` stays
    /// valid even when two Swift strings are canonically equivalent with different code-unit lengths).
    private final class ErkanntEintrag: NSObject, @unchecked Sendable {
        let treffer: [(range: NSRange, url: URL)]
        init(_ treffer: [(range: NSRange, url: URL)]) { self.treffer = treffer }
    }

    // NSDataDetector and NSCache are documented thread-safe by Foundation.
    private nonisolated(unsafe) static let linkDetektor = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)
    private nonisolated(unsafe) static let telefonDetektor = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
    private nonisolated(unsafe) static let erkanntCache: NSCache<NSString, ErkanntEintrag> = {
        let cache = NSCache<NSString, ErkanntEintrag>()
        cache.countLimit = 2048
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    /// Every web address (also `www.…` without scheme), mail address and phone number in plain text, the one rule for
    /// every message bubble and caption on Mac and iPhone (#86). Only `http`, `https`, `mailto` and `tel` targets: a
    /// `javascript:` or an app scheme never becomes tappable.
    ///
    /// A phone number opens `tel:` with its digits and a leading `+`; an extension (`;12`, `,12`) is not dialled. It
    /// needs at least 5 digits and the look of a number: a leading `+` or `0`, or a separator (space, `-`, `/`, `.`,
    /// brackets). A bare run like an order number stays text. Numbers are looked for only up to `grenze` bytes, and
    /// results are cached by exact UTF-16 string so repeated renders hit the cache instead of running `NSDataDetector`.
    public static func erkannt(_ text: String) -> [Fund] {
        guard !text.isEmpty, !kannKeinenLinkEnthalten(text) else { return [] }
        let schluessel = text as NSString
        let eintrag: ErkanntEintrag
        if let gecacht = erkanntCache.object(forKey: schluessel) {
            eintrag = gecacht
        } else {
            let neu = ErkanntEintrag(erkenneRoh(text))
            erkanntCache.setObject(neu, forKey: schluessel, cost: max(1, text.utf8.count))
            eintrag = neu
        }
        guard !eintrag.treffer.isEmpty else { return [] }
        return eintrag.treffer.compactMap { treffer in
            guard let bereich = Range(treffer.range, in: text) else { return nil }
            return Fund(bereich: bereich, url: treffer.url)
        }
    }

    /// Pre-warms link detection off the main actor for all plain segments of `text`, matching what `SafeText` renders.
    public static func vorwaermen(_ text: String) {
        guard !text.isEmpty else { return }
        for teil in teile(text) {
            if case .text(let s) = teil, !s.isEmpty {
                _ = erkannt(s)
            }
        }
    }

    static func istErkanntGecacht(_ text: String) -> Bool {
        erkanntCache.object(forKey: text as NSString) != nil
    }

    /// Conservative fast path before `NSDataDetector`: a string without `.`, `:`, `@`, fullwidth punctuation prefixes
    /// (`0xE3`/`0xEF`) and with fewer than 5 ASCII digits cannot contain an `http(s)`/`mailto` link or a phone number.
    private static func kannKeinenLinkEnthalten(_ text: String) -> Bool {
        var ziffern = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "@")
                || byte == 0xE3 || byte == 0xEF {
                return false
            }
            if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
                ziffern += 1
                if ziffern >= 5 { return false }
            }
        }
        return true
    }

    private static func erkenneRoh(_ text: String) -> [(range: NSRange, url: URL)] {
        guard let detektor = text.utf8.count <= grenze ? telefonDetektor : linkDetektor else { return [] }
        return detektor.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { treffer in
            if treffer.resultType == .phoneNumber {
                guard let nummer = treffer.phoneNumber, let url = telefonZiel(nummer) else { return nil }
                return (treffer.range, url)
            }
            guard let url = treffer.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
                return nil
            }
            return (treffer.range, url)
        }
    }

    /// `tel:` for a number as the detector read it, nil when it does not look like a phone number (see `erkannt`).
    static func telefonZiel(_ nummer: String) -> URL? {
        let haupt = nummer.split(whereSeparator: { ";,".contains($0) }).first.map(String.init) ?? nummer
        let sauber = haupt.trimmingCharacters(in: .whitespaces)
        let ziffern = asciiZiffern(sauber)
        guard ziffern.count >= 5 else { return nil }
        let plus = sauber.hasPrefix("+")
        let trenner = sauber.contains { " -/.()\u{00A0}".contains($0) }
        guard plus || trenner || sauber.hasPrefix("0") else { return nil }
        return URL(string: "tel:\(plus ? "+" : "")\(ziffern)")
    }

    /// `href="…"` or `href='…'` inside one tag (the tag is bounded, so this does not backtrack far).
    private static let hrefMuster = try? NSRegularExpression(pattern: #"\bhref\s*=\s*(?:"([^"]{0,2048})"|'([^']{0,2048})')"#,
                                                             options: [.caseInsensitive])

    private static let postHosts: [(suffix: String, titel: String)] = [
        ("instagram.com", "In Instagram öffnen"), ("facebook.com", "In Facebook öffnen"), ("fb.watch", "In Facebook öffnen"),
    ]

    /// The original post when the text is nothing but its link (a shared reel/post). Text beside the link, or any
    /// other address, is a real caption and gives nil.
    public static func originalLink(in text: String) -> OriginalLink? {
        let teile = teile(text).filter { teil in
            if case .text(let s) = teil { return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return true
        }
        guard teile.count == 1 else { return nil }
        let url: URL
        switch teile[0] {
        case .link(_, let ziel): url = ziel
        case .text(let s):
            guard let roh = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            url = roh
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host?.lowercased(),
              url.path.count > 1 else { return nil }
        guard let treffer = postHosts.first(where: { host == $0.suffix || host.hasSuffix("." + $0.suffix) }) else { return nil }
        return OriginalLink(url: url, titel: treffer.titel)
    }
}
