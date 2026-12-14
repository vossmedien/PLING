import Foundation

/// The bridges write their step instructions in English and in Markdown. This is the one place that turns them into
/// what a person reads: German where the sentence is known, and Markdown shown as formatting instead of raw `**`.
///
/// The known sentences are copied from the bridge sources Pling runs (mautrix-twitter `d4c7abc`
/// `pkg/connector/login.go`, beeper/reddit `62e8dec` `pkg/connector/login.go`, mautrix-linkedin
/// `pkg/connector/login_password.go`). A sentence the table does not know stays as the bridge wrote it: a wrong
/// guess would tell the person something the bridge did not say.
public enum BridgeText {
    /// Exact paragraphs. The bridges join an error line and the body with an empty line, so each paragraph is looked
    /// up on its own.
    private static let known: [String: String] = [
        // mautrix-twitter
        "To retrieve your encrypted messages, please enter your passcode below. For more information see: https://help.x.com/en/using-x/about-chat":
            "Gib deine X-Chat-PIN ein, damit die Bridge deine verschlüsselten Nachrichten abrufen kann. Mehr dazu: https://help.x.com/en/using-x/about-chat",
        "No PIN code is registered yet. Create your X Chat PIN below.":
            "Für dieses Konto gibt es noch keine X-Chat-PIN. Lege sie hier fest.",
        "Invalid passcode.": "Die PIN stimmt nicht.",
        "The request did not complete on this device. Please try again.":
            "Die Anfrage wurde auf diesem Gerät nicht abgeschlossen. Versuche es erneut.",
        "Enter your X username, email, or phone number and password.":
            "Gib deinen X-Benutzernamen, deine E-Mail-Adresse oder Telefonnummer und dein Passwort ein.",
        "X needs additional verification for this login.": "X verlangt für diese Anmeldung eine zusätzliche Bestätigung.",
        "Enter the phone number associated with your X account.": "Gib die Telefonnummer deines X-Kontos ein.",
        "Enter the verification code from X.": "Gib den Bestätigungscode von X ein.",
        "Choose how to verify this X login.": "Wähle, wie du diese X-Anmeldung bestätigst.",
        "Preparing X login.": "Die X-Anmeldung wird vorbereitet.",
        "Generating an X browser token for this login.": "Für diese Anmeldung wird ein X-Browser-Token erzeugt.",
        // beeper/reddit
        "Enter your Reddit username and password.": "Gib deinen Reddit-Benutzernamen und dein Passwort ein.",
        "Verifying with Reddit…": "Reddit prüft die Anmeldung …",
        "Enter the 6-digit code from your authenticator app.": "Gib den sechsstelligen Code aus deiner Authenticator-App ein.",
        // mautrix-linkedin
        "LinkedIn sent a sign-in request to your LinkedIn app. Approve it there, or choose another verification method.":
            "LinkedIn hat eine Anmeldeanfrage an deine LinkedIn-App geschickt. Bestätige sie dort oder wähle einen anderen Weg.",
        "Open the LinkedIn app on your phone and approve this sign-in. To use another verification method, go back.":
            "Öffne die LinkedIn-App auf dem Handy und bestätige diese Anmeldung. Für einen anderen Weg geh zurück.",
    ]

    /// `Invalid passcode. You have 3 guesses remaining.` (mautrix-twitter, `login.go` around the Juicebox recovery).
    private static let guessesLeft = try? NSRegularExpression(pattern: #"^Invalid passcode\. You have (\d+) guess(?:es)? remaining\.$"#)

    /// The German text of a bridge instruction, paragraph by paragraph. Unknown paragraphs stay unchanged.
    public static func german(_ text: String) -> String {
        text.components(separatedBy: "\n\n").map(paragraph).joined(separator: "\n\n")
    }

    private static func paragraph(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = known[trimmed] { return hit }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let match = guessesLeft?.firstMatch(in: trimmed, range: range),
           let count = Range(match.range(at: 1), in: trimmed).flatMap({ Int(trimmed[$0]) }) {
            return "Die PIN stimmt nicht. Du hast noch \(count) \(count == 1 ? "Versuch" : "Versuche")."
        }
        return text
    }

    /// The text with its inline Markdown (`**fett**`, `*kursiv*`, `` `code` ``, links) as formatting. Line breaks stay;
    /// text that is not valid Markdown is shown as it is.
    public static func formatted(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
