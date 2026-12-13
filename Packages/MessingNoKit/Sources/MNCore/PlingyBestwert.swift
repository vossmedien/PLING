import Foundation

/// One best result of the game: the signal, the device it was reached on and the day. Nothing else travels.
///
/// Two devices merge without a winner by clock alone: the higher signal wins, an equal signal keeps the earlier day.
public nonisolated struct PlingyBestwertEintrag: Sendable, Equatable, Codable {
    public nonisolated enum Geraet: String, Sendable, Codable, CaseIterable {
        case mac = "Mac"
        case iPhone = "iPhone"
    }

    /// A manipulated or corrupted sync entry must not win forever; scores and days outside this range are dropped.
    public static let punkteGrenze = 100_000
    /// 2100-01-01 in milliseconds; anything later is not a day this game was played.
    public static let datumGrenze: Int64 = 4_102_444_800_000

    public var punkte: Int
    public var geraet: Geraet
    /// Milliseconds since 1970; the day the run ended.
    public var datum: Int64

    public init(punkte: Int, geraet: Geraet, datum: Date) {
        self.punkte = punkte
        self.geraet = geraet
        self.datum = Int64(datum.timeIntervalSince1970 * 1000)
    }

    public init(punkte: Int, geraet: Geraet, datum: Int64) {
        self.punkte = punkte
        self.geraet = geraet
        self.datum = datum
    }

    public var tag: Date { Date(timeIntervalSince1970: Double(datum) / 1000) }

    /// Scores and days that can come from a real run; everything else is rejected at the sync boundary.
    public var istPlausibel: Bool {
        punkte >= 0 && punkte <= Self.punkteGrenze && datum >= 0 && datum <= Self.datumGrenze
    }

    /// True when this entry beats or ties-with-earlier the other one.
    public func istBesser(als andere: PlingyBestwertEintrag?) -> Bool {
        guard let andere else { return true }
        if punkte != andere.punkte { return punkte > andere.punkte }
        return datum < andere.datum
    }

    public static func zusammenfuehren(_ a: PlingyBestwertEintrag?,
                                       _ b: PlingyBestwertEintrag?) -> PlingyBestwertEintrag? {
        guard let a else { return b }
        guard let b else { return a }
        return a.istBesser(als: b) ? a : b
    }
}

/// The best result of this device, stored locally. One key, a few bytes; no network, no account.
public final class PlingyBestwert {
    public nonisolated static let schluessel = "messingno.plingy.bestwert"

    private let defaults: UserDefaults
    public private(set) var eintrag: PlingyBestwertEintrag?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.eintrag = Self.lesen(defaults)
    }

    public var wert: Int { eintrag?.punkte ?? 0 }

    /// Stores `punkte` when it beats the stored best. Returns the new best (or the unchanged one).
    ///
    /// The stored value is re-read first: the device sync may have written a better entry while this run was going,
    /// and a worse local result must never overwrite it.
    @discardableResult
    public func merken(_ punkte: Int, geraet: PlingyBestwertEintrag.Geraet, jetzt: Date = Date()) -> PlingyBestwertEintrag? {
        eintrag = PlingyBestwertEintrag.zusammenfuehren(eintrag, Self.lesen(defaults))
        let neu = PlingyBestwertEintrag(punkte: punkte, geraet: geraet, datum: jetzt)
        guard neu.istPlausibel, neu.istBesser(als: eintrag) else { return eintrag }
        eintrag = neu
        schreiben()
        return neu
    }

    /// Takes a better entry from the other device without losing the own one.
    public func uebernehmen(_ fremd: PlingyBestwertEintrag?) {
        guard let fremd else { return }
        let zusammen = PlingyBestwertEintrag.zusammenfuehren(eintrag, fremd)
        guard zusammen != eintrag else { return }
        eintrag = zusammen
        schreiben()
    }

    public func schreiben() {
        guard let eintrag, let daten = try? JSONEncoder().encode(eintrag) else {
            defaults.removeObject(forKey: Self.schluessel)
            return
        }
        defaults.set(daten, forKey: Self.schluessel)
    }

    public static func lesen(_ defaults: UserDefaults) -> PlingyBestwertEintrag? {
        guard let daten = defaults.data(forKey: schluessel),
              let eintrag = try? JSONDecoder().decode(PlingyBestwertEintrag.self, from: daten),
              eintrag.istPlausibel else { return nil }
        return eintrag
    }

    /// „BESTE 42 · iPhone · 14.11.2023“ plus the day; nothing while no run was finished. The date follows the user's
    /// locale, the labels come from the game's string catalogue.
    public static func anzeige(_ eintrag: PlingyBestwertEintrag?) -> String? {
        guard let eintrag, eintrag.istPlausibel else { return nil }
        let tag = eintrag.tag.formatted(date: .numeric, time: .omitted)
        return String(format: PlingyText.wert("plingy.beste"), "\(eintrag.punkte)", eintrag.geraet.rawValue, tag)
    }
}
