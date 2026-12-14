import Foundation

/// The order in which the web accounts wake after the start (Orchestrator 8.11.2026, Build 1376): the selected,
/// visible account at once, every other one after it, one at a time, each only once the window rests again. Every
/// awake page draws even at alpha 0 (`WebAccountsHost`), and all of them loading together kept the main thread out of
/// the run loop for seconds after the start.
public enum WebKontenWecken {
    /// The accounts in their list order, split into the one woken at once and those that wait for the window to rest.
    public static func reihenfolge(_ konten: [UUID], gewaehlt: UUID?) -> (sofort: [UUID], gestaffelt: [UUID]) {
        let sofort = konten.filter { $0 == gewaehlt }
        return (sofort, konten.filter { $0 != gewaehlt })
    }

    /// Wakes `sofort` without waiting, then one of `gestaffelt` after each `warteAufRuhe`. Stops at cancellation.
    @MainActor
    public static func wecken(_ konten: [UUID], gewaehlt: UUID?, warteAufRuhe: () async -> Void,
                              wecke: (UUID) -> Void) async {
        let plan = reihenfolge(konten, gewaehlt: gewaehlt)
        plan.sofort.forEach(wecke)
        for konto in plan.gestaffelt {
            await warteAufRuhe()
            guard !Task.isCancelled else { return }
            wecke(konto)
        }
    }
}
