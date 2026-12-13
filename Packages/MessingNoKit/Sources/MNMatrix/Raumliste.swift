import Foundation
import MatrixRustSDK

/// SDK updates describe indices in the *preceding* vector. An independent MainActor task per
/// callback could apply them out of order or after signing out. One consumer per subscription.
final class RoomListListener: RoomListEntriesListener, Sendable {
    // The SDK handles point at the thread-safe core, as in DiffPaket.
    private struct Paket: @unchecked Sendable { let updates: [RoomListEntriesUpdate] }
    private let eingang: AsyncStream<Paket>.Continuation
    private let aufgabe: Task<Void, Never>

    init(anwenden: @escaping @MainActor @Sendable ([RoomListEntriesUpdate]) -> Void) {
        let (strom, fortsetzung) = AsyncStream<Paket>.makeStream()
        eingang = fortsetzung
        aufgabe = Task { @MainActor in
            for await paket in strom {
                guard !Task.isCancelled else { return }
                anwenden(paket.updates)
            }
        }
    }

    func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) {
        eingang.yield(Paket(updates: roomEntriesUpdate))
    }

    func beenden() {
        aufgabe.cancel()
        eingang.finish()
    }

    deinit { beenden() }
}

/// Keep every slot for the next SDK diff, but expose a single row per room, even during a move.
enum Raumliste {
    static func eindeutigeIDs(_ ids: [String], anzahl: Int) -> [String] {
        guard ids.count != anzahl else { return ids }
        var gesehen = Set<String>()
        return ids.filter { gesehen.insert($0).inserted }
    }

    /// The SDK's complete room set also includes invites beyond the paged inbox. Reading each
    /// membership synchronously on the main actor during every refresh blocked text input.
    static func einladungen(_ client: Client) async -> [Room] {
        client.rooms().filter { $0.membership() == .invited }
    }
}
