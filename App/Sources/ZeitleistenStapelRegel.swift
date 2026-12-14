/// How many rows of a chat the Mac timeline shows, counted from its newest one (17.11.2026).
///
/// A timeline that opened with its rows built every bubble on screen in one turn of the main run loop: 140 to 270 ms
/// in the installed app for a chat beyond the warm ones, and as long again when the fresh timeline's first page
/// landed above (Time Profiler, build 1841: the time is SwiftUI's layout of the bubbles, 3 to 4 ms each, no part of
/// the app's own code above 2 %). The rows cannot be built faster, so they are built in slices: a picture adds at
/// most a few rows above the ones it already shows, and the next turn adds the next few. Between two turns the loop
/// handles what the user did.
///
/// The slice is a number of rows from the end, nothing else:
/// - Rows that arrive below the newest one shown are always shown, whatever the turn has built already.
/// - Rows above come `schritt` at a time (`erstes` for the first picture), once per turn (`runde`).
/// - Fewer rows than the slice (the fresh timeline replaces the remembered window): all of them, and the slice
///   shrinks to them, so the page that lands next comes in slices again.
/// - Not `begrenzt` (the reader scrolls, the chat opens at a marker or a found message): every row at once, as before.
///
/// Plain values only, no view and no model: `Scripts/perf/scheibenregel-check.sh` compiles this file alone and runs
/// the cases.
struct Scheibenregel: Equatable {
    /// A row that arrived below is looked for this far from the end. Beyond it the newest rows count as replaced.
    static let suchweite = 64

    /// Rows shown, counted from the newest.
    private(set) var tiefe = 0
    /// Every row is shown.
    private(set) var vollstaendig = true
    private var letzte: String?
    private var rest = 0
    private var runde: Int?
    private var begonnen = false
    private var staffelt = false

    /// SwiftUI can reset the offset while inserting a slice above the visible rows (#92).
    /// The last slice still needs its layout pass. Stop once it lands or the reader takes over.
    mutating func halteEnde(folgte: Bool, uebernommen: Bool, waechst: Bool, amEnde: Bool) -> Bool {
        if uebernommen || (vollstaendig && amEnde) { staffelt = false }
        return staffelt && folgte && waechst && !amEnde
    }

    /// The index of the first row to show.
    ///
    /// - Parameters:
    ///   - anzahl: the rows the chat has now.
    ///   - kennung: the identity of the row at an index.
    ///   - runde: the turn of the main run loop this picture belongs to; asking twice in one turn builds no more
    ///     than asking once.
    mutating func beginn(anzahl: Int, kennung: (Int) -> String, begrenzt: Bool, runde: Int, erstes: Int,
                         schritt: Int) -> Int {
        if self.runde != runde {
            self.runde = runde
            rest = begonnen ? schritt : erstes
        }
        guard anzahl > 0 else {
            tiefe = 0
            staffelt = false
            letzte = nil
            vollstaendig = true
            return 0
        }
        begonnen = true
        defer { letzte = kennung(anzahl - 1) }
        guard begrenzt else {
            staffelt = false
            tiefe = anzahl
            vollstaendig = true
            return 0
        }
        var unten = 0
        if let letzte, tiefe > 0 {
            let grenze = max(0, anzahl - 1 - Self.suchweite)
            var stelle = anzahl - 1
            while stelle >= grenze, kennung(stelle) != letzte { stelle -= 1 }
            if stelle >= grenze { unten = anzahl - 1 - stelle }
        }
        let vorhanden = min(anzahl, tiefe + unten)
        let dazu = min(anzahl - vorhanden, rest)
        rest -= dazu
        // A chat with rows never shows none, also when the turn has nothing left.
        tiefe = max(1, vorhanden + dazu)
        vollstaendig = tiefe >= anzahl
        if !vollstaendig { staffelt = true }
        return anzahl - tiefe
    }
}
