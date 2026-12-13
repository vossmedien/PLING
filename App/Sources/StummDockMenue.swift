import AppKit
import MNMatrix

/// The Dock menu: AppKit asks the delegate, SwiftUI's commands cannot fill it. Same durations as the app menu.
@MainActor
enum StummDockMenue {
    private static let ziel = StummDockZiel()

    static func menue(inbox: InboxModel) -> NSMenu {
        ziel.inbox = inbox
        let menu = NSMenu()
        if let mute = inbox.appSilence() {
            let rest = NSMenuItem(title: StummText.rest(mute), action: nil, keyEquivalent: "")
            rest.isEnabled = false
            menu.addItem(rest)
            let aufheben = NSMenuItem(title: "Stummschaltung aufheben",
                                      action: #selector(StummDockZiel.aufheben), keyEquivalent: "")
            aufheben.target = ziel
            menu.addItem(aufheben)
        } else {
            let kopf = NSMenuItem(title: "Alles stummschalten", action: nil, keyEquivalent: "")
            kopf.isEnabled = false
            menu.addItem(kopf)
            for (index, dauer) in StummDauer.allCases.enumerated() {
                let item = NSMenuItem(title: dauer.titel, action: #selector(StummDockZiel.stumm(_:)), keyEquivalent: "")
                item.tag = index
                item.target = ziel
                menu.addItem(item)
            }
        }
        return menu
    }
}

@MainActor
private final class StummDockZiel: NSObject {
    weak var inbox: InboxModel?

    @objc func aufheben() {
        Task { await inbox?.unsilenceEverything() }
    }

    @objc func stumm(_ sender: NSMenuItem) {
        let daeuer = StummDauer.allCases
        guard sender.tag >= 0, sender.tag < daeuer.count else { return }
        let ende = daeuer[sender.tag].ende()
        Task { await inbox?.silenceEverything(until: ende) }
    }
}
