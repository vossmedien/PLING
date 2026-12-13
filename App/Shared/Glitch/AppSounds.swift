import Foundation
import MNMatrix
import SwiftUI
import UserNotifications
#if os(macOS)
import AVFAudio
#else
import AudioToolbox
#endif

/// The four sounds inside the app. The notification sound (`pling.caf`) is not one of them: the system plays it, and
/// the „App-Töne“ switch never silences it. Sources and choice: `SourceArt/Sounds/HOERPROBE.md`.
enum AppTon: String, CaseIterable {
    /// A message from someone else in the chat that is open right now (instead of the notification sound).
    case empfangen
    /// The own message has reached the server.
    case gesendet
    /// Sending the own message failed.
    case fehler
    /// The assistant finished an answer.
    case assistent

    /// Bundle resource, next to `pling.caf` in `App/Shared/Sounds/`.
    var datei: String { "ton-\(rawValue)" }
}

/// The decisions, without any audio: testable on their own.
enum AppTonRegel {
    /// The same sound again within this gap is dropped; a burst of syncs or rows plays once.
    static let mindestAbstand: TimeInterval = 1

    /// The switch decides, and a voice note that plays or records always wins. „Ruhige Darstellung“ is no input here.
    /// „App-Töne“ stays the master for all in-app sounds; the send tone additionally needs its own switch, which is
    /// on by default (user decision 4.11.2026). Only the send tone reads `sendetonAn`.
    static func darfSpielen(_ ton: AppTon,
                            appToeneAn: Bool,
                            sendetonAn: Bool,
                            sprachnachrichtAktiv: Bool) -> Bool {
        appToeneAn && !sprachnachrichtAktiv && (ton != .gesendet || sendetonAn)
    }

    /// Presentation of a push while the app is in front. When the app plays „empfangen“ for it itself (the chat is on
    /// screen and a sound is allowed), the notification must not sound as well: never both. Otherwise it keeps its sound.
    static func mitteilungsOptionen(appSpieltEmpfangen: Bool) -> UNNotificationPresentationOptions {
        appSpieltEmpfangen ? [.banner, .list] : [.banner, .list, .sound]
    }

    /// The sound for how an own message ended.
    static func ton(fuer ergebnis: Sendeergebnis) -> AppTon {
        switch ergebnis {
        case .gesendet: .gesendet
        case .fehlgeschlagen: .fehler
        }
    }
}

/// Plays the in-app sounds as system sounds: no `AVAudioSession` of its own, so the voice note's session
/// (`AudioWiedergabe`, `Sprachwiedergabe`, `VoiceRecorder`) stays untouched. On iPhone the ring switch silences them.
@MainActor
final class AppSounds {
    static let shared = AppSounds()
    nonisolated static let schluessel = "messingno.appToene"
    /// Separate switch for the send tone. It was introduced with the quieter send sound; it is on by default,
    /// including for existing users (user decision 4.11.2026), and a missing key is that default.
    nonisolated static let sendetonSchluessel = "messingno.sendeton"

    private let defaults: UserDefaults
    private let sprachnachrichtAktiv: () -> Bool
    private let abspielen: (AppTon) -> Void
    private var zuletzt: [AppTon: Date] = [:]

    init(defaults: UserDefaults = .standard,
         sprachnachrichtAktiv: (() -> Bool)? = nil,
         abspielen: ((AppTon) -> Void)? = nil) {
        self.defaults = defaults
        self.sprachnachrichtAktiv = sprachnachrichtAktiv ?? { AppSounds.sprachnachrichtLaeuft() }
        self.abspielen = abspielen ?? SystemTon.spielen
    }

    /// Default on: a missing value is a user who never touched the switch.
    var istAn: Bool { defaults.object(forKey: Self.schluessel) as? Bool ?? true }

    /// Default on, also for existing users: the quieter send tone is wanted (user decision 4.11.2026); turning it
    /// off stays possible and only affects this one sound.
    var istSendetonAn: Bool { defaults.object(forKey: Self.sendetonSchluessel) as? Bool ?? true }

    /// Whether `ton` would be allowed right now (master switch, its own switch for the send tone, no voice note).
    /// The push for the open chat only drops its own sound when this holds, so a switched-off app never leaves a
    /// message in the open chat silent.
    func darfJetztSpielen(_ ton: AppTon) -> Bool {
        AppTonRegel.darfSpielen(ton, appToeneAn: istAn, sendetonAn: istSendetonAn,
                                sprachnachrichtAktiv: sprachnachrichtAktiv())
    }

    /// Plays `ton` when the switches allow it, no voice note plays or records and the same sound did not just play.
    @discardableResult
    func spiele(_ ton: AppTon, jetzt: Date = Date()) -> Bool {
        guard darfJetztSpielen(ton) else { return false }
        if let letzt = zuletzt[ton], jetzt.timeIntervalSince(letzt) < AppTonRegel.mindestAbstand { return false }
        zuletzt[ton] = jetzt
        abspielen(ton)
        return true
    }

    static func sprachnachrichtLaeuft() -> Bool {
        let wiedergabe = Sprachwiedergabe.shared.zustand
        return wiedergabe == .spielt || wiedergabe == .laedt || VoiceRecorder.nimmtIrgendwoAuf
    }
}

#if os(macOS)
/// The first play can synchronously open the audio device. Keep setup and playback on the same actor,
/// outside the main actor that receives the next keystroke. Only the four bundled sounds live here.
private actor MacToene {
    private var klaenge: [String: AVAudioPlayer] = [:]

    func spielen(_ datei: String, erlaubt: @MainActor () -> Bool) async {
        if klaenge[datei] == nil, let url = Bundle.main.url(forResource: datei, withExtension: "caf") {
            klaenge[datei] = try? AVAudioPlayer(contentsOf: url)
        }
        guard let klang = klaenge[datei], klang.prepareToPlay() else { return }
        // A voice note can start or the user can mute sounds while the device is opening.
        guard await erlaubt() else {
            klang.stop()
            return
        }
        klang.currentTime = 0
        klang.play()
    }
}
#endif

/// The audio itself. A missing file plays nothing.
@MainActor
private enum SystemTon {
    #if os(macOS)
    private static let ausgabe = MacToene()
    #else
    private static var klaenge: [AppTon: SystemSoundID] = [:]
    #endif

    static func spielen(_ ton: AppTon) {
        #if os(macOS)
        let datei = ton.datei
        Task {
            await ausgabe.spielen(datei) { AppSounds.shared.darfJetztSpielen(ton) }
        }
        #else
        if klaenge[ton] == nil, let url = Bundle.main.url(forResource: ton.datei, withExtension: "caf") {
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError { klaenge[ton] = id }
        }
        guard let id = klaenge[ton] else { return }
        AudioServicesPlaySystemSound(id)
        #endif
    }
}

/// The settings switch „App-Töne“, shared by the macOS and iOS settings.
struct AppToeneSchalter: View {
    @AppStorage(AppSounds.schluessel) private var an = true

    var body: some View {
        Toggle(isOn: $an) {
            VStack(alignment: .leading, spacing: 2) {
                Text("App-Töne").foregroundStyle(Theme.textPrimary)
                Text("Töne bei Fehlern, für Nachrichten im offenen Chat und für Antworten des Assistenten. Den Ton beim Senden schaltet die Zeile darunter; der Mitteilungston bleibt.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(GlitchSchalterStil())
        .accessibilityIdentifier("einstellungen.appToene")
    }
}

/// The separate switch for the send tone: on by default, also for users who already had „App-Töne“ on.
struct SendetonSchalter: View {
    @AppStorage(AppSounds.sendetonSchluessel) private var an = true

    var body: some View {
        Toggle(isOn: $an) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ton beim Senden").foregroundStyle(Theme.textPrimary)
                Text("Ein kurzer, leiser Ton, wenn die eigene Nachricht angekommen ist. Standardmäßig an; hier abschaltbar.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(GlitchSchalterStil())
        .accessibilityIdentifier("einstellungen.sendeton")
    }
}
