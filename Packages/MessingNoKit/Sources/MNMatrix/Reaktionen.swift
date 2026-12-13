import MNCore
import Foundation

/// What a service accepts as a reaction on one message.
public enum Reaktionsumfang: String, Sendable, Equatable {
    /// Several emoji at once (Matrix, Slack, Telegram).
    case mehrere
    /// One emoji per person and message; a new choice replaces the previous one (WhatsApp, Signal, Messenger, Instagram).
    case eine
    /// The service or bridge reports no reactions for this chat.
    case keine
}

/// The reaction rules of one room: the service default plus what `com.beeper.room_features` says about it. A missing
/// flag stays the service default; unknown does not read as "cannot".
public struct Reaktionsregel: Sendable, Equatable {
    public let umfang: Reaktionsumfang
    /// Emoji the service accepts, empty when every emoji is allowed.
    public let erlaubte: [String]
    /// Upper bound per message when the bridge names one, nil otherwise.
    public let hoechstens: Int?
    /// One sentence for the bar, naming the limit before the user picks. Nil when nothing surprising applies.
    public let hinweis: String?

    public init(umfang: Reaktionsumfang, erlaubte: [String] = [], hoechstens: Int? = nil, hinweis: String? = nil) {
        self.umfang = umfang
        self.erlaubte = erlaubte
        self.hoechstens = hoechstens
        self.hinweis = hinweis
    }

    public var verfuegbar: Bool { umfang != .keine }

    /// The bar's own slots: the allowed list replaces the standard row when the service restricts emoji.
    /// A service that allows a base also allows its skin tone variants; a tone-specific allowance does not cover
    /// the untinted base. Variation selectors never decide the comparison.
    public func erlaubt(_ emoji: String) -> Bool {
        guard !erlaubte.isEmpty else { return true }
        let ziel = Reaktionen.ohneVariation(emoji)
        return erlaubte.contains { erlaubt in
            let wert = Reaktionen.ohneVariation(erlaubt)
            if wert == ziel { return true }
            return Reaktionen.basis(wert) == wert && Reaktionen.basis(ziel) == wert
        }
    }

    public static func regel(network: Network, bridge: BridgeRoomInfo?) -> Reaktionsregel {
        let features = bridge?.features
        if features?.reaction == false {
            return Reaktionsregel(umfang: .keine,
                                  hinweis: "\(network.displayName) meldet für diesen Chat keine Reaktionen.")
        }
        let erlaubte = features?.allowedReactions ?? []
        let anzahl = features?.reactionCount
        let umfang: Reaktionsumfang
        if features?.reaction == true {
            umfang = (anzahl ?? 1) <= 1 ? .eine : .mehrere
        } else {
            umfang = dienstumfang(network)
        }
        var hinweis: String?
        if umfang == .eine {
            hinweis = "\(network.displayName) erlaubt eine Reaktion je Nachricht. Eine neue ersetzt deine bisherige."
        } else if let anzahl, anzahl > 1 {
            hinweis = "\(network.displayName) erlaubt bis zu \(anzahl) Reaktionen je Nachricht."
        }
        if !erlaubte.isEmpty {
            hinweis = "\(network.displayName) erlaubt hier nur \(erlaubte.joined(separator: " "))."
        }
        return Reaktionsregel(umfang: umfang, erlaubte: erlaubte,
                              hoechstens: anzahl, hinweis: hinweis)
    }

    /// The service default from the bridges' behaviour: WhatsApp, Signal, Messenger, Instagram, X and Reddit keep one
    /// reaction per person and message; Matrix, Slack and Telegram allow several.
    static func dienstumfang(_ network: Network) -> Reaktionsumfang {
        switch network {
        case .whatsapp, .signal, .messenger, .instagram, .x, .reddit: .eine
        case .telegram, .slack, .matrix, .discord, .linkedin: .mehrere
        case .nextcloudtalk: .keine
        }
    }
}

/// The one path that sends a reaction and counts a new pick. A failure becomes a sentence for the chat and does not
/// count; a removed reaction is not a new pick.
@MainActor
public enum Reaktionssende {
    public static func ausfuehren(schluessel: String, eigeneVorher: Bool,
                                  senden: (String) async throws -> Void,
                                  zaehlen: (String) -> Void) async -> String? {
        do {
            try await senden(schluessel)
            if !eigeneVorher { zaehlen(schluessel) }
            return nil
        } catch {
            return "Reaktion nicht gesendet: \(error.localizedDescription)"
        }
    }
}
