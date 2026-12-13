import Foundation
import Intents
import os
import MNIntents
import MNMatrix

/// A-36 (P3b): what Pling tells the system so Siri understands names and suggests the right chat. Only while the
/// Siri switch is on. The vocabulary holds chat names; an outgoing donation holds the recipient and the room, never
/// the text (`content: nil`; a source test in MNIntentsTests guards every donation in the app). Sign-out and the
/// switch going off clear both (`SignOutCleanup`, `SiriGrundlage.aktiv`).
@MainActor
enum SiriSpende {
    private static let log = Logger(subsystem: "org.example.pling.source", category: "siri")
    private static var meldungGeloggt = false

    static var berechtigt: Bool { SiriBerechtigung.vorhanden }

    /// One log line per run when the entitlement is missing, never any content.
    private static func ohneBerechtigung() -> Bool {
        let urteil = SiriSpendeWache.urteil(schalterAn: SiriGrundlage.aktiv, berechtigung: berechtigt)
        guard urteil == .ohneBerechtigung else { return false }
        if !meldungGeloggt {
            meldungGeloggt = true
            log.notice("\(SiriSpendeWache.logZeile, privacy: .public)")
        }
        return true
    }

    static func vokabularAktualisieren(_ verzeichnis: SiriVerzeichnis) {
        guard !ohneBerechtigung() else { return }
        guard SiriGrundlage.aktiv else { vokabularLeeren(); return }
        let namen = SiriVokabularRegel.namen(verzeichnis)
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: namen.kontakte), of: .contactName)
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: namen.gruppen), of: .contactGroupName)
        #if DEBUG
        SiriSpendeLabor.vermerke(vokabular: namen.kontakte + namen.gruppen)
        #endif
    }

    static func vokabularLeeren() {
        guard !ohneBerechtigung() else { return }
        INVocabulary.shared().removeAllVocabularyStrings()
        #if DEBUG
        SiriSpendeLabor.vermerke(vokabular: [])
        #endif
    }

    /// After a send from the app or a shortcut: who and where, so Siri can suggest this chat next time.
    static func ausgehend(_ ziel: SiriKandidat) {
        guard !ohneBerechtigung(), SiriGrundlage.aktiv else { return }
        let empfaenger = INPerson(personHandle: INPersonHandle(value: ziel.roomID, type: .unknown),
                                  nameComponents: nil, displayName: ziel.auswahllabel, image: nil,
                                  contactIdentifier: nil, customIdentifier: ziel.roomID)
        let intent = INSendMessageIntent(recipients: ziel.istDirekt ? [empfaenger] : [],
                                         outgoingMessageType: .outgoingMessageText,
                                         content: nil,
                                         speakableGroupName: ziel.istDirekt ? nil : INSpeakableString(spokenPhrase: ziel.anzeigename),
                                         conversationIdentifier: ziel.roomID,
                                         serviceName: nil, sender: nil, attachments: nil)
        let interaktion = INInteraction(intent: intent, response: nil)
        interaktion.direction = .outgoing
        interaktion.donate(completion: nil)
        #if DEBUG
        SiriSpendeLabor.vermerke(spende: intent)
        #endif
    }
}

#if DEBUG
/// Lab only: what the last donation and the vocabulary held, so the simulator lab can read the fields from the app's
/// preferences (the system's donation store is not readable). Invented lab chats only.
enum SiriSpendeLabor {
    static let vokabularSchluessel = "siri.labor.vokabular"
    static let spendeSchluessel = "siri.labor.letzteSpende"

    static func vermerke(vokabular: [String]) {
        UserDefaults.standard.set(vokabular.joined(separator: "|"), forKey: vokabularSchluessel)
    }

    static func vermerke(spende intent: INSendMessageIntent) {
        let inhalt = intent.content == nil ? "leer" : "TEXT"
        let felder = "raum=\(intent.conversationIdentifier ?? "-") empfaenger=\(intent.recipients?.count ?? 0) inhalt=\(inhalt)"
        UserDefaults.standard.set(felder, forKey: spendeSchluessel)
    }
}
#endif
