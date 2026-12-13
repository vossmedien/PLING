import Foundation

/// The sound setting the user last gave a video: volume and mute. One value for every video player of the app,
/// native (`AVPlayer`) and embedded web players (`HTMLVideoElement` in a web account), so the next film starts the
/// way the user left the last one.
public struct VideoTon: Equatable, Sendable {
    /// 0 … 1, as `AVPlayer.volume` and `HTMLMediaElement.volume` take it.
    public var lautstaerke: Float
    public var stumm: Bool

    public init(lautstaerke: Float, stumm: Bool) {
        self.lautstaerke = Self.begrenzt(lautstaerke)
        self.stumm = stumm
    }

    /// Reads a page's report (`{volume, muted}`). Anything else, a missing field, a non-number or NaN is refused,
    /// because the body comes from a web page.
    public init?(seite body: Any) {
        guard let dict = body as? [String: Any],
              let volume = dict["volume"] as? NSNumber, let muted = dict["muted"] as? Bool,
              CFGetTypeID(volume) != CFBooleanGetTypeID() else { return nil }
        let wert = volume.doubleValue
        guard wert.isFinite else { return nil }
        self.init(lautstaerke: Float(wert), stumm: muted)
    }

    /// The answer a page gets: plain JSON types only.
    public var fuerSeite: [String: Any] { ["volume": Double(lautstaerke), "muted": stumm] }

    private static func begrenzt(_ wert: Float) -> Float {
        guard wert.isFinite else { return 1 }
        return min(1, max(0, wert))
    }
}

/// Keeps `VideoTon` on this device across restarts. Nil until the user changed a video's sound once; players then
/// keep their own start values.
public struct VideoTonSpeicher {
    public static let schluessel = "messingno.video.ton"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = schluessel) {
        self.defaults = defaults
        self.key = key
    }

    public var gemerkt: VideoTon? {
        guard let dict = defaults.dictionary(forKey: key) else { return nil }
        return VideoTon(seite: dict)
    }

    /// Stores the setting; returns true when it changed.
    @discardableResult
    public func merken(_ ton: VideoTon) -> Bool {
        guard gemerkt != ton else { return false }
        defaults.set(ton.fuerSeite, forKey: key)
        return true
    }

    public func vergessen() {
        defaults.removeObject(forKey: key)
    }
}
