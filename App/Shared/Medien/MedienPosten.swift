import MNCore
import MNMatrix
import Observation
import SwiftUI

/// One attachment as the viewer needs it: a display name, its kind, and a way to get the content.
/// The same value drives the Mac and the iPhone view, so both name, judge and load a file identically.
struct MedienPosten: Identifiable {
    let id: String
    /// Sender's name, already cleaned by `MedienName`; never used as a path.
    let name: String
    let art: MedienArt
    /// Declared bytes from the event, checked before the SDK loads anything.
    let groesse: Int64?
    /// Shown above the gallery: who sent it and when.
    let absender: String?
    let datum: Date?
    /// MSC2530 caption under the gallery.
    let unterschrift: String?
    let laden: @MainActor () async throws -> MedienInhalt
    /// How the conversation removes the decrypted file; the loader calls it on close and on a stale result.
    let raeume: (@MainActor (URL) -> Void)?
    /// A film that plays while it is still arriving. Nil for everything else and for media whose size
    /// the event does not declare.
    let videoStart: (@MainActor () async -> VideoStart?)?

    init(id: String, name: String, art: MedienArt, groesse: Int64?,
         absender: String? = nil, datum: Date? = nil, unterschrift: String? = nil,
         raeume: (@MainActor (URL) -> Void)? = nil,
         videoStart: (@MainActor () async -> VideoStart?)? = nil,
         laden: @escaping @MainActor () async throws -> MedienInhalt) {
        self.id = id
        self.name = name
        self.art = art
        self.groesse = groesse
        self.absender = absender
        self.datum = datum
        self.unterschrift = unterschrift
        self.raeume = raeume
        self.videoStart = videoStart
        self.laden = laden
    }

    var anzeigeName: String { MedienName.anzeige(name) }

    /// Pictures and GIFs are shown from their bytes, not as a file; the zoom surface handles both.
    var istBild: Bool { art == .bild || art == .gif }

    /// A chat message as a viewer item. Images load their full picture (the row only keeps a thumbnail);
    /// everything else loads the decrypted file through the message's media source.
    @MainActor
    static func aus(_ message: ChatMessage, conversation: ConversationModel) -> MedienPosten? {
        let name: String
        switch message.kind {
        case .image(let n): name = n
        // A sticker carries no name of its own; it is a picture and opens as one.
        case .sticker: name = "sticker.png"
        case .video(let n), .audio(let n), .file(let n): name = n
        default: return nil
        }
        var art = MedienArt.aus(name: name, mime: message.mediaMime)
        switch message.kind {
        case .image: art = message.istGifBild || art == .gif ? .gif : .bild
        case .video: art = .video
        case .audio: art = .audio
        default: break
        }
        var start: (@MainActor () async -> VideoStart?)?
        if art == .video { start = { await conversation.videoStart(fuer: message) } }
        return MedienPosten(id: message.id,
                            name: name.isEmpty ? "anhang" : name,
                            art: art,
                            groesse: message.mediaSize,
                            absender: message.angezeigtEigen ? "Du" : message.senderName,
                            datum: message.timestamp,
                            unterschrift: message.caption,
                            raeume: { conversation.entferneMediendatei($0) },
                            videoStart: start,
                            laden: {
                                if art.istBild || art == .gif {
                                    let daten = try await conversation.bildDaten(for: message)
                                    return .daten(daten)
                                }
                                let datei = try await conversation.medienDatei(for: message, fileName: name)
                                return .datei(datei)
                            })
    }

    /// An already existing file; the lab uses this with invented media, the app never does.
    static func ortsdatei(_ url: URL, art: MedienArt? = nil) -> MedienPosten {
        MedienPosten(id: url.path, name: url.lastPathComponent,
                     art: art ?? MedienArt.aus(name: url.lastPathComponent), groesse: nil,
                     laden: { .datei(url) })
    }

    /// Bytes the viewer already holds.
    static func daten(_ data: Data, name: String, id: String = UUID().uuidString) -> MedienPosten {
        MedienPosten(id: id, name: name, art: MedienArt.aus(name: name), groesse: Int64(data.count),
                     laden: { .daten(data) })
    }
}

/// Which attachments are open and which one is in front. Lives at the screen, not in a chat row: rows come and
/// go with the timeline, and a viewer hanging on a row could not be closed once the row left.
@MainActor @Observable
final class MedienAuswahl {
    private(set) var posten: [MedienPosten] = []
    private(set) var index = 0

    var istOffen: Bool { !posten.isEmpty }
    var aktuell: MedienPosten? { posten.indices.contains(index) ? posten[index] : nil }

    /// All media of the open chat, in timeline order. The name is historical; paging covers pictures, GIFs and videos.
    var bilder: [MedienPosten] { posten }
    var istBildersammlung: Bool { posten.count > 1 }

    /// The chat the viewer was opened from; used to load older media at the beginning.
    private var conversation: ConversationModel?

    /// The room an edited copy can go back into (#41); nil when the viewer was opened without a chat.
    var raumID: String? { conversation?.roomID }

    func oeffnen(_ liste: [MedienPosten], bei id: String) {
        posten = liste
        index = max(0, liste.firstIndex { $0.id == id } ?? 0)
        conversation = nil
    }

    /// One place that decides what a tapped message opens: every visual medium of the chat, so the viewer can page.
    func oeffnen(_ message: ChatMessage, in conversation: ConversationModel) {
        guard let treffer = MedienPosten.aus(message, conversation: conversation) else { return }
        let alle = conversation.rows.compactMap { row -> MedienPosten? in
            guard case .message(let nachricht) = row else { return nil }
            return MedienPosten.aus(nachricht, conversation: conversation)
        }
        oeffnen(alle.isEmpty ? [treffer] : alle, bei: treffer.id)
        self.conversation = conversation
    }

    func schliessen() {
        posten = []
        index = 0
        conversation = nil
    }

    /// Forward through the loaded media. At the end nothing follows until newer media arrive from the timeline.
    func weiter() {
        guard index + 1 < posten.count else { return }
        index += 1
    }

    /// Backwards; at the first loaded medium the chat loads one older page and puts the previous medium in front.
    func zurueck() {
        if index > 0 {
            index -= 1
            return
        }
        Task { await ladeAeltere() }
    }

    private func ladeAeltere() async {
        guard let conversation, !conversation.reachedStart, !conversation.isLoadingOlder else { return }
        let aktuellID = aktuell?.id
        await conversation.loadOlder()
        let neu = conversation.rows.compactMap { row -> MedienPosten? in
            guard case .message(let nachricht) = row else { return nil }
            return MedienPosten.aus(nachricht, conversation: conversation)
        }
        guard !neu.isEmpty else { return }
        posten = neu
        if let aktuellID, let stelle = neu.firstIndex(where: { $0.id == aktuellID }) {
            index = max(0, stelle - 1)
        } else {
            index = 0
        }
    }
}

extension Notification.Name {
    /// Sent by the viewers when the user wants the open medium in the chat; the chat scrolls to the id.
    static let messingnoZeigeImChat = Notification.Name("messingno.zeigeImChat")
}
