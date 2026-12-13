import AppIntents
import Foundation
import MNMatrix

/// Marks this module as a source of App Intents metadata; each app includes it through its own package type.
public struct PlingIntentsPaket: AppIntentsPackage {}

/// One addressable chat for Shortcuts and Siri: room ID, name, service, kind. The ID is the room, never the name,
/// because two people called Anna are two chats (`SiriVerzeichnis`, research §8).
public struct ChatEntity: AppEntity, Identifiable, Sendable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
    public static let defaultQuery = ChatEntityQuery()

    public let id: String

    @Property(title: "Name")
    public var name: String

    @Property(title: "Dienst")
    public var dienst: String

    @Property(title: "Gruppe")
    public var istGruppe: Bool

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: istGruppe ? "\(dienst) · Gruppe" : "\(dienst)")
    }

    public init(_ kandidat: SiriKandidat) {
        id = kandidat.roomID
        name = kandidat.anzeigename
        dienst = kandidat.netzwerk.displayName
        istGruppe = !kandidat.istDirekt
    }
}

public struct ChatEntityQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [ChatEntity] {
        let verzeichnis = try await Self.verzeichnis()
        return identifiers.compactMap { id in
            verzeichnis.kandidaten.first { $0.roomID == id }.map(ChatEntity.init)
        }
    }

    public func entities(matching string: String) async throws -> [ChatEntity] {
        let verzeichnis = try await Self.verzeichnis()
        return await KurzbefehlAblauf.treffer(string, in: verzeichnis).map(ChatEntity.init)
    }

    public func suggestedEntities() async throws -> [ChatEntity] {
        let verzeichnis = try await Self.verzeichnis()
        return await KurzbefehlAblauf.vorschlaege(verzeichnis).map(ChatEntity.init)
    }

    @MainActor
    private static func verzeichnis() async throws -> SiriVerzeichnis {
        try await KurzbefehlZentrale.bereit().verzeichnis
    }
}
