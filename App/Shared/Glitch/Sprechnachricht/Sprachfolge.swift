import Foundation
import MNMatrix

/// One timeline row as the follow rule sees it: who sent it and whether it carries a voice note.
/// Plain values, so the rule stays a pure function with tests and no view or network in reach.
nonisolated struct Sprachfolgezeile: Equatable, Sendable {
    let id: String
    let absender: String
    let istSprachnachricht: Bool

    init(id: String, absender: String, istSprachnachricht: Bool) {
        self.id = id
        self.absender = absender
        self.istSprachnachricht = istSprachnachricht
    }
}

/// WhatsApp-style run of voice notes: only the immediately following voice note of the same sender continues it.
/// Any other message or another sender in between ends the run; read and unread notes count alike.
nonisolated enum Sprachfolge {
    /// A short audible gap between two notes, so the switch sounds deliberate instead of like a stutter.
    static let pause: Duration = .milliseconds(300)

    /// The next note of the run after `id`, or nil when the run ends there.
    static func naechste(nach id: String, in zeilen: [Sprachfolgezeile]) -> String? {
        guard let index = zeilen.firstIndex(where: { $0.id == id }), index + 1 < zeilen.count else { return nil }
        let folgende = zeilen[index + 1]
        guard folgende.istSprachnachricht, folgende.absender == zeilen[index].absender else { return nil }
        return folgende.id
    }

    /// Timeline order without day dividers, the read marker and rows that are no message.
    static func zeilen(aus rows: [TimelineRow]) -> [Sprachfolgezeile] {
        rows.compactMap { row in
            guard case .message(let nachricht) = row else { return nil }
            var sprache = false
            if case .audio = nachricht.kind { sprache = true }
            return Sprachfolgezeile(id: nachricht.id, absender: nachricht.senderID, istSprachnachricht: sprache)
        }
    }

    /// The next note of the run with everything the player needs to load it. `datei` loads the file for a
    /// message the same way the row does, so the run never needs a view of its own.
    @MainActor
    static func eintrag(nach id: String, in rows: [TimelineRow],
                        datei: @escaping @MainActor @Sendable (ChatMessage, String) async -> URL?) -> Sprachfolgeeintrag? {
        guard let folgende = naechste(nach: id, in: zeilen(aus: rows)),
              case .message(let nachricht)? = rows.first(where: { $0.id == folgende }),
              case .audio(let name) = nachricht.kind else { return nil }
        let dateiname = name.isEmpty ? "audio.m4a" : name
        return Sprachfolgeeintrag(id: nachricht.id, dauer: nachricht.voiceNote?.duration,
                                  wellenform: nachricht.voiceNote?.waveform) {
            await datei(nachricht, dateiname)
        }
    }
}

/// The next note a running run may start on its own: what the player needs to load it without a view.
@MainActor
struct Sprachfolgeeintrag {
    let id: String
    let dauer: TimeInterval?
    let wellenform: [UInt16]?
    let datei: @MainActor @Sendable () async -> URL?

    init(id: String, dauer: TimeInterval?, wellenform: [UInt16]?, datei: @escaping @MainActor @Sendable () async -> URL?) {
        self.id = id
        self.dauer = dauer
        self.wellenform = wellenform
        self.datei = datei
    }
}
