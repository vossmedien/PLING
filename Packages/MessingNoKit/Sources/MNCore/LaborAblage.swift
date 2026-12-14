import Foundation

/// Where a lab run keeps its defaults and files, and the check that it never reaches the real app's.
///
/// A lab's `UserDefaults.standard` is the domain of its bundle id. Under the app's bundle id it would read the user's
/// drafts, settings and states. CoreFoundation keeps that domain in the user's real `~/Library/Preferences` even when
/// the lab moves `HOME` (measured 3.11., also with `CFFIXED_USER_HOME` set before launch), so one run's state reached
/// the next picture: a draft from an earlier run showed up in a lab composer. Therefore every run starts with the
/// lab's own domain emptied, and a run that names its home on purpose (`MN_LAB_HOME`, for a deliberate restart on the
/// same state) keeps it only from its second start on.
public enum LaborAblage {
    /// The real apps' bundle ids; their defaults domain and container belong to the user's account.
    public static let echteApps: Set<String> = ["org.example.pling", "org.example.pling.ios"]
    /// Every lab bundle id starts with this; extensions and the apps themselves do not.
    public static let laborKennung = "org.example.pling.glitchlab"
    /// Every lab home's folder name starts with this.
    public static let heimPraefix = "messingno-glitchlab"
    /// Marks a named home whose first run already happened; its next start is a restart and keeps the state.
    public static let laufMarke = ".labor-lauf"

    /// The home of this run: the script's own when it names one, otherwise a fresh folder per run.
    public static func heim(vorgabe: String?, temp: String, lauf: String) -> String {
        if let vorgabe, !vorgabe.isEmpty { return vorgabe }
        return (temp as NSString).appendingPathComponent("\(heimPraefix)-lauf-\(lauf)")
    }

    /// A home the lab made for itself is removed when the run ends; a named one belongs to its script.
    public static func istFluechtig(vorgabe: String?) -> Bool { vorgabe?.isEmpty ?? true }

    /// Whether this run starts on an empty lab domain: always, except the restart of a named home.
    public static func frischerStart(vorgabe: String?, markeVorhanden: Bool) -> Bool {
        istFluechtig(vorgabe: vorgabe) || !markeVorhanden
    }

    /// Why this run must not start, or nil. `heim` is nil where the platform gives each bundle its own container
    /// (iPhone simulator); then only the bundle id decides.
    public static func fehler(bundleID: String?, heim: String?, echtesHeim: String) -> String? {
        guard let bundleID else { return "Das Labor hat keine Bundle-Kennung" }
        if echteApps.contains(bundleID) { return "Das Labor läuft unter der Kennung der App (\(bundleID))" }
        guard bundleID.hasPrefix(laborKennung) else { return "Das Labor läuft unter einer fremden Kennung (\(bundleID))" }
        guard let heim else { return nil }
        let echt = (echtesHeim as NSString).standardizingPath
        let eigenes = (heim as NSString).standardizingPath
        if eigenes == echt || eigenes.hasPrefix(echt + "/") { return "Das Labor läuft im echten Zuhause" }
        guard (eigenes as NSString).lastPathComponent.hasPrefix(heimPraefix) else {
            return "Das Labor läuft nur in einem eigenen Zuhause"
        }
        return nil
    }
}
