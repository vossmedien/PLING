import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@Suite struct InboxRowOrderTests {
    private func arrange(_ order: InboxRowOrder, _ rows: [String], held: Bool, context: String = "alle") -> [String] {
        order.arranged(rows, id: { $0 }, held: held, context: context).upper
    }

    /// Rows named `v…` belong to the lower section, like imported history.
    private func sections(_ order: InboxRowOrder, _ rows: [String], held: Bool) -> (upper: [String], lower: [String]) {
        order.arranged(rows, id: { $0 }, held: held, context: "alle", isLower: { $0.hasPrefix("v") })
    }

    @Test func atTheTopTheCurrentOrderShows() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b", "c"], held: false)
        #expect(arrange(order, ["c", "a", "b"], held: false) == ["c", "a", "b"])
    }

    @Test func aMessageMovesNoRowWhileHeld() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b", "c", "d"], held: false)
        #expect(arrange(order, ["d", "a", "b", "c"], held: true) == ["a", "b", "c", "d"])
        #expect(arrange(order, ["c", "d", "a", "b"], held: true) == ["a", "b", "c", "d"])
    }

    @Test func rowsKeepTheirNewContentWhileHeld() {
        struct Row: Equatable {
            let id: String
            let preview: String
        }
        let order = InboxRowOrder()
        _ = order.arranged([Row(id: "a", preview: "alt"), Row(id: "b", preview: "alt")], id: \.id, held: false, context: "")
        let rows = order.arranged([Row(id: "b", preview: "neu"), Row(id: "a", preview: "alt")], id: \.id, held: true, context: "").upper
        #expect(rows == [Row(id: "a", preview: "alt"), Row(id: "b", preview: "neu")])
    }

    @Test func aNewChatLandsAtTheEndAndAGoneChatLeavesWhileHeld() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b", "c"], held: false)
        #expect(arrange(order, ["neu", "a", "c"], held: true) == ["a", "c", "neu"])
        // The held order is now this one: the new chat stays where it landed.
        #expect(arrange(order, ["c", "neu", "a"], held: true) == ["a", "c", "neu"])
    }

    @Test func backAtTheTopTheCurrentOrderReturns() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b", "c"], held: false)
        _ = arrange(order, ["c", "a", "b"], held: true)
        #expect(arrange(order, ["c", "a", "b"], held: false) == ["c", "a", "b"])
    }

    @Test func anotherFilterDoesNotInheritTheHeldOrder() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b", "c"], held: false)
        #expect(arrange(order, ["c", "x", "a"], held: true, context: "gruppen") == ["c", "x", "a"])
        #expect(arrange(order, ["a", "c", "x"], held: true, context: "gruppen") == ["c", "x", "a"])
    }

    @Test func theHoldStartsFromWhatWasShown() {
        let order = InboxRowOrder()
        _ = arrange(order, ["a", "b"], held: false)
        _ = arrange(order, ["b", "a"], held: false)
        #expect(arrange(order, ["a", "b"], held: true) == ["b", "a"])
    }

    @Test func aRowStaysInItsSectionWhileHeld() {
        let order = InboxRowOrder()
        _ = sections(order, ["a", "b", "v1", "v2"], held: false)
        // v1 got a message and counts as active now, a left the section by a history import: nothing shows it yet.
        let held = order.arranged(["v1", "b", "a", "v2"], id: { $0 }, held: true, context: "alle", isLower: { $0 == "a" || $0 == "v2" })
        #expect(held.upper == ["a", "b"])
        #expect(held.lower == ["v1", "v2"])
        let back = order.arranged(["v1", "b", "a", "v2"], id: { $0 }, held: false, context: "alle", isLower: { $0 == "a" || $0 == "v2" })
        #expect(back.upper == ["v1", "b"])
        #expect(back.lower == ["a", "v2"])
    }

    @Test func aNewChatJoinsItsOwnSectionWhileHeld() {
        // A row seen for the first time takes the section it belongs to now, not the one below the main list.
        let order = InboxRowOrder()
        _ = sections(order, ["a", "b", "v1"], held: false)
        let held = sections(order, ["neu", "a", "b", "v1"], held: true)
        #expect(held.upper == ["a", "b", "neu"])
        #expect(held.lower == ["v1"])
    }

    @Test func aLowerRowThatAppearsWhileHeldJoinsItsOwnSection() {
        let order = InboxRowOrder()
        _ = sections(order, ["a", "b"], held: false)
        let held = sections(order, ["v1", "a", "b"], held: true)
        #expect(held.upper == ["a", "b"])
        #expect(held.lower == ["v1"])
    }

    @Test func aRowThatLeavesAndReturnsLandsAtTheEndOfItsSectionWhileHeld() {
        let order = InboxRowOrder()
        _ = sections(order, ["a", "b", "v1"], held: false)
        _ = sections(order, ["b", "v1"], held: true)
        let held = sections(order, ["a", "b", "v1"], held: true)
        #expect(held.upper == ["b", "a"])
        #expect(held.lower == ["v1"])
    }

    /// Only the open chat is held: it keeps its place while another chat arrives in "Neu", but being read it is no
    /// longer new (issue #26). The rest of the list sorts normally — the earlier version held every row and hid the
    /// new one.
    @Test func onlyTheOpenChatIsHeldWhileAnotherJoinsNew() {
        let order = InboxRowOrder()
        let bucket = { (row: String) in row == "a" || row == "b" ? 0 : 2 }
        let erst = order.arranged(["a", "b", "v1"], id: { $0 }, held: false, context: "alle", bucket: bucket)
        #expect(erst.filter { $0.bucket == 0 }.map(\.row) == ["a", "b"])
        #expect(erst.firstIndex { $0.row == "a" } == 0)

        // a is opened (unread 0 now), c arrives new; the list is not held, only a is pinned.
        let offen = order.arranged(["c", "b", "a", "v1"], id: { $0 }, held: false, context: "alle", bucket: {
            $0 == "b" || $0 == "c" ? 0 : 2
        }, pinned: "a")
        #expect(offen.first { $0.row == "a" }?.bucket == 2, "der offene, gelesene Chat verlässt Neu")
        #expect(offen.firstIndex { $0.row == "a" } == 0, "und behält seine Stelle")
        #expect(offen.contains { $0.row == "c" && $0.bucket == 0 }, "der andere neue Chat steht in Neu")
        #expect(offen.filter { $0.bucket == 0 }.map(\.row) == ["c", "b"], "Neu enthält nur ungelesene Chats")

        // Switch to c: a is no longer pinned and moves to the rest at once.
        let wechsel = order.arranged(["c", "b", "a", "v1"], id: { $0 }, held: false, context: "alle", bucket: {
            $0 == "b" || $0 == "c" ? 0 : 2
        }, pinned: "c")
        #expect(wechsel.contains { $0.row == "a" && $0.bucket != 0 })
        #expect(wechsel.contains { $0.row == "c" && $0.bucket == 0 })
    }

    /// Report 8.11.2026: the open chat got a message at 12:48 and still stood at the very bottom of "Alle Chats",
    /// the place it had when it was opened. Its own new message moves it like any other chat; only the falling count
    /// keeps it where it is.
    @Test func dasOffeneChatRuecktMitEigenerNeuerNachrichtNachOben() {
        struct Zeile: Equatable {
            let id: String
            let zeit: Date
        }
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        func zeile(_ id: String, _ minuten: Double) -> Zeile { Zeile(id: id, zeit: basis.addingTimeInterval(minuten * 60)) }
        let order = InboxRowOrder()
        func ordne(_ zeilen: [Zeile], pinned: String?) -> [String] {
            order.arranged(zeilen, id: \.id, held: false, context: "alle", bucket: { _ in 1 }, pinned: pinned,
                           activity: \.zeit).map(\.row.id)
        }
        // "alt" is the oldest chat at the bottom and gets opened there.
        let vorher = [zeile("a", 30), zeile("b", 20), zeile("c", 10), zeile("alt", 0)]
        #expect(ordne(vorher, pinned: nil) == ["a", "b", "c", "alt"])
        #expect(ordne(vorher, pinned: "alt") == ["a", "b", "c", "alt"])
        // Another chat moving keeps the open one where it is …
        let anderer = [zeile("c", 40), zeile("a", 30), zeile("b", 20), zeile("alt", 0)]
        #expect(ordne(anderer, pinned: "alt") == ["c", "a", "b", "alt"])
        // … but a new message in the open chat itself puts it at the top, and it stays there while open.
        let eigene = [zeile("alt", 50), zeile("c", 40), zeile("a", 30), zeile("b", 20)]
        #expect(ordne(eigene, pinned: "alt") == ["alt", "c", "a", "b"])
        #expect(ordne(eigene, pinned: "alt") == ["alt", "c", "a", "b"])
    }

    /// Report 16.11.2026 (replaces the hold of review 8.11.2026, M1, for the open chat): the open chat gets its new
    /// message while the list is held (scrolled away from the top). It moves up at once, the other rows stay, and it
    /// stays up once the list is back at the top.
    @Test func dasOffeneChatRuecktAuchGehaltenSofortNachOben() {
        struct Zeile {
            let id: String
            let zeit: Date
        }
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        func zeile(_ id: String, _ stunde: Double) -> Zeile { Zeile(id: id, zeit: basis.addingTimeInterval(stunde * 3600)) }
        let order = InboxRowOrder()
        func ordne(_ zeilen: [Zeile], held: Bool) -> [String] {
            order.arranged(zeilen, id: \.id, held: held, context: "alle", bucket: { _ in 1 }, pinned: "c",
                           activity: \.zeit).map(\.row.id)
        }
        #expect(ordne([zeile("a", 10), zeile("b", 9), zeile("c", 8)], held: false) == ["a", "b", "c"])
        let neu = [zeile("c", 12), zeile("a", 10), zeile("b", 9)]
        #expect(ordne(neu, held: true) == ["c", "a", "b"])
        // Another chat's message while held moves nothing, the open chat keeps the place it took.
        let anderer = [zeile("b", 13), zeile("c", 12), zeile("a", 10)]
        #expect(ordne(anderer, held: true) == ["c", "a", "b"])
        #expect(ordne(anderer, held: false) == ["c", "b", "a"])
        #expect(ordne(anderer, held: false) == ["c", "b", "a"])
    }

    /// Report 16.11.2026: the open chat stood among Friday's rows of a scrolled list with the message just sent. It
    /// takes the place its new message gives it in its own section, before the first held row that is older.
    @Test func dasOffeneChatNimmtGehaltenSeinenPlatzInSeinemAbschnitt() {
        struct Zeile {
            let id: String
            let zeit: Date
            let unten: Bool
        }
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        func zeile(_ id: String, _ stunde: Double, unten: Bool = false) -> Zeile {
            Zeile(id: id, zeit: basis.addingTimeInterval(stunde * 3600), unten: unten)
        }
        let order = InboxRowOrder()
        func ordne(_ zeilen: [Zeile], held: Bool) -> [String] {
            order.arranged(zeilen, id: \.id, held: held, context: "alle", bucket: { $0.unten ? 2 : 1 }, pinned: "fr",
                           activity: \.zeit).filter { $0.bucket == 1 }.map(\.row.id)
        }
        let erst = [zeile("heute", 30), zeile("gestern", 20), zeile("fr", 5), zeile("mi", 1), zeile("v", 0, unten: true)]
        #expect(ordne(erst, held: false) == ["heute", "gestern", "fr", "mi"])
        // While held, "heute" got another message too: it keeps its held place, only the open chat moves.
        let danach = [zeile("fr", 40), zeile("heute", 35), zeile("gestern", 20), zeile("mi", 1), zeile("v", 0, unten: true)]
        #expect(ordne(danach, held: true) == ["fr", "heute", "gestern", "mi"])
        // Nothing newer in the open chat: the held order stays as it is.
        #expect(ordne(danach, held: true) == ["fr", "heute", "gestern", "mi"])
    }

    /// A chat clicked in a held list stays under the pointer although it got a message while held; only a message after
    /// the click moves it. Alone in its section, the open chat keeps its place instead of falling to the end.
    @Test func einGehaltenGeoeffneterChatSpringtNichtWeg() {
        struct Zeile {
            let id: String
            let zeit: Date
            let bucket: Int
        }
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        func zeile(_ id: String, _ stunde: Double, _ bucket: Int = 1) -> Zeile {
            Zeile(id: id, zeit: basis.addingTimeInterval(stunde * 3600), bucket: bucket)
        }
        let order = InboxRowOrder()
        func ordne(_ zeilen: [Zeile], held: Bool, offen: String?) -> [String] {
            order.arranged(zeilen, id: \.id, held: held, context: "alle", bucket: \.bucket, pinned: offen,
                           activity: \.zeit).map(\.row.id)
        }
        #expect(ordne([zeile("a", 10), zeile("b", 9), zeile("c", 8)], held: false, offen: nil) == ["a", "b", "c"])
        let neuInC = [zeile("c", 12), zeile("a", 10), zeile("b", 9)]
        #expect(ordne(neuInC, held: true, offen: nil) == ["a", "b", "c"])
        #expect(ordne(neuInC, held: true, offen: "c") == ["a", "b", "c"]) // the click moves nothing
        let nachDemKlick = [zeile("c", 13), zeile("a", 10), zeile("b", 9)]
        #expect(ordne(nachDemKlick, held: true, offen: "c") == ["c", "a", "b"])

        let allein = InboxRowOrder()
        func ordneAllein(_ zeilen: [Zeile], held: Bool) -> [String] {
            allein.arranged(zeilen, id: \.id, held: held, context: "alle", bucket: \.bucket, pinned: "n",
                            activity: \.zeit).map(\.row.id)
        }
        #expect(ordneAllein([zeile("n", 5, 0), zeile("a", 10), zeile("b", 9)], held: false) == ["n", "a", "b"])
        #expect(ordneAllein([zeile("n", 20, 0), zeile("a", 10), zeile("b", 9)], held: true) == ["n", "a", "b"])
    }

    /// The open chat in "Neu" keeps its section when it gets a message while open, and takes its new place in it.
    @Test func dasOffeneChatBleibtMitNeuerNachrichtInNeu() {
        struct Zeile {
            let id: String
            let zeit: Date
            let neu: Bool
        }
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        let order = InboxRowOrder()
        func ordne(_ zeilen: [Zeile], pinned: String?) -> [(String, Int)] {
            order.arranged(zeilen, id: \.id, held: false, context: "alle", bucket: { $0.neu ? 0 : 1 }, pinned: pinned,
                           activity: \.zeit).map { ($0.row.id, $0.bucket) }
        }
        _ = ordne([Zeile(id: "x", zeit: basis.addingTimeInterval(120), neu: true),
                   Zeile(id: "a", zeit: basis.addingTimeInterval(60), neu: true),
                   Zeile(id: "b", zeit: basis, neu: false)], pinned: nil)
        _ = ordne([Zeile(id: "x", zeit: basis.addingTimeInterval(120), neu: true),
                   Zeile(id: "a", zeit: basis.addingTimeInterval(60), neu: false),
                   Zeile(id: "b", zeit: basis, neu: false)], pinned: "a")
        let danach = ordne([Zeile(id: "a", zeit: basis.addingTimeInterval(180), neu: false),
                            Zeile(id: "x", zeit: basis.addingTimeInterval(120), neu: true),
                            Zeile(id: "b", zeit: basis, neu: false)], pinned: "a")
        #expect(danach.map(\.0) == ["a", "x", "b"])
        #expect(danach.first { $0.0 == "a" }?.1 == 1, "der offene, gelesene Chat ist nicht neu")
    }

    @Test func ersteUndNeueNachrichtAktualisierenAuchDenAbschnittDesOffenenChats() {
        struct Zeile { let id: String; let zeit: Date?; let abschnitt: Int }
        for halten in [true, false] {
            let folge = InboxRowOrder()
            let basis = Date(timeIntervalSince1970: 1_800_000_000)
            let alt = Zeile(id: "alt", zeit: basis, abschnitt: 1)
            func ordnen(_ zeilen: [Zeile]) -> [(row: Zeile, bucket: Int)] {
                folge.arranged(zeilen, id: \.id, held: halten, context: "alle", bucket: \.abschnitt,
                               pinned: "offen", activity: \.zeit)
            }
            _ = ordnen([alt, Zeile(id: "offen", zeit: nil, abschnitt: 2)])
            let erste = ordnen([Zeile(id: "offen", zeit: basis.addingTimeInterval(1), abschnitt: 1), alt])
            #expect(erste.map(\.row.id) == ["offen", "alt"])
            #expect(erste.first?.bucket == 1)
            let neu = ordnen([Zeile(id: "offen", zeit: basis.addingTimeInterval(2), abschnitt: 0), alt])
            #expect(neu.first?.bucket == 0)
        }
    }

    @Test func noRowAppearsTwiceInTheBuckets() {
        let order = InboxRowOrder()
        let geordnet = order.arranged(["a", "b", "v1", "v2"], id: { $0 }, held: false, context: "alle") { $0.hasPrefix("v") ? 3 : 0 }
        #expect(geordnet.map(\.row) == ["a", "b", "v1", "v2"])
        #expect(Set(geordnet.map(\.row)).count == 4)
        #expect(geordnet.filter { $0.bucket == 0 }.count == 2)
        #expect(geordnet.filter { $0.bucket == 3 }.count == 2)
    }

    @Test func anotherFilterStartsNewBucketsToo() {
        let order = InboxRowOrder()
        _ = order.arranged(["a", "b"], id: { $0 }, held: true, context: "alle") { _ in 0 }
        let gruppen = order.arranged(["a", "b"], id: { $0 }, held: true, context: "gruppen") { _ in 1 }
        #expect(gruppen.allSatisfy { $0.bucket == 1 })
    }

    @Test func aLowerSectionThatEmptiedTakesNoNewChatWhileHeld() {
        let order = InboxRowOrder()
        _ = sections(order, ["a", "v1"], held: false)
        _ = sections(order, ["a"], held: true)
        let held = sections(order, ["neu", "a"], held: true)
        #expect(held.upper == ["a", "neu"])
        #expect(held.lower.isEmpty)
    }
}

/// The "Neu" section: which chats count, and that the setting is remembered on the device.
@Suite @MainActor struct UnreadSectionTests {
    private func room(unread: Int = 2) -> RoomSummary {
        RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "", timestamp: Date(), unread: unread, isDirect: true)
    }

    @Test func unreadChatsCountAndMutedArchivedInvitesDoNot() {
        var chat = room()
        #expect(chat.isNew)
        chat.isMuted = true
        #expect(!chat.isNew)
        chat.isMuted = false
        chat.isArchived = true
        #expect(!chat.isNew)
        chat.isArchived = false
        chat.isInvite = true
        #expect(!chat.isNew)
        chat.isInvite = false
        chat.isStatusFeed = true
        #expect(!chat.isNew)
        chat.isStatusFeed = false
        chat.isFavourite = true
        #expect(!chat.isNew, "ein angehefteter Chat bleibt im angehefteten Block")
        chat.isFavourite = false
        chat.unread = 0
        #expect(!chat.isNew)
    }

    @Test func theSettingIsOnByDefaultAndSurvivesARestart() {
        let name = Testsuite.name("messingno.unreadsection")
        let defaults = Testsuite.defaults(name: name)
        defer { Testsuite.entferne(name) }

        let first = InboxPreferences(defaults: defaults)
        #expect(first.unreadSection)
        #expect(!first.unreadSectionCollapsed)
        first.unreadSection = false
        first.unreadSectionCollapsed = true

        let second = InboxPreferences(defaults: defaults)
        #expect(!second.unreadSection)
        #expect(second.unreadSectionCollapsed)
    }
}

/// A held "Neu" row must leave the section on every way of leaving the chat; the menu uses the same source.
@Suite struct InboxNewHoldTests {
    private func buckets(_ order: InboxRowOrder, rows: [String], read: Set<String>,
                         pinned: String?, held: Bool = false) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: order.arranged(rows, id: { $0 }, held: held, context: "alle",
                                                        bucket: { read.contains($0) ? 1 : 0 },
                                                        pinned: pinned)
            .map { ($0.row, $0.bucket) })
    }

    @Test func aReadChatLeavesNeuWhenTheStackPops() {
        let order = InboxRowOrder()
        _ = buckets(order, rows: ["a", "b"], read: [], pinned: nil)
        // Opening a: read, it leaves Neu at once although it stays open (issue #26).
        #expect(buckets(order, rows: ["a", "b"], read: ["a"], pinned: "a")["a"] == 1)
        // Back on the list (`pinned` nil) the same row is normal.
        #expect(buckets(order, rows: ["a", "b"], read: ["a"], pinned: nil)["a"] == 1)
    }

    /// Issue #26: the open chat left "Neu" only on a switch. Read, it leaves at once — also while the list is held
    /// away from the top — and until then an unread open chat stays new.
    @Test func theOpenChatLeavesNeuOnceReadAlsoWhileHeld() {
        let order = InboxRowOrder()
        _ = buckets(order, rows: ["a", "b"], read: [], pinned: nil)
        #expect(buckets(order, rows: ["a", "b"], read: [], pinned: "a", held: true)["a"] == 0, "noch ungelesen")
        let gelesen = buckets(order, rows: ["a", "b"], read: ["a"], pinned: "a", held: true)
        #expect(gelesen["a"] == 1, "gelesen verlässt der offene Chat Neu")
        #expect(gelesen["b"] == 0, "ein anderer neuer Chat bleibt in Neu")
        // Any other read row keeps its held bucket: only the open chat is known to be read on screen.
        #expect(buckets(order, rows: ["a", "b"], read: ["a", "b"], pinned: "a", held: true)["b"] == 0)
    }

    @Test func switchingToAnotherChatReleasesTheFirst() {
        let order = InboxRowOrder()
        _ = buckets(order, rows: ["a", "b"], read: [], pinned: nil)
        #expect(buckets(order, rows: ["a", "b"], read: ["a"], pinned: "b")["a"] == 1)
        #expect(buckets(order, rows: ["a", "b"], read: ["a"], pinned: "b")["b"] == 0)
    }

    @Test func backgroundingTheListDropsTheHold() {
        let order = InboxRowOrder()
        _ = buckets(order, rows: ["a"], read: [], pinned: nil)
        // While the list is held, the read row keeps its Neu bucket …
        #expect(buckets(order, rows: ["a"], read: ["a"], pinned: nil, held: true)["a"] == 0)
        // … and the background release recomputes it as normal.
        #expect(buckets(order, rows: ["a"], read: ["a"], pinned: nil, held: false)["a"] == 1)
    }

    @Test func aNeuRowAlwaysOffersMarkRead() {
        #expect(ChatActionCapability.showsMarkRead(hasUnread: true, inNew: false))
        #expect(ChatActionCapability.showsMarkRead(hasUnread: false, inNew: true))
        #expect(!ChatActionCapability.showsMarkRead(hasUnread: false, inNew: false))
    }
}
