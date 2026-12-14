#if os(macOS)
import Foundation
import MatrixRustSDK
import MNAccess
import MNCockpit
import MNCockpitMatrix

/// The Mac service of the cockpit chat (ARCHITEKTUR §1.2): the service account, the encrypted room, the engine
/// and the Cockpit port, steered over the local socket. The product binary and the lab run exactly this code;
/// they differ only in the secrets store, the socket's peer check and the Cockpit port they pass in.
public actor CockpitDienstCore {
    public struct Environment: Sendable {
        public var stateDirectory: URL
        public var secrets: any SecretStorage
        /// Builds the Cockpit port with the control token (or none). Product: the stdio helper; lab: a fake.
        public var makePort: @Sendable (_ token: String?, _ sourceThreadID: String, _ stateDirectory: URL) -> any CockpitPort
        public var tickInterval: Duration
        public var engine: CockpitEngine.Configuration
        /// How long the service waits for a coupling step before it gives up.
        public var couplingTimeout: Duration
        /// Product: exit so launchd's KeepAlive restarts the process. Lab: record the exit without killing its host.
        public var failedStart: @Sendable (Int32) -> Void
        /// How long the conversation list waits after new pins, so the app that sent them follows the room first.
        public var announcementDelay: Duration
        /// Lab only: runs when the device check of `koppeln_ohne_sas` is done and its result not yet applied, so the
        /// lab can change the service in exactly that window. Product: nothing.
        public var nachGeraetePruefung: @Sendable () async -> Void
        /// One line per event into the service's log (`DienstProtokoll`). Product: the file under `~/Library/Logs`;
        /// lab and tests: nothing unless they pass a sink. Never a secret or a message, see `CockpitDienstCore.melde`.
        public var log: @Sendable (String) -> Void
        /// How often the service looks at its own connection (`CockpitVerbindungsWache`).
        public var wachIntervall: Duration
        /// Whether the homeserver answers a plain request; asked only while the sync is offline for long.
        public var serverErreichbar: @Sendable (_ homeserver: String) async -> Bool

        public init(stateDirectory: URL, secrets: any SecretStorage,
                    makePort: @escaping @Sendable (String?, String, URL) -> any CockpitPort,
                    tickInterval: Duration = .seconds(20), engine: CockpitEngine.Configuration = .init(),
                    couplingTimeout: Duration = CockpitKopplungsFrist.dienstSchritt,
                    failedStart: @escaping @Sendable (Int32) -> Void = { exit($0) },
                    announcementDelay: Duration = .seconds(30),
                    nachGeraetePruefung: @escaping @Sendable () async -> Void = {},
                    log: @escaping @Sendable (String) -> Void = { _ in },
                    wachIntervall: Duration = .seconds(5),
                    serverErreichbar: @escaping @Sendable (String) async -> Bool = { await CockpitDienstCore.antwortet($0) }) {
            self.stateDirectory = stateDirectory
            self.secrets = secrets
            self.makePort = makePort
            self.tickInterval = tickInterval
            self.engine = engine
            self.couplingTimeout = couplingTimeout
            self.failedStart = failedStart
            self.announcementDelay = announcementDelay
            self.nachGeraetePruefung = nachGeraetePruefung
            self.log = log
            self.wachIntervall = wachIntervall
            self.serverErreichbar = serverErreichbar
        }
    }

    private let environment: Environment
    private let account: CockpitServiceAccount
    private let store: CockpitStore
    private var config: CockpitDienstConfig?
    private var client: Client?
    private var sync: SyncService?
    private var transport: MatrixCockpitTransport?
    private var engine: CockpitEngine?
    private var service: CockpitService?
    private var port: (any CockpitPort)?
    /// The SAS window; it restarts the client through `restartClient` when a coupling ends without success (N1).
    private lazy var coupling = CockpitKopplung { [weak self] coupled in try await self?.restartClient(coupled: coupled) }
    /// The runtime's problem (start, missing room); it holds until the runtime starts again.
    private var problem: String?
    /// The last failed socket call; the next call clears it, so an old failure never outlives a step that worked.
    private var aufrufProblem: String?
    /// Counts the pins calls, see `announceSoon`.
    private var announcementTicket = 0
    /// The connection's own trouble (dead sync, dead heartbeat) while the watch reconnects; nil once it is back.
    private var verbindungsProblem: String?
    /// The sync is offline for long and the server does not answer (`CockpitVerbindungsWache.offlineText`).
    private var offlineHinweis: String?
    /// The watch over the Matrix connection and what it reads: the sync's state with the time it changed, followed
    /// through `syncHandle` in the order the SDK reports it. `syncGeneration` drops reports of a sync already stopped.
    private var wache = CockpitVerbindungsWache()
    private var wachTask: Task<Void, Never>?
    private var syncZustand = CockpitVerbindungsLage.Sync.startet
    private var syncSeit = Date()
    private var syncGeneration = 0
    private var syncHandle: TaskHandle?
    private var syncLeser: Task<Void, Never>?
    /// The reconnect in flight. Socket calls and restarts of the client wait for it; it starts only while none of
    /// them runs (`laufendeAufrufe`, `umbauten`), so two never rebuild the client at once.
    private var heilung: Task<Void, Never>?
    private var laufendeAufrufe = 0
    private var umbauten = 0
    /// The server refused the session (`CockpitAnmeldungBeobachter`): a new client with the same session cannot
    /// help, so the watch stops rebuilding until the service is signed in anew.
    private var sitzungAbgelehnt = false
    private var anmeldungHandle: TaskHandle?
    /// When a run of the sync ended within seconds, for the last two minutes (`CockpitVerbindungsLage.kurzeLaeufe`).
    private var kurzeLaeufe: [Date] = []
    /// The watch's last look, and the time from which failed sends count. After a sleep of the Mac both start anew:
    /// hours of sleep are no hours without a connection.
    private var letzterBlick = Date()
    private var sendeBasis = Date.distantPast
    private var letztePruefung: (zeit: Date, erreichbar: Bool)?
    /// At most `syncZeilenJeMinute` sync lines per minute; a cycling sync would wash everything else out of the log.
    private var syncLog = (fenster: Date(), zahl: 0, unterdrueckt: 0)
    private static let syncZeilenJeMinute = 12
    /// What the log last said, so a state is written when it changes, not every look.
    private var gemeldet = Gemeldet()

    private struct Gemeldet {
        var krank: String?
        var sendefehler = false
        var herzschlaege = 0
        var cockpit: String?
        var ueberblick = Date()
        var erreichbar: Bool?
        var raum: String?
    }

    public init(environment: Environment) {
        self.environment = environment
        account = CockpitServiceAccount(storeDirectory: environment.stateDirectory.appendingPathComponent("matrix"),
                                        secrets: environment.secrets)
        store = CockpitStore(paths: CockpitPaths(directory: environment.stateDirectory.appendingPathComponent("zustand")),
                             secrets: environment.secrets)
        config = Self.readConfig(environment.stateDirectory)
    }

    private var configURL: URL { environment.stateDirectory.appendingPathComponent("dienst.json") }

    private static func readConfig(_ directory: URL) -> CockpitDienstConfig? {
        (try? Data(contentsOf: directory.appendingPathComponent("dienst.json")))
            .flatMap { try? JSONDecoder().decode(CockpitDienstConfig.self, from: $0) }
    }

    private func saveConfig() throws {
        try FileManager.default.createDirectory(at: environment.stateDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let config else {
            try? FileManager.default.removeItem(at: configURL)
            return
        }
        try JSONEncoder().encode(config).write(to: configURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    // MARK: - Lifetime

    /// After a (re)start: with a stored configuration and session the service resumes on its own.
    public func start() async {
        starteWache()
        let stand = CockpitDienstStand.lesen(konfiguriert: config != nil, sitzung: account.hasSession,
                                             speicher: storeVorhanden)
        melde("start stand=\(stand.wort)")
        switch stand {
        case .nichtEingerichtet:
            return
        case .verloren:
            // Product 16.11.: a clean-up removed the service's folder, the keychain kept its session. Without its
            // store the session names a device whose keys are gone (see `signIn`), so nothing is restored: the
            // service says what is missing and waits for the new setup, which signs in anew.
            config = nil
            problem = CockpitDienstStand.verlorenText
            return
        case .bereit:
            break
        }
        guard let config else { return }
        // A temporarily unreadable keychain must recover without logging out, replacing keys or wiping the store.
        // Three attempts, 2 s apart; the last pause also leaves the problem readable over the already open socket.
        for versuch in 1...3 {
            do {
                guard let restored = try await account.restore(coupled: config.coupled) else {
                    throw CockpitAccountError.notSignedIn
                }
                client = restored
                melde("anmeldung sitzung=wiederhergestellt gekoppelt=\(config.coupled)")
                try await startRuntime()
                return
            } catch {
                problem = "Der Cockpit-Dienst konnte nicht starten. " + CockpitFehlerMeldung.aus(error).text
                melde("start versuch=\(versuch) gescheitert \(Self.fehlerText(error))")
                await shutdown()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        melde("start aufgegeben, der Prozess endet für einen neuen Start durch launchd")
        environment.failedStart(1)
    }

    public func shutdown() async {
        await stopEngine()
        syncGeneration += 1
        syncHandle?.cancel()
        syncHandle = nil
        syncLeser?.cancel()
        syncLeser = nil
        anmeldungHandle?.cancel()
        anmeldungHandle = nil
        setzeSync(.startet)
        await sync?.stop()
        sync = nil
        await transport?.stop()
        transport = nil
        client = nil
    }

    /// The sync of `client`, followed by the watch. Offline mode: after a lost network the SDK finds the server
    /// again on its own (`getrennt`); every other end of the sync is the watch's to repair.
    /// 50 events per room and sync: a burst of orders must not fall into a `limited` gap (§1.3 Nr. 7).
    private func starteSync(_ client: Client) async throws {
        let sync = try await client.syncService().withOfflineMode().withRoomListTimelineLimit(limit: 50).finish()
        syncGeneration += 1
        let generation = syncGeneration
        setzeSync(.startet)
        kurzeLaeufe = []
        anmeldungHandle = try? client.setDelegate(delegate: CockpitAnmeldungBeobachter { [weak self] soft in
            Task { await self?.anmeldungAbgelehnt(soft: soft, generation: generation) }
        })
        let (strom, eingang) = AsyncStream.makeStream(of: SyncServiceState.self)
        syncHandle = sync.state(listener: CockpitSyncBeobachter { eingang.yield($0) })
        syncLeser = Task { [weak self] in
            for await zustand in strom { await self?.syncGeaendert(zustand, generation: generation) }
        }
        await sync.start()
        self.sync = sync
    }

    private func setzeSync(_ zustand: CockpitVerbindungsLage.Sync) {
        guard zustand != syncZustand else { return }
        syncZustand = zustand
        syncSeit = Date()
    }

    private func syncGeaendert(_ zustand: SyncServiceState, generation: Int) {
        guard generation == syncGeneration else { return }
        let neu: CockpitVerbindungsLage.Sync = switch zustand {
        case .idle: .startet
        case .running: .laeuft
        case .offline: .getrennt
        case .error: .fehler
        case .terminated: .beendet
        }
        guard neu != syncZustand else { return }
        let jetzt = Date(), dauer = jetzt.timeIntervalSince(syncSeit)
        kurzeLaeufe.removeAll { jetzt.timeIntervalSince($0) > 120 }
        if syncZustand == .laeuft, dauer < 10 { kurzeLaeufe.append(jetzt) }
        leereSyncLog(jetzt)
        if syncLog.zahl < Self.syncZeilenJeMinute {
            syncLog.zahl += 1
            melde("sync zustand=\(neu.rawValue) vorher=\(syncZustand.rawValue) dauer=\(Int(dauer))s")
        } else {
            syncLog.unterdrueckt += 1
        }
        setzeSync(neu)
    }

    /// Closes the minute of sync lines; the lines left out are counted in one.
    private func leereSyncLog(_ jetzt: Date) {
        guard jetzt.timeIntervalSince(syncLog.fenster) >= 60 else { return }
        if syncLog.unterdrueckt > 0 { melde("sync weitere-wechsel=\(syncLog.unterdrueckt) in-einer-minute") }
        syncLog = (jetzt, 0, 0)
    }

    /// The server refused the session. Only once per client; a rebuild with the same session would meet the same.
    /// The client stops: a refused sync cycles many times a second against the server.
    private func anmeldungAbgelehnt(soft: Bool, generation: Int) async {
        guard generation == syncGeneration, !sitzungAbgelehnt else { return }
        sitzungAbgelehnt = true
        problem = Self.abgelehntText
        melde("anmeldung abgelehnt soft=\(soft) neuverbinden=aus")
        await shutdown()
    }

    public static let abgelehntText = "Der Server lehnt die Anmeldung des Cockpit-Dienstes ab; Neuverbinden hilft nicht. "
        + "Der Dienst ist nicht verbunden und muss neu angemeldet werden."

    private func startRuntime() async throws {
        guard let config, let client else { return }
        if sync == nil { try await starteSync(client) }
        // The room comes with the sync. Ceiling: 30 s polling at start; a service without its room reports it.
        for _ in 0..<300 where (try? client.getRoom(roomId: config.roomID)) == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard (try? client.getRoom(roomId: config.roomID)) != nil else {
            problem = CockpitTransportError.roomMissing.localizedDescription
            melde("laufzeit raum=fehlt sync=\(syncZustand.rawValue)")
            return
        }
        transport = try MatrixCockpitTransport(client: client, roomID: config.roomID, userID: config.owner,
                                               coupled: config.coupled, melde: environment.log)
        await startEngine()
        // A refusal of the server can arrive while the engine starts; it stays named (review 20.11.).
        problem = sitzungAbgelehnt ? Self.abgelehntText : nil
        gemeldet = Gemeldet(krank: gemeldet.krank)
        melde("laufzeit bereit raum=bekannt gekoppelt=\(config.coupled) sync=\(syncZustand.rawValue)")
    }

    private func startEngine() async {
        guard let config, let transport else { return }
        let token = environment.secrets.read(CockpitServiceSecret.controlToken).flatMap { String(data: $0, encoding: .utf8) }
        let port = environment.makePort(token, config.sourceThreadID, environment.stateDirectory)
        let engine = CockpitEngine(store: store, port: port, configuration: environment.engine)
        let service = CockpitService(engine: engine, transport: transport, tickInterval: environment.tickInterval)
        self.port = port
        self.engine = engine
        self.service = service
        await service.start()
        if CockpitAnnouncementRule.dueAtStart(last: config.announcedAt, now: Date()) { await announce() }
    }

    /// The whole conversation list into the room. The old stamp goes first and a new one is kept only when every
    /// event went out: after a failed send, a locked room or a stop in between, the next start announces again.
    private func announce() async {
        config?.announcedAt = nil
        try? saveConfig()
        guard let service, await service.announceConversations() else { return }
        config?.announcedAt = Date()
        try? saveConfig()
    }

    /// The list after a pins call. Not at once: the setup on the Mac sends its pins before it registers the room and
    /// attaches its mirror, which follows the room only from then on (`CockpitEinrichtung.uebernehmen`); an
    /// announcement inside the call would pass it by. Only the last call's delay announces, so a repeated take-over
    /// (its registration failed) gets the list again. Until then there is no stamp: a start in between announces too.
    private func announceSoon() {
        config?.announcedAt = nil
        try? saveConfig()
        announcementTicket += 1
        let ticket = announcementTicket, delay = environment.announcementDelay
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.announce(ticket: ticket)
        }
    }

    private func announce(ticket: Int) async {
        guard ticket == announcementTicket, config != nil else { return }
        await announce()
    }

    private func stopEngine() async {
        // A title still waiting in the backlog dies with this engine, and the next one holds it as told (the state
        // already has it). Then the next start announces the whole list.
        if let service, await service.backlog.contains(where: { if case .meta = $0 { true } else { false } }) {
            config?.announcedAt = nil
            try? saveConfig()
        }
        await service?.stop()
        service = nil
        engine = nil
        if let mcp = port as? MCPCockpitPort { await mcp.shutdown() }
        port = nil
    }

    /// A new client with the same session, e.g. after the coupling switched the key strategy. `coupled` overrides
    /// the stored state only for the SAS of a re-coupling.
    private func restartClient(coupled: Bool? = nil, ausHeilung: Bool = false) async throws {
        if !ausHeilung { while let heilung { await heilung.value } }
        umbauten += 1
        defer { umbauten -= 1 }
        await shutdown()
        guard let config else { return }
        // The store can go under a running service (16.11.); restored into an empty one the session would publish new
        // keys under its old device ID (#62). Like `start`, the service names the loss and waits for the new setup.
        guard storeVorhanden else {
            self.config = nil
            problem = CockpitDienstStand.verlorenText
            melde("neuaufbau abgebrochen stand=verloren fehlt=speicher")
            throw StandVerloren()
        }
        client = try await account.restore(coupled: coupled ?? config.coupled)
        try await startRuntime()
    }

    // MARK: - Watch

    /// One line into the log. Callers pass fixed words, states, counts and `fehlerText` only: no token, password,
    /// key, user or room ID and no content of the room ever goes in (`DienstProtokoll.bereinigt` is the second net).
    private func melde(_ zeile: String) { environment.log(zeile) }

    /// An error for the log: its kind and the plain sentence, cleaned as for Settings › Cockpit (#46).
    static func fehlerText(_ error: any Error) -> String {
        let meldung = CockpitFehlerMeldung.aus(error)
        let detail = meldung.detail.map { " detail=\($0.prefix(160))" } ?? ""
        return "fehler=\(meldung.art.rawValue) grund=\(meldung.text)\(detail)"
    }

    private func starteWache() {
        guard wachTask == nil else { return }
        let intervall = environment.wachIntervall
        wachTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: intervall) } catch { return }
                guard let self else { return }
                await self.wachSchritt()
            }
        }
    }

    /// A rebuild found the SDK store gone; callers stop where they are, the status names the loss.
    struct StandVerloren: LocalizedError {
        var errorDescription: String? { CockpitDienstStand.verlorenText }
    }

    /// Nothing rebuilds the client right now: no socket call, no coupling restart, no reconnect; and a rebuild could
    /// help, which it cannot for a session the server refused.
    private var ruhig: Bool {
        config != nil && !sitzungAbgelehnt && laufendeAufrufe == 0 && umbauten == 0 && heilung == nil
    }

    /// A look later than this after the one before means the Mac slept or the process stood still.
    private var zeitsprungGrenze: TimeInterval {
        let teile = environment.wachIntervall.components
        return max(30, 3 * (Double(teile.seconds) + Double(teile.attoseconds) / 1e18))
    }

    /// Whether the homeserver answers, asked only while the sync is offline longer than its patience and at most
    /// once a minute. False otherwise: the watch needs the answer only there.
    private func serverErreichbar() async -> Bool {
        guard syncZustand == .getrennt,
              Date().timeIntervalSince(syncSeit) > CockpitVerbindungsWache.getrenntGeduld,
              let homeserver = config?.homeserver else { return false }
        if let letzte = letztePruefung, Date().timeIntervalSince(letzte.zeit) < 60 { return letzte.erreichbar }
        let erreichbar = await environment.serverErreichbar(homeserver)
        letztePruefung = (Date(), erreichbar)
        if erreichbar != gemeldet.erreichbar {
            gemeldet.erreichbar = erreichbar
            melde("server erreichbar=\(erreichbar ? "ja" : "nein") sync=getrennt")
        }
        return erreichbar
    }

    /// The homeserver's version list answers without a session; any answer below 500 means it is there.
    public static func antwortet(_ homeserver: String) async -> Bool {
        guard let url = URL(string: homeserver)?.appendingPathComponent("_matrix/client/versions") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (_, antwort) = try? await URLSession.shared.data(for: request),
              let http = antwort as? HTTPURLResponse else { return false }
        return http.statusCode < 500
    }

    /// One look at the connection (`CockpitVerbindungsWache`). A dead sync or heartbeat is reconnected with the
    /// backoff of §1.2, without anyone restarting the service. A SAS window keeps its client: nothing is rebuilt
    /// while one is open.
    private func wachSchritt() async {
        let blick = Date()
        let luecke = blick.timeIntervalSince(letzterBlick)
        letzterBlick = blick
        if luecke > zeitsprungGrenze {
            syncSeit = blick
            sendeBasis = blick
            kurzeLaeufe = []
            wache.zeitsprung(um: luecke)
            melde("wache zeitsprung sekunden=\(Int(luecke))")
        }
        leereSyncLog(blick)
        guard ruhig else { return }
        // The reads below leave the actor free, the server check up to 10 s: a client rebuilt meanwhile is judged
        // at the next look, not with the old transport's counts.
        let generation = syncGeneration
        var sendefehler: (count: Int, erster: Date?, letzter: (any Error)?) = (0, nil, nil)
        var herzschlaege = 0
        var letzterErfolg: Date?
        var raum: String?
        if let transport {
            sendefehler = (await transport.sendefehler, await transport.ersterSendefehler,
                           await transport.letzterSendefehler)
            herzschlaege = await transport.herzschlaege
            letzterErfolg = await transport.letzterErfolg
            raum = CockpitRaumMeldung.zeile(await transport.roomFacts())
        }
        let erreichbar = await serverErreichbar()
        let cockpit = await engine?.currentStatus().cockpit
        // The actor was free during the reads above; from here on nothing suspends until the decision is made.
        guard await coupling.current == nil, ruhig, generation == syncGeneration, let config else { return }
        let jetzt = Date()
        offlineHinweis = syncZustand == .getrennt && jetzt.timeIntervalSince(syncSeit) > CockpitVerbindungsWache.getrenntGeduld
            && !erreichbar ? CockpitVerbindungsWache.offlineText : nil
        kurzeLaeufe.removeAll { jetzt.timeIntervalSince($0) > 120 }
        var lage = CockpitVerbindungsLage(sync: syncZustand, syncSeit: syncSeit,
                                          laufzeitVollstaendig: transport != nil && service != nil,
                                          letzterErfolg: letzterErfolg, kurzeLaeufe: kurzeLaeufe.count,
                                          serverErreichbar: erreichbar)
        // Before the coupling the room is not the service's to send into yet (the user has to join and verify), so
        // a failed send says nothing about the connection there.
        if config.coupled {
            lage.sendefehler = sendefehler.count
            lage.ersterSendefehler = sendefehler.erster.map { max($0, sendeBasis) }
            // Until the user has joined, the room is locked by design; from the coupling on it is worth a line.
            if let raum, raum != gemeldet.raum {
                gemeldet.raum = raum
                melde(raum)
            }
        }
        meldeBetrieb(lage, sendefehler: sendefehler.letzter, herzschlaege: herzschlaege, cockpit: cockpit)
        switch wache.schritt(lage, jetzt: jetzt) {
        case .nichts:
            break
        case .warten(let grund, let rest):
            guard gemeldet.krank != grund else { break }
            gemeldet.krank = grund
            verbindungsProblem = CockpitVerbindungsWache.problemText
            melde("verbindung tot grund=\(grund) naechster-versuch-in=\(rest)s")
        case .neuVerbinden(let versuch, let grund):
            gemeldet.krank = grund
            verbindungsProblem = CockpitVerbindungsWache.problemText
            melde("verbindung neuaufbau versuch=\(versuch) grund=\(grund)")
            heilung = Task { [weak self] in await self?.verbindeNeu(versuch: versuch) }
        case .gesundet(let versuche):
            gemeldet.krank = nil
            verbindungsProblem = nil
            melde("verbindung wieder da nach versuchen=\(versuche)")
        }
    }

    private func verbindeNeu(versuch: Int) async {
        defer { heilung = nil }
        do {
            try await restartClient(ausHeilung: true)
            melde("verbindung neuaufbau versuch=\(versuch) gestartet sync=\(syncZustand.rawValue)")
        } catch {
            // The client is down; the watch sees a sync that does not start and tries again with the next pause.
            melde("verbindung neuaufbau versuch=\(versuch) gescheitert \(Self.fehlerText(error))")
        }
    }

    /// The running service in the log: the first heartbeat after a start, sends that begin to fail or work again,
    /// the Cockpit helper's state when it changes, and one summary line every 15 minutes.
    private func meldeBetrieb(_ lage: CockpitVerbindungsLage, sendefehler: (any Error)?, herzschlaege: Int,
                              cockpit: CockpitReachability?) {
        if gemeldet.herzschlaege == 0, herzschlaege > 0 { melde("herzschlag erster gesendet") }
        gemeldet.herzschlaege = herzschlaege
        if lage.sendefehler > 0, !gemeldet.sendefehler {
            melde("senden gescheitert \(sendefehler.map(Self.fehlerText) ?? "fehler=unbekannt")")
        } else if lage.sendefehler == 0, gemeldet.sendefehler {
            melde("senden wieder möglich")
        }
        gemeldet.sendefehler = lage.sendefehler > 0
        let helfer = cockpit?.rawValue
        if let helfer, helfer != gemeldet.cockpit { melde("cockpit-helfer zustand=\(helfer)") }
        gemeldet.cockpit = helfer ?? gemeldet.cockpit
        if Date().timeIntervalSince(gemeldet.ueberblick) >= 900 {
            gemeldet.ueberblick = Date()
            melde("herzschlag gesendet=\(herzschlaege) sync=\(lage.sync.rawValue) laufzeit=\(lage.laufzeitVollstaendig ? "bereit" : "fehlt") cockpit-helfer=\(helfer ?? "unbekannt")")
        }
    }

    // MARK: - Socket

    public func handle(_ request: CockpitSocketRequest) async -> CockpitSocketResponse {
        guard request.op != .status else { return CockpitSocketResponse(ok: true, status: await status()) }
        // A call that changes the service waits for a reconnect in flight; while it runs, none starts.
        while let heilung { await heilung.value }
        laufendeAufrufe += 1
        defer { laufendeAufrufe -= 1 }
        aufrufProblem = nil
        let antwort = await fuehreAus(request)
        // The operation's name and whether it worked; the request's values (password, token, keys) never.
        melde("aufruf op=\(request.op.rawValue) "
            + (antwort.ok ? "ergebnis=ok" : "ergebnis=fehler grund=\(CockpitFehlerMeldung.aus(roh: antwort.error ?? "", geheim: [request.password, request.token].compactMap { $0 }).text)"))
        return antwort
    }

    private func fuehreAus(_ request: CockpitSocketRequest) async -> CockpitSocketResponse {
        do {
            switch request.op {
            case .status: return CockpitSocketResponse(ok: true, status: await status())
            case .anmelden: return try await signIn(request)
            case .koppelnStart: return try await startCoupling(device: request.deviceID)
            case .koppelnEmojis: return await couplingEmojis()
            case .koppelnBestaetigen: return try await confirmCoupling(request.emojis ?? [])
            case .koppelnOhneSAS: return try await coupleWithoutSAS(request)
            case .pins: return await setPins(request.pins ?? [])
            case .addSignedDevices:
                guard let original = config, request.matchesCoupling(await status()),
                      let current = config, Self.selbeEinrichtung(original, current) else {
                    return .failure(Self.waehrendPruefungGeaendert)
                }
                let added = await store.mutate { state -> Bool? in
                    guard let next = request.addingSignedDevices(to: state.pins) else { return nil }
                    guard next != state.pins else { return false }
                    state.pins = next
                    return true
                }
                guard let added, await store.health() == .ok else { return .failure("Geräteabgleich fehlgeschlagen.") }
                if added { announceSoon() }
                return CockpitSocketResponse(ok: true, status: await status())
            case .token: return try await setToken(request.token)
            case .abmelden: return await signOut()
            }
        } catch {
            aufrufProblem = error.localizedDescription
            return .failure(error.localizedDescription)
        }
    }

    /// The engine's state (requests with stage and detail), for the lab's diagnostics; nil without a running engine.
    public func snapshot() async -> CockpitState? { await service?.snapshot() }

    public func status() async -> CockpitDienstStatus {
        var status = CockpitDienstStatus(
            signedIn: config != nil && account.hasSession, serviceUserID: config?.serviceUserID, owner: config?.owner,
            roomID: config?.roomID, coupled: config?.coupled ?? false, pins: await store.load().pins.count,
            tokenSet: environment.secrets.read(CockpitServiceSecret.controlToken) != nil,
            coupling: Self.phaseName(await coupling.phase), problem: problem ?? verbindungsProblem ?? offlineHinweis ?? aufrufProblem)
        if status.problem == nil { status.problem = await coupling.problem }
        let schritte = await coupling.verlauf
        status.couplingSteps = schritte.isEmpty ? nil : schritte
        if let client, let deviceID = try? client.deviceId(), let key = await client.encryption().curve25519Key() {
            status.servicePin = CockpitSocketPin(deviceID: deviceID, curve25519Key: key)
            status.serviceEd25519Key = await client.encryption().ed25519Key()
        }
        if let engine {
            let current = await engine.currentStatus()
            status.service = current.service
            status.cockpit = current.cockpit
        }
        if let transport {
            status.roomUsable = await transport.roomFacts()?.isUsable ?? false
            status.ownerVerified = await transport.ownerVerified()
            status.undecryptable = await transport.undecryptable
            status.received = await transport.received
            status.published = await transport.published
            status.publishError = await transport.lastPublishError
            status.lastFacts = await transport.lastFacts
            status.lastStage = await transport.lastStage
        }
        if let service {
            status.held = await service.backlog.count
        }
        return status
    }

    private func signIn(_ request: CockpitSocketRequest) async throws -> CockpitSocketResponse {
        guard config == nil else { return .failure("Der Dienst ist schon angemeldet; erst abmelden.") }
        guard let homeserver = request.homeserver, let user = request.user, let password = request.password,
              let owner = request.owner, owner.hasPrefix("@") else {
            return .failure("Anmeldung braucht Server, Dienstkonto, Startpasswort und das eigene Konto.")
        }
        // A lost state or a refused session is what this sign-in repairs; a failure of it speaks for itself, and
        // the watch starts anew for the new session.
        problem = nil
        sitzungAbgelehnt = false
        verbindungsProblem = nil
        offlineHinweis = nil
        wache = CockpitVerbindungsWache()
        gemeldet = Gemeldet()
        await shutdown()
        // A session from an interrupted setup is reused, but only together with its store. A session whose store
        // is gone (§1.2 "Store verloren, Schlüsselbund da") names a device whose keys are lost: restored into an
        // empty store it would publish new keys under the old device ID, which other clients refuse (#62, lab).
        // Then step 1 runs anew: a new device, and the new start password must be replaced like the first one.
        let client: Client
        let alt = account.session()
        if storeVorhanden, let restored = try await account.restore(coupled: false) {
            client = restored
        } else {
            client = try await account.signIn(homeserver: homeserver, user: user, password: password)
            environment.secrets.delete(CockpitServiceSecret.passwordReplaced)
            if let alt { await Self.meldeAb(alt) }
        }
        self.client = client
        melde("anmeldung schritt=angemeldet")
        try await starteSync(client)
        // Step 2, then step 3 (P3). A failure in step 2 leaves the password unchanged.
        try await account.secureIdentity(client, password: password)
        melde("anmeldung schritt=identitaet-gesichert")
        if !account.passwordReplaced { try await account.replacePassword(client, startPassword: password) }
        melde("anmeldung schritt=passwort-ersetzt")
        let roomID = try await MatrixCockpitTransport.createRoom(client: client, inviting: owner)
        melde("anmeldung schritt=raum-angelegt")
        config = CockpitDienstConfig(homeserver: homeserver, serviceUserID: try client.userId(), owner: owner,
                                     roomID: roomID, coupled: false, sourceThreadID: UUID().uuidString.lowercased())
        try saveConfig()
        try await startRuntime()
        return CockpitSocketResponse(ok: true, status: await status())
    }

    /// The SDK store of the service account has data: its device keys exist.
    private var storeVorhanden: Bool {
        let daten = account.storeDirectory.appendingPathComponent("data", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: daten.path)) ?? []).isEmpty == false
    }

    /// Logs out a session whose store is lost, so its device does not stay in the account. Best effort, 15 s.
    private static func meldeAb(_ sitzung: CockpitServiceSession) async {
        guard let url = URL(string: sitzung.homeserver)?.appendingPathComponent("_matrix/client/v3/logout") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(sitzung.accessToken)", forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
    }

    private func startCoupling(device: String?) async throws -> CockpitSocketResponse {
        guard let config else { return .failure("Der Dienst ist nicht angemeldet.") }
        guard let device, !device.isEmpty else { return .failure("Das Gerät von Pling-Mac fehlt.") }
        await coupling.abort()
        if config.coupled {
            // A new coupling (identity reset, new device) needs the identity-based key strategy for its SAS. The
            // stored state stays coupled until the new coupling succeeds; every failure restores the old client.
            try await coupling.beginRecoupling()
        }
        guard let client else {
            await abortCoupling()
            return .failure("Der Dienst ist nicht verbunden.")
        }
        // The SAS can only sign the user's identity when the service knows its master key; without it only the
        // device would be verified. Fetch it first. Ceiling: 15 s, once per coupling.
        var identity: UserIdentity?
        for _ in 0..<60 {
            identity = try? await client.encryption().userIdentity(userId: config.owner, fallbackToServer: true)
            if identity != nil { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let identity else {
            await abortCoupling()
            return .failure("Die Identität des Kontos ist am Server nicht abrufbar.")
        }
        // After a reset of the user's identity ("Identität geändert – neu koppeln") the SDK flags a verification
        // violation and the identity-based strategy encrypts nothing for that user, so the SAS could never start
        // (lab 09.11.). Withdrawing the old verification only makes the identity unverified: the strict shield
        // still rejects its events until this SAS verifies it again (§1.3 Nr. 3).
        if identity.hasVerificationViolation() {
            do { try await identity.withdrawVerification() } catch {
                await abortCoupling()
                return .failure("Die geänderte Identität des Kontos ließ sich nicht neu prüfen.")
            }
        }
        // A controller that is not ready yet throws; the re-coupling's coupled client comes back first (review C1).
        let controller = try await coupling.vorbereiten { try await client.getSessionVerificationController() }
        let sas = CockpitSAS(controller: controller)
        // The window closes on its own; a request after it is declined and the old state comes back. A cancel or
        // failure of the SAS closes it at once (N1).
        await coupling.open(sas, user: config.owner, device: device, window: environment.couplingTimeout * 3)
        return CockpitSocketResponse(ok: true, status: await status())
    }

    private func abortCoupling() async { await coupling.abort() }

    private func couplingEmojis() async -> CockpitSocketResponse {
        guard let sas = await coupling.current else { return .failure("Keine Kopplung offen.") }
        guard let emojis = await sas.emojis(timeout: environment.couplingTimeout) else {
            let phase = Self.phaseName(sas.current)
            await abortCoupling()
            return .failure("Keine Emojis vom Server (\(phase)).")
        }
        return CockpitSocketResponse(ok: true, emojis: emojis)
    }

    /// Pling sends the emojis of its own SAS that the user confirmed; the service approves only when they are its
    /// own. Pling never sends back what `koppeln_emojis` returned, or the comparison would be circular (B4).
    private func confirmCoupling(_ shown: [String]) async throws -> CockpitSocketResponse {
        guard let sas = await coupling.current, var config else { return .failure("Keine Kopplung offen.") }
        guard case .emojis(let own) = sas.current, own == shown, !own.isEmpty else {
            await sas.decline()
            await abortCoupling()
            return .failure("Die Emojis stimmen nicht überein; Kopplung abgebrochen.")
        }
        do { try await sas.approve() } catch {
            await abortCoupling()
            throw error
        }
        let end = await sas.wait(timeout: environment.couplingTimeout) { $0 == .finished }
        guard end == .finished else {
            await abortCoupling()
            return .failure("Kopplung nicht abgeschlossen (\(Self.phaseName(end))).")
        }
        guard let client else {
            await abortCoupling()
            return .failure("Der Dienst ist nicht verbunden.")
        }
        // The signature of the user's identity is uploaded right after `finished`; the local identity counts as
        // verified only after the SDK's next key query brings it back, which took over 20 s on a loaded host (lab,
        // 03.11.). Ceiling: 60 s polling, once; the key renewal below needs the verified identity first.
        var verified = false
        for _ in 0..<240 {
            if let identity = try? await client.encryption().userIdentity(userId: config.owner, fallbackToServer: true),
               identity.isVerified() {
                verified = true
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard verified else {
            await abortCoupling()
            return .failure("Die Identität des Kontos ist nach der Kopplung nicht bestätigt.")
        }
        await coupling.succeeded()
        try await finishCoupling(config)
        return CockpitSocketResponse(ok: true, status: await status())
    }

    /// The owner's identity is verified: the service stores `coupled`, restarts with trusted devices only and
    /// renews its room key. The end of a confirmed SAS and of a coupling without one (#62).
    private func finishCoupling(_ coupled: CockpitDienstConfig) async throws {
        var config = coupled
        config.coupled = true
        let recoupling = await !store.load().pins.isEmpty
        config.announcedAt = self.config?.announcedAt
        self.config = config
        try saveConfig()
        try await restartClient()
        // A new coupling after an identity reset: the user's devices cannot read what the room held before. The list
        // waits for the room key renewed below; on the key from before the coupling it would stay unreadable. The
        // first coupling has no pins yet; its devices step follows and announces (`setPins`).
        if recoupling { announceSoon() }
        if let room = try? self.client?.getRoom(roomId: config.roomID) { try await CockpitSAS.renewRoomKey(room) }
    }

    /// #62: a coupling without a SAS, the mirror of Pling's own check (`CockpitEinrichtung.koppelnOhneEmojis`). The
    /// service agrees only while it holds the owner's identity as verified from an earlier SAS, the server still
    /// names that identity, and the device Pling names is cross-signed by it with exactly the keys named
    /// (`CockpitGeraetePruefung`). Anything else, and anything unknown, changes nothing. After a reset of the owner's
    /// identity the identity is not verified, so this refuses and only a SAS couples again (#39).
    private func coupleWithoutSAS(_ request: CockpitSocketRequest) async throws -> CockpitSocketResponse {
        guard let vorher = config else { return .failure("Der Dienst ist nicht angemeldet.") }
        guard let device = request.deviceID, let curve = request.curve25519Key, let ed = request.ed25519Key,
              !device.isEmpty, !curve.isEmpty, !ed.isEmpty else {
            return .failure("Das Gerät von Pling-Mac fehlt.")
        }
        guard await coupling.current == nil else {
            return .failure("Eine Kopplung mit Emojis ist offen. Bestätige sie oder brich sie ab.")
        }
        guard let client else { return .failure("Der Dienst ist nicht verbunden.") }
        let ergebnis = await CockpitGeraetePruefung.nachweis(
            client: client, nutzer: vorher.owner,
            geraet: CockpitGeraeteSchluessel(deviceID: device, curve25519Key: curve, ed25519Key: ed))
        await environment.nachGeraetePruefung()
        if case .abgelehnt(let grund) = ergebnis { return .failure(CockpitGeraeteNachweis.text(grund, .plingMac)) }
        // Read again after the check; the actor was free meanwhile. A sign-out, a new sign-in (even of the same
        // account for the same owner: its client never ran this check) or a SAS that started wins.
        guard let config, self.client === client, Self.selbeEinrichtung(config, vorher),
              await coupling.current == nil else {
            return .failure(Self.waehrendPruefungGeaendert)
        }
        // A coupled service (another device stored at Pling, or a SAS Pling could not save) has nothing to change.
        if !config.coupled { try await finishCoupling(config) }
        return CockpitSocketResponse(ok: true, status: await status())
    }

    /// The same setup as before the check: account, owner, room, thread and coupling state. `announcedAt` may move.
    private static func selbeEinrichtung(_ a: CockpitDienstConfig, _ b: CockpitDienstConfig) -> Bool {
        var a = a
        a.announcedAt = b.announcedAt
        return a == b
    }

    public static let waehrendPruefungGeaendert = "Der Dienst hat sich während der Prüfung geändert. Es wurde nichts gekoppelt."

    private func setPins(_ pins: [CockpitSocketPin]) async -> CockpitSocketResponse {
        guard config != nil else { return .failure("Der Dienst ist nicht angemeldet.") }
        let devicePins = pins.map { CockpitDevicePin(deviceID: $0.deviceID, curve25519Key: $0.curve25519Key) }
        await store.mutate { $0.pins = devicePins }
        // Pins come from the setup's take-over, a user's step: a device in them may know no conversation yet.
        announceSoon()
        return CockpitSocketResponse(ok: true, status: await status())
    }

    /// A new control token restarts the Cockpit port and the engine (§1.2); the state stays.
    private func setToken(_ token: String?) async throws -> CockpitSocketResponse {
        if let token, !token.isEmpty {
            try environment.secrets.write(Data(token.utf8), account: CockpitServiceSecret.controlToken)
        } else {
            environment.secrets.delete(CockpitServiceSecret.controlToken)
        }
        if transport != nil {
            await stopEngine()
            await startEngine()
        }
        return CockpitSocketResponse(ok: true, status: await status())
    }

    /// §1.2 "Abmelden": the device is logged out; session, token, SDK store and history are gone.
    private func signOut() async -> CockpitSocketResponse {
        let client = client
        await shutdown()
        await account.wipe(client)
        await store.wipe()
        config = nil
        await coupling.reset()
        problem = nil
        verbindungsProblem = nil
        offlineHinweis = nil
        sitzungAbgelehnt = false
        wache = CockpitVerbindungsWache()
        gemeldet = Gemeldet()
        try? saveConfig()
        return CockpitSocketResponse(ok: true, status: await status())
    }

    static func phaseName(_ phase: CockpitSAS.Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .requested: "requested"
        case .accepted: "accepted"
        case .started: "started"
        case .emojis: "emojis"
        case .finished: "finished"
        case .cancelled: "cancelled"
        case .failed: "failed"
        }
    }

}
#endif
