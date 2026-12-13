import Foundation

/// Which rail folders stay collapsed across launches. It sits in this folder so MessingNoGlitchTests can check it
/// without the app target.
struct RailKlappSpeicher {
    static let schluessel = "messingno.railCollapsedFolders"
    var ablage: UserDefaults = .standard

    func laden() -> Set<UUID> {
        Set((ablage.stringArray(forKey: Self.schluessel) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func sichern(_ ordner: Set<UUID>) {
        ablage.set(ordner.map(\.uuidString).sorted(), forKey: Self.schluessel)
    }
}
