import Foundation

/// Proof lines for the lab only: invented files, no content, no names from a real chat. The app writes nothing
/// unless the lab sets `MNMEDIA_PRUEFUNG=1`, so a normal run stays silent.
enum MedienPruefung {
    static var aktiv: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MNMEDIA_PRUEFUNG"] == "1"
        #else
        false
        #endif
    }

    @MainActor private static var begonnen = false

    @MainActor
    static func melden(_ text: String) {
        guard aktiv else { return }
        FileHandle.standardError.write(Data("MNMEDIA \(text)\n".utf8))
        #if os(iOS)
        // The UI test cannot read the app's stderr; the probe file makes the row path visible.
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("medien-probe.log")
        if !begonnen {
            begonnen = true
            try? FileManager.default.removeItem(at: url) // one clean probe per process
        }
        let alt = (try? Data(contentsOf: url)) ?? Data()
        try? (alt + Data("MNMEDIA \(text)\n".utf8)).write(to: url)
        #endif
    }
}
