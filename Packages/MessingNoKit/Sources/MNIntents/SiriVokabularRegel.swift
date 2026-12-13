import Foundation
import MNMatrix

/// A-36 (P3b): which names Siri may learn from Pling. Only names of chats, never a message; direct chats as contact
/// names, groups as group names, the most active first (Apple: Siri may take only the first few strings), each name
/// once — two chats called Anna are one spoken name, and `SiriVerzeichnis` asks which one is meant. Muted chats stay
/// out: they remain addressable, but do not take a place among the few names Siri keeps.
public enum SiriVokabularRegel {
    /// Ceiling: Apple names no number, only that long lists may be cut; the most active chats come first.
    public static let grenze = 30

    public static func namen(_ verzeichnis: SiriVerzeichnis,
                             grenze: Int = grenze) -> (kontakte: [String], gruppen: [String]) {
        var kontakte: [String] = [], gruppen: [String] = []
        var gesehen = Set<String>()
        for kandidat in verzeichnis.kandidaten where !kandidat.istStumm {
            let name = kandidat.anzeigename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, gesehen.insert((kandidat.istDirekt ? "k:" : "g:") + PersonIndex.key(for: name)).inserted
            else { continue }
            if kandidat.istDirekt {
                if kontakte.count < grenze { kontakte.append(name) }
            } else if gruppen.count < grenze {
                gruppen.append(name)
            }
        }
        return (kontakte, gruppen)
    }
}
