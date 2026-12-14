import AVFoundation
import Foundation
import FoundationModels
import MNAsk
import Speech

/// Summaries, reply suggestions and transcription that run entirely on this Mac (Apple's on-device model / Speech).
enum OnDeviceAI {
    static var isAvailable: Bool {
        guard #available(macOS 26.0, *) else { return false }
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static var unavailableReason: String {
        guard #available(macOS 26.0, *) else { return "Zusammenfassungen brauchen macOS 26 mit Apple Intelligence." }
        switch SystemLanguageModel.default.availability {
        case .available: return ""
        case .unavailable(let reason): return "Apple Intelligence ist nicht verfügbar (\(reason))."
        }
    }

    /// Keeps the prompt inside the model's context window: newest lines win.
    static func transcript(_ lines: [String], maxCharacters: Int = 9000) -> String {
        var total = 0
        var kept: [String] = []
        for line in lines.reversed() {
            total += line.count + 1
            if total > maxCharacters { break }
            kept.append(line)
        }
        return kept.reversed().joined(separator: "\n")
    }

    @available(macOS 26.0, *)
    @Generable
    struct Suggestions {
        @Guide(description: "Drei kurze Antworten, die der Nutzer jetzt selbst senden würde, in der Sprache des Chats, je höchstens 12 Wörter", .count(3))
        var replies: [String]
    }

    static func replySuggestions(_ lines: [String], incomingSender: String, incoming: String) async throws -> [String] {
        guard #available(macOS 26.0, *) else { return [] }
        let session = LanguageModelSession(instructions: """
        Du hilfst dem Nutzer beim Antworten in einem Chat. Formuliere drei kurze, natürliche Antworten, die der \
        NUTZER jetzt senden könnte, in der Ich-Perspektive und passend zur letzten eingehenden Nachricht. \
        Schreibe keine Fragen an den Nutzer, keine Begrüßungen des Nutzers und keine Antworten der Gegenseite.
        """)
        let context = transcript(lines, maxCharacters: 2200)
        let response = try await session.respond(to: """
        Verlauf („Ich“ = Nutzer):
        \(context)

        Letzte eingehende Nachricht von \(incomingSender): \(incoming)

        Drei Antworten, die der Nutzer senden könnte:
        """, generating: Suggestions.self)
        return response.content.replies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Strictly on-device transcription for the assistant. No `SFSpeechRecognizer` fallback: that path could send the
    /// audio to Apple when the device reports no local model (`docs/MCP-PLAN.md` §10.6, §10.9).
    nonisolated static func transcribeLocally(fileURL: URL, locale: Locale = Locale.current,
                                              tempDirectory: URL? = nil) async throws -> String {
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else { throw AIError("Spracherkennung wurde nicht erlaubt (Systemeinstellungen › Datenschutz).") }
        guard #available(macOS 26.0, *) else {
            throw AIError("Auf diesem System gibt es keine rein lokale Spracherkennung.")
        }
        return try await transcribeWithAnalyzer(fileURL: fileURL, locale: locale,
                                               installAssets: false, tempDirectory: tempDirectory)
    }

    /// On-device speech recognition of a voice message file.
    ///
    /// macOS 26 transcribes with `SpeechAnalyzer`/`SpeechTranscriber`: Apple's new on-device model is made for
    /// long, conversational and distant audio. The old SFSpeechRecognizer dictation model returned unusable text
    /// for real WhatsApp voice notes (noise, 48 kHz Opus, long rambling sentences). Older systems keep that path.
    ///
    /// `nonisolated`: the Speech framework calls back on its own queues. A MainActor-isolated
    /// closure would trap inside the callback (dispatch_assert_queue_fail), which crashed the app.
    nonisolated static func transcribe(fileURL: URL, locale: Locale = Locale(identifier: "de-DE")) async throws -> String {
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else { throw AIError("Spracherkennung wurde nicht erlaubt (Systemeinstellungen › Datenschutz).") }

        if #available(macOS 26.0, *) {
            do {
                let text = try await transcribeWithAnalyzer(fileURL: fileURL, locale: locale)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
                log("analyzer returned no text")
            } catch {
                log("analyzer failed: \(error.localizedDescription)")
            }
        }
        return try await transcribeWithRecognizer(fileURL: fileURL, locale: locale)
    }

    /// Batch transcription with the macOS 26 speech model. Assets are downloaded once by the system and run
    /// on this Mac only; nothing is sent to Apple.
    @available(macOS 26.0, *)
    nonisolated private static func transcribeWithAnalyzer(fileURL: URL, locale: Locale,
                                                           installAssets: Bool = true,
                                                           tempDirectory: URL? = nil) async throws -> String {
        guard SpeechTranscriber.isAvailable else { throw AIError("Spracherkennung ist auf diesem Mac nicht verfügbar.") }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw AIError("Für \(locale.identifier) ist keine lokale Spracherkennung verfügbar.")
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        if installAssets {
            try await Self.installAssets(for: transcriber)
        } else {
            // The assistant never downloads a speech model in the background; the settings ask first.
            let wanted = Set(transcriber.selectedLocales.map { $0.identifier(.bcp47) })
            let installedLocales = await SpeechTranscriber.installedLocales
            let installed = Set(installedLocales.map { $0.identifier(.bcp47) })
            guard SpeechAssetPolicy.missing(installed: installed, wanted: wanted).isEmpty else {
                throw AIError("Für \(locale.identifier) fehlt das Sprachpaket. Bitte in den Systemeinstellungen laden.")
            }
        }

        // WhatsApp voice notes are Ogg/Opus; AVAudioFile cannot decode that, so transcode first.
        let source: URL
        do { source = try await AudioTranscode.m4a(from: fileURL,
                                                   in: tempDirectory ?? FileManager.default.temporaryDirectory) }
        catch {
            log("transcode failed: \(error.localizedDescription)")
            source = fileURL
        }
        defer { if source != fileURL { try? FileManager.default.removeItem(at: source) } }
        let audioFile: AVAudioFile
        do { audioFile = try AVAudioFile(forReading: source) }
        catch { throw AIError("Audio konnte nicht gelesen werden: \(error.localizedDescription)") }
        log("analyzer source=\(source.lastPathComponent) seconds=\(Double(audioFile.length) / audioFile.processingFormat.sampleRate)")

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Collect concurrently: the results sequence is fed while the file is analyzed, and ends after finalize.
        let collector = Task { () throws -> String in
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw AIError("Transkription fehlgeschlagen: \(error.localizedDescription)")
        }
        return try await collector.value
    }

    /// Loads the speech model for the transcriber's locale once. Downloading is a system asset task,
    /// recognition itself stays on this Mac.
    @available(macOS 26.0, *)
    nonisolated private static func installAssets(for transcriber: SpeechTranscriber) async throws {
        let wanted = Set(transcriber.selectedLocales.map { $0.identifier(.bcp47) })
        let installedLocales = await SpeechTranscriber.installedLocales
        let installed = Set(installedLocales.map { $0.identifier(.bcp47) })
        guard !wanted.isSubset(of: installed) else { return }
        log("installing speech assets for \(wanted.sorted())")
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        try await request.downloadAndInstall()
    }

    /// Legacy path for macOS 14/15 and Macs without the new speech model.
    nonisolated private static func transcribeWithRecognizer(fileURL: URL, locale: Locale) async throws -> String {
        final class Flag: @unchecked Sendable { var finished = false }
        // Keep the recognizer alive until its task finishes; a released recognizer cancels silently.
        final class Holder: @unchecked Sendable {
            let recognizer: SFSpeechRecognizer
            var task: SFSpeechRecognitionTask?
            init(_ recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else { throw AIError("Spracherkennung nicht verfügbar.") }
        // WhatsApp voice notes are Ogg/Opus; Speech needs a format it can decode.
        let source: URL
        do { source = try await AudioTranscode.m4a(from: fileURL) }
        catch {
            log("transcode failed: \(error.localizedDescription)")
            source = fileURL
        }
        defer { if source != fileURL { try? FileManager.default.removeItem(at: source) } }
        if let size = try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int {
            log("source=\(source.lastPathComponent) size=\(size)")
        }
        let request = SFSpeechURLRecognitionRequest(url: source)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false
        let flag = Flag()
        let holder = Holder(recognizer)
        return try await withCheckedThrowingContinuation { cont in
            holder.task = holder.recognizer.recognitionTask(with: request) { result, error in
                guard !flag.finished else { return }
                if let error {
                    flag.finished = true
                    cont.resume(throwing: AIError("Transkription fehlgeschlagen: \(error.localizedDescription)"))
                    return
                }
                if let result, result.isFinal {
                    flag.finished = true
                    cont.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }

    nonisolated private static func log(_ message: String) {
        FileHandle.standardError.write(Data("MNSPEECH \(message)\n".utf8))
    }

    struct AIError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
