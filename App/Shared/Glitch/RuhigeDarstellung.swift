import Foundation
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The system setting „Bewegung reduzieren“, injectable for tests.
protocol GlitchSystemBewegung: AnyObject {
    var istReduziert: Bool { get }
    func beobachten(_ geaendert: @escaping @MainActor () -> Void)
}

final class GlitchEchteSystemBewegung: GlitchSystemBewegung {
    private var beobachter: NSObjectProtocol?

    var istReduziert: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    func beobachten(_ geaendert: @escaping @MainActor () -> Void) {
        #if os(macOS)
        let zentrale = NSWorkspace.shared.notificationCenter
        let name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        #else
        let zentrale = NotificationCenter.default
        let name = UIAccessibility.reduceMotionStatusDidChangeNotification
        #endif
        beobachter = zentrale.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { geaendert() }
        }
    }
}

/// „Ruhige Darstellung“: the user's stored wish plus the system's „Bewegung reduzieren“ and a theme without effects.
/// Query `RuhigeDarstellung.shared.istAktiv` everywhere; SwiftUI views update through Observation.
@Observable
final class RuhigeDarstellung {
    static let shared = RuhigeDarstellung()
    nonisolated static let schluessel = "messingno.ruhigeDarstellung"

    /// The user's choice. It survives while the system forces calm mode.
    private(set) var nutzerWunsch: Bool
    private(set) var systemReduziert: Bool
    /// The chosen theme has no effects. It never changes the stored wish, which applies again in a theme with effects.
    private(set) var themeOhneEffekte: Bool

    /// True when no effect may run.
    var istAktiv: Bool { nutzerWunsch || systemReduziert || themeOhneEffekte }
    /// True when the system decides and the switch is locked.
    var istGesperrt: Bool { systemReduziert }

    /// Binding target of the settings switch; ignored while locked. A theme does not move it.
    var schalter: Bool {
        get { nutzerWunsch || systemReduziert }
        set { setzen(newValue) }
    }

    /// Called synchronously after `istAktiv` changed; GlitchSystem stops running effects here.
    @ObservationIgnored var beiAenderung: ((Bool) -> Void)?

    @ObservationIgnored private let speicher: UserDefaults
    @ObservationIgnored private let system: GlitchSystemBewegung

    init(speicher: UserDefaults = .standard, system: GlitchSystemBewegung = GlitchEchteSystemBewegung()) {
        self.speicher = speicher
        self.system = system
        nutzerWunsch = speicher.bool(forKey: Self.schluessel)
        systemReduziert = system.istReduziert
        themeOhneEffekte = !ThemeKatalog.theme(id: speicher.string(forKey: ThemeStand.themeSchluessel)).effekte
        system.beobachten { [weak self] in self?.systemGeaendert() }
    }

    /// The single place where a theme switches effects on or off.
    func themeGeaendert(effekte: Bool) {
        let vorher = istAktiv
        themeOhneEffekte = !effekte
        melden(vorher)
    }

    func setzen(_ wert: Bool) {
        guard !istGesperrt, wert != nutzerWunsch else { return }
        let vorher = istAktiv
        nutzerWunsch = wert
        speicher.set(wert, forKey: Self.schluessel)
        melden(vorher)
    }

    private func systemGeaendert() {
        let vorher = istAktiv
        systemReduziert = system.istReduziert
        melden(vorher)
    }

    private func melden(_ vorher: Bool) {
        if istAktiv != vorher { beiAenderung?(istAktiv) }
    }
}
