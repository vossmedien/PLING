import Foundation
import Observation

/// The kind of a media attachment, judged from the name the sender gave it. One rule set for Mac and iPhone:
/// the views only choose the surface, never the safety of the file.
public enum MedienArt: String, Sendable, CaseIterable {
    case bild, gif, video, audio, pdf, office, text, archiv, anderer, aktiverInhalt

    /// Web content and scripts: shown as plain text, never handed to a viewer that would run them.
    public static let aktiveEndungen: Set<String> = [
        "html", "htm", "xhtml", "xht", "svg", "svgz", "xml", "xsl", "xslt", "css",
        "js", "mjs", "cjs", "hta", "url", "webloc", "webarchive", "mobileconfig",
        "sh", "bash", "zsh", "command", "scpt", "applescript", "workflow", "terminal",
        "py", "rb", "pl", "php", "jsp", "asp", "aspx", "jar", "app",
    ]

    public static func aus(name: String) -> MedienArt {
        let endung = (name as NSString).pathExtension.lowercased()
        // An active extension stays active, whatever the MIME claims.
        if aktiveEndungen.contains(endung) { return .aktiverInhalt }
        switch endung {
        case "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp", "avif", "ico":
            return .bild
        case "gif":
            return .gif
        case "mp4", "m4v", "mov", "avi", "mkv", "webm", "3gp", "mpg", "mpeg":
            return .video
        case "mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "ogg", "oga", "opus", "flac", "amr":
            return .audio
        case "pdf":
            return .pdf
        case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "ods", "odp", "rtf", "csv":
            return .office
        case "txt", "md", "log", "json", "yaml", "yml", "ini", "conf":
            return .text
        case "zip", "7z", "rar", "tar", "gz", "bz2", "xz":
            return .archiv
        default:
            return .anderer
        }
    }

    /// The kind from the event's MIME, checked against the name. The MIME decides when both are known; an
    /// active extension or an active MIME always wins, and an unknown pair stays neutral. MIME parameters
    /// (`; charset=utf-8`) do not change the type.
    public static func aus(name: String, mime: String?) -> MedienArt {
        guard let mime, !mime.isEmpty else { return aus(name: name) }
        // `; charset=utf-8` without a type is no MIME at all: the extension decides, like an empty MIME.
        let kopf = mime.split(separator: ";", omittingEmptySubsequences: false).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !kopf.isEmpty else { return aus(name: name) }
        let mimeWert = kopf.lowercased()
        // An active extension wins before anything else: a `.html` stays active even if the sender claims PDF.
        if aktiveEndungen.contains((name as NSString).pathExtension.lowercased()) { return .aktiverInhalt }
        let aktiveMimes: Set<String> = [
            "text/html", "application/xhtml+xml", "image/svg+xml", "application/xml", "text/xml",
            "application/javascript", "text/javascript", "application/x-javascript", "application/ecmascript",
        ]
        if aktiveMimes.contains(mimeWert) { return .aktiverInhalt }
        // Office after the active checks: `openxmlformats` contains "xml" but is a document.
        if mimeWert.contains("officedocument") || mimeWert.contains("msword") || mimeWert.contains("rtf")
            || mimeWert.contains("spreadsheet") || mimeWert.contains("presentation") || mimeWert.contains("ms-excel")
            || mimeWert.contains("ms-powerpoint") || mimeWert.contains("opendocument") {
            return .office
        }
        if mimeWert.hasPrefix("image/") { return mimeWert.contains("gif") ? .gif : .bild }
        if mimeWert.hasPrefix("video/") { return .video }
        if mimeWert.hasPrefix("audio/") { return .audio }
        if mimeWert == "application/pdf" { return .pdf }
        if mimeWert.hasPrefix("text/") { return .text }
        if mimeWert.contains("zip") || mimeWert.contains("compressed") || mimeWert.contains("tar") { return .archiv }
        // A generic MIME leaves the decision to the extension (`application/octet-stream` + `.pdf`).
        if mimeWert == "application/octet-stream" { return aus(name: name) }
        return .anderer
    }

    /// Only these are handed to the system preview. Everything else (unknown, active content) stays neutral.
    public var darfVorschau: Bool {
        switch self {
        case .bild, .gif, .video, .audio, .pdf, .office, .text: true
        case .aktiverInhalt, .anderer, .archiv: false
        }
    }

    /// Whether several of these belong in one pager (a chat's pictures are swiped through). A GIF keeps its
    /// own animated preview and opens alone in QuickLook.
    public var istBild: Bool { self == .bild }
}

/// A video row may only use the thumbnail the event carries. Falling back to the video source makes the SDK
/// decode the whole film (for encrypted media into memory) just for a row preview.
public enum MedienVorschau {
    public enum Quelle: Equatable {
        case vorschau, medien, keine
    }

    /// Which source a row preview may use. A video never falls back to its media source: that would decode the
    /// whole film (and for encrypted media pull it into memory just for a thumbnail).
    public static func quelle(istVideo: Bool, hatThumbnail: Bool, hatMedien: Bool) -> Quelle {
        if hatThumbnail { return .vorschau }
        if !istVideo && hatMedien { return .medien }
        return .keine
    }
}

/// The trust boundary for names that come from the network. Everything that ends up in a path or in front of
/// the system goes through here once, on both platforms.
public enum MedienName {
    /// Long enough for real names, short enough for every file system and every viewer title.
    public static let grenze = 120

    /// Last path component, no control or direction characters, no leading dots, bounded length.
    /// An empty result never comes back: an unnamed attachment is still a file.
    public static func sicher(_ name: String, grenze: Int = grenze) -> String {
        // `/` and `:` separate on Apple file systems, `\` comes from Windows senders.
        let teile = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        var rest = teile.last.map(String.init) ?? ""
        rest = rest.replacingOccurrences(of: ":", with: "_")
        rest = String(rest.unicodeScalars.filter { skalar in
            let wert = skalar.value
            let steuerung = wert < 0x20 || wert == 0x7F || (0x80...0x9F).contains(wert)
            let richtung = (0x200E...0x200F).contains(wert) || wert == 0x061C
                || (0x202A...0x202E).contains(wert) || (0x2066...0x2069).contains(wert)
            return !steuerung && !richtung
        })
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        // `..`, `.hidden` and a name of only dots have no business in a temporary file.
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.isEmpty { rest = "anhang" }
        return gekuerzt(rest, grenze: grenze)
    }

    /// The extension handed to the system. Active content becomes `txt`, everything else keeps a plain
    /// lower-case extension, and an unknown or forged one disappears.
    public static func endung(fuer name: String) -> String {
        let roh = (sicher(name) as NSString).pathExtension.lowercased()
        guard !roh.isEmpty, roh.count <= 12, roh.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "" }
        return MedienArt.aktiveEndungen.contains(roh) ? "txt" : roh
    }

    /// Name of the file written to disk: safe base plus the safe extension. A PDF stays a PDF, HTML becomes
    /// text before any viewer sees it.
    public static func dateiname(fuer name: String) -> String {
        let basis = (sicher(name) as NSString).deletingPathExtension
        let endung = endung(fuer: name)
        let sauber = basis.isEmpty ? "anhang" : basis
        return endung.isEmpty ? sauber : "\(sauber).\(endung)"
    }

    /// File name of the copy offered to other apps: a fresh prefix plus the sanitized sender name. One flat
    /// name, no subfolder, so start and sign-out cleanup recognize it like the app's other media files.
    public static func teilenDateiname(fuer name: String) -> String {
        "mn-share-\(UUID().uuidString)-\(dateiname(fuer: name))"
    }

    /// What the row and the viewer show: the sender's name, cleaned, with a hint for active content.
    public static func anzeige(_ name: String) -> String {
        let sicher = sicher(name)
        return MedienArt.aus(name: sicher) == .aktiverInhalt ? "\(sicher) (als Text)" : sicher
    }

    private static func gekuerzt(_ name: String, grenze: Int) -> String {
        guard name.count > grenze else { return name }
        let ns = name as NSString
        let endung = ns.pathExtension
        let behalteneEndung = endung.count <= 12 ? endung : ""
        let platz = max(1, grenze - (behalteneEndung.isEmpty ? 0 : behalteneEndung.count + 1))
        let basis = behalteneEndung.isEmpty ? name : ns.deletingPathExtension
        let kurz = String(basis.prefix(platz))
        return behalteneEndung.isEmpty ? kurz : "\(kurz).\(behalteneEndung)"
    }
}

/// One ceiling for reading attachments into this app. Sending has its own, lower limit; opening a received
/// file may be larger, but never unbounded: a whole file in memory on the main actor is what this prevents.
/// What a file row shows next to the name: a fitting symbol and a readable size. The size is the one the event
/// declared; a missing value stays empty instead of inventing one.
public enum AnhangAnzeige {
    public static func symbol(mime: String?, name: String) -> String {
        let typ = (mime ?? "").lowercased()
        let endung = (name as NSString).pathExtension.lowercased()
        if typ.contains("pdf") || endung == "pdf" { return "doc.richtext" }
        if typ.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp"].contains(endung) { return "photo" }
        if typ.hasPrefix("video/") || ["mp4", "mov", "m4v"].contains(endung) { return "film" }
        if typ.hasPrefix("audio/") || ["m4a", "mp3", "aac", "wav", "ogg"].contains(endung) { return "waveform" }
        if typ.contains("zip") || ["zip", "rar", "7z", "tar", "gz"].contains(endung) { return "archivebox" }
        if typ.hasPrefix("text/") || ["txt", "md", "csv", "json"].contains(endung) { return "doc.text" }
        return "doc"
    }

    public static func typName(mime: String?, name: String) -> String? {
        let typ = (mime ?? "").lowercased()
        let endung = (name as NSString).pathExtension.lowercased()
        if typ.contains("pdf") || endung == "pdf" { return "PDF" }
        if typ.hasPrefix("image/") { return "Bild" }
        if typ.hasPrefix("video/") { return "Video" }
        if typ.hasPrefix("audio/") { return "Audio" }
        if typ.contains("zip") || ["zip", "rar", "7z", "tar", "gz"].contains(endung) { return "Archiv" }
        if !endung.isEmpty { return endung.uppercased() }
        return nil
    }

    public static func groesse(_ bytes: Int64?) -> String? {
        guard let bytes, bytes >= 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Ceiling for animated media in a chat row. A GIF above this stays a static thumbnail instead of being held in
/// memory as a frame set. The send path already caps at 2 MB; this guards media that arrived from another client.
public enum AnimierteGrenze {
    public static let maxBytes = 12 * 1024 * 1024
    /// Width × height × frames. Above this the frame set is not decoded; the static thumbnail stays.
    public static let maxPixel = 64_000_000

    public static func erlaubt(width: Int, height: Int, frames: Int) -> Bool {
        guard width > 0, height > 0, frames > 0 else { return false }
        return Double(width) * Double(height) * Double(frames) <= Double(maxPixel)
    }
}

public enum MedienGroesse {
    public static let maxBytesLesen: Int64 = 256 * 1024 * 1024
    /// Refuses a file whose declared size is already over the ceiling. This runs before the SDK loads
    /// anything; the count check after the fetch stays as the second line for events without a size.
    /// A caller with a smaller ceiling (a vCard: 256 KB) passes it in.
    public static func pruefe(deklariert: Int64?, maxBytes: Int64 = maxBytesLesen) throws {
        guard let deklariert else { return }
        guard deklariert <= maxBytes else { throw MedienFehler.zuGross }
    }
}

/// Why an attachment did not open. The text is for the user, never the server's or the decoder's.
public enum MedienFehler: String, Error, Sendable, Equatable {
    case nichtVorhanden = "Der Anhang ist nicht verfügbar."
    case zuGross = "Der Anhang ist zu groß zum Öffnen."
    case schreiben = "Der Anhang konnte nicht gespeichert werden."
    /// The call failed on the way to the server; the attachment itself may exist.
    case netz = "Der Anhang konnte nicht geladen werden (Netzwerkfehler)."
    /// The cause is not known; the text claims none.
    case unbekannt = "Der Anhang konnte nicht geöffnet werden."

    public var errorDescription: String? { rawValue }
}

/// Paging through a chat's pictures, shared by both viewers: the same order, the same wraparound.
public enum MedienBlaettern {
    public static func naechste(_ stelle: Int, anzahl: Int) -> Int {
        guard anzahl > 0 else { return 0 }
        return (max(0, stelle) + 1) % anzahl
    }

    public static func vorige(_ stelle: Int, anzahl: Int) -> Int {
        guard anzahl > 0 else { return 0 }
        return (max(0, stelle) - 1 + anzahl) % anzahl
    }
}

/// What a loader produced: a decrypted file (removed when the viewer closes) or image bytes.
public enum MedienInhalt: Equatable, Sendable {
    case datei(URL)
    case daten(Data)
}

/// Loading an attachment once, with visible states. A second tap joins the running load instead of starting a
/// second download, a failure stays visible and can be repeated, closing removes what was written.
@MainActor @Observable
public final class MedienLaden {
    public enum Zustand: Equatable {
        case leer
        case laedt
        case fertig
        case fehler(String)
    }

    public private(set) var zustand: Zustand = .leer
    public private(set) var inhalt: MedienInhalt?
    /// A file this loader wrote is removed on close; bytes and already-owned files are not touched.
    public private(set) var besitztDatei = false
    public private(set) var ladevorgaenge = 0

    @ObservationIgnored private var lauf: Task<MedienInhalt, Error>?
    @ObservationIgnored private var quelle: (@MainActor () async throws -> MedienInhalt)?
    /// How the owner removes a decrypted file (the conversation knows its temporary files).
    @ObservationIgnored private var raeume: (@MainActor (URL) -> Void)?
    /// Counts every start and close. A result from an older run must not touch the state of a newer one.
    @ObservationIgnored private var generation = 0

    public init() {}

    public var laedt: Bool { zustand == .laedt }
    public var fehlertext: String? { if case .fehler(let text) = zustand { return text }; return nil }

    /// Starts the load, or returns the running one. The state names the step for the view.
    @discardableResult
    public func oeffnen(_ quelle: @escaping @MainActor () async throws -> MedienInhalt,
                        raeume: (@MainActor (URL) -> Void)? = nil) async -> MedienInhalt? {
        self.quelle = quelle
        self.raeume = raeume
        return await laden(quelle, neu: true)
    }

    /// Repeat after a failure or a dismissed error.
    @discardableResult
    public func wiederholen() async -> MedienInhalt? {
        guard let quelle else { return nil }
        return await laden(quelle, neu: true)
    }

    /// Gives up the running load and removes a file this loader wrote.
    public func schliessen() {
        generation += 1
        lauf?.cancel()
        lauf = nil
        entferneAktuelleDatei()
        inhalt = nil
        besitztDatei = false
        zustand = .leer
    }

    private func laden(_ quelle: @escaping @MainActor () async throws -> MedienInhalt, neu: Bool) async -> MedienInhalt? {
        // A second tap joins the running load instead of starting a second download.
        if let lauf { return try? await lauf.value }
        if neu { entferneAktuelleDatei() }
        inhalt = nil
        besitztDatei = false
        generation += 1
        let gen = generation
        zustand = .laedt
        ladevorgaenge += 1
        let task = Task { try await quelle() }
        lauf = task
        do {
            let geladen = try await task.value
            // Closed, replaced or cancelled while the bytes were on their way: drop the result and its file.
            guard gen == generation, !task.isCancelled else {
                entferne(geladen)
                return nil
            }
            inhalt = geladen
            if case .datei = geladen { besitztDatei = true }
            zustand = .fertig
            lauf = nil
            return geladen
        } catch is CancellationError {
            guard gen == generation else { return nil }
            lauf = nil
            zustand = .leer
            return nil
        } catch {
            guard gen == generation else { return nil }
            lauf = nil
            zustand = .fehler(Self.meldung(error))
            return nil
        }
    }

    private func entferneAktuelleDatei() {
        if case .datei(let url)? = inhalt, besitztDatei { entferne(.datei(url)) }
    }

    private func entferne(_ inhalt: MedienInhalt) {
        guard case .datei(let url) = inhalt else { return }
        if let raeume { raeume(url) } else { try? FileManager.default.removeItem(at: url) }
    }

    /// The loader's own text; a typed `MedienFehler` speaks for itself. Anything else stays neutral: the loader
    /// does not know the cause and must not claim one.
    nonisolated public static func meldung(_ error: Error) -> String {
        (error as? MedienFehler)?.rawValue ?? MedienFehler.unbekannt.rawValue
    }
}

/// Whether a service takes a voice message recorded in Pling, and as which file Pling sends it there.
public struct DienstSprachregel: Hashable, Sendable {
    /// The two files Pling can send: Opus in an Ogg container (MSC3245), or the recorder's AAC in an MP4 container.
    public enum Versand: String, Sendable, CaseIterable {
        case oggOpus, aacMp4

        /// The MIME the event declares. `audio/ogg` without a codec parameter is the spelling every voice table
        /// lists; WhatsApp reads it as Opus.
        public var mimetype: String {
            switch self {
            case .oggOpus: "audio/ogg"
            case .aacMp4: "audio/mp4"
            }
        }
    }

    /// The network's name in this app (`Network.rawValue`): "whatsapp", "x", "matrix" …
    public let dienstID: String
    /// What a voice message leaves as. Nil: the bridge has no voice path, the recording is not offered in this chat.
    public let versand: Versand?
    /// The MIME types the bridge's voice table lists, as written in its source. Empty without a voice path.
    public let formate: [String]
    /// The longest voice message the bridge passes on, nil when it names none.
    public let hoechstdauer: TimeInterval?
    /// Repository, commit and file the entry was read from.
    public let quelle: String

    public var erlaubt: Bool { versand != nil }
}

/// The one place that says which service takes a voice message and in which format. Read on 12 November 2026 from
/// the bridge sources at the commits Pling runs (`docs/BRIDGES.md`; the table with line numbers is in
/// `handoffs/2026-11-12-sprachnachricht-format/README.md`). Every bridge checks an outgoing media event against its
/// `File[org.matrix.msc3245.voice]` table before it converts anything (mautrix-go `bridgev2/portal.go`,
/// `checkMessageContentCaps`): a MIME the table does not list is refused, a missing table refuses every voice message.
///
/// Ogg/Opus is what MSC3245 names and what every voice table accepts; WhatsApp and Signal accept no `audio/mp4`.
/// Three bridges take `audio/mp4` as it is and would have to convert Ogg first (Slack, LinkedIn) or pass it on
/// unconverted outside encrypted chats (Meta, `mediadl/upload.go`): there the recorder's AAC goes out unchanged.
public enum DienstSprachregeln {
    private static let ogg = "audio/ogg"

    public static let alle: [DienstSprachregel] = [
        .init(dienstID: "whatsapp", versand: .oggOpus, formate: ["audio/ogg; codecs=opus", ogg], hoechstdauer: nil,
              quelle: "mautrix/whatsapp 9454743 pkg/connector/capabilities.go"),
        .init(dienstID: "signal", versand: .oggOpus, formate: ["audio/aac", ogg], hoechstdauer: 3600,
              quelle: "mautrix/signal d451962 pkg/connector/capabilities.go"),
        .init(dienstID: "telegram", versand: .oggOpus, formate: [ogg, "audio/mpeg", "audio/mp4"], hoechstdauer: nil,
              quelle: "mautrix/telegram a36e68b pkg/connector/capabilities.go"),
        .init(dienstID: "instagram", versand: .aacMp4, formate: ["audio/mp4", ogg], hoechstdauer: nil,
              quelle: "mautrix/meta 3716f70 pkg/igconnector/capabilities.go"),
        .init(dienstID: "messenger", versand: .aacMp4, formate: ["audio/mp4", ogg], hoechstdauer: nil,
              quelle: "mautrix/meta f48e56a pkg/connector/capabilities.go"),
        .init(dienstID: "slack", versand: .aacMp4, formate: [ogg, "audio/webm; codecs=opus", "audio/mp4"], hoechstdauer: 300,
              quelle: "mautrix/slack 6ffd02f pkg/connector/capabilities.go"),
        .init(dienstID: "linkedin", versand: .aacMp4, formate: [ogg, "audio/mp4"], hoechstdauer: 60,
              quelle: "mautrix/linkedin beddf73 pkg/connector/capabilities.go"),
        .init(dienstID: "discord", versand: .oggOpus,
              formate: ["audio/ogg; codecs=opus", ogg, "audio/webm; codecs=opus", "audio/webm", "audio/*"], hoechstdauer: nil,
              quelle: "mautrix/discord fbb562b pkg/connector/capabilities.go"),
        // No audio and no voice entry in the file table: the bridge answers "unsupported message type".
        .init(dienstID: "x", versand: nil, formate: [], hoechstdauer: nil,
              quelle: "mautrix/twitter 17947a6 pkg/connector/capabilities.go"),
        .init(dienstID: "reddit", versand: nil, formate: [], hoechstdauer: nil,
              quelle: "beeper/reddit 37d6242 pkg/connector/capabilities.go"),
        // The connector announces no file table at all; it has no media path.
        .init(dienstID: "nextcloudtalk", versand: nil, formate: [], hoechstdauer: nil,
              quelle: "bridges/nextcloudtalk pkg/connector/chatinfo.go"),
        // A Matrix room has no bridge in between; MSC3245 names Ogg/Opus.
        .init(dienstID: "matrix", versand: .oggOpus, formate: [ogg], hoechstdauer: nil, quelle: "MSC3245"),
    ]

    public static func fuer(dienstID: String) -> DienstSprachregel? {
        alle.first { $0.dienstID == dienstID }
    }

    /// What a voice message leaves as in this network, nil where the recording is not offered. A network without an
    /// entry is not refused (unknown is not "cannot") and gets the format MSC3245 names.
    public static func versand(dienstID: String) -> DienstSprachregel.Versand? {
        guard let regel = fuer(dienstID: dienstID) else { return .oggOpus }
        return regel.versand
    }

    /// Whether the chat offers the recording.
    public static func erlaubt(dienstID: String) -> Bool { versand(dienstID: dienstID) != nil }
}

/// The bridge bot's failure notice in words a person reads. Source of the wording: mautrix-go `bridgev2/errors.go`
/// and `messagestatus.go` (`ToNoticeEvent`): "⚠️ Your message was not bridged: <reason>". Only reasons an attachment
/// or a voice message can meet are known here; any other notice stays as the bridge wrote it, because a wrong guess
/// would tell the person something the bridge did not say.
public enum BridgeAblehnung {
    private static let gruende: [(anfang: String, text: String)] = [
        ("unsupported media type", "Der Dienst nimmt dieses Dateiformat nicht an."),
        ("unsupported message type", "Der Dienst nimmt diese Art von Nachricht nicht an."),
        ("voice message too long", "Die Sprachnachricht ist für den Dienst zu lang."),
        ("media duration too long", "Die Aufnahme ist für den Dienst zu lang."),
        ("media too large", "Die Datei ist für den Dienst zu groß."),
        ("failed to convert media", "Die Datei ließ sich für den Dienst nicht umwandeln."),
        ("failed to download media", "Die Datei kam bei der Bridge nicht an."),
        ("failed to reupload media", "Die Datei ließ sich nicht an den Dienst übertragen."),
    ]

    /// The short German text for a known reason, nil for anything else.
    public static func text(_ body: String) -> String? {
        let sicher = "\u{26A0}\u{FE0F} Your message was not bridged: "
        let unsicher = "\u{26A0}\u{FE0F} Your message may not have been bridged: "
        let anfang = body.hasPrefix(sicher) ? sicher : unsicher
        guard body.hasPrefix(anfang) else { return nil }
        let grund = body.dropFirst(anfang.count)
        guard let treffer = gruende.first(where: { grund.hasPrefix($0.anfang) }) else { return nil }
        // A voice message names its event class in the reason: "… (audio/mp4 in org.matrix.msc3245.voice)".
        let satz = treffer.anfang == "unsupported media type" && grund.contains("org.matrix.msc3245.voice")
            ? "Der Dienst nimmt dieses Format für Sprachnachrichten nicht an." : treffer.text
        return (anfang == sicher ? "Nicht zugestellt: " : "Vielleicht nicht zugestellt: ") + satz
    }
}
