import Foundation

/// How own messages that were on their way ended between two builds of the same timeline. The host turns it into a
/// sound („gesendet“, „fehler“); the timeline itself shows the state anyway.
public enum Sendeergebnis: Equatable, Sendable {
    case gesendet
    case fehlgeschlagen

    /// The SDK can coalesce the local echo and its confirmation, or replace its identity.
    /// Refresh the inbox even when no sound is due. Paging older rows or dropping a failed send
    /// must not make an old message at the live end look new.
    static func neueEigene(vorher: [TimelineRow]?, nachher: [TimelineRow], listenzeit: Date? = nil) -> Bool {
        for row in nachher.reversed() {
            guard case .message(let neu) = row, neu.sendState == .sent else { continue }
            guard neu.isOwn else { return false }
            guard let vorher else { return listenzeit.map { neu.timestamp > $0 } ?? true }
            for alt in vorher.reversed() {
                guard case .message(let bisher) = alt, bisher.sendState == .sent else { continue }
                return (bisher.eventID ?? bisher.id) != (neu.eventID ?? neu.id)
            }
            return true
        }
        return false
    }

    /// Own messages that left `.sending` since `vorher`. At most one of each result per build, so a queue of messages
    /// confirming at once reports a single success. A message that was never seen sending reports nothing, so
    /// opening a chat with old failed messages stays quiet.
    public static func zwischen(vorher: [TimelineRow], nachher: [TimelineRow]) -> [Sendeergebnis] {
        auswertung(vorher: vorher, nachher: nachher).ergebnisse
    }

    static func auswertung(vorher: [TimelineRow], nachher: [TimelineRow]) -> (ergebnisse: [Sendeergebnis], bestaetigt: ChatMessage?) {
        var unterwegs = Set<String>()
        for row in vorher {
            guard case .message(let message) = row, message.isOwn, message.sendState == .sending else { continue }
            unterwegs.insert(message.id)
            if let transaktion = message.transactionID { unterwegs.insert(transaktion) }
        }
        guard !unterwegs.isEmpty else { return ([], nil) }
        var gesendet: ChatMessage?
        var fehler = false
        for row in nachher {
            guard case .message(let message) = row, message.isOwn else { continue }
            let war = unterwegs.contains(message.id) || message.transactionID.map(unterwegs.contains) == true
            guard war else { continue }
            switch message.sendState {
            case .sent: gesendet = message
            case .failed: fehler = true
            case .sending: break
            }
        }
        return ((gesendet != nil ? [.gesendet] : []) + (fehler ? [.fehlgeschlagen] : []), gesendet)
    }
}

extension ConversationModel {
    func meldeSendeergebnis(vorher: [TimelineRow]?, nachher: [TimelineRow]) {
        let ausgang = vorher.map { Sendeergebnis.auswertung(vorher: $0, nachher: nachher) }
        if let onSendeergebnis { ausgang?.ergebnisse.forEach(onSendeergebnis) }
        if let neu = ausgang?.bestaetigt {
            onEigeneBestaetigt?(neu.eventID, neu.transactionID)
        } else if !isFocused && Sendeergebnis.neueEigene(vorher: vorher, nachher: nachher, listenzeit: summary?.timestamp) {
            for row in nachher.reversed() {
                guard case .message(let neu) = row, neu.isOwn, neu.sendState == .sent else { continue }
                onEigeneBestaetigt?(neu.eventID, neu.transactionID)
                break
            }
        }
    }
}
