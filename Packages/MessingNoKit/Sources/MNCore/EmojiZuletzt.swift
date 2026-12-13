import Foundation

/// The emoji the user picked in the composer, most recent first. Only the emoji is stored, local to this device.
public struct EmojiZuletzt {
    public static let schluessel = "messingno.emoji.zuletzt"
    public static var geraet: EmojiZuletzt { EmojiZuletzt() }

    private let defaults: UserDefaults
    private let key: String
    private let max: Int

    public init(defaults: UserDefaults = .standard, key: String = schluessel, max: Int = 16) {
        self.defaults = defaults
        self.key = key
        self.max = max
    }

    public func liste(max anzahl: Int? = nil) -> [String] {
        let grenze = anzahl ?? max
        guard grenze > 0 else { return [] }
        return Array(gespeichert.prefix(grenze))
    }

    public func merken(_ emoji: String) {
        guard !emoji.isEmpty else { return }
        var liste = gespeichert.filter { Reaktionen.ohneVariation($0) != Reaktionen.ohneVariation(emoji) }
        liste.insert(emoji, at: 0)
        speichern(Array(liste.prefix(max)))
    }

    public func leeren() {
        defaults.removeObject(forKey: key)
    }

    private var gespeichert: [String] {
        guard let data = defaults.data(forKey: key),
              let liste = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return liste
    }

    private func speichern(_ liste: [String]) {
        guard let data = try? JSONEncoder().encode(liste) else { return }
        defaults.set(data, forKey: key)
    }
}
