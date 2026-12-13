import Foundation

/// The seven label colours. Fixed, so every device draws a label the same way and the contrast of text on its mark is
/// checked once for light and dark (`LabelFarbeTests`). The raw value is what travels between devices.
public enum LabelFarbe: String, CaseIterable, Codable, Sendable {
    case cyan, magenta, lime, bernstein, violett, blau, koralle

    public var name: String {
        switch self {
        case .cyan: "Cyan"
        case .magenta: "Magenta"
        case .lime: "Limette"
        case .bernstein: "Bernstein"
        case .violett: "Violett"
        case .blau: "Blau"
        case .koralle: "Koralle"
        }
    }

    /// Text (and the small square) on the mark's own background, dark appearance.
    public var dunkel: (text: UInt32, grund: UInt32) {
        switch self {
        case .cyan: (0x7FE8DC, 0x173A36)
        case .magenta: (0xFFA3C8, 0x3A1D2C)
        case .lime: (0xC8E46A, 0x2A3312)
        case .bernstein: (0xF5C36B, 0x3A2C12)
        case .violett: (0xC9B2FF, 0x2C2142)
        case .blau: (0x8CC4FF, 0x16283F)
        case .koralle: (0xFF9E8F, 0x3D1F1B)
        }
    }

    /// The same pair for the light appearance.
    public var hell: (text: UInt32, grund: UInt32) {
        switch self {
        case .cyan: (0x0A5F58, 0xD7F3EF)
        case .magenta: (0x9E1F4F, 0xFBE0EA)
        case .lime: (0x4A6008, 0xEAF2CF)
        case .bernstein: (0x7A4E00, 0xFBEED3)
        case .violett: (0x5B3BB0, 0xECE4FF)
        case .blau: (0x1F5394, 0xDDEBFB)
        case .koralle: (0xA0301F, 0xFCE3DF)
        }
    }
}

/// A label the user named. The ID never changes, so a rename on one device is one changed entry on the others.
public struct ChatLabel: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    public var farbe: LabelFarbe

    public init(id: String, name: String, farbe: LabelFarbe) {
        self.id = id
        self.name = name
        self.farbe = farbe
    }

    /// Names are one line, trimmed and capped; an empty name is no name. The cap counts characters and UTF-8 bytes:
    /// one emoji or a letter with stacked accents can be dozens of bytes, and the account document has a byte budget.
    public static let hoechsteLaenge = 32
    public static let hoechsteBytes = 64
    public static func bereinigt(_ name: String) -> String? {
        // Control characters and line breaks only: `CharacterSet.controlCharacters` also holds format characters such as
        // the zero-width joiner, which would split a family emoji into single people.
        let zeile = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            ![.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }))
        var text = String(zeile.trimmingCharacters(in: .whitespacesAndNewlines).prefix(hoechsteLaenge))
        while text.utf8.count > hoechsteBytes { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}

/// What a chat row shows: at most two marks, then "+N". A value, so an equatable row only redraws when its own marks
/// changed and not when another chat got a label.
public struct LabelMarken: Equatable, Sendable {
    public static let hoechstens = 2
    public static let leer = LabelMarken(sichtbar: [], weitere: 0)

    public let sichtbar: [ChatLabel]
    public let weitere: Int

    public init(sichtbar: [ChatLabel], weitere: Int) {
        self.sichtbar = sichtbar
        self.weitere = weitere
    }

    public init(_ labels: [ChatLabel]) {
        sichtbar = Array(labels.prefix(Self.hoechstens))
        weitere = max(0, labels.count - Self.hoechstens)
    }

    public var istLeer: Bool { sichtbar.isEmpty }
    /// "+1" for the third label and so on; nil while everything fits.
    public var mehrText: String? { weitere > 0 ? "+\(weitere)" : nil }
}

/// The account's labels and which chat carries which. Pure, so creation, deletion and the sync mapping are testable
/// without the app. An assignment always names an existing label: deleting a label takes it off every chat.
public struct LabelBestand: Codable, Equatable, Sendable {
    /// Sorted by name, so every device lists them in the same order.
    public private(set) var labels: [ChatLabel] = []
    /// Room ID → label IDs. A room without labels has no entry.
    public private(set) var zuordnungen: [String: Set<String>] = [:]

    public init() {}

    /// The labels' share of the account document (48 KB, `Geraetesync.maxBytes`): at most half, so bookmarks, read
    /// marks and the other settings always keep the rest. A label or an assignment that would go beyond it is refused,
    /// and the screens say why (`LabelBudgetTests`).
    public static let budgetBytes = 24_000
    public static let hoechstensLabels = 40

    /// An upper estimate of what the labels cost in the account document: key, stamp and JSON punctuation per entry,
    /// names counted twice for escapes. Measured against the real encoding in `LabelBudgetTests`.
    public var geschaetzteBytes: Int {
        labels.reduce(0) { $0 + Self.kosten($1) } + zuordnungen.reduce(0) { $0 + Self.kosten(raum: $1.key, ids: $1.value) }
    }

    static func kosten(_ label: ChatLabel) -> Int { 72 + label.id.utf8.count + 2 * label.name.utf8.count }
    static func kosten(raum: String, ids: Set<String>) -> Int {
        ids.isEmpty ? 0 : 44 + 2 * raum.utf8.count + ids.reduce(0) { $0 + $1.utf8.count + 3 }
    }

    /// Two devices that created the same name at the same time end with two IDs for it. The label with the smaller ID
    /// stays and takes over the other's chats, the same choice on every device, so both converge on one label.
    public init(labels: [ChatLabel], zuordnungen: [String: Set<String>]) {
        var behalten: [String: ChatLabel] = [:]
        var ersetzt: [String: String] = [:]
        for label in labels.sorted(by: { $0.id < $1.id }) {
            let schluessel = label.name.lowercased()
            if let erster = behalten[schluessel] { ersetzt[label.id] = erster.id } else { behalten[schluessel] = label }
        }
        self.labels = Self.sortiert(Array(behalten.values))
        let ids = Set(self.labels.map(\.id))
        self.zuordnungen = zuordnungen.compactMapValues { satz in
            let gueltig = Set(satz.map { ersetzt[$0] ?? $0 }).intersection(ids)
            return gueltig.isEmpty ? nil : gueltig
        }
    }

    /// Room for one more label with the longest name.
    public var kannLabelAnlegen: Bool {
        labels.count < Self.hoechstensLabels
            && geschaetzteBytes + Self.kosten(ChatLabel(id: "00000000", name: String(repeating: "x", count: ChatLabel.hoechsteBytes), farbe: .bernstein))
            <= Self.budgetBytes
    }

    /// Whether one more label fits on this chat.
    public func kannZuordnen(_ roomID: String, _ labelID: String = "00000000") -> Bool {
        let bisher = zuordnungen[roomID] ?? []
        let mehr = Self.kosten(raum: roomID, ids: bisher.union([labelID])) - Self.kosten(raum: roomID, ids: bisher)
        return geschaetzteBytes + mehr <= Self.budgetBytes
    }

    public var istLeer: Bool { labels.isEmpty }
    public var ids: Set<String> { Set(labels.map(\.id)) }

    public func label(_ id: String) -> ChatLabel? { labels.first { $0.id == id } }

    /// The labels of one chat in the list's order.
    public func labels(fuer roomID: String) -> [ChatLabel] {
        guard let satz = zuordnungen[roomID], !satz.isEmpty else { return [] }
        return labels.filter { satz.contains($0.id) }
    }

    public func marken(fuer roomID: String) -> LabelMarken {
        let eigene = labels(fuer: roomID)
        return eigene.isEmpty ? .leer : LabelMarken(eigene)
    }

    public func traegt(_ roomID: String, _ labelID: String) -> Bool { zuordnungen[roomID]?.contains(labelID) ?? false }

    public func anzahlChats(_ labelID: String) -> Int { zuordnungen.values.filter { $0.contains(labelID) }.count }

    // MARK: Changes. Each returns whether anything changed, so the caller saves only then.

    /// A new label. A name the account already has (ignoring case) returns that label instead of a second one.
    /// IDs are short (8 hex characters): every labelled chat repeats them in the account document's limited budget.
    public mutating func anlegen(name: String, farbe: LabelFarbe,
                                 id: String = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8))) -> ChatLabel? {
        guard let name = ChatLabel.bereinigt(name) else { return nil }
        if let vorhanden = labels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return vorhanden }
        guard label(id) == nil, kannLabelAnlegen else { return nil }
        let neu = ChatLabel(id: id, name: name, farbe: farbe)
        labels = Self.sortiert(labels + [neu])
        return neu
    }

    /// A name another label already has (ignoring case) is refused: two labels must not look alike. So is a longer
    /// name that no longer fits the budget.
    @discardableResult
    public mutating func umbenennen(_ id: String, in name: String) -> Bool {
        guard let name = ChatLabel.bereinigt(name), let index = labels.firstIndex(where: { $0.id == id }),
              labels[index].name != name,
              !labels.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              geschaetzteBytes + 2 * (name.utf8.count - labels[index].name.utf8.count) <= Self.budgetBytes
        else { return false }
        labels[index].name = name
        labels = Self.sortiert(labels)
        return true
    }

    @discardableResult
    public mutating func umfaerben(_ id: String, in farbe: LabelFarbe) -> Bool {
        guard let index = labels.firstIndex(where: { $0.id == id }), labels[index].farbe != farbe else { return false }
        labels[index].farbe = farbe
        return true
    }

    /// Removes the label and takes it off every chat.
    @discardableResult
    public mutating func loeschen(_ id: String) -> Bool {
        guard labels.contains(where: { $0.id == id }) else { return false }
        labels.removeAll { $0.id == id }
        for roomID in zuordnungen.keys { entferne(id, von: roomID) }
        return true
    }

    /// Puts a label on a chat or takes it off.
    @discardableResult
    public mutating func setze(_ labelID: String, an roomID: String, _ an: Bool) -> Bool {
        guard label(labelID) != nil, traegt(roomID, labelID) != an, !an || kannZuordnen(roomID, labelID) else { return false }
        if an { zuordnungen[roomID, default: []].insert(labelID) } else { entferne(labelID, von: roomID) }
        return true
    }

    /// A removed room keeps no labels.
    @discardableResult
    public mutating func vergessen(_ roomID: String) -> Bool { zuordnungen.removeValue(forKey: roomID) != nil }

    private mutating func entferne(_ labelID: String, von roomID: String) {
        guard var satz = zuordnungen[roomID] else { return }
        satz.remove(labelID)
        zuordnungen[roomID] = satz.isEmpty ? nil : satz
    }

    private static func sortiert(_ labels: [ChatLabel]) -> [ChatLabel] {
        labels.sorted { lhs, rhs in
            let vergleich = lhs.name.localizedStandardCompare(rhs.name)
            return vergleich == .orderedSame ? lhs.id < rhs.id : vergleich == .orderedAscending
        }
    }

    // MARK: Coding: the sorted order and the "only existing IDs" rule hold for stored data too.

    private enum CodingKeys: String, CodingKey { case labels, zuordnungen }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(labels: try container.decodeIfPresent([ChatLabel].self, forKey: .labels) ?? [],
                  zuordnungen: try container.decodeIfPresent([String: Set<String>].self, forKey: .zuordnungen) ?? [:])
    }
}
