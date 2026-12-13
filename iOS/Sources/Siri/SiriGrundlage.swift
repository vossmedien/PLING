import Foundation
import Intents
import MNIntents
import MNMatrix
import UIKit

/// P2 groundwork for SiriKit on the iPhone: the intents the app answers, the handler the app delegate returns, the
/// one place that asks for Siri authorization, and the DEBUG counter for lab runs. The answers themselves (send,
/// read out, mark read) are `SiriNachrichtenHandler` (A-35, A-38).
enum SiriGrundlage {
    /// The three message intents `SiriNachrichtenHandler` answers; the same names stand in `project.yml`.
    static let intentNamen = [
        "INSendMessageIntent",
        "INSearchForMessagesIntent",
        "INSetMessageAttributeIntent",
    ]

    /// The switch's stored choice. Off unless the user turns it on; nothing asks Siri before that.
    static let schalterSchluessel = "siri.aktiv"

    static var aktiv: Bool {
        get { UserDefaults.standard.bool(forKey: schalterSchluessel) }
        set {
            UserDefaults.standard.set(newValue, forKey: schalterSchluessel)
            // A-36: the vocabulary exists only while Siri may be used; off clears it, on fills it from the chats.
            if newValue, let anbindung = KurzbefehlZentrale.anbindung {
                SiriSpende.vokabularAktualisieren(anbindung.verzeichnis)
            } else {
                SiriSpende.vokabularLeeren()
            }
        }
    }

    /// The system's answer without a prompt. `INPreferences` only exists on iOS; this target is iPhone-only.
    /// The lab apps carry no Siri entitlement and `INPreferences` throws without it, so they report "not asked". An
    /// unsigned simulator build has none either (`SiriBerechtigung`): opening the settings ended the app with
    /// `NSInternalInconsistencyException` (8.11.2026). Siri cannot be used there, so it reports "restricted".
    static var status: INSiriAuthorizationStatus {
        #if LABOR
        .notDetermined
        #else
        SiriBerechtigung.vorhanden ? INPreferences.siriAuthorizationStatus() : .restricted
        #endif
    }

    /// The visible state of the switch: asked, allowed, refused or restricted.
    static func statusText(_ status: INSiriAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "Nicht gefragt"
        case .restricted: return "Eingeschränkt"
        case .denied: return "Verweigert"
        case .authorized: return "Erlaubt"
        @unknown default: return "Unbekannt"
        }
    }

    /// Asks the system only when the user switches Siri on. The answer comes back on the main actor.
    /// Without the entitlement there is nothing to ask: the switch goes back off with "restricted".
    static func frageAutorisierung(_ fertig: @escaping (INSiriAuthorizationStatus) -> Void) {
        guard SiriBerechtigung.vorhanden else {
            Task { @MainActor in fertig(.restricted) }
            return
        }
        INPreferences.requestSiriAuthorization { status in
            Task { @MainActor in fertig(status) }
        }
    }

    /// What the app delegate hands SiriKit. Returning `nil` for anything else mirrors Apple's rule that SiriKit
    /// only calls this for intents the app declares.
    @MainActor
    static func handler(fuer intent: INIntent) -> Any? {
        #if DEBUG
        SiriZaehler.zaehleHandler()
        #endif
        // The app's own switch is the opt-out even after iOS granted Siri: no handler, so Siri cannot send anything.
        guard aktiv else {
            #if DEBUG
            SiriZaehler.zaehleAbgewiesen()
            #endif
            return nil
        }
        switch intent {
        case is INSendMessageIntent, is INSearchForMessagesIntent, is INSetMessageAttributeIntent:
            return SiriNachrichtenHandler()
        default:
            return nil
        }
    }
}

#if DEBUG
/// Lab only: how often the app delegate's `application(_:handlerFor:)` ran. The lab build shows it in the Siri
/// section, so a simulator run can prove the wiring without Siri (which only runs on a device).
enum SiriZaehler {
    static let schluessel = "siri.labor.handlerAufrufe"
    static let abgewiesenSchluessel = "siri.labor.abgewiesen"

    static var stand: Int { UserDefaults.standard.integer(forKey: schluessel) }
    static var abgewiesen: Int { UserDefaults.standard.integer(forKey: abgewiesenSchluessel) }

    static func zuruecksetzen() {
        UserDefaults.standard.set(0, forKey: schluessel)
        UserDefaults.standard.set(0, forKey: abgewiesenSchluessel)
    }

    static func zaehleHandler() { UserDefaults.standard.set(stand + 1, forKey: schluessel) }

    static func zaehleAbgewiesen() { UserDefaults.standard.set(abgewiesen + 1, forKey: abgewiesenSchluessel) }
}
#endif
