import Foundation

/// Retry counter of one media placeholder. "Erneut laden" calls `erneut()`, and the view keys its load task on
/// `kennung`, so every press really starts a new attempt instead of reusing the failed task's id.
public struct MedienNeuversuch: Equatable, Sendable {
    public private(set) var versuch = 0

    public init() {}

    public mutating func erneut() {
        versuch += 1
    }

    /// The identity of the current attempt.
    public var kennung: Int { versuch }
}
