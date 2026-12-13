import AVFoundation
import Foundation
import Observation
import os

/// One voice note at a time, shared by every row on Mac and iPhone. Playback lives here and not in a row,
/// so scrolling, lazy lists and cell reuse never lose the position, and only one note can sound.
@MainActor @Observable
final class Sprachwiedergabe {
    static let shared = Sprachwiedergabe()

    enum Zustand: Equatable {
        case leer
        case laedt
        case spielt
        case pausiert
        case fertig
        case fehler
    }

    private(set) var meldungID: String?
    private(set) var zustand: Zustand = .leer
    private(set) var position: TimeInterval = 0
    private(set) var dauer: TimeInterval?
    private(set) var fehler: String?
    /// Bars in 0…1 for the current note, already normalized for display.
    private(set) var balken: [Double] = Sprachbalken.ersatz()
    /// Whether the bars came from the event; kept for the lab and for diagnosis, never needed for drawing.
    private(set) var balkenAusEreignis = false
    /// Bumped on every reset to 1× so the view can show a short, visible acknowledgement.
    private(set) var rueckmeldung = 0

    var tempo: Double {
        didSet {
            let gueltig = Sprachtempo.gueltig(tempo)
            if gueltig != tempo { tempo = gueltig }
            Sprachtempo.speichern(tempo)
            tempoEinheit.rate = Float(tempo)
        }
    }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let knoten = AVAudioPlayerNode()
    @ObservationIgnored private let tempoEinheit = AVAudioUnitTimePitch()
    @ObservationIgnored private var datei: AVAudioFile?
    @ObservationIgnored private var startBild: AVAudioFramePosition = 0
    @ObservationIgnored private var takt: Task<Void, Never>?
    @ObservationIgnored private var planung = 0
    @ObservationIgnored private var ladeLauf = 0
    @ObservationIgnored private var temporäreDateien: [URL] = []
    @ObservationIgnored private var sitzungAktiv = false
    @ObservationIgnored private var beobachtungen: [NSObjectProtocol] = []
    /// Resolves the note after the running one; nil when no run is active. Bound to the open chat, so a chat
    /// switch drops it together with `beenden()`.
    @ObservationIgnored private var folgeAufloeser: (@MainActor (String) async -> Sprachfolgeeintrag?)?
    /// Readable for a focused test that must hold the task while the resolver is suspended.
    @ObservationIgnored private(set) var folgeLauf: Task<Void, Never>?
    /// Hands the audio session back so music and podcasts resume. iOS deactivates for real; a focused test
    /// replaces it to count the exact release points without an audio device.
    @ObservationIgnored var sitzungFreigeben: @MainActor @Sendable () -> Void = {}

    init() {
        tempo = Sprachtempo.gespeichert()
        engine.attach(knoten)
        engine.attach(tempoEinheit)
        tempoEinheit.pitch = 0 // time pitch keeps the voice at its own pitch, also when slowing down
        tempoEinheit.rate = Float(tempo)
        #if os(iOS)
        sitzungFreigeben = { [weak self] in
            guard let self, self.sitzungAktiv else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.sitzungAktiv = false
        }
        beobachteSitzung()
        #endif
        #if os(macOS)
        beobachteEngine()
        #endif
    }

    var spielt: Bool { zustand == .spielt }
    var laedt: Bool { zustand == .laedt }

    /// The app left the active state: a running note must not keep sounding in the background.
    nonisolated static func endetImHintergrund(phaseAktiv: Bool) -> Bool { !phaseAktiv }

    func istAktiv(_ id: String) -> Bool { meldungID == id && zustand != .leer }

    var fortschritt: Double {
        guard let dauer, dauer > 0 else { return 0 }
        return min(1, max(0, position / dauer))
    }

    var positionstext: String { Sprachzeit.text(position) }
    var dauertext: String { Sprachzeit.text(dauer) }
    var tempotext: String { Sprachtempo.text(tempo) }

    /// Fraction to resume at after the end: the last sought spot, except at the very end where it starts over.
    nonisolated static func fortsetzAnteil(position: TimeInterval, dauer: TimeInterval?) -> Double {
        guard let dauer, dauer > 0 else { return 0 }
        return position >= dauer - 0.05 ? 0 : min(1, max(0, position / dauer))
    }

    /// Play, pause or resume the note; a different note replaces the running one.
    /// `folge` resolves the next note of a run; nil keeps this note a single playback.
    func umschalten(id: String, dauer ereignisDauer: TimeInterval?, wellenform: [UInt16]?,
                    folge: (@MainActor (String) async -> Sprachfolgeeintrag?)? = nil,
                    datei quelle: @escaping @MainActor () async -> URL?) async {
        await umschalten(id: id, dauer: ereignisDauer, wellenform: wellenform, startAnteil: nil, folge: folge, datei: quelle)
    }

    /// Loads a note and starts it at `startAnteil`; tapping a waveform that is not playing yet must not
    /// begin at zero and jump afterwards.
    func umschalten(id: String, dauer ereignisDauer: TimeInterval?, wellenform: [UInt16]?,
                    startAnteil: Double?, folge: (@MainActor (String) async -> Sprachfolgeeintrag?)? = nil,
                    datei quelle: @escaping @MainActor () async -> URL?) async {
        guard meldungID == id, datei != nil else {
            await laden(id: id, dauer: ereignisDauer, wellenform: wellenform, startAnteil: startAnteil,
                        folge: folge, quelle: quelle)
            return
        }
        switch zustand {
        case .spielt: pausieren()
        case .pausiert:
            if let startAnteil { springen(zu: startAnteil) }
            weiterspielen()
        case .fertig:
            // The scheduled data is used up. Resuming starts where the user last sought; the very end starts over.
            let anteil = startAnteil ?? Self.fortsetzAnteil(position: position, dauer: dauer)
            springen(zu: anteil)
            weiterspielen()
        case .laedt: break
        case .fehler, .leer:
            await laden(id: id, dauer: ereignisDauer, wellenform: wellenform, startAnteil: startAnteil, quelle: quelle)
        }
    }

    /// Starts the note from its beginning even when it already played.
    func erneutAbspielen(id: String, dauer ereignisDauer: TimeInterval?, wellenform: [UInt16]?,
                         datei quelle: @escaping @MainActor () async -> URL?) async {
        if meldungID != id || datei == nil {
            await laden(id: id, dauer: ereignisDauer, wellenform: wellenform, quelle: quelle)
        } else {
            springen(zu: 0)
            weiterspielen()
        }
    }

    private func laden(id: String, dauer ereignisDauer: TimeInterval?, wellenform: [UInt16]?,
                       startAnteil: Double? = nil,
                       folge: (@MainActor (String) async -> Sprachfolgeeintrag?)? = nil,
                       quelle: @escaping @MainActor () async -> URL?) async {
        ladeLauf += 1
        let lauf = ladeLauf
        aufraeumen()
        folgeAufloeser = folge
        meldungID = id
        zustand = .laedt
        position = 0
        dauer = ereignisDauer
        fehler = nil
        balkenAusEreignis = wellenform?.isEmpty == false
        balken = wellenform.map { Sprachbalken.reihe(aus: $0) } ?? Sprachbalken.ersatz()

        // A second load replaces this one; anything still in flight must not touch the player or keep files.
        var eigene: [URL] = []
        defer {
            if lauf != ladeLauf {
                for datei in eigene { try? FileManager.default.removeItem(at: datei) }
            }
        }

        #if os(iOS)
        if !sitzungAktiv {
            do { try Self.sitzungStarten(); sitzungAktiv = true }
            catch { fehlerMelden(error, name: "Audio"); return }
        }
        #endif

        guard let geliefert = await quelle() else {
            guard lauf == ladeLauf, !Task.isCancelled else { return }
            fehlerMelden(AudioFehler(.download), name: "Audio")
            return
        }
        eigene.append(geliefert)
        guard lauf == ladeLauf, !Task.isCancelled else { return }

        do {
            let spielbar = try await AudioTranscode.spielbar(geliefert)
            if spielbar != geliefert { eigene.append(spielbar) }
            guard lauf == ladeLauf, !Task.isCancelled else { return }
            let datei = try AVAudioFile(forReading: spielbar)
            guard datei.length > 0 else { throw AudioFehler(.dekodierung) }
            self.datei = datei
            let gemessen = Double(datei.length) / datei.processingFormat.sampleRate
            dauer = gemessen
            if !balkenAusEreignis {
                if let roh = await WellenformAblage.wellenform(id: id, ereignis: nil, datei: spielbar) {
                    guard lauf == ladeLauf else { return }
                    balken = Sprachbalken.reihe(aus: roh)
                }
            }
            guard lauf == ladeLauf, !Task.isCancelled else { return }
            try graphVorbereiten(datei)
            let start = AVAudioFramePosition((startAnteil ?? 0) * gemessen * datei.processingFormat.sampleRate)
            try abspielen(ab: min(max(0, start), datei.length))
            // Only now does this load own the files; an older load deletes its own copies in the defer above.
            temporäreDateien.append(contentsOf: eigene)
            eigene.removeAll()
            // A long chat session must not pile up decrypted notes: keep the newest few.
            while temporäreDateien.count > 4 {
                try? FileManager.default.removeItem(at: temporäreDateien.removeFirst())
            }
        } catch {
            guard lauf == ladeLauf else { return }
            fehlerMelden(error, name: bezeichnung(quelle: geliefert))
        }
    }

    struct WellenformErgebnis: Sendable {
        let roh: [UInt16]
        let dauer: TimeInterval?
    }

    /// Draws the bars before anyone presses play: event first, then cache, then the file computed here.
    /// Runs with a short delay in the view so fast scrolling does not download every voice note.
    /// At most two rows work at once; leaving the cell cancels the download, decode and computation.
    /// Returns the raw amplitudes for the calling row and updates the player when this is the current note.
    func wellenformErmitteln(id: String, ereignis: [UInt16]?,
                             datei quelle: @escaping @MainActor () async -> URL?) async -> WellenformErgebnis? {
        if let ereignis, !ereignis.isEmpty {
            if meldungID == id { balken = Sprachbalken.reihe(aus: ereignis); balkenAusEreignis = true }
            return WellenformErgebnis(roh: ereignis, dauer: nil)
        }
        if let zwischengespeichert = WellenformAblage.laden(id: id) {
            if meldungID == id { balken = Sprachbalken.reihe(aus: zwischengespeichert) }
            return WellenformErgebnis(roh: zwischengespeichert, dauer: nil)
        }
        guard meldungID != id, !Task.isCancelled else { return nil }
        await WellenformTor.shared.eintreten()
        defer { Task { await WellenformTor.shared.verlassen() } }
        guard !Task.isCancelled else { return nil }
        guard let geliefert = await quelle() else { return nil }
        defer { try? FileManager.default.removeItem(at: geliefert) }
        guard !Task.isCancelled else { return nil }
        guard let spielbar = try? await AudioTranscode.spielbar(geliefert) else { return nil }
        defer { if spielbar != geliefert { try? FileManager.default.removeItem(at: spielbar) } }
        guard !Task.isCancelled else { return nil }
        guard let roh = try? await WellenformBerechnung.ausDatei(spielbar) else { return nil }
        WellenformAblage.sichern(id: id, werte: roh)
        // The cell may have left while the file was decoding; the cached bars still greet it next time.
        guard !Task.isCancelled else { return WellenformErgebnis(roh: roh, dauer: nil) }
        if meldungID == id { balken = Sprachbalken.reihe(aus: roh) }
        let gemessen = (try? AVAudioFile(forReading: spielbar)).map {
            Double($0.length) / $0.processingFormat.sampleRate
        }
        return WellenformErgebnis(roh: roh, dauer: gemessen)
    }

    func pausieren() {
        // Pause ends the run: resuming plays this note alone, it does not queue the next one again.
        folgeLauf?.cancel()
        folgeLauf = nil
        folgeAufloeser = nil
        aktualisierePosition()
        knoten.pause()
        engine.pause()
        zustand = .pausiert
        takt?.cancel()
    }

    func weiterspielen() {
        guard datei != nil else { return }
        #if os(iOS)
        if !sitzungAktiv {
            do { try Self.sitzungStarten(); sitzungAktiv = true }
            catch { fehlerMelden(error, name: "Audio"); return }
        }
        #endif
        do {
            if !engine.isRunning { try engine.start() }
            knoten.play()
            zustand = .spielt
            starteTakt()
        } catch {
            fehlerMelden(error, name: "Audio")
        }
    }

    /// Jumps to a fraction of the note; a running playback keeps going from there.
    func springen(zu anteil: Double) {
        guard let datei, let dauer, dauer > 0 else { return }
        let ziel = min(1, max(0, anteil)) * dauer
        let bild = AVAudioFramePosition(ziel * datei.processingFormat.sampleRate)
        let warSpielend = zustand == .spielt
        takt?.cancel()
        knoten.stop()
        startBild = min(bild, datei.length)
        position = min(ziel, dauer)
        planen(ab: startBild)
        if warSpielend {
            if !engine.isRunning { try? engine.start() }
            knoten.play()
            zustand = .spielt
            starteTakt()
        }
    }

    func tempoSetzen(_ neu: Double) {
        tempo = Sprachtempo.gueltig(neu)
    }

    /// Long press, right click and VoiceOver all land here: back to 1× with a signal for the view.
    func tempoZuruecksetzen() {
        tempo = Sprachtempo.standard
        rueckmeldung += 1
    }

    func tempoUmstellen(_ richtung: Int) {
        tempo = Sprachtempo.verschoben(tempo, um: richtung)
    }

    /// Stops everything and removes the temporary decrypted files.
    /// Lab counter: a chat switch must stop a running playback.
    nonisolated(unsafe) static var beendet = 0

    func beenden() {
        Self.beendet += 1
        ladeLauf += 1
        folgeLauf?.cancel()
        folgeLauf = nil
        folgeAufloeser = nil
        aufraeumen()
        meldungID = nil
        zustand = .leer
        position = 0
        dauer = nil
        fehler = nil
        balken = Sprachbalken.ersatz()
        balkenAusEreignis = false
        sitzungFreigeben()
    }

    // MARK: - Engine

    private func graphVorbereiten(_ datei: AVAudioFile) throws {
        engine.stop()
        engine.disconnectNodeOutput(knoten)
        engine.disconnectNodeOutput(tempoEinheit)
        engine.reset()
        let format = datei.processingFormat
        engine.connect(knoten, to: tempoEinheit, format: format)
        engine.connect(tempoEinheit, to: engine.mainMixerNode, format: format)
        tempoEinheit.rate = Float(tempo)
        tempoEinheit.pitch = 0
        engine.prepare()
        try engine.start()
    }

    private func abspielen(ab bild: AVAudioFramePosition) throws {
        guard let datei, let dauer else { return }
        startBild = bild
        position = min(dauer, Double(bild) / datei.processingFormat.sampleRate)
        planen(ab: bild)
        if !engine.isRunning { try engine.start() }
        knoten.play()
        zustand = .spielt
        starteTakt()
    }

    private func planen(ab bild: AVAudioFramePosition) {
        guard let datei else { return }
        let rest = datei.length - bild
        guard rest > 0 else { return }
        planung += 1
        let lauf = planung
        knoten.scheduleSegment(datei, startingFrame: bild, frameCount: AVAudioFrameCount(rest), at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.planung == lauf else { return }
                self.wiedergabeBeendet()
            }
        }
    }

    /// The current note reached its end. Internal so a focused test can hand the run its end without
    /// waiting for a real audio device to run dry.
    func wiedergabeBeendet() {
        guard zustand == .spielt || zustand == .pausiert else { return }
        takt?.cancel()
        if let dauer { position = dauer }
        zustand = .fertig
        // The run decides about the session: with a resolver the next note may still come and the session
        // stays until that is resolved. Without one nothing follows, so music and podcasts may resume now.
        if folgeAufloeser == nil { sitzungFreigeben() }
        folgeStarten()
    }

    /// Starts the next note of the run after a short gap. Only the note that just ended owns the start: a
    /// pause, another note or a chat switch bumps the run and this task drops out at its next check.
    private func folgeStarten() {
        guard let aufloeser = folgeAufloeser, let ende = meldungID else { return }
        folgeAufloeser = nil
        let lauf = ladeLauf
        folgeLauf?.cancel()
        folgeLauf = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Sprachfolge.pause)
            // A pause, a chat switch or another note owns the session from here; this stale run keeps out.
            guard !Task.isCancelled, let self, self.ladeLauf == lauf,
                  self.zustand == .fertig, self.meldungID == ende else { return }
            guard let eintrag = await aufloeser(ende) else {
                // The run ends here: only this still-current run releases the session, so music resumes.
                if self.ladeLauf == lauf, self.meldungID == ende, self.zustand == .fertig {
                    self.sitzungFreigeben()
                }
                return
            }
            guard !Task.isCancelled, self.ladeLauf == lauf,
                  self.zustand == .fertig, self.meldungID == ende else { return }
            // This task is the follow load itself now; aufraeumen() inside laden must not cancel it.
            self.folgeLauf = nil
            await self.laden(id: eintrag.id, dauer: eintrag.dauer, wellenform: eintrag.wellenform,
                             startAnteil: nil, folge: aufloeser, quelle: eintrag.datei)
        }
    }

    /// Awaits the pending follow start; a test waits on this event instead of a wall-clock sleep.
    func folgeAbwarten() async { await folgeLauf?.value }

    private func starteTakt() {
        takt?.cancel()
        takt = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.zustand == .spielt else { return }
                self.aktualisierePosition()
            }
        }
    }

    private func aktualisierePosition() {
        guard let datei, let render = knoten.lastRenderTime, let zeit = knoten.playerTime(forNodeTime: render) else { return }
        let sekunden = Double(startBild + zeit.sampleTime) / datei.processingFormat.sampleRate
        if let dauer { position = min(dauer, max(0, sekunden)) } else { position = max(0, sekunden) }
    }

    private func aufraeumen() {
        takt?.cancel()
        takt = nil
        folgeLauf?.cancel()
        folgeLauf = nil
        folgeAufloeser = nil
        planung += 1
        knoten.stop()
        engine.stop()
        datei = nil
        startBild = 0
        for datei in temporäreDateien { try? FileManager.default.removeItem(at: datei) }
        temporäreDateien.removeAll()
    }

    private func fehlerMelden(_ error: Error, name: String) {
        aufraeumen()
        zustand = .fehler
        // A failed note leaves nothing playing: give the session back so other audio resumes.
        sitzungFreigeben()
        if let audio = error as? AudioFehler {
            // Numbers only: no message, room or device may end up in the log.
            Logger(subsystem: "org.example.pling.source", category: "audio")
                .error("voice \(audio.stufe.rawValue, privacy: .public) failed, code \(audio.code ?? 0, privacy: .public)")
            fehler = "\(name): \(audio.localizedDescription)"
        } else {
            fehler = "\(name): nicht abspielbar"
        }
    }

    private func bezeichnung(quelle: URL) -> String {
        let endung = quelle.pathExtension.lowercased()
        return endung.isEmpty ? quelle.lastPathComponent : "Format \(endung)"
    }

    #if os(iOS)
    /// `.playback` sounds with the ring switch on silent and routes Bluetooth through A2DP on its own. The category
    /// and the activation are separate steps: a refused category is retried plain, and the failure names what failed.
    static func sitzungStarten() throws {
        let sitzung = AVAudioSession.sharedInstance()
        // A running dictation or recording holds `.record`; switching the category under it can fail, so release it.
        if sitzung.category == .record || sitzung.category == .playAndRecord {
            try? sitzung.setActive(false, options: .notifyOthersOnDeactivation)
        }
        let fehler = Sitzungsaufbau.ausfuehren(
            setze: { kategorie, modus, optionen in
                let mode: AVAudioSession.Mode = modus == Sprachsitzung.modus ? .spokenAudio : .default
                let form: AVAudioSession.Category = kategorie == .playAndRecord ? .playAndRecord : .playback
                do {
                    try sitzung.setCategory(form, mode: mode,
                                            options: AVAudioSession.CategoryOptions(optionen.map(option)))
                    return 0
                } catch { return Int32((error as NSError).code) }
            },
            aktiviere: {
                do { try sitzung.setActive(true); return 0 } catch { return Int32((error as NSError).code) }
            })
        if let fehler {
            // Numbers only: no message, room or device may end up in the log.
            Logger(subsystem: "org.example.pling.source", category: "audio")
                .error("voice session \(fehler.schritt.rawValue, privacy: .public) failed, status \(fehler.status, privacy: .public)")
            throw AudioFehler(.audiositzung, code: Int(fehler.status), detail: fehler.schritt.rawValue)
        }
    }

    private static func option(_ option: Sprachsitzung.Option) -> AVAudioSession.CategoryOptions {
        switch option {
        case .allowBluetoothA2DP: .allowBluetoothA2DP
        }
    }

    private func beobachteSitzung() {
        let mitte = NotificationCenter.default
        beobachtungen.append(mitte.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.neuAufbauen() }
        })
        beobachtungen.append(mitte.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] meldung in
            let art = meldung.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let optionen = meldung.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in self?.unterbrochen(art: art, optionen: optionen) }
        })
    }
    #endif

    /// A different output needs a fresh engine graph; the position survives, so Bluetooth keeps the same spot.
    private func neuAufbauen() {
        guard let datei, zustand == .spielt || zustand == .pausiert else { return }
        let warAmSpielen = zustand == .spielt
        let ziel = startBild + (knoten.lastRenderTime.flatMap { knoten.playerTime(forNodeTime: $0) }?.sampleTime ?? 0)
        knoten.stop()
        do {
            try graphVorbereiten(datei)
            startBild = min(max(0, ziel), datei.length)
            planen(ab: startBild)
            if warAmSpielen {
                knoten.play()
                zustand = .spielt
                starteTakt()
            } else {
                zustand = .pausiert
            }
        } catch {
            fehlerMelden(error, name: "Audio")
        }
    }

    #if os(macOS)
    /// The Mac has no AVAudioSession; a changed output device stops the engine, so rebuild it at the same spot.
    private func beobachteEngine() {
        beobachtungen.append(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.neuAufbauen() }
            })
    }
    #endif

    #if os(iOS)
    private func unterbrochen(art roh: UInt, optionen rohOption: UInt) {
        guard let art = AVAudioSession.InterruptionType(rawValue: roh) else { return }
        switch art {
        case .began:
            if zustand == .spielt { pausieren() }
        case .ended:
            let optionen = AVAudioSession.InterruptionOptions(rawValue: rohOption)
            if optionen.contains(.shouldResume) { weiterspielen() }
        @unknown default:
            break
        }
    }
    #endif
}

/// At most two waveform computations run at once: scrolling through a bridge chat must not download and
/// decode every visible note in parallel. A cancelled row leaves the queue as soon as it gets its turn.
actor WellenformTor {
    static let shared = WellenformTor()
    private let grenze = 2
    private var aktiv = 0
    private var wartend: [CheckedContinuation<Void, Never>] = []

    func eintreten() async {
        if aktiv < grenze {
            aktiv += 1
            return
        }
        await withCheckedContinuation { wartend.append($0) }
    }

    func verlassen() {
        if wartend.isEmpty {
            aktiv = max(0, aktiv - 1)
        } else {
            wartend.removeFirst().resume()
        }
    }
}
