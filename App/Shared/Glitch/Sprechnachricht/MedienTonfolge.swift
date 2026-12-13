import AVFoundation
import MNCore
import ObjectiveC

/// The order both viewers use when a film starts: end the running voice note first, then build and start the
/// player. The closures are injectable so the order is testable without an audio device or a real file.
@MainActor
enum MedienTonfolge {
    /// Returns the player the view keeps. Ending the note before the player exists is the point: no frame of
    /// the film may sound over a still running voice note.
    @discardableResult
    static func videoStartet(_ datei: URL,
                             beenden: () -> Void = { Sprachwiedergabe.shared.beenden() },
                             baue: (URL) -> AVPlayer = { AVPlayer(url: $0) },
                             ton: VideoTonSpeicher = VideoTonSpeicher(),
                             starte: (AVPlayer) -> Void = { $0.play() }) -> AVPlayer {
        beenden()
        let spieler = baue(datei)
        VideoTonMerker.uebernehmen(spieler, speicher: ton)
        starte(spieler)
        return spieler
    }

    /// Same order for a tone file: the running voice note ends before the new player starts.
    @discardableResult
    static func audioStartet(_ datei: URL,
                             beenden: () -> Void = { Sprachwiedergabe.shared.beenden() },
                             baue: (URL) -> AVPlayer = { AVPlayer(url: $0) },
                             starte: (AVPlayer) -> Void = { $0.play() }) -> AVPlayer {
        // A tone is no film: it keeps its own volume and never changes the one videos remember.
        beenden()
        let spieler = baue(datei)
        starte(spieler)
        return spieler
    }

    /// The same order for a film that arrives from a stream: the asset already carries the resource
    /// loader that answers `AVFoundation` while the rest is still downloading.
    @discardableResult
    static func videoStartet(asset: AVURLAsset,
                             beenden: () -> Void = { Sprachwiedergabe.shared.beenden() },
                             ton: VideoTonSpeicher = VideoTonSpeicher(),
                             starte: (AVPlayer) -> Void = { $0.play() }) -> AVPlayer {
        beenden()
        let spieler = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        VideoTonMerker.uebernehmen(spieler, speicher: ton)
        starte(spieler)
        return spieler
    }
}

/// Gives a film player the remembered volume and mute and remembers every change the user makes in its controls,
/// so the next film starts the same way, also after a restart. The watch lives as long as the player.
@MainActor
enum VideoTonMerker {
    nonisolated(unsafe) private static var schluessel: UInt8 = 0

    static func uebernehmen(_ spieler: AVPlayer, speicher: VideoTonSpeicher) {
        if let ton = speicher.gemerkt {
            spieler.volume = ton.lautstaerke
            spieler.isMuted = ton.stumm
        }
        let waechter = Waechter(spieler, speicher: speicher)
        objc_setAssociatedObject(spieler, &schluessel, waechter, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Watches only after the start values are set, so applying them is never mistaken for a change.
    private final class Waechter: NSObject {
        private var beobachtungen: [NSKeyValueObservation] = []

        init(_ spieler: AVPlayer, speicher: VideoTonSpeicher) {
            super.init()
            let merken: (AVPlayer) -> Void = { spieler in
                let ton = VideoTon(lautstaerke: spieler.volume, stumm: spieler.isMuted)
                if speicher.merken(ton) {
                    MedienPruefung.melden("video ton gemerkt lautstaerke=\(String(format: "%.2f", ton.lautstaerke)) stumm=\(ton.stumm)")
                }
            }
            beobachtungen = [
                spieler.observe(\.volume, options: [.new]) { spieler, _ in merken(spieler) },
                spieler.observe(\.isMuted, options: [.new]) { spieler, _ in merken(spieler) },
            ]
        }
    }
}
