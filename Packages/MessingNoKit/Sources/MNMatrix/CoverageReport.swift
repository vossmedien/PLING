import Foundation
import MNAccess

/// Stage 0: the size of the local store and the rooms per service. Numbers only; no timeline, no name, no content.
/// The app shows this to the user; MCP sees only the part about granted rooms through `messingno_status`.
public struct CoverageReport: Equatable, Sendable {
    public var status: PortStatus

    public init(status: PortStatus) {
        self.status = status
    }

    public static func collect(port: any MessageReadPort) async throws -> CoverageReport {
        CoverageReport(status: try await port.status())
    }

    /// One line per number, safe for the log: no room, no person, no text.
    public var lines: [String] {
        var result: [String] = []
        for kind in StoreKind.allCases {
            guard let size = status.stores[kind] else { continue }
            result.append("\(kind.rawValue): \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
        }
        let services = status.roomsByNetwork.sorted { $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        result.append("Räume: \(status.roomsTotal) (\(services))")
        if status.unreadableRooms > 0 { result.append("Nicht lesbar: \(status.unreadableRooms)") }
        return result
    }
}
