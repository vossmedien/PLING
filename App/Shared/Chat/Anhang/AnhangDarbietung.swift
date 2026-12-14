#if os(iOS)
import UIKit

/// #31: the attachment sheet presented while the system photo picker (or the camera) is still sliding away loses its
/// keyboard avoidance, and the caption field and „Senden“ end up under the keyboard. The pickers hand over their
/// result before their own dismissal ends, so the caller waits here until the picker is closed and no presentation
/// is in flight, then presents the sheet on a settled stack.
enum AnhangDarbietung {
    /// Returns once `offen` is false and no presented controller of the app is moving, checked twice in a row;
    /// gives up after about three seconds so a stuck state never swallows the selection.
    @MainActor static func warteAufRuhe(solange offen: () -> Bool) async {
        var ruhig = 0
        for _ in 0..<60 where ruhig < 2 {
            try? await Task.sleep(for: .milliseconds(50))
            ruhig = offen() || inBewegung ? 0 : ruhig + 1
        }
    }

    @MainActor private static var inBewegung: Bool {
        let fenster = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return fenster.contains { fenster in
            var oben = fenster.rootViewController
            while let weiter = oben?.presentedViewController {
                if weiter.isBeingPresented || weiter.isBeingDismissed { return true }
                oben = weiter
            }
            return oben?.transitionCoordinator != nil
        }
    }
}
#endif
