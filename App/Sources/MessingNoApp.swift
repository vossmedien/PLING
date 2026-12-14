import MNCore
import MNIntents
import MNMatrix
import SwiftUI
import AppKit

@main
struct MessingNoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        // Sparkle starts once with the app: the daily background check and the menu item below (docs/AUSLIEFERUNG.md).
        _ = Aktualisierung.shared
        // Decrypted files of a crashed or force-quit earlier run must not outlive it.
        SignOutCleanup.removeMedia(in: FileManager.default.temporaryDirectory)
        let model = AppModel()
        _model = State(initialValue: model)
        // A-40: Shortcuts and Siri reach the inbox only through this binding. Registered here and not in the window's
        // task, so an intent that launched the app finds it; `start()` is guarded and runs once either way.
        KurzbefehlZentrale.registriere(InboxKurzbefehle(
            inbox: model.inbox,
            start: { await model.start() },
            oeffnen: { roomID in
                model.select(.inbox)
                model.inbox.selectRoom(id: roomID)
                NSApp.activate()
            }))
    }

    var body: some Scene {
        Window("Pling", id: "main") {
            // Once per cold start the boot animation lies over the window; it never holds the start back.
            PlingBootGate(bereit: model.startBereit) {
                RootView().environment(\.openURL, OpenURLAction { url in NSWorkspace.shared.open(url); return .handled })
                    .environment(model)
            }
                .frame(minWidth: 900, minHeight: 560)
                .task {
                    AppDelegate.inbox = model.inbox
                    await model.start()
                    // A link that launched the app, or arrived while the window was closed, waited in the delegate;
                    // from here on links come through the notification below. A closed window cancels this task.
                    if !Task.isCancelled {
                        for url in AppDelegate.linkPuffer.verbinden() { model.handle(url) }
                    }
                    // The chats a phrase may name come from the inbox; the system asks the query again (A-41).
                    PlingAppShortcuts.updateAppShortcutParameters()
                }
                .onDisappear { AppDelegate.linkPuffer.trennen() }
                .onReceive(NotificationCenter.default.publisher(for: .messingNoFocusChanged)) { _ in model.applyFocusProfile() }
                // Same buffer as the delegate: both paths run at the same moment, so `handle` sees one link once.
                .onOpenURL { url in for link in AppDelegate.linkPuffer.ankommen([url]) { model.handle(link) } }
                .onReceive(NotificationCenter.default.publisher(for: .messingNoOpenURL)) { note in
                    if let url = note.object as? URL { model.handle(url) }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: ["main"])
        .commands {
            // While the boot animation covers the window every command waits: none may act on the hidden app.
            let befehle = PlingBootStatus.shared.befehleErlaubt
            // Under the app menu, as on every Mac app. It acts on no chat, so the boot animation does not hold it back.
            CommandGroup(after: .appInfo) {
                NachUpdatesSuchen()
            }
            CommandGroup(after: .newItem) {
                Group {
                    Button("Neue Nachricht …") { model.showingNewMessage = true }
                        .keyboardShortcut("n", modifiers: .command)
                    Button("Konto hinzufügen …") { model.showingAddAccount = true }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                }
                .disabled(!befehle)
            }
            CommandMenu("Gehe zu") {
                Group {
                    Button("Schnellzugriff …") { model.showingPalette = true }.keyboardShortcut("k", modifiers: .command)
                    Button("Suche …") { model.showingSearch = true }.keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("Erwähnungen") { model.select(.inbox); model.inbox.filter = .mentions }.keyboardShortcut("m", modifiers: [.command, .shift])
                    Button("Alle als gelesen markieren") { Task { await model.inbox.markAllRead() } }
                    Button("Nächster neuer Chat") { model.openNextNewChat() }
                        .keyboardShortcut("n", modifiers: [.command, .option])
                        .disabled(model.inbox.visibleRooms.filter(\.isNew).isEmpty)
                }
                .disabled(!befehle)
            }
            CommandMenu("Konten") {
                Group {
                    ForEach(1..<10) { n in
                        Button("Konto \(n)") { model.selectShortcut(n) }
                            .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                    }
                    Divider()
                    Button("Aktuelles Konto neu laden") {
                        if case .account(let id) = model.selection { model.session(for: id)?.reload() }
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    Divider()
                    // Only counts and service types, for a diagnosis of the duplicate tiles; nothing leaves the Mac
                    // unless the user pastes it somewhere.
                    Button("Dienst-Diagnose kopieren (nur Zahlen)") { model.kopiereDienstDiagnose() }
                }
                .disabled(!befehle)
            }
            CommandMenu("Mitteilungen") {
                Group {
                    stummMenue(inbox: model.inbox, dienst: nil)
                }
                .disabled(!befehle)
            }
        }

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

extension Notification.Name {
    nonisolated static let messingNoOpenURL = Notification.Name("messingno.openURL")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The running inbox, for the Dock menu: AppKit asks the delegate, not the SwiftUI scene.
    static weak var inbox: InboxModel?

    /// The watermark writes run on a serial utility queue; quitting waits for it so the last read state is on disk.
    func applicationWillTerminate(_ notification: Notification) { InboxModel.wasserzeichenAbwarten() }

    /// Whole-app silence from the Dock, with the same four durations as the app menu.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let inbox = Self.inbox else { return nil }
        return StummDockMenue.menue(inbox: inbox)
    }

    /// Custom URL scheme: forward to the running window. While no window can receive links (cold start, closed
    /// window) they wait in `linkPuffer`; each link runs exactly once, reopening the window replays nothing.
    func application(_ application: NSApplication, open urls: [URL]) {
        let jetzt = Self.linkPuffer.ankommen(urls)
        for url in jetzt { NotificationCenter.default.post(name: .messingNoOpenURL, object: url) }
        // A closed window takes the link only once it is open again: bring it to the front now, not hours later.
        if jetzt.isEmpty, !urls.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            application.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }

    @MainActor static var linkPuffer = LinkPuffer<URL>()

    /// Closing the window keeps MessingNo running so notifications keep arriving.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil) }
        return true
    }
}
