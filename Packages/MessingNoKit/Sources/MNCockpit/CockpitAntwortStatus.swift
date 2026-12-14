import Foundation

/// The one status line of an answer receipt, decided without a view so it can be tested with an injected clock (#58).
public struct CockpitAntwortStatus: Equatable, Sendable {
    public enum Art: Equatable, Sendable {
        /// Sent, the service has not confirmed it yet.
        case wartet
        /// No receipt within `acceptanceTimeout`; "Erneut senden" applies.
        case nichtAngenommen
        /// The service took it and is still working on it.
        case unterwegs
        /// Delivered and done.
        case erledigt
        /// The question was answered elsewhere first; this answer was never delivered (P5: not an error).
        case schonBeantwortet
        /// Refused, expired or unclear.
        case fehler
    }

    public let art: Art
    public let text: String
    /// Taken by the service, but no further stage for `stalledAfter`: a stage held by a restarted service is lost.
    public let stalled: Bool

    /// No `accepted` within this time shows "Nicht angenommen" with "Erneut senden" (§1.1).
    public static let acceptanceTimeout: TimeInterval = 60
    /// How long a delivered (or already answered) receipt stays below the chat.
    public static let finishedLinger: TimeInterval = 5 * 60
    /// How long a failed receipt stays; the session chat keeps its notice.
    public static let failedLinger: TimeInterval = 24 * 60 * 60
    /// An answer normally reaches its session within seconds. After this time without a new stage the question is
    /// free again and "Erneut senden" asks the service for the last stage.
    public static let stalledAfter: TimeInterval = 5 * 60

    public init(_ record: CockpitRequestRecord, now: Date, timeout: TimeInterval = acceptanceTimeout) {
        guard record.receiptSeen else {
            let late = now.timeIntervalSince(record.sentAt) > timeout
            art = late ? .nichtAngenommen : .wartet
            text = late ? "Nicht angenommen" : "Wartet auf Annahme"
            stalled = false
            return
        }
        var stalled = false
        switch record.stage {
        case .answered where record.detail == CockpitRejection.questionGone.text:
            art = .schonBeantwortet
            text = "Schon beantwortet · nicht zugestellt"
        case .answered:
            art = .erledigt
            text = record.detail == "Eingereiht" ? "Eingereiht" : CockpitStage.answered.text
        case .failed, .expired, .unknown:
            art = .fehler
            let detail = record.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            text = detail.isEmpty ? record.stage.text
                : detail.hasPrefix(record.stage.text) ? detail : "\(record.stage.text): \(detail)"
        case .accepted, .awaitingConfirmation, .relaying, .relayed:
            art = .unterwegs
            text = record.stage.text
            stalled = now.timeIntervalSince(record.updatedAt) > Self.stalledAfter
        }
        self.stalled = stalled
    }

    /// Still on its way: the same question must not get a second answer meanwhile. A stalled answer no longer
    /// blocks, or a lost stage would lock the question for good.
    public var isPending: Bool { art == .wartet || art == .nichtAngenommen || (art == .unterwegs && !stalled) }
    public var canResend: Bool { art == .nichtAngenommen || (art == .unterwegs && stalled) }

    /// Finished receipts leave the chat after a short while; pending ones stay until they finish.
    public static func isVisible(_ record: CockpitRequestRecord, now: Date) -> Bool {
        let status = CockpitAntwortStatus(record, now: now)
        switch status.art {
        case .wartet: return true
        case .unterwegs: return !status.stalled || now.timeIntervalSince(record.updatedAt) <= failedLinger
        case .nichtAngenommen: return now.timeIntervalSince(record.sentAt) <= failedLinger
        case .erledigt, .schonBeantwortet: return now.timeIntervalSince(record.updatedAt) <= finishedLinger
        case .fehler: return now.timeIntervalSince(record.updatedAt) <= failedLinger
        }
    }
}
