import Foundation

/// Holds custom-scheme links (`messingno://share`, `messingno://ask`) only while no window can receive them.
/// A link that launches the app, or arrives while the window is closed, waits here; once a window is connected every
/// link goes straight through. Each link leaves the buffer exactly once, so reopening the window never replays an
/// older link (an `ask` link would otherwise send its question again).
public struct LinkPuffer<Link> {
    private var wartend: [Link] = []
    private var empfaenger = 0

    public init() {}

    /// The links to forward now; while no window is connected this is empty and the links wait.
    public mutating func ankommen(_ links: [Link]) -> [Link] {
        guard empfaenger == 0 else { return links }
        wartend.append(contentsOf: links)
        return []
    }

    /// A window can receive links from now on; returns the waiting ones and empties the buffer.
    public mutating func verbinden() -> [Link] {
        empfaenger += 1
        defer { wartend.removeAll() }
        return wartend
    }

    /// A window went away; with none left, links wait again.
    public mutating func trennen() {
        empfaenger = max(0, empfaenger - 1)
    }
}
