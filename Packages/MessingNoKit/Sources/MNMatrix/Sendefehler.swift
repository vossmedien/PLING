import Foundation
import MatrixRustSDK
import MNCore

/// Why an upload did not arrive. The outbox row shows the reason, so "konnte nicht gesendet werden" no longer hides
/// whether the file was too large, the connection was gone or the upload simply ran out of time.
public enum Sendefehlerart: String, Codable, Hashable, Sendable {
    case zuGross, zeitueberschreitung, netzwerk, anderer
}

public enum Sendefehler {
    /// The SDK reports a server refusal as `ClientError.MatrixApi` with `ErrorKind.tooLarge` (`M_TOO_LARGE`, HTTP 413).
    /// A transport problem arrives as a `Generic` error whose text names the timeout, or as `URLError` from the
    /// request layer. The classification only reads the error, it never retries.
    public static func art(fuer error: Error) -> Sendefehlerart {
        if let fehler = error as? ClientError {
            switch fehler {
            case .MatrixApi(let kind, let code, let msg, let details):
                if kind == .tooLarge || code == "M_TOO_LARGE" || code == "M_UPLOAD_TOO_LARGE" {
                    return .zuGross
                }
                if kind == .connectionTimeout || kind == .connectionFailed {
                    return kind == .connectionTimeout ? .zeitueberschreitung : .netzwerk
                }
                return art(im: [code, msg, details ?? ""])
            case .Generic(let msg, let details):
                return art(im: [msg, details ?? ""])
            case .ContentScanner(let reason, let info):
                return art(im: [String(describing: reason), info])
            }
        }
        if let fehler = error as? URLError {
            switch fehler.code {
            case .timedOut: return .zeitueberschreitung
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .secureConnectionFailed, .dataNotAllowed, .internationalRoamingOff:
                return .netzwerk
            default: return .anderer
            }
        }
        return art(im: [String(describing: error)])
    }

    /// Keyword fallback for wrapped errors whose type is lost across the FFI boundary.
    public static func art(fuerText text: String) -> Sendefehlerart {
        let text = text.lowercased()
        if text.contains("too_large") || text.contains("too large") || text.contains("413")
            || text.contains("upload size") || text.contains("payload too large") {
            return .zuGross
        }
        if text.contains("timeout") || text.contains("timed out") || text.contains("time out")
            || text.contains("zeitüberschreitung") {
            return .zeitueberschreitung
        }
        if text.contains("network") || text.contains("connection") || text.contains("offline")
            || text.contains("dns") {
            return .netzwerk
        }
        return .anderer
    }

    /// The short label a failed row shows next to the file, so the cause is visible without opening the outbox.
    public static func kurz(_ art: Sendefehlerart) -> String {
        switch art {
        case .zuGross: "Zu groß"
        case .zeitueberschreitung: "Zeitüberschreitung"
        case .netzwerk: "Keine Verbindung"
        case .anderer: "Nicht gesendet"
        }
    }

    private static func art(im texte: [String]) -> Sendefehlerart {
        art(fuerText: texte.joined(separator: " "))
    }

    /// The row's text. A too-large refusal names the limit when the caller knows it; a timeout says that the upload
    /// took too long; a network failure says that the connection is missing.
    public static func meldung(dateiname: String, art: Sendefehlerart, grenze: MedienGrenze? = nil) -> String {
        let name = dateiname.isEmpty ? "Die Datei" : "„\(dateiname)“"
        switch art {
        case .zuGross:
            if let grenze {
                switch grenze.herkunft {
                case .server: return "\(name) ist zu groß. Der Server nimmt höchstens \(grenze.anzeige) je Datei an."
                case .dienst: return "\(name) ist zu groß. \(grenze.dienst ?? "Der Dienst") erlaubt höchstens \(grenze.anzeige)."
                }
            }
            return "\(name) ist zu groß für den Server. Die Datei wurde nicht gesendet."
        case .zeitueberschreitung:
            return "Der Upload von \(name) hat zu lange gedauert. Prüfe die Verbindung und sende erneut."
        case .netzwerk:
            return "\(name) wurde nicht gesendet: keine Verbindung zum Server."
        case .anderer:
            return "\(name) konnte nicht gesendet werden."
        }
    }
}
