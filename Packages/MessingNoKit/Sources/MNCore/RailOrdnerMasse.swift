import CoreGraphics

/// Dimensions of a service inside a folder, in one place for rail and iPhone row.
///
/// The visual tile is deliberately smaller than a standalone tile: the common surface, the bracket and the
/// smaller picture carry the grouping. The hit area stays at the platform minimum, so a smaller picture never
/// makes the control harder to reach: the Mac row is 68 × 58 pt, the iPhone cell is 44 × 44 pt.
public enum RailOrdnerMasse {
    /// Picture size of a contained service on the Mac.
    public static let kachelMac: CGFloat = 32
    /// Picture size of a contained service in the iPhone's service row.
    public static let kachelIPhone: CGFloat = 30
    /// Minimum hit area on the iPhone (Apple's 44 pt).
    public static let trefferIPhone: CGFloat = 44
    /// The bracket beside the contained services.
    public static let klammerBreite: CGFloat = 2
}
