import Foundation

/// What a service tile offers, as a plain rule: which view opens, which side can be added, what removing may touch.
/// The views read it instead of repeating the same conditions; a test can state each combination.
public enum DienstAktion: String, CaseIterable, Sendable {
    case chat
    case web
    /// "Nativ verbinden …": the tile has no native side yet but the catalog knows a bridge.
    case nativVerbinden
    /// "Im Web anmelden …": the tile has no web account yet but the service has a web address.
    case webAnmelden
    case entfernen
}

public enum DienstAktionenRegel {
    /// The menu of one tile. A missing side gets its "add" entry; removing is always offered because every tile has
    /// at least one side.
    public static func angebot(hatNativ: Bool, hatWeb: Bool, hatBridge: Bool, hatWebAdresse: Bool,
                               entfernbar: Bool? = nil) -> [DienstAktion] {
        var angebot: [DienstAktion] = []
        if hatNativ { angebot.append(.chat) }
        if hatWeb { angebot.append(.web) }
        if !hatNativ, hatBridge { angebot.append(.nativVerbinden) }
        if !hatWeb, hatWebAdresse { angebot.append(.webAnmelden) }
        if entfernbar ?? (hatNativ || hatWeb) { angebot.append(.entfernen) }
        return angebot
    }
}

/// Which side a confirmation removes. "Beides" exists only when both sides do.
public enum DienstEntfernenSeite: String, CaseIterable, Sendable {
    case web
    case nativ
    case beides
}

public enum DienstEntfernenRegel {
    /// The choices the dialog offers: never a side the tile does not have.
    public static func seiten(hatNativ: Bool, hatWeb: Bool) -> [DienstEntfernenSeite] {
        var seiten: [DienstEntfernenSeite] = []
        if hatWeb { seiten.append(.web) }
        if hatNativ { seiten.append(.nativ) }
        if hatNativ && hatWeb { seiten.append(.beides) }
        return seiten
    }

    /// What one choice touches. The web removal never ends the bridge login; the native logout never deletes web data.
    public static func betrifft(_ seite: DienstEntfernenSeite) -> (web: Bool, nativ: Bool) {
        switch seite {
        case .web: (web: true, nativ: false)
        case .nativ: (web: false, nativ: true)
        case .beides: (web: true, nativ: true)
        }
    }
}
