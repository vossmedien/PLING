import AVFoundation
import Speech
import Observation

/// Live dictation into the composer (speech to text, no audio is sent).
@MainActor
@Observable
public final class DictationEngine {
    public init() {}

    public private(set) var isDictating = false
    public private(set) var transcript = ""
    public private(set) var errorText: String?

    /// Built on the first dictation, not with the view. A chat switch creates a new composer, and the
    /// speech recogniser alone cost several hundred milliseconds on the main thread.
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    private final class RequestBox: @unchecked Sendable {
        let request: SFSpeechAudioBufferRecognitionRequest
        init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
    }

    public func start() async -> Bool {
        guard !isDictating else { return true }
        errorText = nil
        transcript = ""
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            errorText = "Mikrofonzugriff fehlt."
            return false
        }
        let speechStatus = await Self.speechAuthorization()
        guard speechStatus == .authorized else {
            errorText = "Spracherkennung ist nicht erlaubt."
            return false
        }
        let recognizer = self.recognizer ?? SFSpeechRecognizer(locale: Locale(identifier: "de-DE"))
        self.recognizer = recognizer
        guard let recognizer, recognizer.isAvailable else {
            errorText = "Spracherkennung ist gerade nicht verfügbar."
            return false
        }
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine

        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        do {
            // `.record` has no output to mix or duck: `duckOthers` is not a valid option for it, and the system would
            // silently keep the previous category. Recording alone needs the plain record category.
            try audioSession.setCategory(.record, mode: .measurement, options: [])
            try audioSession.setActive(true)
        } catch {
            errorText = "Mikrofon konnte nicht geöffnet werden."
            return false
        }
        #endif
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Dictation must not leave the device (`docs/MCP-PLAN.md` §10.6). Without a local model, dictation stays off
        // instead of falling back to a network path.
        guard recognizer.supportsOnDeviceRecognition else {
            errorText = "Diktat gibt es auf diesem Gerät nur mit lokaler Erkennung."
            return false
        }
        request.requiresOnDeviceRecognition = true
        let box = RequestBox(request)

        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        // Invalid formats (e.g. a virtual device that is not running) make AVAudioEngine throw an
        // Objective-C/C++ exception that Swift cannot catch, so refuse to install the tap instead.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorText = "Kein gültiges Audio-Eingabegerät gefunden."
            engine.stop()
            return false
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            box.request.append(buffer)
        }
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let failed = error != nil
            Task { @MainActor in
                guard let self else { return }
                if let text, text.isEmpty == false {
                    self.transcript = text
                }
                if failed, self.isDictating {
                    self.errorText = "Diktat beendet."
                }
            }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.request = nil
            task?.cancel()
            task = nil
            errorText = "Aufnahme konnte nicht gestartet werden."
            return false
        }
        self.request = request
        isDictating = true
        return true
    }

    /// Stops dictation and returns the recognised text.
    /// TCC answers on a background queue; the continuation must not be actor-isolated.
    private nonisolated static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func stop() -> String {
        if isDictating {
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
            isDictating = false
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
        let result = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        return result
    }

    /// Lab counter: a chat switch must cancel a running dictation.
    public nonisolated(unsafe) static var abbrueche = 0

    public func cancel() {
        Self.abbrueche += 1
        _ = stop()
        transcript = ""
    }
}
