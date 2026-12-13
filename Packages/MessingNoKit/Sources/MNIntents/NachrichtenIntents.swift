import AppIntents
import Foundation
import MNMatrix

/// "Nachricht senden": text and chat are required, and the send waits for an explicit confirmation that names the
/// recipient, the service and the text. An automation cannot send silently: without someone to confirm, the
/// system's confirmation fails and nothing is sent (user decision 3.11.2026, "nur mit Bestätigung").
public struct SendeNachrichtIntent: AppIntent {
    public static let title: LocalizedStringResource = "Nachricht senden"
    public static let description = IntentDescription("Sendet eine Textnachricht in einen bestehenden Pling-Chat. Pling fragt vor dem Senden nach.")

    @Parameter(title: "Chat", requestValueDialog: "An wen?")
    public var chat: ChatEntity

    @Parameter(title: "Nachricht", requestValueDialog: "Was soll ich schreiben?")
    public var text: String

    public static var parameterSummary: some ParameterSummary {
        Summary("\(\.$text) an \(\.$chat) senden")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let roomID = chat.id
        let text = text
        let antwort = try await Self.ausfuehren(text, an: roomID) { zeile in
            try await requestConfirmation(actionName: .send, dialog: IntentDialog("\(zeile)"))
        }
        return .result(dialog: "\(antwort)")
    }

    @MainActor
    private static func ausfuehren(_ text: String, an roomID: String,
                                   bestaetige: @Sendable (String) async throws -> Void) async throws -> String {
        let anbindung = try await KurzbefehlZentrale.bereit()
        return try await KurzbefehlAblauf.senden(text, an: roomID, ueber: anbindung, bestaetige: bestaetige)
    }
}

/// "Ungelesene Chats": how many chats wait and which, by name and service. No message text.
public struct UngeleseneIntent: AppIntent {
    public static let title: LocalizedStringResource = "Ungelesene Chats"
    public static let description = IntentDescription("Nennt, wie viele Chats in Pling ungelesen sind, mit Name und Dienst. Nachrichtentexte bleiben in Pling.")

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let (anzahl, antwort) = try await Self.zusammenfassen()
        return .result(value: anzahl, dialog: "\(antwort)")
    }

    @MainActor
    private static func zusammenfassen() async throws -> (Int, String) {
        let chats = try await KurzbefehlZentrale.bereit().ungelesen
        return (chats.count, KurzbefehlAblauf.ungelesenAntwort(chats))
    }
}

/// "Chat öffnen": brings Pling to the front with the chat. The system opens the app for an `OpenIntent`.
public struct ChatOeffnenIntent: OpenIntent {
    public static let title: LocalizedStringResource = "Chat öffnen"
    public static let description = IntentDescription("Öffnet einen Chat in Pling.")

    @Parameter(title: "Chat")
    public var target: ChatEntity

    public init() {}

    public func perform() async throws -> some IntentResult {
        try await Self.oeffnen(target.id)
        return .result()
    }

    @MainActor
    private static func oeffnen(_ roomID: String) async throws {
        let anbindung = try await KurzbefehlZentrale.bereit()
        _ = try KurzbefehlAblauf.kandidat(roomID, in: anbindung.verzeichnis)
        anbindung.oeffne(roomID)
    }
}

/// "Als gelesen markieren": only in Pling, the service gets no read receipt (user decision 3.11.2026).
public struct MarkiereGelesenIntent: AppIntent {
    public static let title: LocalizedStringResource = "Chat als gelesen markieren"
    public static let description = IntentDescription("Markiert einen Chat nur in Pling als gelesen. Der Dienst erhält keine Lesebestätigung.")

    @Parameter(title: "Chat")
    public var chat: ChatEntity

    public static var parameterSummary: some ParameterSummary {
        Summary("\(\.$chat) als gelesen markieren")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let antwort = try await Self.markieren(chat.id)
        return .result(dialog: "\(antwort)")
    }

    @MainActor
    private static func markieren(_ roomID: String) async throws -> String {
        let anbindung = try await KurzbefehlZentrale.bereit()
        let kandidat = try KurzbefehlAblauf.kandidat(roomID, in: anbindung.verzeichnis)
        // The shortcut read no message: the receipt goes on the server's newest message at this moment.
        guard await anbindung.markiereGelesen(roomID, bis: nil, frist: SiriNachrichtenAblauf.schrittBudget) else {
            throw KurzbefehlFehler.chatUnbekannt
        }
        return KurzbefehlAblauf.gelesenAntwort(kandidat)
    }
}
