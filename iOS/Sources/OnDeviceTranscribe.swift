import AVFoundation
import Foundation
import MNAsk
import Speech

/// On-device speech recognition for voice messages on iOS.
///
/// iOS 26 transcribes with `SpeechAnalyzer`/`SpeechTranscriber`: Apple's new on-device model is made for long,
/// conversational and distant audio, while the old SFSpeechRecognizer dictation model produced unusable text for
/// real WhatsApp voice notes. Older systems keep that path.
///
/// `nonisolated`: the Speech framework calls back on its own queues, so a MainActor-isolated
/// callback would trap. Recognition runs on the device only.
enum OnDeviceTranscribe {
    struct TranscriptionError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Strictly on-device transcription for the assistant. No `SFSpeechRecognizer` fallback: that path could send the
    /// audio to Apple when the device reports no local model (`docs/MCP-PLAN.md` §10.6, §10.9).
    nonisolated static func textLocally(fileURL: URL, locale: Locale = Locale.current,
                                        tempDirectory: URL? = nil) async throws -> String {
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw TranscriptionError(message: "Spracherkennung wurde nicht erlaubt (Einstellungen › Datenschutz).")
        }
        guard #available(iOS 26.0, *) else {
            throw TranscriptionError(message: "Auf diesem System gibt es keine rein lokale Spracherkennung.")
        }
        return try await textWithAnalyzer(fileURL: fileURL, locale: locale, installAssets: false,
                                          tempDirectory: tempDirectory)
    }

    nonisolated static func text(fileURL: URL, locale: Locale = Locale(identifier: "de-DE")) async throws -> String {
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw TranscriptionError(message: "Spracherkennung wurde nicht erlaubt (Einstellungen › Datenschutz).")
        }

        if #available(iOS 26.0, *) {
            do {
                let transcribed = try await textWithAnalyzer(fileURL: fileURL, locale: locale)
                if !transcribed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return transcribed }
                log("analyzer returned no text")
            } catch {
                log("analyzer failed: \(error.localizedDescription)")
            }
        }
        return try await textWithRecognizer(fileURL: fileURL, locale: locale)
    }

    /// Batch transcription with the iOS 26 speech model. Assets are downloaded once by the system and run
    /// on this device only; nothing is sent to Apple.
    @available(iOS 26.0, *)
    nonisolated private static func textWithAnalyzer(fileURL: URL, locale: Locale, installAssets: Bool = true,
                                                     tempDirectory: URL? = nil) async throws -> String {
        guard SpeechTranscriber.isAvailable else {
            throw TranscriptionError(message: "Spracherkennung ist auf diesem Gerät nicht verfügbar.")
        }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError(message: "Für \(locale.identifier) ist keine lokale Spracherkennung verfügbar.")
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        if installAssets {
            try await Self.installAssets(for: transcriber)
        } else {
            let wanted = Set(transcriber.selectedLocales.map { $0.identifier(.bcp47) })
            let installedLocales = await SpeechTranscriber.installedLocales
            let installed = Set(installedLocales.map { $0.identifier(.bcp47) })
            guard SpeechAssetPolicy.missing(installed: installed, wanted: wanted).isEmpty else {
                throw TranscriptionError(message: "Für \(locale.identifier) fehlt das Sprachpaket. Bitte in den Einstellungen laden.")
            }
        }

        let source = (try? await AudioTranscode.m4a(from: fileURL,
                                                    in: tempDirectory ?? FileManager.default.temporaryDirectory)) ?? fileURL
        defer { if source != fileURL { try? FileManager.default.removeItem(at: source) } }
        let audioFile: AVAudioFile
        do { audioFile = try AVAudioFile(forReading: source) }
        catch { throw TranscriptionError(message: "Audio konnte nicht gelesen werden: \(error.localizedDescription)") }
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
            throw TranscriptionError(message: "Transkription fehlgeschlagen: \(error.localizedDescription)")
        }
        return try await collector.value
    }

    /// Loads the speech model for the transcriber's locale once. Downloading is a system asset task,
    /// recognition itself stays on this device.
    @available(iOS 26.0, *)
    nonisolated private static func installAssets(for transcriber: SpeechTranscriber) async throws {
        let wanted = Set(transcriber.selectedLocales.map { $0.identifier(.bcp47) })
        let installedLocales = await SpeechTranscriber.installedLocales
        let installed = Set(installedLocales.map { $0.identifier(.bcp47) })
        guard !wanted.isSubset(of: installed) else { return }
        log("installing speech assets for \(wanted.sorted())")
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        try await request.downloadAndInstall()
    }

    /// Legacy path for iOS 17/18 and devices without the new speech model.
    nonisolated private static func textWithRecognizer(fileURL: URL, locale: Locale) async throws -> String {
        final class Flag: @unchecked Sendable { var finished = false }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw TranscriptionError(message: "Spracherkennung ist auf diesem Gerät nicht verfügbar.")
        }
        let source = (try? await AudioTranscode.m4a(from: fileURL)) ?? fileURL
        defer { if source != fileURL { try? FileManager.default.removeItem(at: source) } }
        let request = SFSpeechURLRecognitionRequest(url: source)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false
        let flag = Flag()
        // Neither object is retained by the framework: released here, the callback would never come.
        var task: SFSpeechRecognitionTask?
        defer { withExtendedLifetime((recognizer, task)) {} }
        return try await withCheckedThrowingContinuation { cont in
            task = recognizer.recognitionTask(with: request) { result, error in
                guard !flag.finished else { return }
                if let error {
                    flag.finished = true
                    cont.resume(throwing: TranscriptionError(message: "Transkription fehlgeschlagen: \(error.localizedDescription)"))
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
}
