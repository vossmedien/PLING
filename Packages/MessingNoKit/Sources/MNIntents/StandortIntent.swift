import AppIntents
import Foundation
import MNMatrix

/// A-41 (P7b): "Standort senden" from Shortcuts or Siri. There is no SiriKit intent for a location, so this is an App
/// Intent with an App Shortcut phrase. It never locates in the background and never sends by itself: it opens the
/// chat with Pling's own "Standort senden" sheet, which asks for the position once while it is open and sends only
/// after the tap on Senden. That keeps the location usage text true as written (research §4, option 1).
public struct StandortSendenIntent: AppIntent {
    public static let title: LocalizedStringResource = "Standort senden"
    public static let description = IntentDescription("Öffnet den Chat mit „Standort senden“. Pling ortet nur, solange das Blatt offen ist, und sendet erst nach deinem Tipp auf Senden.")
    /// Before iOS/macOS 26 the system reads this; from 26 on `supportedModes`. Both say: in front, never hidden.
    public static let openAppWhenRun = true

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Chat", requestValueDialog: "An wen?")
    public var chat: ChatEntity

    public static var parameterSummary: some ParameterSummary {
        Summary("Standort an \(\.$chat) senden")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let antwort = try await Self.zeigen(chat.id)
        return .result(dialog: "\(antwort)")
    }

    @MainActor
    private static func zeigen(_ roomID: String) async throws -> String {
        let anbindung = try await KurzbefehlZentrale.bereit()
        return try KurzbefehlAblauf.standortZeigen(roomID, ueber: anbindung)
    }
}

/// Requests a shortcut hands to the chat views. The open chat takes its request once and shows the sheet.
@MainActor @Observable
public final class KurzbefehlAuftraege {
    public static let shared = KurzbefehlAuftraege()

    public private(set) var standortRaum: String?

    public init() {}

    public func standort(fuer roomID: String) { standortRaum = roomID }

    /// `true` once for the chat the request names; the view then opens "Standort senden".
    public func nimmStandort(fuer roomID: String) -> Bool {
        guard standortRaum == roomID else { return false }
        standortRaum = nil
        return true
    }
}

extension KurzbefehlAblauf {
    /// A service that cannot carry a location refuses with `TeilenKatalog`'s own sentence before anything opens.
    public static func standortZeigen(_ roomID: String, ueber anbindung: any KurzbefehlAnbindung,
                                      auftraege: KurzbefehlAuftraege = .shared) throws -> String {
        let verzeichnis = anbindung.verzeichnis
        let ziel = try kandidat(roomID, in: verzeichnis)
        if let ablehnung = verzeichnis.faehigkeit(ziel, fuer: .standort) {
            throw KurzbefehlFehler.abgelehnt(ablehnung.grund)
        }
        auftraege.standort(fuer: roomID)
        anbindung.oeffne(roomID)
        return "Pling zeigt „Standort senden“ für \(ziel.auswahllabel). Gesendet wird erst nach deinem Tipp auf Senden."
    }
}
