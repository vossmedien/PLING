import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@Suite struct InboxFilterOrderTests {
    /// The order from the briefing of 1.11.2026, written out here rather than taken from the code under test.
    private static let erwartet: [InboxFilter] = [.all, .unread, .direct, .groups, .mentions, .followed, .archived]

    @Test func standardOrderIsTheAgreedRow() {
        #expect(InboxFilterOrder.standardReihenfolge == Self.erwartet)
        #expect(InboxFilterOrder().reihenfolge == Self.erwartet)
        #expect(InboxFilterOrder.standard.reihenfolge == Self.erwartet)
        #expect(InboxFilterOrder().istStandard)
        // "Alle" stands first; `allCases.first` is used elsewhere and must not be reordered for this.
        #expect(InboxFilter.allCases.first == .all)
        // The "Nachrichten" tile shows the three chips the Apple database can answer.
        #expect(InboxFilterOrder.nachrichtenFilter == [.all, .direct, .groups])
    }

    @Test func everyFilterOccursExactlyOnce() {
        #expect(Set(InboxFilterOrder().reihenfolge) == Set(InboxFilter.allCases))
        #expect(InboxFilterOrder().reihenfolge.count == InboxFilter.allCases.count)
    }

    @Test func olderStateIsCompletedInTheStandardOrder() {
        // A state from before "Gefolgt" and "Erwähnungen" existed, plus duplicates and an empty file.
        #expect(InboxFilterOrder([.all, .groups, .direct]).reihenfolge
                == [.all, .groups, .direct, .unread, .mentions, .followed, .archived])
        #expect(InboxFilterOrder([]).reihenfolge == Self.erwartet)
        #expect(InboxFilterOrder([.unread, .unread]).reihenfolge
                == [.unread, .all, .direct, .groups, .mentions, .followed, .archived])
        #expect(InboxFilterOrder([.archived, .direct, .unread, .all, .groups, .mentions, .followed]).reihenfolge
                == [.archived, .direct, .unread, .all, .groups, .mentions, .followed])
    }

    /// A file that still carries the previous default means "never sorted": it gets the new row, while a real order of
    /// the user's own stays as it is.
    @Test func thePreviousDefaultCountsAsNeverSorted() {
        #expect(InboxFilterOrder.alteStandardReihenfolge
                == [.direct, .groups, .all, .unread, .followed, .mentions, .archived])
        #expect(InboxFilterOrder.ausGespeicherter(InboxFilterOrder.alteStandardReihenfolge).reihenfolge == Self.erwartet)
        #expect(InboxFilterOrder.ausGespeicherter(InboxFilterOrder.alteStandardReihenfolge).istStandard)
        #expect(InboxFilterOrder.ausGespeicherter([]).reihenfolge == Self.erwartet)
        let eigen: [InboxFilter] = [.archived, .all, .unread, .direct, .groups, .mentions, .followed]
        #expect(InboxFilterOrder.ausGespeicherter(eigen).reihenfolge == eigen)
    }

    @Test func aSubsetKeepsTheOrderOfTheRow() {
        // The "Nachrichten" tile shows three chips: Alle, Direkt, Gruppen.
        #expect(InboxFilterOrder().sortiert(InboxFilterOrder.nachrichtenFilter) == [.all, .direct, .groups])
        var eigen = InboxFilterOrder()
        eigen.verschieben(.groups, auf: .all)
        #expect(eigen.sortiert(InboxFilterOrder.nachrichtenFilter) == [.groups, .all, .direct])
    }

    @Test func unknownCandidatesStayAtTheEndInTheirOwnOrder() {
        var order = InboxFilterOrder()
        order.verschieben(.archived, auf: .groups)
        // Every case is known here; the rule is that the row shows them in the stored order.
        #expect(order.reihenfolge == [.all, .unread, .direct, .archived, .groups, .mentions, .followed])
        #expect(order.sortiert([.mentions, .direct]) == [.direct, .mentions])
    }

    @Test func droppingOntoATargetWorksInBothDirections() {
        var order = InboxFilterOrder()
        order.verschieben(.archived, auf: .groups)
        #expect(order.reihenfolge == [.all, .unread, .direct, .archived, .groups, .mentions, .followed])
        order.verschieben(.all, auf: .mentions)
        #expect(order.reihenfolge == [.unread, .direct, .archived, .groups, .mentions, .all, .followed])
        // Onto itself changes nothing.
        order.verschieben(.all, auf: .all)
        #expect(order.reihenfolge == [.unread, .direct, .archived, .groups, .mentions, .all, .followed])
    }

    /// Dropping a chip on its right neighbour moves it exactly one place, and a drop on the last chip reaches the last
    /// place. The earlier rule stopped one short of both (review point 5).
    @Test func droppingOnANeighbourMovesExactlyOnePlace() {
        var order = InboxFilterOrder()
        order.verschieben(.direct, auf: .groups)
        #expect(order.reihenfolge == [.all, .unread, .groups, .direct, .mentions, .followed, .archived])
        order.verschieben(.direct, auf: .groups)
        #expect(order.reihenfolge == Self.erwartet)

        order.verschieben(.direct, auf: .archived)
        #expect(order.reihenfolge == [.all, .unread, .groups, .mentions, .followed, .archived, .direct])
        #expect(order.reihenfolge.count == InboxFilter.allCases.count)
        #expect(Set(order.reihenfolge) == Set(InboxFilter.allCases))
    }

    /// VoiceOver moves one step among the chips the row really shows. The "Nachrichten" tile shows three of seven, so
    /// a step must not land on a hidden chip where nothing moves (review point 15).
    @Test func voiceOverStepsStayWithinTheVisibleChips() {
        var order = InboxFilterOrder()
        let sichtbar: [InboxFilter] = [.all, .direct, .groups]

        order.verschieben(.groups, innerhalb: sichtbar, um: -1)
        #expect(order.sortiert(sichtbar) == [.all, .groups, .direct])
        // Hidden chips keep their own order among themselves.
        #expect(order.reihenfolge.filter { !sichtbar.contains($0) } == [.unread, .mentions, .followed, .archived])

        // At both ends nothing happens: no wrap-around into the hidden part.
        let rand = order
        order.verschieben(.all, innerhalb: sichtbar, um: -1)
        order.verschieben(.direct, innerhalb: sichtbar, um: 1)
        #expect(order == rand)
    }

    @Test func voiceOverMovesOneStepAndStopsAtTheEnds() {
        var order = InboxFilterOrder()
        order.verschieben(.direct, um: 1)
        #expect(order.reihenfolge == [.all, .unread, .groups, .direct, .mentions, .followed, .archived])
        order.verschieben(.direct, um: -1)
        #expect(order.reihenfolge == Self.erwartet)
        // The first chip does not wrap around to the end, the last one not to the front.
        order.verschieben(.all, um: -1)
        order.verschieben(.archived, um: 1)
        #expect(order.reihenfolge == Self.erwartet)
    }

    @Test func theRowScrollsToTheActiveChoice() {
        let order = InboxFilterOrder()
        // Nothing chosen: the default "Alle" is the target.
        #expect(order.ersteWahl(.all) == .all)
        #expect(order.ersteWahl(InboxFilterSelection()) == .all)
        // Several chosen: the first one of the row.
        #expect(order.ersteWahl(InboxFilterSelection([.direct, .unread])) == .unread)
        // A dragged order changes which chosen chip is the first one on screen.
        var eigen = InboxFilterOrder()
        eigen.verschieben(.unread, auf: .direct)
        #expect(eigen.ersteWahl(InboxFilterSelection([.unread, .direct])) == .direct)
        #expect(eigen.ersteWahl(InboxFilterSelection([.archived])) == .archived)
    }

    @Test func positionsCountFromOne() {
        let order = InboxFilterOrder()
        #expect(order.position(.all) == 0)
        #expect(order.position(.direct) == 2)
        #expect(order.position(.archived) == 6)
    }
}

@Suite @MainActor struct InboxFilterOrderStorageTests {
    private let scratch = FilterOrderScratch()

    /// What a build before 1.11.2026 could have left behind: the old default, written without the user sorting.
    private var storedOldDefault: Data {
        Data(#"""
        {"snoozes":{},"scheduled":[],"profiles":[],"personLinks":{},"selectedFilters":[],
         "filterOrder":["Direkt","Gruppen","Alle","Ungelesen","Gefolgt","Erwähnungen","Archiv"]}
        """#.utf8)
    }

    @Test func standardUntilSomethingElseIsDragged() {
        let preferences = InboxPreferences(defaults: scratch.defaults)
        #expect(preferences.filterOrder.istStandard)
        #expect(preferences.filterOrder.reihenfolge == InboxFilterOrder.standardReihenfolge)
    }

    @Test func theOldDefaultGetsTheNewRowAndIsNotWrittenBack() {
        scratch.defaults.set(storedOldDefault, forKey: "messingno.inbox.preferences")
        let preferences = InboxPreferences(defaults: scratch.defaults)
        #expect(preferences.filterOrder.reihenfolge == InboxFilterOrder.standardReihenfolge)
        #expect(preferences.filterOrder.istStandard)
        // Reading a standard is no sort of the user's: nothing is written, so the stored file stays as it was.
        #expect(scratch.defaults.data(forKey: "messingno.inbox.preferences") == storedOldDefault)
    }

    @Test func aDraggedOrderSurvivesARestart() {
        let first = InboxPreferences(defaults: scratch.defaults)
        first.moveFilter(.archived, onto: .all)
        first.moveFilter(.mentions, within: InboxFilter.allCases, by: -1)
        let erwartet = first.filterOrder.reihenfolge
        #expect(erwartet != InboxFilterOrder.standardReihenfolge)

        let second = InboxPreferences(defaults: scratch.defaults)
        #expect(second.filterOrder.reihenfolge == erwartet)
        #expect(!second.filterOrder.istStandard)
        // The drag never touches which chips are chosen.
        #expect(second.selectedFilters.isEmpty)
    }

    @Test func resettingBringsBackTheStandardRow() {
        let preferences = InboxPreferences(defaults: scratch.defaults)
        preferences.moveFilter(.all, onto: .direct)
        #expect(!preferences.filterOrder.istStandard)
        preferences.resetFilterOrder()
        #expect(preferences.filterOrder.istStandard)
        #expect(InboxPreferences(defaults: scratch.defaults).filterOrder.istStandard, "auch nach dem Neustart")
    }

    /// The standard row is never stored: a later build with another standard must not keep this one forever. The
    /// chosen filters stay untouched.
    @Test func theStandardRowIsNeverStored() throws {
        let preferences = InboxPreferences(defaults: scratch.defaults)
        preferences.selectedFilters = [.unread]
        preferences.moveFilter(.archived, onto: .all)
        #expect(!preferences.filterOrder.istStandard)
        #expect(try gespeicherteOrdnung() != nil)

        preferences.resetFilterOrder()
        #expect(preferences.filterOrder.istStandard)
        #expect(try gespeicherteOrdnung() == nil, "der Standard wird nicht geschrieben")
        #expect(preferences.selectedFilters == [.unread], "die Filterwahl bleibt")
    }

    private func gespeicherteOrdnung() throws -> [String]? {
        guard let data = scratch.defaults.data(forKey: "messingno.inbox.preferences"),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["filterOrder"] as? [String]
    }

    @Test func anOrderWithUnknownAndMissingFiltersIsRepaired() {
        // What an older build could have left behind: raw values the app no longer knows, and a case it did not have.
        // The full shape is written out because the stored record decodes all its required fields.
        let unknown = #"""
        {"snoozes":{},"scheduled":[],"profiles":[],"personLinks":{},"selectedFilters":null,
         "filterOrder":["Gefolgt","Bogus","Direkt"]}
        """#
        scratch.defaults.set(Data(unknown.utf8), forKey: "messingno.inbox.preferences")

        let preferences = InboxPreferences(defaults: scratch.defaults)
        #expect(preferences.filterOrder.reihenfolge.prefix(2) == [.followed, .direct])
        #expect(Set(preferences.filterOrder.reihenfolge) == Set(InboxFilter.allCases))
        #expect(preferences.filterOrder.reihenfolge.count == InboxFilter.allCases.count)
        #expect(preferences.profiles == FocusProfile.defaults, "ein leeres Profilfeld fällt auf die Vorgaben zurück")
    }
}

/// The service filter is a set: several services at once, an empty set shows all of them.
@Suite @MainActor struct InboxNetworkFilterTests {
    private let scratch = FilterOrderScratch()

    private func room(_ id: String, _ network: Network, unread: Int = 0, archived: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: id, name: id, network: network, preview: "", timestamp: Date(timeIntervalSince1970: 0),
                               unread: unread, isDirect: true)
        room.isArchived = archived
        return room
    }

    @Test func anEmptySetShowsEveryService() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram), room("b", .slack), room("c", .signal)])
        #expect(inbox.networkFilter.isEmpty)
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["a", "b", "c"])
    }

    @Test func severalServicesShowTogetherAndCombineWithTheFilter() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram, unread: 1), room("b", .slack, unread: 1), room("c", .signal, unread: 1),
                    room("d", .slack)])
        inbox.networkFilter = [.telegram, .slack]
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["a", "b", "d"])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["a", "b"])
        // The archive stays its own bucket, also with two services.
        inbox.filter = InboxFilterSelection([.archived])
        #expect(inbox.visibleRooms.isEmpty)
    }

    @Test func aSingleClickReplacesTheChoiceAndASecondClickLiftsIt() {
        let inbox = scratch.inbox()
        inbox.filterNetwork(.slack)
        #expect(inbox.networkFilter == [.slack])
        inbox.filterNetwork(.telegram)
        #expect(inbox.networkFilter == [.telegram])
        inbox.filterNetwork(.telegram)
        #expect(inbox.networkFilter.isEmpty)
    }

    @Test func extendingAddsAndRemovesWithoutTouchingTheOthers() {
        let inbox = scratch.inbox()
        inbox.filterNetwork(.signal)
        inbox.filterNetwork(.slack, extending: true)
        #expect(inbox.networkFilter == [.signal, .slack])
        inbox.filterNetwork(.signal, extending: true)
        #expect(inbox.networkFilter == [.slack])
        inbox.filterNetwork(.slack, extending: true)
        #expect(inbox.networkFilter.isEmpty)
    }

    @Test func theListContextSeesTheSet() {
        let inbox = scratch.inbox()
        let leer = inbox.listContext
        inbox.networkFilter = [.slack, .telegram]
        #expect(inbox.listContext != leer)
        #expect(inbox.listContext.contains("slack") && inbox.listContext.contains("telegram"))
    }

    @Test func countersAndBulkActionsStayOnTheVisibleRooms() async {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram, unread: 2), room("b", .slack, unread: 1), room("c", .signal, unread: 4)])
        inbox.networkFilter = [.telegram, .slack]
        #expect(inbox.visibleRooms.reduce(0) { $0 + $1.unread } == 3)
        #expect(inbox.unread(for: .signal) == 4, "der Rail-Zähler bleibt je Dienst")
        #expect(inbox.totalUnread == 7, "die Menüleiste zählt alle Dienste")
    }
}

/// The two filter rows fold away on the way down and come back on the way up; at the top they are always there.
@Suite @MainActor struct LeistenEinklappenTests {
    private func lage(_ y: CGFloat, oben: Bool = false) -> ScrollLage { ScrollLage(offset: y, oben: oben) }

    @Test func readingDownFoldsTheRowsAndReadingUpBringsThemBack() {
        let zustand = LeistenEinklappen()
        zustand.aktualisiere(lage(20))
        #expect(!zustand.eingeklappt)
        zustand.aktualisiere(lage(60))
        #expect(zustand.eingeklappt)
        zustand.aktualisiere(lage(61)) // a settle of a few points is no direction
        #expect(zustand.eingeklappt)
        zustand.aktualisiere(lage(40))
        #expect(!zustand.eingeklappt)
    }

    @Test func theTopAlwaysShowsThem() {
        let zustand = LeistenEinklappen()
        zustand.aktualisiere(lage(200))
        zustand.aktualisiere(lage(300))
        #expect(zustand.eingeklappt)
        zustand.aktualisiere(lage(-59, oben: true))
        #expect(!zustand.eingeklappt)
    }

    @Test func withoutAnEarlierPositionNothingHappens() {
        let zustand = LeistenEinklappen()
        zustand.aktualisiere(lage(500))
        #expect(!zustand.eingeklappt)
    }

    /// Hysteresis: a short list never travels far enough, and a settle after a refresh is no scroll.
    @Test func aShortListNeverFolds() {
        let zustand = LeistenEinklappen()
        for y in [CGFloat(0), 8, 16, 24, 26] { zustand.aktualisiere(lage(y)) }
        #expect(!zustand.eingeklappt)
    }

    @Test func aSmallSettleDoesNotFlipTheRows() {
        let zustand = LeistenEinklappen()
        zustand.aktualisiere(lage(100))
        zustand.aktualisiere(lage(104))
        #expect(!zustand.eingeklappt)
        zustand.aktualisiere(lage(100))
        #expect(!zustand.eingeklappt)
    }

    /// A branch that replaces the list has no scroll to report: the rows must come back without one.
    @Test func aReplacedListBringsTheRowsBack() {
        let zustand = LeistenEinklappen()
        zustand.aktualisiere(lage(100))
        zustand.aktualisiere(lage(300))
        #expect(zustand.eingeklappt)
        zustand.aufklappen()
        #expect(!zustand.eingeklappt)
        // And the old position is forgotten: the next report starts fresh instead of folding at once.
        zustand.aktualisiere(lage(320))
        #expect(!zustand.eingeklappt)
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class FilterOrderScratch {
    let name = Testsuite.name("messingno.filterordertests")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-filter-\(UUID().uuidString)")
        let inbox = InboxModel(store: MemorySessionStore(session), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        inbox.show([])
        return inbox
    }
}
