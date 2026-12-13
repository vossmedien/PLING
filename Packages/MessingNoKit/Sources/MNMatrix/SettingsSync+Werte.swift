import Foundation
import MNCore

/// How labels and the game's values travel in the synced document, and how they are read back.
extension SettingsSync {
    /// A label as it travels: name and colour. A colour this build does not know (a newer app's) is kept as it came,
    /// or this device would overwrite it with its fallback at the next beat.
    static func labelWert(_ label: ChatLabel, bisher: SyncValue?) -> SyncValue {
        var farbe = label.farbe.rawValue
        if let fremd = bisher?.mapValue?["farbe"]?.stringValue, LabelFarbe(rawValue: fremd) == nil,
           label.farbe == labelFarbeErsatz {
            farbe = fremd
        }
        return .map(["name": .string(label.name), "farbe": .string(farbe)])
    }

    static let labelFarbeErsatz = LabelFarbe.cyan

    /// The labels and their chats the document carries. Entries without a usable name are skipped; an assignment to a
    /// label that is gone (deleted on another device meanwhile) is dropped by `LabelBestand`.
    static func labelBestand(aus document: SyncedDocument) -> LabelBestand {
        let labels = document.entries(in: "label").compactMap { id, value -> ChatLabel? in
            guard let map = value.mapValue, let name = map["name"]?.stringValue.flatMap(ChatLabel.bereinigt) else { return nil }
            let farbe = map["farbe"]?.stringValue.flatMap(LabelFarbe.init(rawValue:)) ?? labelFarbeErsatz
            return ChatLabel(id: id, name: name, farbe: farbe)
        }
        var zuordnungen: [String: Set<String>] = [:]
        for (roomID, value) in document.entries(in: "labelRaum") {
            zuordnungen[roomID] = Set((value.listValue ?? []).compactMap(\.stringValue))
        }
        return LabelBestand(labels: labels, zuordnungen: zuordnungen)
    }

    /// The game's best result as a small map: score, device and day only.
    static func bestwertWert(_ eintrag: PlingyBestwertEintrag) -> SyncValue {
        .map(["s": .int(Int64(eintrag.punkte)), "g": .string(eintrag.geraet.rawValue), "d": .int(eintrag.datum)])
    }

    /// The paused run as one string: the encoded stand plus its own day, so a broken entry is recognisable.
    static func spielStandWert(_ stand: PlingySpielstand) -> SyncValue {
        guard let daten = stand.daten, let text = String(data: daten, encoding: .utf8) else {
            return .map(["t": .int(stand.stand)])
        }
        return .map(["t": .int(stand.stand), "s": .string(text)])
    }

    /// Reads a paused run back. A manipulated or broken stand (points beyond the limit, a day in the future, a mode
    /// that cannot exist) never reaches the game.
    static func spielStandAus(_ wert: SyncValue?) -> PlingySpielstand? {
        guard let map = wert?.mapValue, let text = map["s"]?.stringValue,
              let daten = text.data(using: .utf8),
              let stand = PlingySpielstand(spielstand: daten), stand.istAktuell else { return nil }
        return stand
    }

    static func bestwertAus(_ wert: SyncValue?) -> PlingyBestwertEintrag? {
        guard let map = wert?.mapValue, let punkte = map["s"]?.intValue,
              let geraet = map["g"]?.stringValue.flatMap(PlingyBestwertEintrag.Geraet.init(rawValue:)),
              let datum = map["d"]?.intValue else { return nil }
        let eintrag = PlingyBestwertEintrag(punkte: Int(punkte), geraet: geraet, datum: datum)
        // A corrupted or manipulated account value (10^9 points, a day in the future) never wins.
        return eintrag.istPlausibel ? eintrag : nil
    }
}
