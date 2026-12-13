import Foundation
import MNCockpit

/// What the service knows about its own Matrix connection at one moment. Facts only; the judgement is
/// `CockpitVerbindungsWache`.
public struct CockpitVerbindungsLage: Equatable, Sendable {
    /// The SDK sync as the service follows it. `getrennt` is the SDK's offline mode: it reconnects on its own.
    public enum Sync: String, Sendable {
        case startet, laeuft, getrennt, fehler, beendet
    }

    public var sync: Sync
    /// Since when `sync` holds.
    public var syncSeit: Date
    /// The room is known and transport and engine run: the service can take orders and send its heartbeat.
    public var laufzeitVollstaendig: Bool
    /// Events that failed to go out in a row, and when the first of them failed. A heartbeat that cannot be sent
    /// is a dead connection even while the sync still claims to run.
    public var sendefehler: Int
    public var ersterSendefehler: Date?
    /// The last event that went out. One after `syncSeit` proves the connection, as does a sync that held.
    public var letzterErfolg: Date?
    /// Runs of the sync that ended within seconds, lately. A server that refuses the session lets the SDK's offline
    /// mode cycle between running and offline many times a second; no single state then lasts long enough to judge.
    public var kurzeLaeufe: Int
    /// Whether the server answered a plain request while the sync was offline. Without a network a new client
    /// cannot help, and rebuilding it would only drop the events the service holds (`CockpitService.backlog`).
    public var serverErreichbar: Bool

    public init(sync: Sync, syncSeit: Date, laufzeitVollstaendig: Bool, sendefehler: Int = 0,
                ersterSendefehler: Date? = nil, letzterErfolg: Date? = nil, kurzeLaeufe: Int = 0,
                serverErreichbar: Bool = false) {
        self.sync = sync
        self.syncSeit = syncSeit
        self.laufzeitVollstaendig = laufzeitVollstaendig
        self.sendefehler = sendefehler
        self.ersterSendefehler = ersterSendefehler
        self.letzterErfolg = letzterErfolg
        self.kurzeLaeufe = kurzeLaeufe
        self.serverErreichbar = serverErreichbar
    }
}

/// The service's watch over its Matrix connection (ARCHITEKTUR §1.2 "eigenes Backoff"). Product 20.11.: a service
/// without a connection stayed that way until someone restarted it by hand. The watch decides from the facts when
/// the connection is dead and when the next reconnect is due: 5 s, 30 s, 5 min, then every 15 min. Pure and without a
/// clock of its own, so the rule is testable; `CockpitDienstCore` feeds it and reconnects.
///
/// A connection counts as back only with proof: a sync that held for `haltezeit` or an event that went out since
/// it started (the SDK reports `running` right before a start fails). The backoff keeps its step until the
/// connection held for `stabilZeit`, so a connection that dies again and again is tried less and less often.
public struct CockpitVerbindungsWache: Equatable, Sendable {
    public enum Befund: Equatable, Sendable {
        case gesund
        /// Not connected yet or not any more, but within the time the SDK or the start may take.
        case abwarten
        /// Dead; the reason is a fixed word for the log.
        case krank(String)
    }

    public enum Schritt: Equatable, Sendable {
        case nichts
        /// Dead, the next reconnect is not due yet.
        case warten(grund: String, nochSekunden: Int)
        /// Reconnect now. `versuch` counts from 1 since the connection died.
        case neuVerbinden(versuch: Int, grund: String)
        /// Healthy again after `versuche` reconnects (0: it recovered on its own).
        case gesundet(versuche: Int)
    }

    /// The pause before the first, second, third reconnect; the last value repeats.
    public static let fristen: [TimeInterval] = [5, 30, 300, 900]
    /// A starting sync (after the service's start or a reconnect) may take this long to run.
    public static let anlauf: TimeInterval = 60
    /// The SDK's offline mode may take this long to find the server again before the service rebuilds its client.
    public static let getrenntGeduld: TimeInterval = 120
    /// A running sync whose room, transport or engine is still missing after this time is dead as well.
    public static let laufzeitGeduld: TimeInterval = 45
    /// Three failed sends over this time: the heartbeat is dead (one tick retries every 20 s).
    public static let sendeGeduld: TimeInterval = 90
    public static let sendefehlerGrenze = 3
    /// A running sync proves the connection after this time, unless an event went out earlier.
    public static let haltezeit: TimeInterval = 60
    /// The backoff starts from its first step again only after the connection held this long.
    public static let stabilZeit: TimeInterval = 600
    /// This many runs that ended within seconds (`CockpitVerbindungsLage.kurzeLaeufe`) are a dead sync.
    public static let flatterGrenze = 5
    /// What the service's status says while the watch reconnects.
    public static let problemText = "Der Cockpit-Dienst hat die Verbindung zum Server verloren und verbindet sich neu."
    /// What the status says while the sync is offline and the server does not answer: no rebuild, the SDK reconnects.
    public static let offlineText = "Der Cockpit-Dienst erreicht den Server nicht. Er verbindet sich von selbst, "
        + "sobald der Server wieder erreichbar ist."

    public private(set) var versuche = 0
    public private(set) var krankSeit: Date?
    private var letzterVersuch: Date?
    private var gesundSeit: Date?

    public init() {}

    /// The Mac slept or the process stood still for `sekunden`: the watch's own times move on by as much, so sleep
    /// counts neither as a stable connection nor as a pause of the backoff.
    public mutating func zeitsprung(um sekunden: TimeInterval) {
        krankSeit = krankSeit?.addingTimeInterval(sekunden)
        letzterVersuch = letzterVersuch?.addingTimeInterval(sekunden)
        gesundSeit = gesundSeit?.addingTimeInterval(sekunden)
    }

    public static func befund(_ lage: CockpitVerbindungsLage, jetzt: Date) -> Befund {
        let dauer = jetzt.timeIntervalSince(lage.syncSeit)
        if lage.kurzeLaeufe >= flatterGrenze { return .krank("sync-flattert") }
        switch lage.sync {
        case .fehler: return .krank("sync-fehler")
        case .beendet: return .krank("sync-beendet")
        case .startet: return dauer > anlauf ? .krank("sync-startet-nicht") : .abwarten
        case .getrennt:
            return dauer > getrenntGeduld && lage.serverErreichbar ? .krank("sync-getrennt") : .abwarten
        case .laeuft: break
        }
        guard lage.laufzeitVollstaendig else { return dauer > laufzeitGeduld ? .krank("raum-fehlt") : .abwarten }
        if lage.sendefehler >= sendefehlerGrenze, let erster = lage.ersterSendefehler,
           jetzt.timeIntervalSince(erster) > sendeGeduld {
            return .krank("herzschlag-tot")
        }
        guard lage.sendefehler == 0 else { return .abwarten }
        let gesendet = lage.letzterErfolg.map { $0 >= lage.syncSeit } ?? false
        return dauer >= haltezeit || gesendet ? .gesund : .abwarten
    }

    /// One look at the connection. The caller reconnects on `.neuVerbinden` and looks again a few seconds later; the
    /// state the reconnect leaves behind (a starting sync) then counts as `abwarten` until it runs or its time is up.
    public mutating func schritt(_ lage: CockpitVerbindungsLage, jetzt: Date) -> Schritt {
        switch Self.befund(lage, jetzt: jetzt) {
        case .gesund:
            if krankSeit != nil {
                krankSeit = nil
                gesundSeit = jetzt
                return .gesundet(versuche: versuche)
            }
            if versuche > 0, let seit = gesundSeit, jetzt.timeIntervalSince(seit) >= Self.stabilZeit {
                versuche = 0
                letzterVersuch = nil
                gesundSeit = nil
            }
            return .nichts
        case .abwarten:
            return .nichts
        case .krank(let grund):
            gesundSeit = nil
            let seit = krankSeit ?? jetzt
            krankSeit = seit
            let frist = Self.fristen[min(versuche, Self.fristen.count - 1)]
            let rest = frist - jetzt.timeIntervalSince(letzterVersuch ?? seit)
            guard rest <= 0 else { return .warten(grund: grund, nochSekunden: Int(rest.rounded(.up))) }
            versuche += 1
            letzterVersuch = jetzt
            return .neuVerbinden(versuch: versuche, grund: grund)
        }
    }
}

/// What the service finds of itself at its start: the configuration file, the session in the keychain and the SDK
/// store belong together (ARCHITEKTUR §1.2).
public enum CockpitDienstStand: Equatable, Sendable {
    /// Never set up, or signed out: nothing is there and nothing is missing.
    case nichtEingerichtet
    case bereit
    /// A part is gone while another stayed. Product 16.11.: the sign-out of the main account removed the service's
    /// folder (configuration and store) and left its keychain entries; from the next start on the service had no
    /// connection and said nothing. The word names the missing part for the log.
    case verloren(String)

    /// A configuration without a session in the keychain counts as `bereit`: a keychain read can fail for a moment
    /// (securityd, product 10.11.), and the start's own retries tell that apart.
    /// A session with its store and no configuration is a setup interrupted before its room existed: the setup's
    /// sign-in resumes it with that session, so nothing is lost.
    public static func lesen(konfiguriert: Bool, sitzung: Bool, speicher: Bool) -> CockpitDienstStand {
        if konfiguriert { return speicher ? .bereit : .verloren("speicher") }
        return sitzung && !speicher ? .verloren("konfiguration") : .nichtEingerichtet
    }

    public var wort: String {
        switch self {
        case .nichtEingerichtet: "nicht-eingerichtet"
        case .bereit: "bereit"
        case .verloren(let teil): "verloren fehlt=\(teil)"
        }
    }

    /// The service's status for Settings › Cockpit. The way back is the setup's sign-in ("Store verloren,
    /// Schlüsselbund da", §1.2): a new start password, the identity stays.
    public static let verlorenText = "Der Stand des Cockpit-Dienstes fehlt auf diesem Mac: Seine Konfiguration oder "
        + "sein Schlüsselspeicher wurde gelöscht, die frühere Anmeldung ist damit unbrauchbar. Der Dienst ist nicht "
        + "verbunden. Richte ihn neu ein: im Admin-Raum ein neues Startpasswort setzen, dann hier anmelden."
}

/// The service's room as one log line: why nothing goes into it (§1.4). A locked room is no failed send and no dead
/// sync, so without this line the log of a service that sends nothing shows a healthy connection. Counts and
/// yes/no only, no IDs.
public enum CockpitRaumMeldung {
    public static func zeile(_ raum: CockpitRoomFacts?) -> String {
        guard let raum else { return "raum fakten=fehlen" }
        if raum.isUsable { return "raum nutzbar=ja" }
        func wort(_ wert: Bool) -> String { wert ? "ja" : "nein" }
        return "raum gesperrt beigetreten=\(raum.joinedMembers) verschluesselt=\(wort(raum.encrypted)) "
            + "ersteller-dienst=\(wort(raum.creatorIsService)) ehemalige=\(wort(raum.hadFormerMembers)) "
            + "fremde=\(wort(raum.foreignMembers)) abgeloest=\(wort(raum.tombstoned))"
    }
}
