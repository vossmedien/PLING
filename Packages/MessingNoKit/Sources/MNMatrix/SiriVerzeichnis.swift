import Foundation

/// P1 (3.11.2026): the shared, pure Siri core. SiriKit handlers (P3) and App Intents (P7) resolve a spoken
/// recipient only here, so both paths obey the same rules. No system framework, no SDK, no message text.
///
/// Rules from the research (§8 "Fehlsendungen vermeiden"):
/// - Only rooms that already exist and are joined; Siri never opens a bridge contact search.
/// - Ambiguity always becomes a choice with the service in the label ("Anna · WhatsApp").
/// - A group is only addressed by its own name, never by a member's name.
/// - Archived rooms and status feeds are never candidates; a muted room ranks behind a loud one.
/// - A service's ability comes from `TeilenKatalog`; a location to Slack is refused with its reason.
public enum SiriAbsicht: String, Codable, Sendable, Hashable {
    case nachricht, standort
}

/// Why Siri must not send. `grund` is the sentence Siri speaks, so it names the real reason instead of a code.
public struct SiriAblehnung: Equatable, Sendable {
    public enum Art: String, Codable, Sendable, Hashable {
        /// No room with that name at all.
        case unbekannterEmpfaenger
        /// Rooms with that name exist, but none on the service the user named.
        case keinRaumBeiDienst
        /// The service cannot carry what was asked (e.g. a location in Slack); `grund` is `TeilenKatalog`'s line.
        case faehigkeitFehlt
        /// Several rooms match and even their labels are equal: a choice would be a blind pick.
        case mehrdeutigGleich
    }

    public let art: Art
    public let grund: String

    public init(art: Art, grund: String) {
        self.art = art
        self.grund = grund
    }
}

/// One addressable room. It carries what the system may see, never a message: room ID, shown name, service,
/// direct or group, last activity. `Codable` on purpose: this is exactly the snapshot for a cold start.
public struct SiriKandidat: Codable, Hashable, Identifiable, Sendable {
    public let roomID: String
    public let anzeigename: String
    public let netzwerk: Network
    public let istDirekt: Bool
    public let letzteAktivitaet: Date?
    /// A muted chat may still be the one meant, but the choice lists it last.
    public let istStumm: Bool

    public var id: String { roomID }

    /// The label Siri reads in a choice: the service always, the kind where a name could collide.
    public var auswahllabel: String {
        istDirekt
            ? "\(anzeigename) · \(netzwerk.displayName)"
            : "\(anzeigename) · \(netzwerk.displayName) · Gruppe"
    }

    public init(roomID: String, anzeigename: String, netzwerk: Network, istDirekt: Bool,
                letzteAktivitaet: Date? = nil, istStumm: Bool = false) {
        self.roomID = roomID
        self.anzeigename = anzeigename
        self.netzwerk = netzwerk
        self.istDirekt = istDirekt
        self.letzteAktivitaet = letzteAktivitaet
        self.istStumm = istStumm
    }
}

/// The room list stored for a cold start: room ID, name, service, kind, activity. No preview, no body, no
/// message text — the explicit fields of `SiriKandidat` are the guarantee, and a test keeps it that way.
public struct SiriVerzeichnisSchnappschuss: Codable, Equatable, Sendable {
    public static let aktuelleVersion = 1

    public let version: Int
    public let erstellt: Date
    public let kandidaten: [SiriKandidat]

    public init(version: Int = SiriVerzeichnisSchnappschuss.aktuelleVersion, erstellt: Date,
                kandidaten: [SiriKandidat]) {
        self.version = version
        self.erstellt = erstellt
        self.kandidaten = kandidaten
    }
}

/// What the spoken address carried: the name to match and the service if the sentence named one.
public struct SiriAdressierung: Equatable, Sendable {
    public let name: String
    public let dienst: Network?

    public init(name: String, dienst: Network?) {
        self.name = name
        self.dienst = dienst
    }
}

public enum SiriAufloesung: Equatable, Sendable {
    case erfolg(SiriKandidat)
    case auswahl([SiriKandidat])
    case abgelehnt(SiriAblehnung)
}

public struct SiriVerzeichnis: Sendable {
    /// Always ranked: non-muted first, then the most recent activity.
    public let kandidaten: [SiriKandidat]

    public init(kandidaten: [SiriKandidat]) {
        self.kandidaten = Self.sortiert(kandidaten)
    }

    /// From the inbox rows. Only joined rooms that are not archived, no invitation and no status feed; a room
    /// without a speakable name is left out, because Siri could not address it.
    public init(rooms: [RoomSummary]) {
        self.init(kandidaten: rooms.compactMap { room in
            guard !room.isStatusFeed, !room.isArchived, !room.isInvite,
                  room.membership == .joined, room.removalNotice == nil else { return nil }
            let name = room.displayName
            guard !PersonIndex.key(for: name).isEmpty else { return nil }
            return SiriKandidat(roomID: room.id, anzeigename: name, netzwerk: room.network,
                                istDirekt: room.isDirect, letzteAktivitaet: room.timestamp,
                                istStumm: room.isMuted)
        })
    }

    /// A cold start reads the snapshot instead of waiting for the SDK's room list.
    public init(schnappschuss: SiriVerzeichnisSchnappschuss) {
        self.init(kandidaten: schnappschuss.kandidaten)
    }

    public func schnappschuss(erstellt: Date = Date()) -> SiriVerzeichnisSchnappschuss {
        SiriVerzeichnisSchnappschuss(erstellt: erstellt, kandidaten: kandidaten)
    }

    // MARK: - Auflösen

    /// Resolves one spoken address. `dienst` wins over a service the sentence itself named — the system's
    /// `serviceName` is the caller's own knowledge. Never invents a room and never picks one of two equal names,
    /// not even when only one of them could carry the intent: choosing by capability would be a silent pick.
    public func aufloesen(_ gesprochen: String, dienst: Network? = nil,
                          absicht: SiriAbsicht = .nachricht) -> SiriAufloesung {
        let zerlegt = SiriVerzeichnis.zerlege(gesprochen)
        let dienst = dienst ?? zerlegt.dienst
        let nameKey = PersonIndex.key(for: zerlegt.name)
        guard !nameKey.isEmpty else {
            return .abgelehnt(.init(art: .unbekannterEmpfaenger, grund: "Ich habe keinen Namen gehört."))
        }
        let name = zerlegt.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ohneNeuenChat = "Neue Chats lege ich nicht an."

        var treffer = kandidaten.filter { passt($0, nameKey: nameKey) }
        guard !treffer.isEmpty else {
            return .abgelehnt(.init(art: .unbekannterEmpfaenger,
                                    grund: "Kein Chat mit „\(name)“ gefunden. \(ohneNeuenChat)"))
        }
        if let dienst {
            treffer = treffer.filter { $0.netzwerk == dienst }
            guard !treffer.isEmpty else {
                return .abgelehnt(.init(art: .keinRaumBeiDienst,
                                        grund: "Kein Chat mit „\(name)“ über \(dienst.displayName). \(ohneNeuenChat)"))
            }
        }
        guard treffer.count == 1 else {
            // Every option has to be distinguishable by what Siri reads. Two chats with the same name on the same
            // service would look identical, so they are refused instead of guessed.
            let labels = treffer.map { SiriVerzeichnis.sprechschluessel($0.auswahllabel) }
            let mehrfach = Set(labels.filter { label in labels.filter { $0 == label }.count > 1 })
            guard mehrfach.isEmpty else {
                let dienste = treffer.filter { mehrfach.contains(SiriVerzeichnis.sprechschluessel($0.auswahllabel)) }.map(\.netzwerk)
                let wo = Set(dienste).count == 1 ? " bei \(dienste[0].displayName)" : ""
                return .abgelehnt(.init(art: .mehrdeutigGleich,
                                        grund: "Mehrere Chats passen zu „\(name)“\(wo). Ich kann sie nicht auseinanderhalten; bitte wähle den Chat in der App."))
            }
            return .auswahl(treffer)
        }
        let ziel = treffer[0]
        if let ablehnung = faehigkeit(ziel, fuer: absicht) { return .abgelehnt(ablehnung) }
        return .erfolg(ziel)
    }

    /// Whether this exact room may carry the intent. P3/P7 ask again for the candidate the user chose, so a
    /// location never reaches a service that cannot carry it, whatever path led to the room.
    public func faehigkeit(_ kandidat: SiriKandidat, fuer absicht: SiriAbsicht) -> SiriAblehnung? {
        guard absicht == .standort else { return nil }
        let faehigkeit = TeilenKatalog.faehigkeit(.standort, netzwerk: kandidat.netzwerk)
        return faehigkeit.senden ? nil : SiriAblehnung(art: .faehigkeitFehlt, grund: faehigkeit.empfehlung)
    }

    /// A direct chat may also be addressed by the first part of its name ("Anna" → "Anna Schmidt"); two such
    /// chats stay a choice. A group only matches its own full name — never a member's.
    private func passt(_ kandidat: SiriKandidat, nameKey: String) -> Bool {
        let key = PersonIndex.key(for: kandidat.anzeigename)
        if key == nameKey { return true }
        guard kandidat.istDirekt else { return false }
        return key.hasPrefix(nameKey + " ")
    }

    // MARK: - Bestätigung

    /// The line `confirm` speaks: recipient with service, and a short form of the text.
    public func bestaetigung(_ kandidat: SiriKandidat, text: String,
                             absicht: SiriAbsicht = .nachricht) -> String {
        if absicht == .standort { return "Standort an \(kandidat.auswahllabel) senden." }
        let kurz = SiriVerzeichnis.kurzform(text)
        return kurz.isEmpty ? "An \(kandidat.auswahllabel): neue Nachricht"
                            : "An \(kandidat.auswahllabel): „\(kurz)“"
    }

    /// One line, whitespace collapsed, cut at a word boundary. Only for speaking; the sent text stays untouched.
    public static func kurzform(_ text: String, grenze: Int = 80) -> String {
        let sauber = Fremdtext.saeubere(text, grenze: 200)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard sauber.count > grenze else { return sauber }
        var schnitt = String(sauber.prefix(grenze))
        if let letzterAbstand = schnitt.lastIndex(of: " "),
           schnitt.distance(from: schnitt.startIndex, to: letzterAbstand) > grenze / 2 {
            schnitt = String(schnitt[..<letzterAbstand])
        }
        return schnitt.trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: - Gesprochene Adresse

    /// Splits "Anna WhatsApp", "Anna über Signal" or "Anna Nextcloud Talk" into name and service. The service
    /// list is the app's own `Network.displayName`, so no second vocabulary can drift away from the first.
    public static func zerlege(_ gesprochen: String) -> SiriAdressierung {
        let teile = gesprochen.split(whereSeparator: \.isWhitespace).map(String.init)
        for anzahl in [2, 1] where teile.count > anzahl {
            let suffix = teile.suffix(anzahl).joined(separator: " ")
            guard let dienst = dienstName(suffix) else { continue }
            var namensteile = Array(teile.dropLast(anzahl))
            if let letztes = namensteile.last, verbinder.contains(PersonIndex.key(for: letztes)) {
                namensteile.removeLast()
            }
            let name = namensteile.joined(separator: " ")
            guard !PersonIndex.key(for: name).isEmpty else { continue }
            return SiriAdressierung(name: name, dienst: dienst)
        }
        return SiriAdressierung(name: gesprochen.trimmingCharacters(in: .whitespacesAndNewlines), dienst: nil)
    }

    /// The service whose `displayName` the given words are, compared with the same normalisation as a name.
    public static func dienstName(_ text: String) -> Network? {
        let key = PersonIndex.key(for: text)
        guard !key.isEmpty else { return nil }
        return Network.allCases.first { PersonIndex.key(for: $0.displayName) == key }
    }

    /// What Siri actually pronounces of a label: case and accents folded, punctuation and emoji dropped. Words in
    /// parentheses stay, so "Anna (Arbeit)" and "Anna (privat)" remain two distinguishable options.
    static func sprechschluessel(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "de_DE"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let verbinder: Set<String> = ["uber", "ueber", "bei", "auf", "via", "per"]

    // MARK: - Reihenfolge

    private static func sortiert(_ kandidaten: [SiriKandidat]) -> [SiriKandidat] {
        kandidaten.sorted { a, b in
            if a.istStumm != b.istStumm { return !a.istStumm }
            let zeitA = a.letzteAktivitaet ?? .distantPast
            let zeitB = b.letzteAktivitaet ?? .distantPast
            if zeitA != zeitB { return zeitA > zeitB }
            if a.anzeigename != b.anzeigename { return a.anzeigename < b.anzeigename }
            return a.roomID < b.roomID
        }
    }
}
