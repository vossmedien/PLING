import Foundation
import MNAsk

/// Joins the two platform pieces for F3: the app downloads one voice message without the media cache, and the
/// platform's strictly on-device speech model turns it into text. Nothing leaves the device.
struct AssistantTranscriberAdapter: AssistantTranscriber {
    var file: @Sendable (String, String) async -> (url: URL, seconds: Double?)?
    var speech: @Sendable (URL) async -> String?

    func transcript(for audio: AssistantAudioRef) async -> AssistantTranscriptResult? {
        guard let (url, seconds) = await file(audio.roomID, audio.eventID) else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let text = await speech(url)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return AssistantTranscriptResult(text: text, seconds: seconds ?? audio.seconds ?? 60)
    }
}
