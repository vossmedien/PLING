import Foundation
import Intents
import MNAccess
import MNIntents
import MNMatrix

/// A-35 (P3a) and A-38 (P5): Pling's answer to SiriKit's three message intents on the iPhone. This class only
/// translates between `Intents` and `SiriNachrichtenAblauf` (MNIntents), where the rules live and are unit-tested:
/// recipients through `SiriVerzeichnis` with a choice per service, sending through the app's own send path, reading
/// through the receipt-free port, "als gelesen" only in Pling. Every step that needs the chats waits at most
/// `SiriNachrichtenAblauf.frist`; a cold start that takes longer answers `failureRequiringAppLaunch`.
///
/// The methods are the async forms of the SiriKit protocols. They read the intent's plain values here and hand only
/// those to the main actor, so no `INIntent` crosses an isolation boundary.
final class SiriNachrichtenHandler: NSObject, INSendMessageIntentHandling, INSearchForMessagesIntentHandling,
    INSetMessageAttributeIntentHandling {

    // MARK: - Senden (INSendMessageIntent)

    func resolveRecipients(for intent: INSendMessageIntent) async -> [INSendMessageRecipientResolutionResult] {
        switch await Self.empfaengerAntwort(intent) {
        case .unveraendert(let personen): return personen.map { .success(with: $0) }
        case .erfolg(let person): return [.success(with: person)]
        case .auswahl(let personen): return [.disambiguation(with: personen)]
        case .abgelehnt(let anzahl): return (0..<anzahl).map { _ in .unsupported(forReason: .noValidHandle) }
        case .fehlt: return [.needsValue()]
        case .gruppe: return []
        }
    }

    /// SiriKit's resolution results expose nothing to read back, so the decision is a value of its own; the lab
    /// (`laborAblauf`) checks it, `resolveRecipients` only wraps it.
    enum EmpfaengerAntwort {
        /// The chats are not there in time: keep what Siri heard; `confirm` answers "open Pling", nothing is sent.
        case unveraendert([INPerson])
        case erfolg(INPerson)
        case auswahl([INPerson])
        case abgelehnt(Int)
        case fehlt
        /// A group is addressed by its name (`resolveSpeakableGroupName`), not by a recipient.
        case gruppe
    }

    static func empfaengerAntwort(_ intent: INSendMessageIntent) async -> EmpfaengerAntwort {
        let personen = intent.recipients ?? []
        let chat = konversation(intent)
        guard !personen.isEmpty || chat != nil else {
            return intent.speakableGroupName == nil ? .fehlt : .gruppe
        }
        let dienst = SiriNachrichtenAblauf.dienst(intent.serviceName)
        guard let ergebnis = await empfaenger(personen.map(angabe), gruppe: nil, dienst: dienst,
                                              konversation: chat) else {
            return .unveraendert(personen)
        }
        switch ergebnis {
        case .erfolg(let kandidat): return .erfolg(person(kandidat))
        case .auswahl(let kandidaten): return .auswahl(kandidaten.map(person))
        case .abgelehnt: return .abgelehnt(personen.count)
        case .fehlt: return .fehlt
        }
    }

    func resolveSpeakableGroupName(for intent: INSendMessageIntent) async -> INSpeakableStringResolutionResult {
        // An answer names its chat in `conversationIdentifier` (Review M1); the group name then decides nothing.
        guard let gruppe = intent.speakableGroupName, (intent.recipients ?? []).isEmpty, Self.konversation(intent) == nil
        else { return .notRequired() }
        let dienst = SiriNachrichtenAblauf.dienst(intent.serviceName)
        // A group Pling offered in a choice comes back with its room ID as vocabulary identifier.
        let gewaehlt = gruppe.vocabularyIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        let angaben = gewaehlt.map { [SiriEmpfaengerAngabe(name: gruppe.spokenPhrase, kennung: $0)] } ?? []
        guard let ergebnis = await Self.empfaenger(angaben, gruppe: gewaehlt == nil ? gruppe.spokenPhrase : nil,
                                                   dienst: dienst) else {
            return .success(with: gruppe)
        }
        switch ergebnis {
        case .erfolg(let kandidat): return .success(with: Self.gruppenname(kandidat))
        case .auswahl(let kandidaten): return .disambiguation(with: kandidaten.map(Self.gruppenname))
        case .abgelehnt: return .unsupported()
        case .fehlt: return .needsValue()
        }
    }

    func resolveContent(for intent: INSendMessageIntent) async -> INStringResolutionResult {
        let text = (intent.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .needsValue() : .success(with: text)
    }

    func confirm(intent: INSendMessageIntent) async -> INSendMessageIntentResponse {
        let ergebnis = await Self.senden(intent, pruefe: true)
        switch ergebnis {
        case .bereit: return INSendMessageIntentResponse(code: .ready, userActivity: nil)
        default: return Self.antwort(ergebnis)
        }
    }

    func handle(intent: INSendMessageIntent) async -> INSendMessageIntentResponse {
        Self.antwort(await Self.senden(intent, pruefe: false))
    }

    // MARK: - Vorlesen (INSearchForMessagesIntent)

    func handle(intent: INSearchForMessagesIntent) async -> INSearchForMessagesIntentResponse {
        let attribute = intent.attributes
        let kalender = Calendar.current
        let anfrage = SiriLeseanfrage(
            // "Lies meine Nachrichten" asks for the unread ones; only an explicit "read" attribute widens it.
            nurUngelesen: attribute.contains(.unread) || !attribute.contains(.read),
            chats: intent.conversationIdentifiers ?? [],
            absender: (intent.senders ?? []).map(\.displayName).filter { !$0.isEmpty },
            gruppen: (intent.speakableGroupNames ?? []).map(\.spokenPhrase),
            kennungen: intent.identifiers ?? [],
            seit: intent.dateTimeRange?.startDateComponents.flatMap { kalender.date(from: $0) },
            bis: intent.dateTimeRange?.endDateComponents.flatMap { kalender.date(from: $0) })
        switch await SiriNachrichtenAblauf.lesen(anfrage) {
        case .appStarten:
            return INSearchForMessagesIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        case .nachrichten(let nachrichten):
            let antwort = INSearchForMessagesIntentResponse(code: .success, userActivity: nil)
            antwort.messages = nachrichten.map(Self.message)
            return antwort
        }
    }

    // MARK: - Als gelesen (INSetMessageAttributeIntent)

    func resolveAttribute(for intent: INSetMessageAttributeIntent) async -> INMessageAttributeResolutionResult {
        switch intent.attribute {
        case .read: return .success(with: .read)
        case .unknown: return .needsValue()
        default: return .unsupported()
        }
    }

    func handle(intent: INSetMessageAttributeIntent) async -> INSetMessageAttributeIntentResponse {
        // Only "read", and only in Pling (user decision 3.11.2026): no receipt, no read marker to any service.
        guard intent.attribute == .read else {
            return INSetMessageAttributeIntentResponse(code: .failureMessageAttributeNotSet, userActivity: nil)
        }
        switch await SiriNachrichtenAblauf.markieren(intent.identifiers ?? []) {
        case .gesetzt: return INSetMessageAttributeIntentResponse(code: .success, userActivity: nil)
        // Review M2: chats Siri did not read completely stay unread, so "done" would be wrong.
        case .teilweise: return INSetMessageAttributeIntentResponse(code: .failure, userActivity: nil)
        case .nichtGefunden: return INSetMessageAttributeIntentResponse(code: .failureMessageNotFound, userActivity: nil)
        case .appStarten: return INSetMessageAttributeIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        }
    }

    // MARK: - Übersetzung

    /// The room ID Pling handed out travels in `customIdentifier`; a person Siri built from speech has none.
    private static func angabe(_ person: INPerson) -> SiriEmpfaengerAngabe {
        SiriEmpfaengerAngabe(name: person.displayName, kennung: person.customIdentifier)
    }

    /// One chat as Siri shows and reads it: the label carries the service ("Anna · WhatsApp"), the room ID stays in
    /// `customIdentifier`. A person is never one contact across services.
    static func person(_ kandidat: SiriKandidat) -> INPerson {
        INPerson(personHandle: INPersonHandle(value: kandidat.roomID, type: .unknown), nameComponents: nil,
                 displayName: kandidat.auswahllabel, image: nil, contactIdentifier: nil,
                 customIdentifier: kandidat.roomID)
    }

    private static func gruppenname(_ kandidat: SiriKandidat) -> INSpeakableString {
        INSpeakableString(vocabularyIdentifier: kandidat.roomID, spokenPhrase: kandidat.auswahllabel,
                          pronunciationHint: nil)
    }

    /// `nil` when the chats did not arrive within the deadline.
    @MainActor
    private static func empfaenger(_ angaben: [SiriEmpfaengerAngabe], gruppe: String?,
                                   dienst: Network?, konversation: String? = nil) async -> SiriEmpfaengerErgebnis? {
        guard let anbindung = try? await SiriNachrichtenAblauf.zentrale() else { return nil }
        return SiriNachrichtenAblauf.empfaenger(angaben, gruppe: gruppe, dienst: dienst, konversation: konversation,
                                                in: anbindung.verzeichnis)
    }

    /// The chat an answer belongs to: the room ID Pling put on the message Siri read out.
    static func konversation(_ intent: INSendMessageIntent) -> String? {
        intent.conversationIdentifier.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A chosen group comes back as a speakable string whose identifier is the room ID.
    private static func senden(_ intent: INSendMessageIntent, pruefe: Bool) async -> SiriSendeErgebnis {
        var angaben = (intent.recipients ?? []).map(angabe)
        var gruppe = intent.speakableGroupName?.spokenPhrase
        if angaben.isEmpty, let name = intent.speakableGroupName, let raum = name.vocabularyIdentifier, !raum.isEmpty {
            angaben = [SiriEmpfaengerAngabe(name: name.spokenPhrase, kennung: raum)]
            gruppe = nil
        }
        return await SiriNachrichtenAblauf.senden(intent.content, an: angaben, gruppe: gruppe,
                                                  dienst: SiriNachrichtenAblauf.dienst(intent.serviceName),
                                                  konversation: konversation(intent), pruefe: pruefe)
    }

    /// The sent message is named by chat only (`content: nil`): the system keeps handled interactions, and the text
    /// it already has from the utterance need not travel back a second time (`SiriDatenschutzQuelltest`).
    private static func antwort(_ ergebnis: SiriSendeErgebnis) -> INSendMessageIntentResponse {
        switch ergebnis {
        case .gesendet(let kandidat):
            let antwort = INSendMessageIntentResponse(code: .success, userActivity: nil)
            antwort.sentMessages = [INMessage(identifier: UUID().uuidString, conversationIdentifier: kandidat.roomID,
                                              content: nil, dateSent: Date(), sender: nil,
                                              recipients: [person(kandidat)], groupName: nil, messageType: .text,
                                              serviceName: kandidat.netzwerk.displayName)]
            return antwort
        case .appStarten: return INSendMessageIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        case .bereit, .fehlgeschlagen: return INSendMessageIntentResponse(code: .failure, userActivity: nil)
        }
    }

    /// What Siri reads: cleaned sender and text from the core, the chat name cleaned the same way, the kind only.
    /// An answer goes back through `conversationIdentifier` (Review M1). Only a direct chat's sender carries its room
    /// ID; a group member's never does, so "Schreib Bob" after a group read-out cannot land in the group (W2-G4b N3).
    static func message(_ nachricht: SiriGeleseneNachricht) -> INMessage {
        let absender = INPerson(personHandle: INPersonHandle(value: nil, type: .unknown), nameComponents: nil,
                                displayName: nachricht.absender, image: nil, contactIdentifier: nil,
                                customIdentifier: nachricht.chat.istDirekt ? nachricht.chat.roomID : nil)
        let gruppe = nachricht.chat.istDirekt ? nil : INSpeakableString(spokenPhrase: nachricht.chatname)
        return INMessage(identifier: nachricht.kennung, conversationIdentifier: nachricht.chat.roomID,
                         content: nachricht.text, dateSent: nachricht.zeit, sender: absender, recipients: nil,
                         groupName: gruppe, messageType: art(nachricht.art),
                         serviceName: nachricht.chat.netzwerk.displayName)
    }

    private static func art(_ art: MNAccess.MessageKind) -> INMessageType {
        switch art {
        case .text, .notice, .emote, .redacted, .undecryptable, .other: .text
        case .image: .mediaImage
        case .video: .mediaVideo
        case .audio: .mediaAudio
        case .file: .file
        case .location: .mediaLocation
        case .sticker: .sticker
        case .poll: .text
        }
    }
}
