#if os(macOS)
import Foundation
import MNCore
import WebKit

/// The sign-in state read from the main page's address (`WebAnmeldeRegel`) and its confirmation wait (#73, #74, #76).
extension WebAccountSession {
    /// Applies what the main page's address says about the sign-in (`WebAnmeldeRegel`). Only the address is read.
    /// A sign-in page and an app page count once the address stayed there. Another page of the service clears a
    /// signed-out state the same way, so a service without app address does not stay signed out after a new sign-in.
    /// A sign-in page the page left again counts only when the page went on to a foreign host, not when it is back
    /// on an own page.
    func pruefeAnmeldung(_ url: URL?) {
        guard let neu = WebAnmeldeRegel.stand(url: url, serviceID: account.serviceID,
                                              kontoHost: account.startURL?.host) else {
            // A foreign page says nothing, but it is no return either: an own step after the sign-in page may lead
            // on to a sign-in host the rule does not know, and the waiting logout then counts.
            anmeldeseiteVerlassen = false
            return
        }
        anmeldePruefungen += 1
        switch neu {
        case .unbekannt where anmeldung != .abgemeldet:
            // Another own page says nothing new. After a waiting sign-in page it decides when the wait ends.
            if ausstehendeAnmeldung?.stand == .abgemeldet {
                anmeldeseiteVerlassen = true
            } else {
                ausstehendeAnmeldung = nil
            }
        case .abgemeldet where anmeldung == .abgemeldet, .angemeldet where anmeldung == .angemeldet:
            ausstehendeAnmeldung = nil
        case .abgemeldet, .angemeldet, .unbekannt:
            anmeldeseiteVerlassen = false
            let nummer = anmeldePruefungen
            ausstehendeAnmeldung = (nummer, neu)
            warteAufBestaetigung(nummer, runde: 0)
        }
    }

    /// How often a still loading page starts the wait over before the address counts anyway.
    static let anmeldeVerlaengerungen = 3

    /// The wait runs on the suspending clock: a Mac that sleeps through it does not skip it (#76).
    private func warteAufBestaetigung(_ nummer: Int, runde: Int) {
        let warten = anmeldeBestaetigung
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: warten, clock: SuspendingClock())
            self?.bestaetigeAnmeldung(nummer, runde: runde)
        }
    }

    /// Takes the waiting state when no later address replaced it meanwhile. A page that still loads when the wait
    /// ends is on its way somewhere: a slow pass through the sign-in address on a busy Mac or a slow network is no
    /// logout, so the wait starts over a bounded number of times (#76).
    func bestaetigeAnmeldung(_ nummer: Int, runde: Int = 0) {
        guard let ausstehend = ausstehendeAnmeldung, ausstehend.nummer == nummer else { return }
        if runde < Self.anmeldeVerlaengerungen, seiteLaedt?() ?? webView?.isLoading ?? false {
            warteAufBestaetigung(nummer, runde: runde + 1)
            return
        }
        ausstehendeAnmeldung = nil
        if ausstehend.stand == .abgemeldet, anmeldeseiteVerlassen { return }
        setzeAnmeldung(ausstehend.stand)
    }

    private func setzeAnmeldung(_ neu: WebAnmeldeStand) {
        guard neu != anmeldung else { return }
        let vorher = anmeldung
        let melden = WebAnmeldeRegel.meldet(vorher: vorher, neu: neu)
            && angemeldetSeit.map { uhr().timeIntervalSince($0) >= WebAnmeldeRegel.meldeSchwelle } ?? true
        angemeldetSeit = neu == .angemeldet ? uhr() : nil
        anmeldung = neu
        anmeldeMerker.merke(neu, konto: account.id)
        onAnmeldung?(self, vorher, melden)
    }
}
#endif
