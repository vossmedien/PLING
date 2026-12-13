import AVFoundation
import Foundation

/// Plays a film that is still arriving.
///
/// `AVPlayer` only asks its resource loader for URLs it cannot fetch itself — a custom scheme takes
/// it out of the picture and lets this class answer every byte request from `MedienStrom`. The
/// answer is honest about what it does *not* have yet: a request for bytes that are still in flight
/// waits until they land instead of failing, which is exactly what turns a download into playback.
///
/// The delegate is held weakly by `AVAssetResourceLoader`; whoever creates this object must keep it
/// alive as long as the player lives. `VideoWiedergabe` does that.
public final class VideoStromLader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public let asset: AVURLAsset
    private let strom: MedienStrom
    private let gesamt: Int64
    private let mime: String
    private let scheme: String
    private let schlange = DispatchQueue(label: "org.example.pling.source.videostrom")
    private var aufgaben: [ObjectIdentifier: Task<Void, Never>] = [:]

    public init?(strom: MedienStrom, gesamt: Int64, mime: String, scheme: String = "pling-media") {
        guard gesamt > 0 else { return nil }
        self.strom = strom
        self.gesamt = gesamt
        self.mime = mime
        self.scheme = scheme
        guard let url = URL(string: "\(scheme)://video/\(UUID().uuidString)") else { return nil }
        self.asset = AVURLAsset(url: url)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: schlange)
    }

    /// Ends every running answer. The task table is only ever touched on `schlange`, so closing
    /// while AVFoundation is still asking cannot race with the delegate callbacks.
    public func beende() {
        let zuBeenden: [Task<Void, Never>] = schlange.sync {
            let werte = Array(aufgaben.values)
            aufgaben.removeAll()
            return werte
        }
        for aufgabe in zuBeenden { aufgabe.cancel() }
        asset.resourceLoader.setDelegate(nil, queue: nil)
    }

    // MARK: - AVAssetResourceLoaderDelegate

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                               shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = UTType(mimeType: mime)?.identifier
            info.contentLength = gesamt
            info.isByteRangeAccessSupported = true
        }
        guard let anfrage = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let kennung = ObjectIdentifier(loadingRequest)
        let von = anfrage.currentOffset != 0 ? anfrage.currentOffset : anfrage.requestedOffset
        let bis = anfrage.requestsAllDataToEndOfResource
            ? gesamt
            : min(gesamt, von + Int64(anfrage.requestedLength))
        let aufgabe = Task { [weak self] in
            await self?.bediene(loadingRequest, anfrage: anfrage, von: von, bis: bis)
            self?.entferne(kennung)
        }
        schlange.async { [weak self] in self?.aufgaben[kennung] = aufgabe }
        return true
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                               didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        schlange.async { [weak self] in
            self?.aufgaben.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
        }
    }

    private func entferne(_ kennung: ObjectIdentifier) {
        schlange.async { [weak self] in self?.aufgaben[kennung] = nil }
    }

    /// Answers one request in pieces: `AVPlayer` wants the header first and the rest while it plays,
    /// so a request that asks for "everything from here" is fed as the bytes arrive.
    private func bediene(_ anfrage: AVAssetResourceLoadingRequest,
                         anfrage daten: AVAssetResourceLoadingDataRequest, von: Int64, bis: Int64) async {
        var position = von
        let stueckGroesse: Int64 = 512 * 1024
        do {
            while position < bis {
                if anfrage.isCancelled || anfrage.isFinished { return }
                let laenge = min(stueckGroesse, bis - position)
                let teil: Data
                do {
                    teil = try await strom.lies(von: position, laenge: laenge)
                } catch is CancellationError {
                    return
                } catch {
                    anfrage.finishLoading(with: error)
                    return
                }
                if anfrage.isCancelled || anfrage.isFinished { return }
                daten.respond(with: teil)
                position += Int64(teil.count)
            }
            if !anfrage.isFinished { anfrage.finishLoading() }
        }
    }
}

/// What a viewer needs to start a film: the asset with its loader, the stream behind it and a way to
/// ask how far it got. The loader must live as long as the player, so both travel together.
public struct VideoWiedergabe {
    public let asset: AVURLAsset
    public let lader: VideoStromLader
    public let strom: MedienStrom

    public init(asset: AVURLAsset, lader: VideoStromLader, strom: MedienStrom) {
        self.asset = asset
        self.lader = lader
        self.strom = strom
    }

    /// Fraction of the file that is on disk, 0…1.
    public func fortschritt() async -> Double { await strom.fortschritt }

    /// The viewer closed: reading stops. A finished film stays in the cache, an unfinished one is
    /// dropped — without byte ranges it could not be continued anyway.
    public func beende() {
        lader.beende()
        // Only the actor travels into the task; the struct itself is not sendable.
        let strom = self.strom
        Task { await strom.beende() }
    }
}

/// How a film starts: from a finished cache file, or from the stream that is still filling it.
public enum VideoStart {
    case datei(URL)
    case strom(VideoWiedergabe)
}
