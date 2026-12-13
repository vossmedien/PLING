import Foundation

/// One album bubble or a single message. The timeline keeps its message rows; this groups only the drawing.
public struct AlbumGruppe: Identifiable, Hashable, Sendable {
    public let nachrichten: [ChatMessage]

    public var id: String { nachrichten.first?.id ?? "leer" }
    public var istAlbum: Bool { nachrichten.count >= 2 }
    /// A caption may sit on the last picture; then it belongs under the grid, not in its own bubble.
    public var unterschrift: String? { nachrichten.last?.caption }
    public var letzte: ChatMessage? { nachrichten.last }

    /// The album is one drawn row for all its pictures: a jump to any of them lands on it (review 288f7426).
    public func enthaelt(eventID: String) -> Bool {
        nachrichten.contains { $0.eventID == eventID }
    }

    public init(_ nachrichten: [ChatMessage]) {
        self.nachrichten = nachrichten
    }
}

/// WhatsApp-like albums: consecutive pictures/videos from the same sender, at most two minutes apart, without a
/// text in between. A caption can only belong to the last picture of a grid; a captioned picture in the middle ends
/// the group and stays a single bubble.
public enum AlbumGruppierung {
    public static let maxAbstand: TimeInterval = 120

    public static func istMedium(_ message: ChatMessage) -> Bool {
        switch message.kind {
        case .image, .video: true
        default: false
        }
    }

    public static func gruppiere(_ nachrichten: [ChatMessage]) -> [AlbumGruppe] {
        var ergebnis: [AlbumGruppe] = []
        var lauf: [ChatMessage] = []

        func schliessen() {
            guard !lauf.isEmpty else { return }
            ergebnis.append(AlbumGruppe(lauf))
            lauf = []
        }

        for nachricht in nachrichten {
            guard istMedium(nachricht) else {
                schliessen()
                continue
            }
            if let letzte = lauf.last {
                let gleicherAbsender = nachricht.senderID == letzte.senderID
                let abstand = abs(nachricht.timestamp.timeIntervalSince(letzte.timestamp))
                if !gleicherAbsender || abstand > maxAbstand {
                    schliessen()
                }
            }
            if let letzte = lauf.last {
                // A caption may only sit on the last picture of a grid; anything after a captioned picture starts a
                // new one. A caption on the last picture stays under the grid.
                if letzte.caption != nil {
                    schliessen()
                }
            }
            lauf.append(nachricht)
        }
        schliessen()
        return ergebnis
    }
}
