import Foundation

/// Where the bytes of a medium come from. One sequential request, no byte ranges: the lab server
/// (Tuwunel 1.9.4) answers `Range` with `200` and the whole body, so asking for ranges would only
/// buy a second download path. The stream yields the bytes in order and ends after the last one.
public protocol MedienAbruf: Sendable {
    func strom(_ quelle: MedienQuelle) -> AsyncThrowingStream<Data, Error>
}

/// The authenticated Matrix download endpoint. The access token travels in the `Authorization`
/// header only — never in the URL, a log line or a cache name.
public struct MatrixMedienAbruf: MedienAbruf {
    public let homeserver: URL
    public let accessToken: String
    public let sitzung: URLSession

    public init(homeserver: URL, accessToken: String, sitzung: URLSession = .shared) {
        self.homeserver = homeserver
        self.accessToken = accessToken
        self.sitzung = sitzung
    }

    public func strom(_ quelle: MedienQuelle) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { fortsetzung in
            guard let url = quelle.downloadURL(homeserver: homeserver) else {
                fortsetzung.finish(throwing: MedienFehler.nichtVorhanden)
                return
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            // The whole film arrives in one body; a stale cached copy would hide a replaced file.
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let abruf = StromAbruf(request: request, sitzung: sitzung, fortsetzung: fortsetzung)
            fortsetzung.onTermination = { _ in abruf.abbrechen() }
            abruf.starten()
        }
    }
}

/// `URLSession` delivers the body in chunks; handing each chunk to an `AsyncThrowingStream` is the
/// only variant that stays cheap for a 120 MB file. `URLSession.bytes` would hand over one byte at
/// a time.
private final class StromAbruf: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let sitzung: URLSession
    private let fortsetzung: AsyncThrowingStream<Data, Error>.Continuation
    private var aufgabe: URLSessionDataTask?
    private var beendet = false
    private let sperre = NSLock()

    init(request: URLRequest, sitzung: URLSession,
         fortsetzung: AsyncThrowingStream<Data, Error>.Continuation) {
        self.request = request
        self.sitzung = sitzung
        self.fortsetzung = fortsetzung
    }

    func starten() {
        // A private session per stream: the app's shared session must not keep a delegate alive
        // after the viewer closed, and no cookie jar is wanted for media.
        let eigene = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        aufgabe = eigene.dataTask(with: request)
        aufgabe?.resume()
        sitzungSpeichern(eigene)
    }

    private var eigeneSitzung: URLSession?

    private func sitzungSpeichern(_ s: URLSession) {
        sperre.lock(); eigeneSitzung = s; sperre.unlock()
    }

    func abbrechen() {
        sperre.lock()
        let schonFertig = beendet
        beendet = true
        sperre.unlock()
        guard !schonFertig else { return }
        aufgabe?.cancel()
        eigeneSitzung?.invalidateAndCancel()
    }

    private func beende(_ fehler: Error?) {
        sperre.lock()
        if beendet { sperre.unlock(); return }
        beendet = true
        sperre.unlock()
        if let fehler { fortsetzung.finish(throwing: fehler) } else { fortsetzung.finish() }
        eigeneSitzung?.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive antwort: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = antwort as? HTTPURLResponse else {
            completionHandler(.cancel)
            beende(MedienFehler.netz)
            return
        }
        // 200 only: a server that would answer 206 would still have to send the whole body here,
        // and a redirect has already been followed by the session.
        guard http.statusCode == 200 else {
            completionHandler(.cancel)
            beende(Self.fehler(fuer: http.statusCode))
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive daten: Data) {
        fortsetzung.yield(daten)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError fehler: Error?) {
        if let fehler {
            if (fehler as? URLError)?.code == .cancelled { beende(CancellationError()) }
            else { beende(MedienFehler.netz) }
            return
        }
        beende(nil)
    }

    /// What a failed download may honestly say. The server's own text never reaches the user.
    static func fehler(fuer status: Int) -> MedienFehler {
        switch status {
        case 404: .nichtVorhanden
        case 401, 403: .netz
        default: .netz
        }
    }
}
