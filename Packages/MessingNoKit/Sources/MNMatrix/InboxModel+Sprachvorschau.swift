import Foundation
import MNSummary

/// The inbox side of the voice preview: one queue for both platforms, fed by the host's local speech recognition.
extension InboxModel {
    /// Injects local speech recognition and the N16 exclusion state once per launch. Mac and iPhone call the same path;
    /// only the recognizer differs. Without this call the inbox shows the previous microphone preview.
    public func configureSprachvorschau(ablage: SprachvorschauAblage = SprachvorschauAblage(),
                                        transcribe: @escaping @Sendable (URL) async -> String?,
                                        isExcluded: @escaping @Sendable (String) async -> Bool?) async {
        guard sprachvorschauLauf == nil else { return }
        let lauf = SprachvorschauLauf(
            ablage: ablage,
            hole: { [weak self] roomID in await self?.holeSprachvorschau(roomID) },
            transkribiere: transcribe,
            ausgenommen: isExcluded)
        lauf.onChange = { [weak self] in self?.sprachvorschauBuendeln() }
        sprachvorschauLauf = lauf
        await lauf.lade()
        sprachvorschauAnbieten()
    }

    /// Stops the queue and forgets its lines. The encrypted cache and its key go with `SignOutCleanup`.
    public func stopSprachvorschau() {
        sprachvorschauLauf?.abbrechen()
    }

    /// The N16 switch changed. The rows drop their short versions at once and the exclusion state is read again;
    /// the inbox does not wait for the next room-list refresh.
    public func sprachvorschauAusnahmeGeaendert() {
        guard let lauf = sprachvorschauLauf else { return }
        lauf.ausnahmeGeaendert()
        sprachvorschauAktualisieren()
    }

    /// Reads the newest voice message of one room. The audio is fetched without the SDK's media cache and lands in
    /// this app's temporary folder; `SignOutCleanup` removes leftovers at start and sign-out.
    @MainActor
    private func holeSprachvorschau(_ roomID: String) async -> SprachvorschauQuelle? {
        guard let room = rooms.first(where: { $0.id == roomID }), room.isVoiceLast, room.keyFailure == nil,
              let ts = room.timestamp else { return nil }
        let eventID: String
        if let bekannt = room.lastEventID {
            eventID = bekannt
        } else if let neueste = await newestMessageID(in: roomID) {
            eventID = neueste
        } else {
            return nil
        }
        guard let datei = await assistantMediaFile(roomID: roomID, eventID: eventID,
                                                   tempDir: FileManager.default.temporaryDirectory) else { return nil }
        // The row may have moved on while the audio was on its way: a newer message must not inherit this text.
        guard rooms.first(where: { $0.id == roomID })?.timestamp == ts else {
            try? FileManager.default.removeItem(at: datei.url)
            return nil
        }
        return SprachvorschauQuelle(eventID: eventID, datei: datei.url, sekunden: datei.seconds)
    }

    /// Offers the current list to the queue. Called after every refresh; the queue itself skips handled events.
    func sprachvorschauAnbieten() {
        guard let lauf = sprachvorschauLauf else { return }
        lauf.anbieten(visibleRooms)
    }

    /// How long answers of the queue are collected before the rows take them.
    nonisolated static var sprachvorschauBuendelung: Duration { .milliseconds(250) }

    /// The queue answers one exclusion read after another, for every voice chat in view and again on later refreshes.
    /// Each answer walked and compared the whole list on the main thread; on the start of build 1974 that was a steady
    /// share of the busy main thread (issue #87). The answers of a short moment now reach the rows together. A changed
    /// switch (`sprachvorschauAusnahmeGeaendert`) still clears the lines at once.
    private func sprachvorschauBuendeln() {
        guard sprachvorschauAuftrag == nil else { return }
        sprachvorschauAuftrag = Task { [weak self] in
            try? await Task.sleep(for: Self.sprachvorschauBuendelung)
            guard let self else { return }
            self.sprachvorschauAuftrag = nil
            self.sprachvorschauAktualisieren()
        }
    }

    private func sprachvorschauAktualisieren() {
        guard let lauf = sprachvorschauLauf else { return }
        var next = rooms
        lauf.wendeAn(&next)
        applySprachvorschau(next)
    }
}
