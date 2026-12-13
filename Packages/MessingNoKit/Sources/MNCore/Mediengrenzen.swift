import Foundation

/// What a service treats differently on its upload path. A short video usually fits the media path; a long one only
/// fits the document path, and most messengers allow far more there.
public enum Anhangklasse: String, Hashable, Sendable, Codable {
    case bild, video, datei, sprache
}

/// One service's own ceiling, taken from its help page or bridge documentation. The values are the limit of the
/// *network*, not of this app: Pling never sends more than `Sendeausgang.maxBytes` and never more than the homeserver
/// accepts, whichever is smaller.
///
/// A large video may still go out as a document when the service's document path takes more than its media path.
public struct DienstMediengrenze: Hashable, Sendable {
    public let dienstID: String
    public let name: String
    /// Pictures, voice notes and everything the service shows inline.
    public let medien: Int64
    /// A video on the media path (some services transcode or cap it separately).
    public let video: Int64
    /// Documents and files: the path a too-large video can take.
    public let datei: Int64
    public let quelle: String
    /// When the source was checked, ISO day, e.g. "2026-11-03".
    public let stand: String
    /// What the number does not cover, or where it came from when the help page names none.
    public let hinweis: String?

    public init(dienstID: String, name: String, medien: Int64, video: Int64, datei: Int64,
                quelle: String, stand: String, hinweis: String? = nil) {
        self.dienstID = dienstID
        self.name = name
        self.medien = medien
        self.video = video
        self.datei = datei
        self.quelle = quelle
        self.stand = stand
        self.hinweis = hinweis
    }
}

/// The network ceilings Pling knows, with source and date. Checked on 3 November 2026.
///
/// Only values that a source names are in here. LinkedIn names no number in its help pages; it stays out of the table,
/// so only the app and server limits apply there.
public enum DienstMediengrenzen {
    static let mb: Int64 = 1024 * 1024
    static let gb: Int64 = 1024 * 1024 * 1024

    public static let alle: [DienstMediengrenze] = [
        // WhatsApp: documents up to 2 GB, media (pictures and videos) 16 MB. A longer video goes as a document.
        .init(dienstID: "whatsapp", name: "WhatsApp", medien: 16 * mb, video: 16 * mb, datei: 2 * gb,
              quelle: "https://faq.whatsapp.com/453914586839706 (Dokumente 2 GB), https://faq.whatsapp.com/823886715479103 (Videos)",
              stand: "2026-11-03", hinweis: "WhatsApp verkleinert Videos; über 16 MB nur als Dokument."),
        // Signal: the help centre names no number; the app refuses above 100 MB per attachment.
        .init(dienstID: "signal", name: "Signal", medien: 100 * mb, video: 100 * mb, datei: 100 * mb,
              quelle: "https://support.signal.org (keine Zahl in der Hilfe) / Signal-Issuetracker",
              stand: "2026-11-03", hinweis: "100 MB stammen aus dem Signal-Issuetracker, nicht aus der Hilfe."),
        // Telegram: 2 GB per file, 4 GB with Premium; the bridge uses the free ceiling.
        .init(dienstID: "telegram", name: "Telegram", medien: 2 * gb, video: 2 * gb, datei: 2 * gb,
              quelle: "https://telegram.org/faq", stand: "2026-11-03",
              hinweis: "4 GB nur mit Telegram Premium."),
        // Slack: 1 GB per file on every plan.
        .init(dienstID: "slack", name: "Slack", medien: 1 * gb, video: 1 * gb, datei: 1 * gb,
              quelle: "https://slack.com/help/articles/201330736-Add-files-to-Slack", stand: "2026-11-03"),
        // Messenger/Instagram (one Meta bridge): 25 MB on the media path, 100 MB as a file.
        .init(dienstID: "meta", name: "Messenger", medien: 25 * mb, video: 25 * mb, datei: 100 * mb,
              quelle: "https://www.messenger.com/help/141024792690630 (25 MB), Meta-Hilfe zum Dateiversand (100 MB)",
              stand: "2026-11-03", hinweis: "Instagram nutzt denselben Bridge-Weg; 25 MB Medien, 100 MB Dateien."),
        // Discord: 20 MB without Nitro (50 MB Nitro Basic, 1 GB Nitro). The bridge runs without Nitro.
        .init(dienstID: "discord", name: "Discord", medien: 20 * mb, video: 20 * mb, datei: 20 * mb,
              quelle: "https://support.discord.com/hc/en-us/articles/25444343291031-File-Attachments-FAQ",
              stand: "2026-11-03", hinweis: "50 MB Nitro Basic, 1 GB Nitro; die Bridge hat kein Nitro."),
    ]

    /// The limit of a bridge's network ID (`m.bridge.protocol.id`), nil for Matrix rooms and unknown bridges.
    public static func fuer(dienstID: String?) -> DienstMediengrenze? {
        guard let dienstID, !dienstID.isEmpty else { return nil }
        return alle.first { $0.dienstID == dienstID }
    }
}

/// One concrete ceiling with its origin, so the refusal can name the number and who set it.
public struct MedienGrenze: Hashable, Sendable {
    public enum Herkunft: String, Hashable, Sendable {
        case server, dienst
    }

    public let bytes: Int64
    public let herkunft: Herkunft
    /// Service name for `.dienst` (WhatsApp, Slack…), nil otherwise.
    public let dienst: String?

    public init(bytes: Int64, herkunft: Herkunft, dienst: String? = nil) {
        self.bytes = bytes
        self.herkunft = herkunft
        self.dienst = dienst
    }

    /// "200 MB", "2 GB", "1,5 GB" — the number the user sees and can compare with the file.
    public var anzeige: String { MedienGrenzen.groesse(bytes) }
}

/// What the three limits say about one file. The decision is made before anything is copied or uploaded.
public enum Grenzentscheidung: Hashable, Sendable {
    /// Fits every known limit; `grenze` is the narrowest one (nil only when no limit is known at all).
    case erlaubt(grenze: MedienGrenze?)
    /// Too large for the narrowest limit. Nothing is uploaded.
    case zuGross(grenze: MedienGrenze)
    /// A video over the service's video limit, but inside its document limit: send it as a document instead.
    case alsDatei(grenze: MedienGrenze)
}

public enum MedienGrenzen {
    /// The narrowest of server and network limit, judged for this file's class.
    ///
    /// `server` is `m.upload.size` of the homeserver (`nil` when it is unknown), `dienst` the bridge's network.
    /// Pling has no ceiling of its own: without a known limit the file is tried, and a 413 is reported as
    /// "too large for the server". With no limit at all `grenze` is nil and the upload still runs.
    public static func entscheide(groesse: Int64, klasse: Anhangklasse, server: Int64?,
                                  dienst: DienstMediengrenze?) -> Grenzentscheidung {
        var kandidaten: [MedienGrenze] = []
        if let server, server > 0 { kandidaten.append(MedienGrenze(bytes: server, herkunft: .server)) }
        if let dienst {
            let grenze = klasse == .video ? dienst.video : dienst.medien
            kandidaten.append(MedienGrenze(bytes: grenze, herkunft: .dienst, dienst: dienst.name))
        }
        guard let strengste = kandidaten.min(by: { $0.bytes < $1.bytes }) else { return .erlaubt(grenze: nil) }
        guard groesse > strengste.bytes else { return .erlaubt(grenze: strengste) }
        // A long video often fits the service's document path even when its media path refuses it.
        if klasse == .video, let dienst, dienst.datei > dienst.video {
            var dateiKandidaten = kandidaten.filter { $0.herkunft != .dienst }
            dateiKandidaten.append(MedienGrenze(bytes: dienst.datei, herkunft: .dienst, dienst: dienst.name))
            if let dateiGrenze = dateiKandidaten.min(by: { $0.bytes < $1.bytes }), groesse <= dateiGrenze.bytes {
                return .alsDatei(grenze: dateiGrenze)
            }
        }
        return .zuGross(grenze: strengste)
    }

    /// The sentence the user sees. It names the file, its real size, the limit that refused it and — for a bridged
    /// chat — the service. "Konnte nicht gesendet werden" alone hid the actual cause.
    public static func meldung(dateiname: String, groesse: Int64, grenze: MedienGrenze) -> String {
        let name = dateiname.isEmpty ? "Die Datei" : "„\(dateiname)“"
        let groesseText = Self.groesse(groesse)
        switch grenze.herkunft {
        case .server:
            return "\(name) ist zu groß: \(groesseText). Der Server nimmt höchstens \(grenze.anzeige) je Datei an."
        case .dienst:
            let dienst = grenze.dienst ?? "Der Dienst"
            return "\(name) ist zu groß: \(groesseText). \(dienst) erlaubt höchstens \(grenze.anzeige)."
        }
    }

    /// A size in the unit that keeps it readable: whole MB below 1 GB, one decimal above.
    public static func groesse(_ bytes: Int64) -> String {
        let mb = Double(bytes) / Double(1024 * 1024)
        if mb < 1 { return "\(max(0, bytes / 1024)) KB" }
        if mb < 1024 { return "\(Int(mb.rounded())) MB" }
        let gb = mb / 1024
        if gb >= 10 || gb == gb.rounded() { return "\(Int(gb.rounded())) GB" }
        let text = String(format: "%.1f", gb).replacingOccurrences(of: ".", with: ",")
        return "\(text) GB"
    }
}
