import Foundation

public enum BridgeText {
    /// Keep bridge instructions in the language supplied by the service.
    public static func german(_ text: String) -> String { text }

    /// Never interpret instructions from a bridge as active links.
    public static func formatted(_ text: String) -> AttributedString { AttributedString(text) }
}
