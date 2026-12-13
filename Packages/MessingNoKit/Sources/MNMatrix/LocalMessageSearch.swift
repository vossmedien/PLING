import Foundation
import MatrixRustSDK

/// Searches the local, decrypted SDK store so end-to-bridge encrypted rooms are included.
/// The homeserver search API cannot read those rooms, so this complements `MessageSearch`.
public enum LocalMessageSearch {
    /// Runs the SDK search for `term`, paginates until the sources are exhausted or `timeout` passes.
    public static func search(client: Client, term: String, timeout: Duration = .seconds(8)) async -> [SearchHit] {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else { return [] }
        let service = client.searchService()
        let collector = Collector()
        let handle = await service.subscribeToResults(listener: collector)
        defer { handle.cancel() }
        do {
            try await service.setQuery(query: needle)
        } catch {
            return []
        }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if case .idle(let endReached) = service.paginationState() {
                if endReached { break }
                do { try await service.paginate() } catch { break }
            } else {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        return collector.hits
    }

    private final class Collector: SearchServiceResultsListener, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [SearchServiceResult] = []

        var hits: [SearchHit] {
            lock.withLock {
                values.compactMap { result in
                    guard case .message(let roomID, let message) = result else { return nil }
                    guard let body = SDKMapping.preview(message.content), !body.isEmpty else { return nil }
                    return SearchHit(id: message.eventId, roomID: roomID,
                                     senderID: message.sender,
                                     senderName: SDKMapping.name(message.senderProfile, fallback: message.sender),
                                     body: body, timestamp: Anzeigezeit.neueste(SDKMapping.date(message.timestamp)))
                }
            }
        }

        func onUpdate(updates: [SearchServiceResultsUpdate]) {
            lock.withLock {
                for update in updates {
                    switch update {
                    case .append(let values): self.values.append(contentsOf: values)
                    case .clear: values.removeAll()
                    case .pushFront(let value): values.insert(value, at: 0)
                    case .pushBack(let value): values.append(value)
                    case .popFront: if !values.isEmpty { values.removeFirst() }
                    case .popBack: if !values.isEmpty { values.removeLast() }
                    case .insert(let index, let value): if Int(index) <= values.count { values.insert(value, at: Int(index)) }
                    case .set(let index, let value): if Int(index) < values.count { values[Int(index)] = value }
                    case .remove(let index): if Int(index) < values.count { values.remove(at: Int(index)) }
                    case .truncate(let length): if Int(length) < values.count { values.removeSubrange(Int(length)...) }
                    case .reset(let values): self.values = values
                    }
                }
            }
        }
    }
}
