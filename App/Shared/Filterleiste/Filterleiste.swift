import MNCore
import MNMatrix
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// The drag state of one filter row. Both platforms build their chips from the same order in `InboxPreferences`,
/// so a drag on the iPhone shows up on the Mac after the next read of that device setting.
@MainActor @Observable
final class FilterZug {
    /// The chip currently being dragged, nil otherwise.
    var gezogen: InboxFilter?
}

extension View {
    /// Makes a filter chip draggable (long press on the iPhone, a plain drag on the Mac) and a drop target for
    /// another chip. `sichtbare` are the chips this row shows: VoiceOver moves only between them, because a step
    /// over a hidden chip would change the order without anything moving.
    func filterChipZug(_ filter: InboxFilter, in sichtbare: [InboxFilter], inbox: InboxModel, zug: FilterZug) -> some View {
        modifier(FilterChipZug(filter: filter, sichtbare: sichtbare, inbox: inbox, zug: zug))
    }
}

private struct FilterChipZug: ViewModifier {
    let filter: InboxFilter
    let sichtbare: [InboxFilter]
    let inbox: InboxModel
    let zug: FilterZug

    func body(content: Content) -> some View {
        content
            .onDrag {
                zug.gezogen = filter
                return NSItemProvider(object: filter.rawValue as NSString)
            }
            .onDrop(of: [.text], delegate: FilterChipAblage(ziel: filter, inbox: inbox, zug: zug))
            .accessibilityAction(named: "Nach links") {
                inbox.preferences.moveFilter(filter, within: sichtbare, by: -1)
            }
            .accessibilityAction(named: "Nach rechts") {
                inbox.preferences.moveFilter(filter, within: sichtbare, by: 1)
            }
    }
}

/// Dropping onto a chip puts the dragged one at that place. The target changes as the drag passes over the row, so the
/// order grows with the finger instead of jumping only at release.
private struct FilterChipAblage: DropDelegate {
    let ziel: InboxFilter
    let inbox: InboxModel
    let zug: FilterZug

    func dropEntered(info: DropInfo) {
        guard let gezogen = zug.gezogen, gezogen != ziel else { return }
        withAnimation(.easeOut(duration: 0.16)) { inbox.preferences.moveFilter(gezogen, onto: ziel) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        zug.gezogen = nil
        return true
    }
}

extension InboxFilter {
    /// "Position 3 von 7" for VoiceOver, counted among the chips this row really shows.
    func positionstext(in order: InboxFilterOrder, innerhalb sichtbare: [InboxFilter]? = nil) -> String? {
        let anzeige = sichtbare.map(order.sortiert) ?? order.reihenfolge
        guard let index = anzeige.firstIndex(of: self) else { return nil }
        return "Position \(index + 1) von \(anzeige.count)"
    }
}

// MARK: - Einklappen der beiden Zeilen

/// The position of the top marker in the list's coordinate space. A preference instead of `onScrollGeometryChange`
/// (iOS 18/macOS 15): the same code runs on every supported system.
private struct LeistenLage: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if value == nil { value = nextValue() }
    }
}

/// Zero-height marker at the very top of a scroll content. Its position in the named space gives the list's offset and
/// whether it still stands at the top; the service and filter rows and the iPhone's row order read it.
struct LeistenSonde: View {
    let raum: String

    var body: some View {
        GeometryReader { geometrie in
            Color.clear.preference(key: LeistenLage.self, value: geometrie.frame(in: .named(raum)).minY)
        }
        .frame(height: 0)
        .accessibilityHidden(true)
    }
}

#if os(iOS)
/// Reports the offset of the list this view lies behind on every supported iOS version. `onScrollGeometryChange` needs
/// iOS 18, and a preference out of a lazy list row is not reliable; the list's scroll view is observed directly.
struct ListenBeobachter: UIViewRepresentable {
    /// Offset, whether the list stands at its top, and whether a finger moves it (a drag or its momentum).
    let melden: (CGFloat, Bool, Bool) -> Void

    func makeUIView(context: Context) -> UIView { Sonde(melden: melden) }

    func updateUIView(_ view: UIView, context: Context) {
        // Not inside the update: binding reports the list's position, and that writes state.
        guard let sonde = view as? Sonde, sonde.window != nil, sonde.ungebunden else { return }
        Task { @MainActor in sonde.bindenWennNoetig() }
    }

    static func dismantleUIView(_ view: UIView, coordinator: ()) { (view as? Sonde)?.stoppen() }

    final class Sonde: UIView {
        private let melden: (CGFloat, Bool, Bool) -> Void
        private var beobachter: NSKeyValueObservation?
        private weak var liste: UIScrollView?
        /// The top inset the list had when it last stood at its top; nil once it has left it.
        private var insetAmAnfang: CGFloat?

        init(melden: @escaping (CGFloat, Bool, Bool) -> Void) {
            self.melden = melden
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            binden()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            bindenWennNoetig()
        }

        /// The list is laid out after this view, and SwiftUI may build a new one; every update of the view asks.
        var ungebunden: Bool { beobachter == nil || liste?.window == nil }

        func bindenWennNoetig() {
            if ungebunden { binden() }
        }

        private func binden() {
            stoppen()
            guard window != nil, let liste = eigeneListe() else { return }
            self.liste = liste
            beobachter = liste.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                // KVO of a scroll view's offset arrives on the main thread.
                MainActor.assumeIsolated { self?.lage(scroll) }
            }
            liste.panGestureRecognizer.addTarget(self, action: #selector(fingerLosgelassen(_:)))
            lage(liste)
        }

        func stoppen() {
            beobachter?.invalidate()
            beobachter = nil
            liste?.panGestureRecognizer.removeTarget(self, action: #selector(fingerLosgelassen(_:)))
            liste = nil
            insetAmAnfang = nil
        }

        /// The finger let go: a list that stands still sends no further offset, so its position is judged once more.
        @objc private func fingerLosgelassen(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended || pan.state == .cancelled || pan.state == .failed else { return }
            // After this turn of the run loop: the scroll view clears its tracking state once the handlers ran.
            Task { @MainActor [weak self] in
                guard let self, let liste = self.liste else { return }
                self.lage(liste)
            }
        }

        private func lage(_ scroll: UIScrollView) {
            let inset = scroll.adjustedContentInset.top
            let offset = scroll.contentOffset.y
            let gefuehrt = scroll.isTracking || scroll.isDragging || scroll.isDecelerating
            // The list stood at its top and the top moved up under it: the service and filter rows unfolded and the
            // inset grew by their height. UIKit sets the old offset again, which reports here. A jump the system
            // animates (tap on the status bar) aimed at the old top and would leave the list that height short of
            // its top, "away from the top" for the row order with nothing left to report. The list follows instead;
            // with a finger on it, it follows when the finger lets go (`ListenAnfang`).
            switch ListenAnfang.entscheiden(inset: inset, offset: offset, gefuehrt: gefuehrt, alt: insetAmAnfang) {
            case .folgen(let anfang):
                insetAmAnfang = anfang
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -anfang), animated: false)
            case .melden(let oben, let anfang):
                // Also with a finger on it: the last report of a scroll by hand carries that mark.
                insetAmAnfang = anfang
                melden(offset, oben, gefuehrt)
            }
        }

        /// The list this view lies behind: the tall vertical scroll view nearest to it. The search widens from this
        /// view's container outwards, stops at its own page and passes over every other page: a chat that is just
        /// being left has a scroll view in the same window, and bound to that one the list counted as scrolled for
        /// good (issue #63). The service and filter rows scroll sideways and are low; both rule them out.
        private func eigeneListe() -> UIScrollView? {
            guard bounds.height > 0 else { return nil }
            var huelle = superview
            while let aktuell = huelle {
                var kandidaten: [UIScrollView] = []
                func suchen(_ view: UIView) {
                    if let scroll = view as? UIScrollView {
                        if scroll.bounds.height >= bounds.height / 2, scroll.contentSize.width <= scroll.bounds.width + 1 {
                            kandidaten.append(scroll)
                        }
                        return
                    }
                    if view !== aktuell, Self.istSeite(view), !isDescendant(of: view) { return }
                    for sub in view.subviews { suchen(sub) }
                }
                suchen(aktuell)
                if let liste = kandidaten.max(by: { $0.bounds.height < $1.bounds.height }) { return liste }
                if Self.istSeite(aktuell) { return nil }
                huelle = aktuell.superview
            }
            return nil
        }

        /// Whether `view` is a whole page: what a navigation, tab or split container shows, a sheet or the root.
        private static func istSeite(_ view: UIView) -> Bool {
            guard let controller = view.next as? UIViewController else { return false }
            guard let eltern = controller.parent else { return true }
            return eltern is UINavigationController || eltern is UITabBarController || eltern is UISplitViewController
        }
    }
}
#endif

extension View {
    /// Hands the list's position to the collapse state and to the row-order hold. `abseits` is true while the list
    /// stands below its top; the rows fold away with the direction of the scroll.
    @ViewBuilder func listenLage(_ zustand: LeistenEinklappen, abseits: Binding<Bool>) -> some View {
        #if os(iOS)
        background(ListenBeobachter { offset, oben, gefuehrt in
            // Only the reader's finger gives a direction. A jump the system animates aims at the top the list has
            // right now; rows that unfold in mid-flight move that top, so they come back when the list has arrived.
            if oben || gefuehrt { zustand.aktualisiere(ScrollLage(offset: offset, oben: oben)) }
            // Away from the top means below the list's own inset, not below the navigation bar.
            abseits.wrappedValue = !oben
        })
        #else
        self
        #endif
    }

    /// Hands a scroll view's position to the collapse state and the row-order hold (macOS; the iPhone observes its
    /// list directly).
    func leistenLage(_ raum: String, _ zustand: LeistenEinklappen, abseits: Binding<Bool>) -> some View {
        coordinateSpace(name: raum)
            .onPreferenceChange(LeistenLage.self) { minY in
                guard let minY else { return }
                zustand.aktualisiere(ScrollLage(offset: -minY, oben: minY >= -1))
                abseits.wrappedValue = minY < -24
            }
    }
}

/// The empty result of a restricted list. It always names the active restriction and offers the one tap back to
/// every chat, so a read chat dropping out of "Ungelesen" can never leave the user without a way out.
struct FilterLeerzustand: View {
    let inbox: InboxModel

    /// The active restrictions in the user's words, e.g. "Ungelesen · WhatsApp".
    private var einschraenkung: String {
        var teile: [String] = []
        if !inbox.filter.filters.isEmpty {
            teile.append(inbox.preferences.filterOrder.sortiert(Array(inbox.filter.filters)).map(\.rawValue).joined(separator: " · "))
        }
        let labels = inbox.gewaehlteLabelNamen
        if !labels.isEmpty { teile.append("Label " + labels.joined(separator: " oder ")) }
        if !inbox.search.trimmingCharacters(in: .whitespaces).isEmpty { teile.append("Suche „\(inbox.search)“") }
        if let profil = inbox.preferences.activeProfile { teile.append(profil.name) }
        if !inbox.networkFilter.isEmpty {
            teile.append(inbox.networkFilter.map(\.displayName).sorted().joined(separator: " · "))
        }
        if inbox.imOnly { teile.append("Nachrichten") }
        return teile.joined(separator: " · ")
    }

    private var eingeschraenkt: Bool {
        !inbox.filter.nurBekannteLabels(inbox.preferences.labels).isEmpty
            || !inbox.search.trimmingCharacters(in: .whitespaces).isEmpty
            || inbox.preferences.activeProfile != nil || !inbox.networkFilter.isEmpty || inbox.imOnly
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(eingeschraenkt ? "Keine Treffer für \(einschraenkung)." : "Keine Treffer.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if eingeschraenkt {
                Button("Alle Chats zeigen") { inbox.clearListFilters() }
                    .buttonStyle(FilterChipStil(groesse: 13, aktiv: true))
                    .accessibilityIdentifier("inbox.alleChats")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Dienste

/// The service row above the filters: logos only, evenly spaced, several at once, 44 pt per tap target.
/// Mac: a click selects one service as before, ⌘-click adds or removes one. iPhone: a tap toggles the service.
/// An empty set means every service; the leading "Alle Dienste" control makes that state visible and resets it.
/// Service folders from the rail appear here too: the folder chip opens its services in place.
struct DienstLeiste: View {
    let inbox: InboxModel

    /// One shared instance for the whole app (see `InboxModel.railLayout`). The model creates the service folders;
    /// this row only shows them.
    private var layout: RailLayout { inbox.railLayout }

    private var form: GlitchForm { GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv, rundung: 9) }

    /// The visible entries in the stored order, with folders around their members.
    private var rows: [RailRow] {
        let entries = inbox.filterableServiceEntries
        let byID = Dictionary(uniqueKeysWithValues: entries.map { (slotID($0), $0) })
        // A rail the user arranged keeps its own order; one the app wrote itself shows the default order of the
        // Singlebox list. The row only reads that decision, so a late service cannot be frozen into a partial order.
        let rank = layout.istUnberuehrt(basis: entries.map(slotID))
            ? [String: Int]()
            : Dictionary(uniqueKeysWithValues: layout.orderIDs.enumerated().map { ($0.element, $0.offset) })
        let members = Set(layout.folders.flatMap(\.slotIDs))
        var rows: [(row: RailRow, rank: Int, base: Int)] = []
        for (base, entry) in entries.enumerated() where !members.contains(slotID(entry)) {
            let stelle = rank[slotID(entry)] ?? RailStandardordnung.rang(fuer: entry.network.serviceID) ?? (1000 + base)
            rows.append((.slot(entry), stelle, base))
        }
        let basis = entries.map(slotID)
        for folder in layout.folders {
            let enthaltene = folder.slotIDs.compactMap { byID[$0] }
            guard !enthaltene.isEmpty else { continue }
            let base = enthaltene.count
            // A folder takes the best place of its members, so the group moves as one in the default order as well.
            let standard = enthaltene.compactMap { RailStandardordnung.rang(fuer: $0.network.serviceID) }.min()
            let marke = enthaltene.compactMap { rank[slotID($0)] ?? RailStandardordnung.rang(fuer: $0.network.serviceID) }.min()
            let marker = layout.ordnerRang(folder, gespeichert: rank[RailFolder.orderID(for: folder.id)] ?? marke,
                                           standard: standard, basis: basis) ?? marke ?? (1000 + base)
            rows.append((.folder(folder, enthaltene), marker, base))
        }
        return rows.sorted { ($0.rank, $0.base) < ($1.rank, $1.base) }.map(\.row)
    }

    private func slotID(_ entry: ServiceLoginRef) -> String {
        entry.loginID.map { RailSlot.login(entry.network, $0).id } ?? RailSlot.service(entry.network).id
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    alleDienste
                    Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        switch row {
                        case .slot(let entry):
                            dienst(entry).id(slotID(entry))
                        case .folder(let folder, let enthaltene):
                            ordnerChip(folder, enthaltene: enthaltene, proxy: proxy)
                                .id(ordnerZeilenID(folder.id))
                            if !layout.isCollapsed(folder.id) {
                                ordnerGruppe(enthaltene, ordnerName: folder.name)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 48)
            }
            .scrollIndicators(.never)
            // A hint that more services stand to the right; the row itself scrolls and follows the selection.
            .overlay(alignment: .trailing) {
                LinearGradient(colors: [Theme.bgBase.opacity(0), Theme.bgBase], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 22)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Dienste")
            // A chosen account may stand past the visible row; the row follows the choice, so the selected chip
            // (and its name) is where the user looks.
            .onAppear {
                folgeAuswahl(proxy, animated: false)
            }
            .onChange(of: inbox.networkFilter) { _, _ in folgeAuswahl(proxy) }
            .onChange(of: inbox.loginFilter) { _, _ in folgeAuswahl(proxy) }
        }
    }

    private enum RailRow { case slot(ServiceLoginRef), folder(RailFolder, [ServiceLoginRef]) }

    /// One folder in the service row: its name and how many services it holds, opening them inline.
    private func ordnerChip(_ folder: RailFolder, enthaltene: [ServiceLoginRef], proxy: ScrollViewProxy) -> some View {
        let zu = layout.isCollapsed(folder.id)
        return Button {
            layout.toggleCollapsed(folder.id)
            // Opening puts the chip at the leading edge, so the group grows into the visible row. Collapsing never jumps.
            // A folder of one service also shows that service, as in the rail (#72).
            if zu {
                inbox.oeffneOrdner(folder.slotIDs)
                scrolleZuOrdner(folder.id, proxy: proxy)
            }
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    form.fill(Theme.bgElevated)
                    form.stroke(Theme.line)
                    Text("\(enthaltene.count)")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(width: 26, height: 26)
                Text(folder.name)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Image(systemName: zu ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 5)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(folder.name): Ordner \(zu ? "aufklappen" : "zuklappen")")
        .accessibilityLabel("Ordner \(folder.name), \(enthaltene.count) Dienste")
        .accessibilityIdentifier("service.folder.\(folder.id.uuidString)")
    }

    private func ordnerZeilenID(_ id: UUID) -> String { "dienst.ordner.\(id.uuidString)" }

    /// A group wider than the screen still starts at the chip; the rest stays reachable by scrolling.
    private func scrolleZuOrdner(_ id: UUID, proxy: ScrollViewProxy) {
        let ziel = ordnerZeilenID(id)
        // The group only exists after the state change, so scroll on the next run-loop turn.
        DispatchQueue.main.async {
            if RuhigeDarstellung.shared.istAktiv || bewegungReduziert {
                proxy.scrollTo(ziel, anchor: .leading)
            } else {
                withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(ziel, anchor: .leading) }
            }
        }
    }

    private var bewegungReduziert: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// The open folder's services as one group: a common plate, a bracket at each end and smaller pictures.
    /// Every picture keeps a 44 pt hit area, so the smaller tile costs no reach.
    private func ordnerGruppe(_ enthaltene: [ServiceLoginRef], ordnerName: String) -> some View {
        HStack(spacing: 0) {
            ForEach(enthaltene, id: \.self) { entry in
                ordnerKind(entry, ordnerName: ordnerName).id(slotID(entry))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: RailOrdnerMasse.trefferIPhone)
        // A tinted plate in one closed frame instead of another chip surface: the group must read in light and dark,
        // and no line may look like a connection between two services.
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.selection))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.cyan.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Im Ordner")
    }

    private func ordnerKind(_ entry: ServiceLoginRef, ordnerName: String) -> some View {
        let an = inbox.isServiceFiltered(entry)
        let login = entry.loginID.flatMap { inbox.login(for: entry.network, loginID: $0) }
        let severalLogins = inbox.sichtbareLogins(for: entry.network).count > 1
        let label = login.map { "\(entry.network.displayName) \($0.shortName)" }
            ?? (severalLogins ? "\(entry.network.displayName) (alle Anmeldungen)" : entry.network.displayName)
        #if os(iOS)
        let unread = inbox.unread(for: entry)
        #endif
        return Button {
            #if os(macOS)
            inbox.filterService(entry, extending: NSEvent.modifierFlags.contains(.command))
            #else
            inbox.filterService(entry, extending: true)
            #endif
        } label: {
            VStack(spacing: 1) {
                ZStack {
                    ServiceTile(service: ServiceCatalog.service(id: entry.network.serviceID), size: RailOrdnerMasse.kachelIPhone)
                    if an {
                        Circle().fill(Theme.cyan)
                            .frame(width: 11, height: 11)
                            .overlay {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 6, weight: .black))
                                    .foregroundStyle(Theme.onAccent)
                            }
                            .offset(x: RailOrdnerMasse.kachelIPhone / 2 - 2, y: RailOrdnerMasse.kachelIPhone / 2 - 5.5)
                    }
                    #if os(iOS)
                    if unread > 0 {
                        UnreadBadge(count: unread, groesse: 15)
                            // Inside the 44 pt cell: the row clips 2 pt above the tile.
                            .offset(x: RailOrdnerMasse.kachelIPhone / 2 - 2, y: -RailOrdnerMasse.kachelIPhone / 2 + 5)
                    }
                    #endif
                }
                // Two logins of the same service stay apart, as they do outside the folder.
                if let login {
                    Text(login.shortName)
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .foregroundStyle(an ? Theme.cyan : Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else if severalLogins {
                    Text("alle Konten")
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: RailOrdnerMasse.trefferIPhone, height: RailOrdnerMasse.trefferIPhone)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help("\(label), im Ordner \(ordnerName): Klick wählt nur diese Anmeldung, ⌘-Klick erweitert die Auswahl")
        #else
        .help("\(label), im Ordner \(ordnerName): Tippen schaltet diese Anmeldung an oder aus")
        #endif
        .accessibilityLabel("\(label), im Ordner \(ordnerName)")
        #if os(iOS)
        .accessibilityValue("\(an ? "an" : "aus"), \(unread) ungelesen")
        #else
        .accessibilityValue(an ? "an" : "aus")
        #endif
        .accessibilityAddTraits(an ? .isSelected : [])
        .accessibilityIdentifier(entry.loginID.map { "service.\(entry.network.rawValue).\($0)" } ?? "service.\(entry.network.rawValue)")
    }

    private func folgeAuswahl(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let entry = inbox.filterableServiceEntries.first(where: { inbox.isServiceFiltered($0) }) else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(entry, anchor: .center) }
        } else {
            proxy.scrollTo(entry, anchor: .center)
        }
    }

    private var alleDienste: some View {
        let an = inbox.networkFilter.isEmpty
        return Button {
            inbox.networkFilter = []
            inbox.loginFilter = []
        } label: {
            ZStack {
                form.fill(an ? Theme.cyan : Theme.bgElevated)
                form.stroke(an ? Theme.cyan : Theme.line)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(an ? Theme.onAccent : Theme.textSecondary)
            }
            .frame(width: 30, height: 30)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help("Alle Dienste: Klick zeigt wieder jeden Dienst")
        #else
        .help("Alle Dienste: Tippen zeigt wieder jeden Dienst")
        #endif
        .accessibilityLabel("Alle Dienste")
        .accessibilityValue(an ? "an" : "aus")
        .accessibilityAddTraits(an ? .isSelected : [])
        .accessibilityIdentifier("service.alle")
    }

    private func dienst(_ entry: ServiceLoginRef) -> some View {
        let an = inbox.isServiceFiltered(entry)
        let konto = inbox.accountLabel(for: entry)
        let severalLogins = inbox.sichtbareLogins(for: entry.network).count > 1
        let label = konto.map { "\(entry.network.displayName) \($0)" }
            ?? (severalLogins ? "\(entry.network.displayName) (alle Anmeldungen)" : entry.network.displayName)
        #if os(iOS)
        // The iPhone's service and login badges: the same rule as the rail and the app icon.
        let unread = inbox.unread(for: entry)
        #endif
        return Button {
            #if os(macOS)
            inbox.filterService(entry, extending: NSEvent.modifierFlags.contains(.command))
            #else
            inbox.filterService(entry, extending: true)
            #endif
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    form.fill(an ? Theme.cyan.opacity(0.16) : Theme.bgElevated)
                    form.stroke(an ? Theme.cyan : Theme.line, lineWidth: an ? 2 : 1)
                    ServiceTile(service: ServiceCatalog.service(id: entry.network.serviceID), size: 22)
                    if an {
                        Circle().fill(Theme.cyan)
                            .frame(width: 11, height: 11)
                            .overlay {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 6, weight: .black))
                                    .foregroundStyle(Theme.onAccent)
                            }
                            .offset(x: 11, y: 11)
                    }
                    if inbox.isSilenced(entry.network) || inbox.isEverythingSilenced() {
                        StummZeichen().offset(x: -11, y: 11)
                    }
                }
                .frame(width: 32, height: 32)
                // The account's own name, and only while two accounts of this service need telling apart.
                if let konto {
                    Text(konto)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(an ? Theme.cyan : Theme.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: 96, alignment: .leading)
                } else if severalLogins {
                    Text("alle Konten")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                }
                #if os(iOS)
                if unread > 0 {
                    UnreadBadge(count: unread)
                        .opacity(inbox.isEverythingSilenced() || inbox.isSilenced(entry.network) ? 0.45 : 1)
                }
                #endif
            }
            .padding(.horizontal, 4)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help("\(label): Klick wählt nur diese Anmeldung, ⌘-Klick erweitert die Auswahl")
        #else
        .help("\(label): Tippen schaltet diese Anmeldung an oder aus")
        #endif
        .accessibilityLabel(label)
        #if os(iOS)
        .accessibilityValue("\(an ? "an" : "aus"), \(unread) ungelesen")
        #else
        .accessibilityValue(an ? "an" : "aus")
        #endif
        .accessibilityAddTraits(an ? .isSelected : [])
        .accessibilityIdentifier(entry.loginID.map { "service.\(entry.network.rawValue).\($0)" } ?? "service.\(entry.network.rawValue)")
        .contextMenu { stummMenue(inbox: inbox, dienst: entry.network) }
    }
}

// MARK: - Filter

/// One chip style for both platforms; `groesse` keeps the Mac's smaller row and the iPhone's touch row.
/// `id` lets the filter row tear as individual chips during a rift.
struct FilterChipStil: ButtonStyle {
    var groesse: CGFloat = 12
    let aktiv: Bool
    var id: String? = nil

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if let id {
            inhalt(configuration).glitchBlock(id: "filter.\(id)", anteil: 0.3)
        } else {
            inhalt(configuration)
        }
    }

    private func inhalt(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: groesse, weight: aktiv ? .semibold : .regular))
            .foregroundStyle(aktiv ? Theme.onAccent : Theme.textSecondary)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, groesse + 2)
            .padding(.vertical, groesse > 12 ? 7 : 5)
            .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(aktiv ? Theme.cyan : .clear))
            .overlay(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(aktiv ? .clear : Theme.line))
            .contentShape(Rectangle())
    }
}

/// The filter chips in the order the user dragged them into, identical on Mac and iPhone. The row scrolls to the
/// active choice; the "Nachrichten" tile shows only the three chips its database can answer.
struct FilterChipLeiste: View {
    let inbox: InboxModel
    var groesse: CGFloat = 12
    /// The Mac shows the "Nachrichten" lift chip while the iMessage tile is active.
    var zeigtNachrichten = false
    @State private var zug = FilterZug()

    private var sichtbar: [InboxFilter] {
        inbox.preferences.filterOrder.sortiert(inbox.imOnly ? InboxFilterOrder.nachrichtenFilter : InboxFilter.allCases)
    }

    /// What the chips denote while the "Nachrichten" tile is active: only its three filters count.
    private var auswahl: InboxFilterSelection {
        // A chosen label deleted meanwhile (also on the other device) chooses nothing: "Alle" lights up again.
        inbox.imOnly ? InboxFilterSelection(inbox.filter.filters.intersection(InboxFilterOrder.nachrichtenFilter))
            : inbox.filter.nurBekannteLabels(inbox.preferences.labels)
    }

    private var ziel: InboxFilter { inbox.preferences.filterOrder.ersteWahl(auswahl) }

    /// The first chosen label chip, which sits behind the divider and would stay out of sight otherwise.
    private var labelZiel: String? {
        inbox.preferences.labels.labels.first { auswahl.containsLabel($0.id) }.map { "label.\($0.id)" }
    }

    /// Where a change scrolls to: the first chosen label while only labels are chosen, otherwise the first chip.
    private var zielID: String { auswahl.filters.isEmpty ? labelZiel ?? ziel.rawValue : ziel.rawValue }

    var body: some View {
        ScrollViewReader { leiste in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if zeigtNachrichten, inbox.imOnly {
                        Button { inbox.imOnly = false } label: {
                            HStack(spacing: 4) {
                                Text("Nachrichten")
                                Image(systemName: "xmark.circle.fill")
                            }
                        }
                        .buttonStyle(FilterChipStil(groesse: groesse, aktiv: true, id: "inbox.clearIM"))
                        .help("Nachrichten-Filter aufheben")
                        .accessibilityIdentifier("inbox.clearIM")
                    }
                    ForEach(sichtbar, id: \.self) { filter in
                        Button {
                            inbox.filter.choose(filter)
                        } label: {
                            HStack(spacing: 4) {
                                Text(filter.rawValue)
                                if filter == .mentions, inbox.mentionCount > 0 {
                                    Text("\(inbox.mentionCount)")
                                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                }
                            }
                        }
                        .buttonStyle(FilterChipStil(groesse: groesse, aktiv: auswahl.contains(filter), id: filter.rawValue))
                            .help(filter == .all ? "Alle Filter aufheben" : "Mit den anderen Filtern kombinieren")
                            .accessibilityIdentifier("filter.\(filter.rawValue)")
                            .accessibilityAddTraits(auswahl.contains(filter) ? .isSelected : [])
                            .accessibilityValue(filter.positionstext(in: inbox.preferences.filterOrder, innerhalb: sichtbar) ?? "")
                            .filterChipZug(filter, in: sichtbar, inbox: inbox, zug: zug)
                            .id(filter.rawValue)
                    }
                    // The kinds "Direkt" and "Gruppen" do not cover, in the same row: Slack's "Kanäle" (#72).
                    if let dienst = inbox.kindSwitchEntry?.network ?? inbox.networkFilter.first {
                        ForEach(inbox.zusatzRaumarten, id: \.self) { kind in
                            let an = inbox.kindFilter.contains(kind)
                            Button { inbox.toggleRoomKind(kind) } label: { Text(kind.label(dienst)) }
                                .buttonStyle(FilterChipStil(groesse: groesse, aktiv: an, id: "kind.\(kind.rawValue)"))
                                .help("\(kind.label(dienst)): zeigt nur diese Art, ein zweiter Klick alle")
                                .accessibilityValue(an ? "an" : "aus")
                                .accessibilityAddTraits(an ? .isSelected : [])
                                .accessibilityIdentifier("kind.\(kind.rawValue)")
                        }
                    }
                    // The account's labels behind a divider: OR among themselves, AND with the chips before them.
                    // Apple's chats carry no labels, so the "Nachrichten" tile shows none.
                    if !inbox.imOnly, !inbox.preferences.labels.istLeer {
                        Rectangle().fill(Theme.line).frame(width: 1, height: groesse + 8).padding(.horizontal, 2)
                            .accessibilityHidden(true)
                        ForEach(inbox.preferences.labels.labels) { label in
                            let aktiv = inbox.filter.containsLabel(label.id)
                            Button { inbox.filter.chooseLabel(label.id) } label: {
                                HStack(spacing: 5) {
                                    LabelQuadrat(farbe: label.farbe, kante: groesse - 4)
                                    Text(label.name)
                                }
                            }
                            .buttonStyle(FilterChipStil(groesse: groesse, aktiv: aktiv, id: "label.\(label.id)"))
                            .help("Chats mit diesem Label; mehrere Labels zeigen Chats mit einem davon")
                            .accessibilityLabel("Label \(label.name)")
                            .accessibilityIdentifier("filter.label.\(label.name)")
                            .accessibilityAddTraits(aktiv ? .isSelected : [])
                            .id("label.\(label.id)")
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.never)
            .onAppear { leiste.scrollTo(zielID, anchor: .center) }
            .onChange(of: auswahl.key) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { leiste.scrollTo(zielID, anchor: .center) }
            }
        }
    }
}
