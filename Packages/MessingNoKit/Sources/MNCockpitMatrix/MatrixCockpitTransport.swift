import Foundation
import MatrixRustSDK
import MNCockpit

/// The production transport of the service (ARCHITEKTUR §1.4): one encrypted room the service account created,
/// with exactly the user as second member. It hands the user's `order` and `confirm` events to the engine and
/// publishes the engine's events with `sendRaw` (encrypted, because the room is). Whether a room is usable is
/// decided anew for every event and every publish from the SDK's room state.
public actor MatrixCockpitTransport: CockpitTransport {
    public nonisolated let roomID: String
    public nonisolated let userID: String
    public nonisolated let serviceUserID: String
    private let client: Client
    /// The service's stored coupling state: with it, an owner no longer verified is a changed identity (§1.3 Nr. 3).
    private let coupled: Bool
    private var subscription: CockpitRoomSubscription?
    private var undecryptedSubscription: CockpitRoomSubscription?
    private var consumer: Task<Void, Never>?
    /// Events of the room the SDK could not decrypt during the sync. The subscription never reports them later, even
    /// when their key arrives (FFI `subscribeToMessageLikeEvents`); the app's "Erneut senden" with the same request ID
    /// is the recovery. Counted so the setup and the lab can tell a lost order from a refused one.
    public private(set) var undecryptable = 0
    /// Counters for the setup view and the lab: user events received, events published, the last publish error.
    public private(set) var received = 0
    public private(set) var published = 0
    public private(set) var lastPublishError: String?
    /// The facts of the last user event and the last stage published (stage and rejection code), so a refused
    /// order can be told from a lost one without reading any content.
    public private(set) var lastFacts: String?
    public private(set) var lastStage: String?
    /// The send side as the service's watch reads it (`CockpitVerbindungsWache`): sends that failed in a row, when
    /// the first of them failed, the status events (heartbeats) that went out and the kind of the last failure.
    public private(set) var sendefehler = 0
    public private(set) var ersterSendefehler: Date?
    public private(set) var herzschlaege = 0
    public private(set) var letzterSendefehler: (any Error)?
    /// When the last event went out; with a sync that started before, it proves the connection.
    public private(set) var letzterErfolg: Date?

    /// The server's member list as last read, and when (`CockpitMitgliederFrische`).
    private var serverMitglieder: [String: CockpitMitgliedschaft]?
    private var mitgliederGeladen: Date?
    private var ladefehlerGemeldet = false
    private let abruf: CockpitGeraetePruefung.Abruf
    /// The service's log; names and counts only.
    private let melde: @Sendable (String) -> Void
    /// One attempt of a send and the whole send. The whole is the limit for a send that never reaches the server
    /// (a lock inside the SDK), which no request timeout ends.
    static let sendeVersuch: UInt64 = 20_000
    static let sendeGrenze: Duration = .seconds(50)
    /// A send that outlived the limit, with the event it carries. It may still reach the room; the same event is
    /// not started a second time while it runs, and a late success is handed back as that event's ID (review 21.11.:
    /// a question sent twice could not be answered any more). Only one SDK send is ever outstanding.
    private var haengend: (ereignis: String, aufgabe: Task<String, any Error>)?

    public init(client: Client, roomID: String, userID: String, coupled: Bool,
                melde: @escaping @Sendable (String) -> Void = { _ in },
                abruf: @escaping CockpitGeraetePruefung.Abruf = { try await URLSession.shared.data(for: $0) }) throws {
        self.client = client
        self.roomID = roomID
        self.userID = userID
        self.coupled = coupled
        self.melde = melde
        self.abruf = abruf
        serviceUserID = try client.userId()
    }

    /// The hardened room of §1.4: encrypted from the start, invite only, history from the join on, power to invite,
    /// kick, ban, redact and change state only for the service. The user is invited at creation.
    public static func createRoom(client: Client, inviting userID: String) async throws -> String {
        let service = try client.userId()
        func create(_ users: [String: Int32]) async throws -> String {
            let levels = PowerLevels(usersDefault: 0, eventsDefault: 0, stateDefault: 100, ban: 100, kick: 100,
                                     redact: 100, invite: 100, notifications: nil, users: users, events: [:])
            return try await client.createRoom(request: CreateRoomParameters(
                name: nil, isEncrypted: true, isDirect: true, visibility: .private, preset: .privateChat,
                invite: [userID], powerLevelContentOverride: levels, joinRuleOverride: .invite,
                historyVisibilityOverride: .joined))
        }
        do {
            // Room versions before 12: the creator needs its 100 in `users`.
            return try await create([service: 100])
        } catch let error as ClientError where "\(error)".contains("creator user IDs are not allowed") {
            // Room version 12 (Tuwunel 1.9.4 default): creators hold unlimited power and must not be listed.
            return try await create([:])
        }
    }

    private func room() -> Room? { try? client.getRoom(roomId: roomID) }

    public nonisolated func events() -> AsyncStream<CockpitEventFacts> {
        AsyncStream { continuation in
            Task { await self.attach(continuation) }
        }
    }

    /// The SDK calls back synchronously; the raw events queue in order and are judged one by one with the room
    /// facts of that moment.
    private func attach(_ continuation: AsyncStream<CockpitEventFacts>.Continuation) {
        guard let room = room() else {
            continuation.finish()
            return
        }
        let (raw, feed) = AsyncStream.makeStream(of: (RoomMessageLikeEvent, String).self)
        subscription = CockpitRoomSubscription(room: room, types: CockpitMatrixFacts.userEventTypes) { event, type in
            feed.yield((event, type))
        }
        undecryptedSubscription = CockpitRoomSubscription(room: room, types: ["m.room.encrypted"]) { [weak self] _, _ in
            Task { await self?.countUndecryptable() }
        }
        consumer = Task { [weak self] in
            for await (event, type) in raw {
                guard let self else { continue }
                await self.countReceived()
                guard let facts = await self.roomFacts() else { continue }
                let eventFacts = CockpitMatrixFacts.userEvent(event, type: type, room: facts,
                                                              ownerVerified: await self.ownerVerified(),
                                                              coupled: self.coupled)
                await self.note(eventFacts)
                continuation.yield(eventFacts)
            }
            continuation.finish()
        }
    }

    private func countUndecryptable() { undecryptable += 1 }
    private func countReceived() { received += 1 }
    private func note(_ facts: CockpitEventFacts) {
        lastFacts = "shield=\(facts.shield) verschluesselt=\(facts.encryptedOnWire) raum=\(facts.room.isUsable) "
            + "geraet=\(facts.senderDeviceID ?? "-") schluessel=\(facts.senderCurve25519Key == nil ? "nein" : "ja")"
    }

    public func publish(_ outbound: CockpitOutbound) async throws -> String? {
        guard let room = room() else { throw CockpitTransportError.roomMissing }
        do {
            // Bounded twice: the request itself (one retry), and the call as a whole. A failed or timed-out send
            // stays first in the service's backlog and goes out again with the next tick or event.
            let type = outbound.eventType, body = outbound.body
            let eventID = try await sende(room: room, type: type, body: body)
            published += 1
            sendefehler = 0
            ersterSendefehler = nil
            letzterErfolg = Date()
            if case .status = outbound { herzschlaege += 1 }
            if case .stage(let stage) = outbound { lastStage = "\(stage.stage.rawValue)/\(stage.code ?? "-")" }
            return eventID
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let grenze = error as? CockpitZeitgrenzeUeberschritten {
                melde("senden zeitgrenze sekunden=\(grenze.sekunden) art=\(outbound.eventType) "
                    + "wiederholung=naechster-takt")
            }
            lastPublishError = "\(error)"
            letzterSendefehler = error
            sendefehler += 1
            if ersterSendefehler == nil { ersterSendefehler = Date() }
            throw error
        }
    }

    /// One SDK send under the limit, or the wait for the one still outstanding. A late success of the same event
    /// is its result; a late failure sends it anew. An outstanding send of another event (a newer status replaced
    /// the old one in the backlog) is waited for first, and the event asked for now goes after it, never beside it.
    private func sende(room: Room, type: String, body: String) async throws -> String {
        let ereignis = "\(type)\n\(body)"
        if let alt = haengend {
            let altesErgebnis: Result<String, any Error>
            do {
                altesErgebnis = .success(try await CockpitZeitgrenze.warte(auf: alt.aufgabe, grenze: Self.sendeGrenze))
            } catch let fehler as CockpitZeitgrenzeUeberschritten {
                melde("senden haengt weiter art=\(type)")
                throw fehler
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                altesErgebnis = .failure(error)
            }
            if haengend?.aufgabe == alt.aufgabe { haengend = nil }
            melde("senden spaet beendet ergebnis=\((try? altesErgebnis.get()) == nil ? "fehler" : "ok")")
            if alt.ereignis == ereignis, case .success(let eventID) = altesErgebnis { return eventID }
        }
        let grenzen = RequestConfigOverride(retryLimit: 1, timeout: Self.sendeVersuch)
        let aufgabe = Task { try await room.sendRaw(eventType: type, content: body, requestConfigOverride: grenzen) }
        do {
            return try await CockpitZeitgrenze.warte(auf: aufgabe, grenze: Self.sendeGrenze)
        } catch let fehler as CockpitZeitgrenzeUeberschritten {
            haengend = (ereignis, aufgabe)
            throw fehler
        } catch is CancellationError {
            haengend = (ereignis, aufgabe)
            throw CancellationError()
        }
    }

    /// Whether the service holds the user's identity as verified right now (§1.3 Nr. 3, #39). Read from the SDK's
    /// own store, which its key query after a device-list change keeps current; no identity counts as not verified.
    /// Ceiling: an event that arrives before that key query came back is still judged by the old identity.
    public func ownerVerified() async -> Bool {
        (try? await client.encryption().userIdentity(userId: userID, fallbackToServer: false))?.isVerified() == true
    }

    /// A coupled service verified its owner once; not verified any more means the identity changed (#39).
    public func identityChanged() async -> Bool {
        guard coupled else { return false }
        return await !ownerVerified()
    }

    /// The room's facts from the SDK's store and the server's member list, which this transport reads when
    /// `CockpitMitgliederFrische` says so and keeps until the next read.
    public func roomFacts() async -> CockpitRoomFacts? {
        guard let room = room() else { return nil }
        let vorher = await CockpitMatrixFacts.room(room, registered: true, userID: userID, serviceUserID: serviceUserID,
                                                  server: serverMitglieder)
        guard CockpitMitgliederFrische.faellig(nutzbar: vorher?.isUsable == true, geladen: mitgliederGeladen,
                                               jetzt: Date()) else { return vorher }
        // Stamped before the request: the actor is free while it runs, and a second look must not ask as well.
        mitgliederGeladen = Date()
        guard let geladen = await ladeMitglieder() else {
            // An old list proves nothing about now (review 21.11.): back to the store's verdict alone, as before.
            serverMitglieder = nil
            let lokal = await CockpitMatrixFacts.room(room, registered: true, userID: userID,
                                                     serviceUserID: serviceUserID)
            if !ladefehlerGemeldet { melde("raum mitglieder vom server nicht lesbar stand=\(Self.wort(lokal))") }
            ladefehlerGemeldet = true
            return lokal
        }
        ladefehlerGemeldet = false
        serverMitglieder = geladen
        let nachher = await CockpitMatrixFacts.room(room, registered: true, userID: userID,
                                                   serviceUserID: serviceUserID, server: geladen)
        if Self.wort(vorher) != Self.wort(nachher) {
            melde("raum mitglieder vom server vorher=\(Self.wort(vorher)) nachher=\(Self.wort(nachher))")
        }
        return nachher
    }

    private func ladeMitglieder() async -> [String: CockpitMitgliedschaft]? {
        guard let sitzung = try? client.session(),
              let anfrage = CockpitRaumMitglieder.anfrage(homeserver: sitzung.homeserverUrl, raum: roomID,
                                                          token: sitzung.accessToken),
              let (daten, antwort) = try? await abruf(anfrage) else { return nil }
        return CockpitRaumMitglieder.lies(antwort: daten, status: (antwort as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func wort(_ raum: CockpitRoomFacts?) -> String {
        guard let raum else { return "fehlt" }
        return raum.isUsable ? "nutzbar" : "gesperrt(beigetreten=\(raum.joinedMembers))"
    }

    public func stop() async {
        subscription?.cancel()
        subscription = nil
        undecryptedSubscription?.cancel()
        undecryptedSubscription = nil
        consumer?.cancel()
        consumer = nil
    }
}

public enum CockpitTransportError: Error, LocalizedError {
    case roomMissing

    public var errorDescription: String? { "Der Cockpit-Raum ist auf diesem Gerät nicht bekannt." }
}
