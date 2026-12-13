import Foundation

/// The app's delivered notifications for one room, as the inbox needs them: remove one chat's, or every chat's
/// that is read meanwhile. The model never touches UserNotifications; the Mac and the iPhone bring their own
/// store, and the tests bring a recording one.
@MainActor
public protocol RaumMitteilungen {
    /// Removes the delivered notifications of one chat.
    func entfernen(raum: String)
}
