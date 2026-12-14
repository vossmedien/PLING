import AppKit
import MNCore
import MNMatrix
import MNWeb
import SwiftUI

/// A rail row: the tile plus its caption line. One height for every row keeps drag arithmetic on one pitch.
struct AccountRail: View {
    @Environment(AppModel.self) private var model
    /// The stored order, folders and folded state. One instance for the whole app: the iPhone service row and the
    /// Mac rail read and write the same document, so a second writer cannot create a second service folder.
    private var layout: RailLayout { model.inbox.railLayout }

    /// One shared document for the whole app. The rail never keeps a second copy of order or folders, so a change
    /// made here, by the model or by the iPhone row cannot diverge into a duplicate service.
    private var orderIDs: [String] { layout.orderIDs }
    private var folders: [RailFolder] { layout.folders }
    private var collapsedFolderIDs: Set<UUID> { layout.collapsed }
    /// A service that is one confirmation away from being removed.
    @State private var entfernen: RailEntfernen?
    /// The explicit deletion of a tile's native chats. It has its own entry and confirmation: the side dialog above
    /// already holds the most buttons a macOS dialog shows (a fourth one was dropped together with "Abbrechen").
    @State private var loeschen: RailEntfernen?
    /// The logo opens the Plingy game as a sheet.
    @State private var zeigtPlingy = false

    /// Drag state: a reeled tile follows the pointer while its row holds the place.
    @State private var dragSource: RailDragSource?
    @State private var dragMode: RailDragMode = .reorder
    @State private var dragOriginY: CGFloat = 0
    @State private var dragTranslation: CGSize = .zero
    @State private var dropTarget: RailRow?
    @State private var dropKante: RailDropKante?
    /// The middle third only folds after a short hold; until then the same spot still reorders.
    @State private var ordnerBereit = false
    @State private var verweilAufgabe: Task<Void, Never>?
    /// The last shown drop: the release performs exactly this. Only without a shown drop does the release point
    /// decide (leaving a folder, the rail's start or end, a cancel beside the rail).
    @State private var ablage: RailAblage.Ziel?
    /// A closed folder held under the pointer springs open; a folder opened this way closes again at the end of the
    /// drag unless it took the drop.
    @State private var aufklappAufgabe: Task<Void, Never>?
    @State private var gefedert: Set<UUID> = []
    @State private var abbruchBeobachter: Any?
    /// Stays true after Escape until the running gesture ends, so further pointer moves cannot restart the drag.
    @State private var dragAbgebrochen = false
    @State private var isSettling = false
    @GestureState private var dragLaeuft = false

    @State private var hoveredProfileID: String?
    @State private var renameFolderID: UUID?
    @State private var renameText = ""
    @State private var isRenamePresented = false
    /// The login whose name is being changed: network and login ID.
    @State private var renameLogin: ServiceLoginRef?
    @State private var loginRenameText = ""
    @State private var isLoginRenamePresented = false

    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }
    /// No spring in calm mode: tiles jump straight to their place.
    private var reorderAnimation: Animation? { ruhig ? nil : .spring(response: 0.32, dampingFraction: 0.82) }
    /// Design offsets of the tile column; the inbox tile takes the first one.
    private static let spalte: [CGFloat] = [0, 4, -3, 6, 0, -4, 2]
    private func versatz(zeile: Int) -> CGFloat { Self.spalte[zeile % Self.spalte.count] }
    /// Contained tile plus 10 pt margin each side; the rail stays 8 pt wider on each side.
    private static let schalenBreite = RailOrdnerMasse.kachelMac + 20
    /// Anchor at the very top of the rail's scroll content.
    private static let obenID = "rail.oben"

    var body: some View {
        #if DEBUG
        let _ = RailLaborZaehler.koerper += 1
        #endif
        // One order per pass: every row's menu asks where it stands, and rebuilding the order per row and question
        // (each time from the full tile list) hung build 1086 at start.
        let eintraege = orderedEntries()
        let rows = railRows(eintraege)
        // What every row is in the raster: the rows inside an open folder are lower than a service's (`RailRaster`).
        let arten = rows.map(ablageArt)
        let raster = RailAblage.raster(arten)
        VStack(spacing: 10) {
            PlingyLogoKnopf(breite: 56, pling: PlingSignal.shared.zaehler) { zeigtPlingy = true }
                // The hidden title bar already keeps the content below the traffic lights (≈37 pt safe area in the
                // lab shot), and the mark's own raster is empty above the envelope; a small gap is enough to keep it
                // clear of them (#43: it sat 10 pt lower).
                .padding(.top, 4)
                .padding(.bottom, 4)
                .sheet(isPresented: $zeigtPlingy) { plingyBlatt }

            RailButton(isSelected: model.selection == .inbox && model.inbox.networkFilter.isEmpty && !model.inbox.imOnly,
                       unread: model.inbox.totalUnread, statusPunkt: model.inbox.statusUnseenTotal > 0,
                       label: "Posteingang", blockID: "posteingang", leereZeileHalten: true) {
                model.inbox.networkFilter = []
                model.inbox.imOnly = false
                model.select(.inbox)
            } content: {
                let aktiv = model.selection == .inbox && model.inbox.networkFilter.isEmpty && !model.inbox.imOnly
                GlitchForm.kachel()
                    .fill(aktiv ? Theme.cyan : Theme.bgElevated)
                    .overlay(GlitchForm.kachel().stroke(aktiv ? Theme.cyan : Theme.line))
                    .overlay {
                        Image(systemName: "tray.fill").font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(aktiv ? Theme.onAccent : Theme.cyan)
                    }
                    .frame(width: Theme.tileSize, height: Theme.tileSize)
            }

            ScrollViewReader { leiste in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.obenID)
                        // The rows start one gap below the scroll anchor, as before. The gesture, the floating tile
                        // and the drop arithmetic share the rows' own frame: with the anchor inside it, every pointer
                        // sat 10 pt above the tile it showed and the visible middle of a tile was its lower third.
                        VStack(spacing: RailAblage.abstand) {
                            ForEach(Array(rows.enumerated()), id: \.element.key) { zeile, row in
                                rowView(row, zeile: zeile + 1, art: raster[zeile], eintraege: eintraege)
                            }
                        }
                        // The folder frames share the rows' frame as well: behind the outer stack they sat 10 pt
                        // above their rows, over the caption before the folder and short of its last caption (#43).
                        .background(alignment: .top) { ordnerSchalen(rows, raster: raster) }
                        .onChange(of: arten, initial: true) { _, neu in RailAblage.laborZeilen = neu }
                        .overlay(alignment: .top) { floatingTile }
                        .contentShape(Rectangle())
                        .simultaneousGesture(railDragGesture())
                        .onChange(of: dragLaeuft) { _, laeuft in
                            // A cancelled gesture never reaches onEnded (sheet, app switch); no tile may stay floating.
                            if !laeuft, !isSettling {
                                if dragSource != nil { finishDrag() }
                                dragAbgebrochen = false
                            }
                        }
                        .padding(.top, RailAblage.abstand)
                    }
                    .padding(.top, 8).padding(.bottom, 4)
                }
                // A folder created while the app runs is inserted above the visible rows. Keep the rail at its top,
                // so the new service folder is where the user looks instead of one row off-screen.
                .onChange(of: folders.count) { alt, neu in
                    if neu > alt { leiste.scrollTo(Self.obenID, anchor: .top) }
                }
            }

            Spacer(minLength: 0)

            profileDots
                .padding(.bottom, 6)

            // The foot's tile mass runs behind these controls, so each of them has a solid plate.
            Button { model.showingConnectService = true } label: {
                GlitchForm.kachel()
                    .fill(Theme.bgElevated)
                    .overlay(GlitchForm.kachel().stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                    .frame(width: Theme.tileSize, height: Theme.tileSize)
                    .overlay(Image(systemName: "plus").font(.system(size: 18)).foregroundStyle(Theme.textSecondary))
            }
            .buttonStyle(GlitchDruckStil())
            .help("Dienst verbinden")
            .accessibilityLabel("Dienst verbinden")
            .accessibilityIdentifier("rail.connectService")

            SettingsLink {
                Image(systemName: "gearshape").font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 30)
                    .background(GlitchForm(stufe: 3, ruhig: ruhig, rundung: 8).fill(Theme.bgElevated))
            }
            .buttonStyle(GlitchDruckStil())
            .help("Einstellungen")
            .padding(.bottom, 10)
        }
        .frame(width: Theme.railWidth)
        .frame(maxHeight: .infinity)
        .background(alignment: .bottomLeading) { hintergrund }
        .onAppear(perform: loadStoredData)
        // A new bridge login is turned into its service entry by the model (`ensureServiceFolders`), which writes
        // the same document this rail reads. No second writer exists here.
        .onChange(of: entryIDs) { _, _ in abgleich() }
        // A login's chosen name or an account's name changes the label an automatic folder derives; the names are
        // the view's, so the view has to refresh them.
        .onChange(of: model.inbox.bridgeLogins) { _, _ in abgleich() }
        // The one-time cleanup of an older rail waits for the first room list and for each bridge's answer.
        .onChange(of: model.inbox.ersteRaumlisteDa) { _, _ in
            loadStoredData()
            abgleich()
        }
        .onChange(of: model.inbox.ersterAntwortpassDa) { _, _ in loadStoredData() }
        .onChange(of: model.inbox.beantworteteBridges) { _, _ in abgleich() }
        .onChange(of: model.accounts.map(\.displayName)) { _, _ in abgleich() }
        // Esc cancels a running drag without touching the stored rail.
        .onChange(of: dragSource != nil) { _, laeuft in
            if laeuft, abbruchBeobachter == nil {
                abbruchBeobachter = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ereignis in
                    guard ereignis.keyCode == 53 else { return ereignis }
                    // A settle after a successful drop has already ended the drag; Escape there must not arm the
                    // abort for the next gesture.
                    if !isSettling {
                        Task { @MainActor in finishDrag(abgebrochen: true) }
                    }
                    return nil
                }
            } else if !laeuft, let beobachter = abbruchBeobachter {
                NSEvent.removeMonitor(beobachter)
                abbruchBeobachter = nil
            }
        }
        .onDisappear {
            if let beobachter = abbruchBeobachter { NSEvent.removeMonitor(beobachter) }
            abbruchBeobachter = nil
            verweilAufgabe?.cancel()
            aufklappAufgabe?.cancel()
        }
        .alert("Ordner umbenennen", isPresented: $isRenamePresented) {
            TextField("Name", text: $renameText)
            Button("Umbenennen") { commitRename() }
            Button("Abbrechen", role: .cancel) { renameFolderID = nil }
        } message: {
            Text("Name für den Dienst-Ordner")
        }
        .alert("Konto umbenennen", isPresented: $isLoginRenamePresented) {
            TextField("Name", text: $loginRenameText)
            Button("Umbenennen") { commitLoginRename() }
            Button("Abbrechen", role: .cancel) { renameLogin = nil }
        } message: {
            Text("Name für dieses Konto; der Name des Dienstes bleibt daneben sichtbar.")
        }
        .confirmationDialog(entfernenTitel, isPresented: entfernenBinding, titleVisibility: .visible) {
            if let entfernen {
                ForEach(DienstEntfernenRegel.seiten(hatNativ: entfernen.hatNativ, hatWeb: entfernen.hatWeb),
                        id: \.rawValue) { seite in
                    Button(entfernenKnopf(seite), role: .destructive) { entferne(seite) }
                }
            }
            Button("Abbrechen", role: .cancel) { self.entfernen = nil }
        } message: {
            Text(entfernen?.hinweis ?? "")
        }
        .confirmationDialog(loeschenTitel, isPresented: loeschenBinding, titleVisibility: .visible) {
            Button("Native Chats entfernen und Daten löschen", role: .destructive) { loescheNativ() }
            Button("Abbrechen", role: .cancel) { loeschen = nil }
        } message: {
            Text(loeschen?.loeschHinweis ?? "")
        }
    }

    /// The game as a sheet; its own view keeps the builder small enough for the type checker.
    private var plingyBlatt: some View {
        PlingySpielView(onBestwert: { model.inbox.plingyBestwertMelden() })
            .frame(width: 420, height: 720)
    }

    private var entfernenTitel: String {
        guard let entfernen else { return "Dienst entfernen?" }
        return "„\(entfernen.name)“ entfernen – welche Seite?"
    }

    private var loeschenTitel: String {
        "„\(loeschen?.name ?? "Dienst")“ – native Chats entfernen und Daten löschen?"
    }

    private var loeschenBinding: Binding<Bool> {
        Binding(get: { loeschen != nil }, set: { if !$0 { loeschen = nil } })
    }

    /// Leaves the native side's chats and drops this device's data for them. A web side of the tile stays.
    private func loescheNativ() {
        guard case .dienst(let kachel, let network, _, let nativEntfernbar) = loeschen else { return }
        loeschen = nil
        model.fuehreAus(DienstEntfernenPlan.bauen(.nativ, kachel: kachel, nativEntfernbar: nativEntfernbar,
                                                  datenLoeschen: true),
                        network: network)
    }

    private var entfernenBinding: Binding<Bool> {
        Binding(get: { entfernen != nil }, set: { if !$0 { entfernen = nil } })
    }

    /// The button label states exactly what it removes, so no choice can be mistaken for another.
    private func entfernenKnopf(_ seite: DienstEntfernenSeite) -> String {
        switch seite {
        case .web: "Nur Web-Daten entfernen"
        case .nativ: "Nur native Anmeldung abmelden"
        case .beides: "Beides entfernen"
        }
    }

    /// Each choice removes exactly what its label names. The native logout leaves the web login alone and the web
    /// removal leaves the bridge login alone; both need a new connection only for the side they end.
    private func entferne(_ seite: DienstEntfernenSeite) {
        guard let eintrag = entfernen else { return }
        entfernen = nil
        guard case .dienst(let kachel, let network, _, let nativEntfernbar) = eintrag else { return }
        model.fuehreAus(DienstEntfernenPlan.bauen(seite, kachel: kachel, nativEntfernbar: nativEntfernbar),
                        network: network)
    }

    /// The tile mass reaches past the rail into the list. Web pages get the full width back.
    private var hintergrund: some View {
        let imWeb = if case .account = model.selection { true } else { false }
        return ZStack(alignment: .bottomLeading) {
            Theme.bgRail.frame(width: Theme.railWidth)
            GlitchScanlines().frame(width: Theme.railWidth)
            GlitchKachelebene(.leiste)
        }
        .frame(width: imWeb ? Theme.railWidth : GlitchMasse.leiste.groesse.width, alignment: .bottomLeading)
        .clipped()
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
    }

    // MARK: - Rows

    /// Top-level tiles plus the children of expanded folders.
    private func railRows() -> [RailRow] { railRows(orderedEntries()) }

    private func railRows(_ eintraege: [RailEntry]) -> [RailRow] {
        var rows: [RailRow] = []
        let sichtbar = Set(orderedSlots())
        for entry in eintraege {
            switch entry {
            case .slot(let slot):
                rows.append(.slot(slot))
            case .folder(let id):
                guard let folder = folder(id) else { continue }
                rows.append(.folder(id))
                guard !collapsedFolderIDs.contains(id), dragSource != .folder(id) else { continue }
                for slotID in folder.slotIDs {
                    if let slot = RailSlot(id: slotID), sichtbar.contains(slot) {
                        rows.append(.child(folderID: id, slot: slot))
                    }
                }
            }
        }
        return rows
    }

    @ViewBuilder
    private func rowView(_ row: RailRow, zeile: Int, art: RailRaster.Zeile, eintraege: [RailEntry]) -> some View {
        if isPlaceholder(row) {
            // Reserve the dragged row while its tile floats above the list.
            Color.clear
                .frame(width: Theme.railWidth, height: RailRaster.hoehe(art))
                .accessibilityHidden(true)
        } else {
            Group {
                switch row {
                case .slot(let slot):
                    slotTile(slot, versatz: versatz(zeile: zeile))
                        .contextMenu { slotMenu(slot, eintraege: eintraege) }
                case .child(let folderID, let slot):
                    // The tray carries the hierarchy; VoiceOver names the folder through the tile's own label.
                    slotTile(slot, imOrdner: true, ordnerName: folder(folderID)?.name)
                        .contextMenu { slotMenu(slot, eintraege: eintraege) }
                case .folder(let id):
                    folderRow(id, versatz: versatz(zeile: zeile))
                        .contextMenu { folderMenu(id, eintraege: eintraege) }
                }
            }
            // The frame's margin above an open folder's head and below its last member is part of the row.
            .padding(.top, RailRaster.randOben(art))
            .padding(.bottom, RailRaster.randUnten(art))
            .contentShape(Rectangle())
            .overlay { dropHighlight(row, art: art) }
            .overlay(alignment: .top) { einfuegelinie(row, art: art, kante: .oben) }
            .overlay(alignment: .bottom) { einfuegelinie(row, art: art, kante: .unten) }
        }
    }

    /// The visible insertion line for the place the release takes (`RailAblage.Ziel`). It stands in the middle of
    /// the gap above or below its row, so the lower edge of one row and the upper edge of the next show one line.
    /// The end of an open folder is the exception: its line stands inside the frame, in the middle of the margin
    /// under the last caption, and so apart from the place after the folder.
    @ViewBuilder
    private func einfuegelinie(_ row: RailRow, art: RailRaster.Zeile, kante: RailDropKante) -> some View {
        if dragMode == .reorder, dropTarget == row, dropKante == kante {
            Rectangle()
                .fill(Theme.cyan)
                .frame(height: 2)
                .padding(.horizontal, 4)
                .offset(y: linienVersatz(art, kante: kante))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// How far the 2 pt line moves from the row's edge so that its middle stands in the middle of the gap.
    private func linienVersatz(_ art: RailRaster.Zeile, kante: RailDropKante) -> CGFloat {
        let halb = RailAblage.abstand / 2
        if kante == .oben { return -(halb + 1) }
        // The end of an open folder: inside the frame, in the middle of the margin under the last caption.
        if case .einfuegen = ablage, RailRaster.randUnten(art) > 0 { return 1 - RailRaster.randUnten(art) / 2 }
        return halb + 1
    }

    @ViewBuilder
    private var floatingTile: some View {
        if let dragSource {
            Group {
                switch dragSource {
                case .slot(let slot):
                    slotTile(slot)
                case .folder(let id):
                    if let folder = folder(id) { folderTile(folder) }
                }
            }
            .offset(x: dragTranslation.width, y: dragOriginY + dragTranslation.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func dropHighlight(_ row: RailRow, art: RailRaster.Zeile) -> some View {
        if dragMode == .merge, dropTarget == row {
            if case .ordnerKopf = art {
                // An open head is its cap and its name: the highlight frames both, inside the folder's frame.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.cyan, lineWidth: 2)
                    .frame(width: Self.schalenBreite - 6,
                           height: RailRaster.feld(art) - RailRaster.randOben(art) + 6)
                    .offset(y: (RailRaster.randOben(art) - RailRaster.randUnten(art)) / 2)
                    .allowsHitTesting(false)
            } else {
                GlitchForm.kachel(Theme.tileSize + 8)
                    .stroke(Theme.cyan, lineWidth: 2)
                    .frame(width: Theme.tileSize + 8, height: Theme.tileSize + 8)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Slots

    @ViewBuilder
    private func slotTile(_ slot: RailSlot, versatz: CGFloat = 0, imOrdner: Bool = false, ordnerName: String? = nil) -> some View {
        let groesse = imOrdner ? RailOrdnerMasse.kachelMac : Theme.tileSize
        switch slot {
        case .service(let network):
            serviceTile(network, versatz: versatz, groesse: groesse, ordnerName: ordnerName)
        case .login(let network, let loginID):
            loginTile(network, loginID: loginID, versatz: versatz, groesse: groesse, ordnerName: ordnerName)
        case .account(let id):
            if let account = model.accounts.first(where: { $0.id == id }) {
                let kachel = kachel(fuer: slot)
                AccountTile(account: account, versatz: versatz, groesse: groesse, ordnerName: ordnerName,
                            unread: kachel.map { model.ungelesen(fuer: $0) }, caption: beschriftung(slot))
            }
        case .messages:
            messagesTile(versatz: versatz, groesse: groesse, ordnerName: ordnerName)
        }
    }

    /// The line under a slot's tile, or nil when the tile is the service itself. The tiles and the raster read it
    /// from here: a row without a caption ends with its tile (`RailRaster.beschriftungszeile`), so tile and raster
    /// must agree on it.
    private func beschriftung(_ slot: RailSlot) -> String? {
        switch slot {
        case .service(let network):
            // Only logins that are a tile count: one the bridge still lists without a chat is none.
            let severalLogins = model.inbox.sichtbareLogins(for: network).filter {
                model.inbox.hatQuelle(ServiceLoginRef(network: network, loginID: $0.loginID))
            }.count > 1
            return severalLogins ? "alle Konten" : nil
        case .login(let network, let loginID):
            let entry = ServiceLoginRef(network: network, loginID: loginID)
            // A login connected in this run shows up at once; until its first chat arrives the tile says so.
            if model.inbox.istFrischVerbunden(entry) && !model.inbox.isLoginConnected(entry) { return "Chats folgen" }
            // The account's own name only while two accounts of the service need telling apart.
            return model.inbox.accountLabel(for: entry)
        case .account(let id):
            guard let account = model.accounts.first(where: { $0.id == id }) else { return nil }
            let kachel = kachel(fuer: slot)
            // A second tile of the service says which one it is: its own name, else that it is the web side.
            let geschwister = model.dienstKacheln.filter { $0.dienstSchluessel == kachel?.dienstSchluessel }
                .compactMap(\.konto)
            return model.dienstKacheln.zeigtKontonamen(kachel)
                ? DienstKacheln.webUnterscheidung(account, neben: geschwister) : nil
        case .messages:
            return nil
        }
    }

    /// A small globe in the tile's corner: this service also has a web account, reachable through the same tile.
    /// It stands out to the left only: above the tile it would narrow the gap to the row before (#43).
    @ViewBuilder
    private func webMark(_ kachel: DienstEintrag?) -> some View {
        if let konto = kachel?.konto, kachel?.hatWeb == true {
            // A web side the service signed out is marked in the same place, in the error colour (#73).
            let abgemeldet = model.session(for: konto.id)?.anmeldung == .abgemeldet
            Image(systemName: abgemeldet ? "exclamationmark" : "globe")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(abgemeldet ? Theme.error : Theme.textSecondary)
                .padding(3)
                .background(Circle().fill(Theme.bgRail))
                .offset(x: -3)
                // The mark sits on a bridge tile whose caption is the login: it names the web account it speaks of,
                // so it cannot be read as the workspace's or another web account's state (build 1824, #73).
                .help(abgemeldet
                      ? "Web-Konto „\(DienstKacheln.webName(konto))“ abgemeldet – Rechtsklick: Neu anmelden"
                      : "Web-Konto „\(DienstKacheln.webName(konto))“")
                .accessibilityHidden(true)
        }
    }

    /// The tile of one login: the service glyph plus the account's own short name, so two tiles of one service are
    /// told apart at a glance. When the account also has a web login, this one tile opens either side.
    private func loginTile(_ network: Network, loginID: String, versatz: CGFloat, groesse: CGFloat = Theme.tileSize,
                           ordnerName: String? = nil) -> some View {
        let entry = ServiceLoginRef(network: network, loginID: loginID)
        let login = model.inbox.login(for: network, loginID: loginID)
        let loggedIn = model.inbox.isLoginConnected(entry) || model.inbox.isBridgeLoggedIn(network)
        // The account's own name only while two accounts of the service need telling apart.
        let konto = model.inbox.accountLabel(for: entry)
        let caption = beschriftung(.login(network, loginID))
        let kachel = kachel(fuer: .login(network, loginID))
        let chatGewaehlt = model.selection == .inbox && model.inbox.isServiceFiltered(entry)
        let webGewaehlt = kachel?.webKontoIDs.contains { model.selection == .account($0) } ?? false
        // A login connected in this run shows up at once; until its first chat arrives the tile says so.
        let chatsFolgen = model.inbox.istFrischVerbunden(entry) && !model.inbox.isLoginConnected(entry)
        let name = konto.map { "\(network.displayName) \($0)" } ?? network.displayName
        return RailButton(isSelected: chatGewaehlt || webGewaehlt,
                          unread: kachel.map { model.ungelesen(fuer: $0) } ?? model.inbox.unread(for: entry),
                          label: chatsFolgen ? "\(name), Chats folgen" : name,
                          versatz: versatz, blockID: slotID(entry), caption: caption,
                          ordnerName: ordnerName,
                          kachelGroesse: groesse,
                          gedimmt: model.inbox.isEverythingSilenced() || model.inbox.isSilenced(network)) {
            oeffne(kachel ?? DienstEintrag(id: slotID(entry), dienstSchluessel: network.rawValue,
                                          network: network, nativ: entry))
        } content: {
            ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: groesse)
                .opacity(loggedIn ? 1 : 0.55)
                .overlay(alignment: .topLeading) { webMark(kachel) }
                .overlay(alignment: .bottomTrailing) {
                    // Inside the tile, away from the unread badge on the top edge. Only a service with several
                    // accounts needs its initials: with one account the tile is the service itself.
                    if konto != nil, let badge = login?.badge {
                        Text(badge)
                            .font(.system(size: groesse < 40 ? 7 : 8, weight: .black, design: .rounded))
                            .foregroundStyle(Theme.onAccent)
                            .lineLimit(1)
                            .frame(minWidth: groesse < 40 ? 11 : 12, minHeight: groesse < 40 ? 11 : 12)
                            .padding(.horizontal, 2)
                            .background(Capsule().fill(Theme.magenta))
                            .overlay(Capsule().stroke(Theme.bgRail, lineWidth: 1.5))
                            .offset(x: groesse < 40 ? -2 : -3, y: groesse < 40 ? -2 : -3)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if model.inbox.isSilenced(network) { StummZeichen().offset(x: 3, y: -3) }
                }
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("rail.service.\(network.rawValue).\(loginID)")
    }

    private func slotID(_ entry: ServiceLoginRef) -> String {
        entry.loginID.map { RailSlot.login(entry.network, $0).id } ?? RailSlot.service(entry.network).id
    }

    private func serviceTile(_ network: Network, versatz: CGFloat, groesse: CGFloat = Theme.tileSize,
                             ordnerName: String? = nil) -> some View {
        let entry = ServiceLoginRef(network: network)
        let kachel = kachel(fuer: .service(network))
        let chatGewaehlt = model.selection == .inbox && model.inbox.isServiceFiltered(entry)
        let webGewaehlt = kachel?.webKontoIDs.contains { model.selection == .account($0) } ?? false
        return RailButton(isSelected: chatGewaehlt || webGewaehlt,
                          unread: kachel.map { model.ungelesen(fuer: $0) } ?? model.inbox.unread(for: entry),
                          label: network.displayName,
                          versatz: versatz, blockID: network.rawValue,
                          caption: beschriftung(.service(network)), ordnerName: ordnerName, kachelGroesse: groesse,
                          gedimmt: model.inbox.isEverythingSilenced() || model.inbox.isSilenced(network)) {
            oeffne(kachel ?? DienstEintrag(id: slotID(entry), dienstSchluessel: network.rawValue,
                                          network: network, nativ: entry))
        } content: {
            ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: groesse)
                .overlay(alignment: .topLeading) { webMark(kachel) }
                .overlay(alignment: .bottomLeading) {
                    if model.inbox.isSilenced(network) { StummZeichen().offset(x: 3, y: -3) }
                }
                .contentShape(Rectangle())
        }
        .help(network.displayName)
        .accessibilityIdentifier("rail.service.\(network.rawValue)")
    }

    private func messagesTile(versatz: CGFloat, groesse: CGFloat = Theme.tileSize, ordnerName: String? = nil) -> some View {
        RailButton(isSelected: model.selection == .inbox && model.inbox.imOnly, unread: 0, label: "Nachrichten",
                   versatz: versatz, blockID: "nachrichten", ordnerName: ordnerName, kachelGroesse: groesse) {
            model.inbox.networkFilter = []
            model.inbox.imOnly = true
            model.selectedIMChatID = nil
            model.inbox.selectRoom(id: nil)
            model.select(.inbox)
        } content: {
            Image("imessage")
                .resizable()
                .frame(width: groesse, height: groesse)
                .clipShape(GlitchForm.kachel(groesse))
        }
        .accessibilityIdentifier("rail.native.messages")
    }

    // MARK: - Folders

    private func folderRow(_ id: UUID, versatz: CGFloat) -> some View {
        return Group {
            if let folder = folder(id) {
                let expanded = !collapsedFolderIDs.contains(id)
                // Open, the selected child shows the selection itself and the tray needs the column straight.
                RailButton(isSelected: !expanded && (selectedSlotID.map { folder.slotIDs.contains($0) } ?? false),
                           unread: expanded ? 0 : unread(in: folder),
                           label: ordnerAnzeige(folder) == .laedt ? "\(folder.name), lädt" : folder.name,
                           versatz: expanded ? 0 : versatz, blockID: id.uuidString,
                           // The name is the row's caption, open or closed: centred under the picture and one gap
                           // above the first contained service. Open, the picture is the cap alone.
                           caption: folder.name, feldHoehe: expanded ? RailRaster.kappe : nil, imRahmen: expanded) {
                    withAnimation(reorderAnimation) { toggleFolder(id) }
                } content: {
                    folderTile(folder)
                }
                .accessibilityIdentifier("rail.folder.\(id.uuidString)")
            }
        }
    }

    /// Closed: iOS-style mini grid of the contained logos. Open: a cap with the member count above the contained
    /// services. Cap and name read like a tile and its caption.
    @ViewBuilder
    private func folderTile(_ folder: RailFolder) -> some View {
        if collapsedFolderIDs.contains(folder.id) || dragSource == .folder(folder.id) {
            GlitchForm.kachel()
                .fill(Theme.bgElevated)
                .overlay(GlitchForm.kachel().stroke(Theme.line))
                .overlay { folderPreview(folder) }
                .frame(width: Theme.tileSize, height: Theme.tileSize)
        } else {
            HStack(spacing: 3) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.cyan)
                let kopf = ordnerKopf(folder)
                Text(kopf ?? "lädt …")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
                // While it loads there is nothing to fold away, and "lädt …" needs the room.
                if kopf != nil {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, 3)
            .frame(width: Self.schalenBreite - 10, height: RailRaster.kappe)
            .background(GlitchForm(stufe: 2, ruhig: ruhig, rundung: 6).fill(Theme.bgRail))
            .overlay(GlitchForm(stufe: 2, ruhig: ruhig, rundung: 6).stroke(Theme.line))
        }
    }

    /// One frame behind each open folder, from its head row to its last member's row. Head and last member carry
    /// the frame's margin in their own rows, so the frame ends with them.
    private func ordnerSchalen(_ rows: [RailRow], raster: [RailRaster.Zeile]) -> some View {
        let oben = RailRaster.oberkanten(raster)
        return ZStack(alignment: .top) {
            ForEach(offeneOrdner(rows), id: \.id) { ordner in
                let letzte = ordner.zeile + ordner.kinder
                let hoehe = oben[letzte] + RailRaster.hoehe(raster[letzte]) - oben[ordner.zeile]
                // One closed frame around head and members: no bracket and no base line, so no stray corner and no
                // line that reads as a connection between two rows.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.bgElevated)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.line, lineWidth: 1))
                    .frame(width: Self.schalenBreite, height: hoehe)
                    .offset(y: oben[ordner.zeile])
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func offeneOrdner(_ rows: [RailRow]) -> [(id: UUID, zeile: Int, kinder: Int)] {
        rows.enumerated().compactMap { zeile, row in
            guard case .folder(let id) = row else { return nil }
            let kinder = rows.dropFirst(zeile + 1).prefix { $0.liegt(in: id) }.count
            return kinder > 0 ? (id, zeile, kinder) : nil
        }
    }

    @ViewBuilder
    private func folderPreview(_ folder: RailFolder) -> some View {
        let slots = folder.slotIDs.compactMap(visibleSlot)
        let count = slots.count
        // Beyond four members the fourth cell becomes a small counter.
        let shown = count > 4 ? Array(slots.prefix(3)) : Array(slots.prefix(4))
        let iconSize: CGFloat = count == 1 ? 22 : 16
        let rows = shown.count <= 2 ? 1 : 2

        if count == 0 {
            // Only shown while the first pass is still out (`ordnerAnzeige`); afterwards such a folder is hidden.
            Text("lädt …")
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
        } else {
            VStack(spacing: 3) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 3) {
                        ForEach(0..<2, id: \.self) { column in
                            let index = row * 2 + column
                            if index < shown.count {
                                previewIcon(shown[index], size: iconSize)
                            } else if count > 4, index == 3 {
                                Text("+\(count - 3)")
                                    .font(.system(size: 8, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: iconSize, height: iconSize)
                            } else {
                                Color.clear.frame(width: iconSize, height: iconSize)
                            }
                        }
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func previewIcon(_ slot: RailSlot, size: CGFloat) -> some View {
        switch slot {
        case .service(let network):
            ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: size)
        case .login(let network, let loginID):
            ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: size)
                .overlay(alignment: .bottomTrailing) {
                    // Only a service with several accounts marks its initials.
                    if model.inbox.sichtbareLogins(for: network).count > 1 {
                        Text(model.inbox.login(for: network, loginID: loginID)?.badge ?? "")
                            .font(.system(size: size * 0.32, weight: .black, design: .rounded))
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 1)
                            .background(Capsule().fill(Theme.magenta))
                    }
                }
        case .account(let id):
            if let account = model.accounts.first(where: { $0.id == id }) {
                AccountServiceTile(account: account, size: size)
            } else {
                ServiceTile(service: nil, size: size)
            }
        case .messages:
            Image("imessage")
                .resizable()
                .frame(width: size, height: size)
                .clipShape(GlitchForm.kachel(size))
        }
    }

    @ViewBuilder
    private func folderMenu(_ id: UUID, eintraege: [RailEntry]) -> some View {
        let expanded = !collapsedFolderIDs.contains(id)
        Button(expanded ? "Zuklappen" : "Aufklappen") {
            withAnimation(reorderAnimation) { toggleFolder(id) }
        }
        Button("Umbenennen …") { startRename(id) }
        Divider()
        Button("Ordner auflösen") {
            withAnimation(reorderAnimation) { dissolveFolder(id, atEnd: false) }
        }
        Button("Ordner löschen", role: .destructive) {
            withAnimation(reorderAnimation) { dissolveFolder(id, atEnd: true) }
        }
        Divider()
        Button("Nach oben verschieben") { moveEntry(RailFolder.orderID(for: id), by: -1) }
            .disabled(!canMoveEntry(RailFolder.orderID(for: id), by: -1, in: eintraege))
        Button("Nach unten verschieben") { moveEntry(RailFolder.orderID(for: id), by: 1) }
            .disabled(!canMoveEntry(RailFolder.orderID(for: id), by: 1, in: eintraege))
    }

    @ViewBuilder
    private func slotMenu(_ slot: RailSlot, eintraege: [RailEntry]) -> some View {
        if let owner = folderID(containing: slot.id) {
            Button("Aus Ordner entfernen") {
                withAnimation(reorderAnimation) { removeSlot(slot.id, from: owner) }
            }
            Divider()
        } else {
            Button("Nach oben verschieben") { moveEntry(slot.id, by: -1) }
                .disabled(!canMoveEntry(slot.id, by: -1, in: eintraege))
            Button("Nach unten verschieben") { moveEntry(slot.id, by: 1) }
                .disabled(!canMoveEntry(slot.id, by: 1, in: eintraege))
        }

        switch slot {
        case .service(let network):
            dienstMenu(kachel(fuer: slot), network: network, entry: nil)
        case .login(let network, let loginID):
            dienstMenu(kachel(fuer: slot), network: network,
                       entry: ServiceLoginRef(network: network, loginID: loginID))
        case .account(let id):
            dienstMenu(kachel(fuer: slot), network: kachel(fuer: slot)?.network, entry: kachel(fuer: slot)?.nativ)
        case .messages:
            EmptyView()
        }
    }

    /// One service tile's menu: both sides of the service are reachable here, and the missing one can be added.
    @ViewBuilder
    private func dienstMenu(_ kachel: DienstEintrag?, network: Network?, entry: ServiceLoginRef?) -> some View {
        if let network {
            stummMenue(inbox: model.inbox, dienst: network)
            Divider()
        }
        let entry = entry ?? kachel?.nativ ?? network.map { ServiceLoginRef(network: $0) }
        let serviceID = kachel?.konto?.serviceID ?? network?.serviceID
        let service = serviceID.flatMap(ServiceCatalog.service(id:))
        let angebot = DienstAktionenRegel.angebot(
            hatNativ: kachel?.hatNativ == true,
            hatWeb: kachel?.hatWeb == true,
            hatBridge: network.flatMap(bridgeID(for:)) != nil,
            hatWebAdresse: service?.webURL != nil,
            entfernbar: kachel?.hatWeb == true || nativeEntfernbar(kachel, network: network))
        if let entry, kachel?.hatNativ == true {
            Button("Alles als gelesen markieren") { Task { await model.inbox.markAllRead(for: entry) } }
            if let loginID = entry.loginID, let network {
                Button("Umbenennen …") { startLoginRename(network, loginID) }
            }
        }
        Divider()
        if angebot.contains(.nativVerbinden), let network, let bridge = bridgeID(for: network) {
            Button("Nativ verbinden …") {
                if let kachel { model.verbindeNativ(kachel, bridgeID: bridge) } else { model.connectService(bridgeID: bridge) }
            }
        }
        if angebot.contains(.webAnmelden), let kachel, kachel.network != nil {
            Button("Im Web anmelden …") { model.oeffneWeb(kachel) }
        }
        if let kachel, kachel.hatWeb {
            Button("Im Web öffnen") { model.oeffneWeb(kachel) }
        }
        if let kachel, kachel.hatBeideSeiten {
            Picker("Standardansicht", selection: Binding(get: { model.ansicht(fuer: kachel) },
                                                         set: { model.setzeAnsicht($0, fuer: kachel) })) {
                Text("Chat").tag(DienstAnsicht.chat)
                Text("Web").tag(DienstAnsicht.web)
            }
        }
        if let konto = kachel?.konto {
            Divider()
            if model.session(for: konto.id)?.anmeldung == .abgemeldet {
                Button("Neu anmelden …") { model.neuAnmelden(konto.id) }
            }
            Button("Einstellungen …") { model.editingAccount = konto }
            Button("Neu laden") { model.session(for: konto.id)?.reload() }
            if model.session(for: konto.id)?.state == .sleeping {
                Button("Aufwecken") { model.session(for: konto.id)?.wake() }
            } else {
                Button("Schlafen legen") { model.session(for: konto.id)?.sleep() }
            }
        }
        verknuepfenMenue(kachel)
        if let network {
            Button("Weiteres Konto hinzufügen …") { model.connectService(bridgeID: bridgeID(for: network)) }
            // The same login signs in again: its chats stay where they are and its hidden ones return.
            if let loginID = entry?.loginID, kachel?.hatNativ == true, let bridge = bridgeID(for: network) {
                Button("Neu verbinden …") { model.connectService(bridgeID: bridge, reloginID: loginID) }
            }
        }
        if kachel == nil {
            Button("Dienst verbinden") { model.showingConnectService = true }
        }
        if angebot.contains(.entfernen) {
            Divider()
            Button("Entfernen …", role: .destructive) {
                entfernen = entfernenEintrag(kachel, network: network)
            }
            if kachel?.hatNativ == true, nativeEntfernbar(kachel, network: network) {
                Button("Native Chats entfernen und Daten löschen …", role: .destructive) {
                    loeschen = entfernenEintrag(kachel, network: network)
                }
            }
        }
    }

    /// Hand-made pairing: link this tile with the other side of its service, or split a pair.
    @ViewBuilder
    private func verknuepfenMenue(_ kachel: DienstEintrag?) -> some View {
        if let kachel {
            if kachel.hatBeideSeiten {
                Button("Verknüpfung trennen") { model.trenne(kachel) }
            } else {
                let andere = DienstKachelRegeln.verknuepfbar(mit: kachel, in: model.dienstKacheln,
                                                             webKennung: model.webKennungen)
                if !andere.isEmpty {
                    // The rule could not pair (no identity, several candidates): the user says which belong together.
                    Menu(kachel.hatWeb ? "Login zuordnen …" : "Web-Konto zuordnen …") {
                        ForEach(andere) { andere in
                            Button(verknuepfName(andere)) { model.verknuepfe(kachel, mit: andere) }
                        }
                    }
                }
            }
        }
    }

    private func verknuepfName(_ kachel: DienstEintrag) -> String {
        if let konto = kachel.konto { return "„\(DienstKacheln.webName(konto))“ (Web)" }
        if let nativ = kachel.nativ, let network = kachel.network {
            let name = nativ.loginID.flatMap { model.inbox.login(for: network, loginID: $0)?.shortName }
            return "„\(name ?? network.displayName)“ (nativ)"
        }
        return "Konto"
    }

    /// Names the tile in the confirmation title: the account, else the service.
    private func entfernenEintrag(_ kachel: DienstEintrag?, network: Network?) -> RailEntfernen {
        let name: String
        if let network, let loginID = kachel?.nativ?.loginID, let login = model.inbox.login(for: network, loginID: loginID) {
            name = "\(network.displayName) \(login.shortName)"
        } else if let konto = kachel?.konto {
            name = konto.displayName
        } else {
            name = network?.displayName ?? "Dienst"
        }
        let nativEntfernbar = nativeEntfernbar(kachel, network: network)
        return .dienst(kachel: kachel, network: network, name: name, nativEntfernbar: nativEntfernbar)
    }

    /// The login-less remainder of a service with named logins is no account of its own: ending "the native login"
    /// there would end every login. Only a real login, or a service without logins, may be removed from its tile.
    private func nativeEntfernbar(_ kachel: DienstEintrag?, network: Network?) -> Bool {
        guard let network else { return false }
        return kachel?.nativ?.loginID != nil || model.inbox.logins(for: network).isEmpty
    }

    private func bridgeID(for network: Network) -> String? {
        BridgeInfo.all.first { $0.network == network }?.id
    }

    // MARK: - Order

    /// Visible slots in their default grouping: one tile per service account, built by the shared pairing rule. A web
    /// account and a bridge login of the same account share one tile; an account that cannot be paired keeps its own
    /// tile with its name. The rail does not decide this itself: the same tiles feed the iPhone service row.
    private func defaultSlots() -> [RailSlot] {
        let kacheln = model.dienstKacheln.compactMap { kachel -> RailSlot? in
            if let nativ = kachel.nativ, let network = kachel.network {
                return nativ.loginID.map { RailSlot.login(network, $0) } ?? RailSlot.service(network)
            }
            if let konto = kachel.konto { return RailSlot.account(konto.id) }
            return kachel.network.map(RailSlot.service)
        }
        return kacheln + [.messages]
    }


    /// The tile behind a slot, with both sides when they belong to one account.
    private func kachel(fuer slot: RailSlot) -> DienstEintrag? {
        switch slot {
        case .service(let network):
            return model.dienstKacheln.first { $0.nativ?.network == network && $0.nativ?.loginID == nil }
        case .login(let network, let loginID):
            return model.dienstKacheln.first { $0.nativ?.network == network && $0.nativ?.loginID == loginID }
        case .account(let id):
            return model.dienstKacheln.first { $0.konto?.id == id }
        case .messages:
            return nil
        }
    }

    /// The view this tile opens: the user's choice, else Chat when the native side exists, else Web.
    private func oeffne(_ kachel: DienstEintrag) {
        switch model.ansicht(fuer: kachel) {
        case .chat where kachel.hatNativ:
            zeigeChat(kachel)
        case .web where kachel.hatWeb:
            zeigeWeb(kachel)
        default:
            if kachel.hatNativ { zeigeChat(kachel) } else if kachel.hatWeb { zeigeWeb(kachel) }
        }
    }

    private func zeigeChat(_ kachel: DienstEintrag) {
        guard let network = kachel.network else { return }
        let entry = kachel.nativ ?? ServiceLoginRef(network: network)
        model.inbox.imOnly = false
        // A press on the active tile while its chats are shown lifts the filter; coming from the web side only
        // changes the view and keeps the chosen chats.
        if model.selection == .inbox, model.inbox.isServiceFiltered(entry) {
            model.inbox.filterService(entry)
        } else if !model.inbox.isServiceFiltered(entry) {
            model.inbox.filterService(entry)
        }
        model.select(.inbox)
    }

    private func zeigeWeb(_ kachel: DienstEintrag) {
        guard let konto = kachel.konto else { return }
        model.webReturnFilter = kachel.hatNativ ? kachel.network : nil
        model.select(.account(konto.id))
    }

    /// Visible slots in the saved order. A slot the saved list does not name takes its place in the default order of
    /// the Singlebox list; a service that list does not name keeps today's grouping after the named ones.
    private func orderedSlots() -> [RailSlot] {
        let defaults = defaultSlots()
        let rank = stellenMap(basis: defaults.map(\.id))
        let base = Dictionary(uniqueKeysWithValues: defaults.enumerated().map { ($1.id, $0) })
        return defaults.sorted { left, right in
            let leftBase = base[left.id] ?? 0
            let rightBase = base[right.id] ?? 0
            return (stellenwert(left.id, rank: rank, base: leftBase), leftBase)
                < (stellenwert(right.id, rank: rank, base: rightBase), rightBase)
        }
    }

    /// The place of one slot: the user's stored order first, then the default order of the Singlebox list, then the
    /// order the tiles have today.
    private func stellenwert(_ slotID: String, rank: [String: Int], base: Int) -> Int {
        rank[slotID] ?? RailLayout.standardRang(slotID, dienst: dienstID(fuerSlotID:)) ?? (1000 + base)
    }

    /// The stable service ID of a slot from the data basis: a bridge by its catalog ID, a web account by its
    /// service. Nil for `messages` and an account no tile knows; such a slot keeps today's place.
    private func dienstID(fuerSlotID id: String) -> String? {
        guard let slot = RailSlot(id: id) else { return nil }
        switch slot {
        case .service(let network), .login(let network, _): return network.serviceID
        case .account(let kontoID): return model.kachel(fuerKonto: kontoID)?.konto?.serviceID
        case .messages: return nil
        }
    }

    private func rankMap() -> [String: Int] {
        var rank: [String: Int] = [:]
        for (index, id) in orderIDs.enumerated() where rank[id] == nil { rank[id] = index }
        return rank
    }

    /// The stored places for display: none while the rail still carries the order the app wrote itself. Its offsets
    /// are compact (0, 1, 2 …) and cannot be compared with the catalog rank of a service that arrived later, so the
    /// default order alone decides; a rail the user arranged keeps its own offsets.
    private func stellenMap(basis: [String]) -> [String: Int] {
        layout.istUnberuehrt(basis: basis) ? [:] : rankMap()
    }

    /// Top-level rail entries: single slots plus folders, ordered by the stored list.
    private func orderedEntries() -> [RailEntry] {
        let defaults = defaultSlots()
        let baseByID = Dictionary(uniqueKeysWithValues: defaults.enumerated().map { ($1.id, $0) })
        let basis = defaults.map(\.id)
        let frei = layout.istUnberuehrt(basis: basis)
        let rank = frei ? [:] : rankMap()
        let members = Set(folders.flatMap(\.slotIDs))
        var entries: [(entry: RailEntry, rank: Int, base: Int)] = []

        let geordnet = orderedSlots()
        for slot in geordnet where !members.contains(slot.id) {
            let base = baseByID[slot.id] ?? 0
            entries.append((.slot(slot), stellenwert(slot.id, rank: rank, base: base), base))
        }
        let sichtbar = Set(geordnet.map(\.id))
        for folder in folders where ordnerAnzeige(folder, sichtbar: sichtbar) != .verborgen {
            let base = folder.slotIDs.compactMap { baseByID[$0] }.min() ?? 0
            // A folder takes the best place of its members, so the group moves as one in the default order as well.
            let standard = folder.slotIDs.compactMap { RailLayout.standardRang($0, dienst: dienstID(fuerSlotID:)) }.min()
            let fallback = folder.slotIDs.compactMap { rank[$0] ?? RailLayout.standardRang($0, dienst: dienstID(fuerSlotID:)) }
                .min() ?? (1000 + base)
            let gespeichert = frei ? nil : rank[RailFolder.orderID(for: folder.id)] ?? fallback
            let stelle = layout.ordnerRang(folder, gespeichert: gespeichert, standard: standard, basis: basis) ?? fallback
            entries.append((.folder(folder.id), stelle, base))
        }
        return entries
            .sorted { ($0.rank, $0.base) < ($1.rank, $1.base) }
            .map(\.entry)
    }

    private func loadStoredData() {
        // A web account that now belongs to a service moves onto that service's slot once, before the order is read.
        model.vereinheitlicheDienstSlots()
        // Once: an order the app wrote itself takes the default order of the Singlebox list. A rail the user arranged
        // stays as it is, and a service the list names but this installation lacks is never created. Only after the
        // first complete pass: before it the tile list is partial, and the one-shot flag must not be spent on it.
        if model.inbox.ersterAntwortpassDa {
            layout.standardisiere(basis: defaultSlots().map(\.id), dienst: dienstID(fuerSlotID:))
        }
        // `RailLayout` loads and repairs at creation; the rail only needs the labels it adds here.
        abgleich()
    }

    /// The rail slots the inbox currently offers. A change here means a service or login appeared or left.
    private var entryIDs: [String] { defaultSlots().map(\.id) }

    /// Runs the rail's invariants with this view's names after every change. The rules themselves live in
    /// `RailLayout`; the view only supplies the account and login labels the package cannot know.
    private func abgleich() {
        #if DEBUG
        RailLaborZaehler.abgleich += 1
        #endif
        // One tile per account: an account that just arrived may merge into an existing service slot.
        model.vereinheitlicheDienstSlots()
        layout.normalisiere(displayName: { displayName(forSlotID: $0) })
    }

    private func persistEntries(_ entries: [RailEntry]) {
        var ids: [String] = []
        for entry in entries {
            ids.append(entry.orderID)
            if case .folder(let id) = entry, let folder = folder(id) {
                ids.append(contentsOf: folder.slotIDs)
            }
        }
        // Slots that are hidden right now keep their place for when they return.
        let sichtbar = Set(ids)
        for (index, id) in orderIDs.enumerated() where !sichtbar.contains(id) {
            ids.insert(id, at: min(index, ids.count))
        }
        layout.setOrder(ids)
        abgleich()
    }

    private func canMoveEntry(_ orderID: String, by offset: Int, in entries: [RailEntry]) -> Bool {
        guard let index = entries.firstIndex(where: { $0.orderID == orderID }) else { return false }
        let target = index + offset
        return target >= 0 && target < entries.count
    }

    private func moveEntry(_ orderID: String, by offset: Int) {
        var entries = orderedEntries()
        guard let from = entries.firstIndex(where: { $0.orderID == orderID }) else { return }
        let to = min(max(from + offset, 0), entries.count - 1)
        guard to != from else { return }
        withAnimation(reorderAnimation) {
            let entry = entries.remove(at: from)
            entries.insert(entry, at: to)
            persistEntries(entries)
        }
    }

    /// Display only; the stored folder keeps its slots (`RailLayout.ordnerAnzeige`).
    private func ordnerAnzeige(_ folder: RailFolder, sichtbar: Set<String>? = nil) -> RailLayout.OrdnerAnzeige {
        let sichtbar = sichtbar ?? Set(orderedSlots().map(\.id))
        return RailLayout.ordnerAnzeige(folder, sichtbar: { sichtbar.contains($0) },
                                        antwortpassFertig: model.inbox.ersterAntwortpassDa)
    }

    /// The member count for the folder head; nil while the folder loads.
    private func ordnerKopf(_ folder: RailFolder) -> String? {
        if case .mitglieder(let anzahl) = ordnerAnzeige(folder) { return "\(anzahl)" }
        return nil
    }

    private func visibleSlot(_ id: String) -> RailSlot? {
        guard let slot = RailSlot(id: id) else { return nil }
        return orderedSlots().contains(slot) ? slot : nil
    }

    private func folder(_ id: UUID) -> RailFolder? {
        folders.first { $0.id == id }
    }

    private func folderID(containing slotID: String) -> UUID? {
        folders.first { $0.slotIDs.contains(slotID) }?.id
    }

    private var selectedSlotID: String? {
        guard let selection = model.selection else { return nil }
        switch selection {
        case .inbox:
            if model.inbox.imOnly { return RailSlot.messages.id }
            if model.inbox.networkFilter.count == 1, let network = model.inbox.networkFilter.first {
                if model.inbox.loginFilter.count == 1, let loginID = model.inbox.loginFilter.first {
                    return RailSlot.login(network, loginID).id
                }
                return RailSlot.service(network).id
            }
            return nil
        case .account(let id):
            return RailSlot.account(id).id
        case .nativeMessages:
            return RailSlot.messages.id
        }
    }

    private func displayName(forSlotID id: String) -> String? {
        guard let slot = RailSlot(id: id) else { return nil }
        switch slot {
        case .service(let network): return network.displayName
        case .login(let network, let loginID):
            // Unknown until the bridge answers; a fallback to the service name would make an old automatic folder
            // name look hand-set before the login is known.
            guard let label = model.inbox.accountLabel(for: ServiceLoginRef(network: network, loginID: loginID)),
                  !label.isEmpty else {
                return nil
            }
            return label
        case .account(let accountID): return model.accounts.first { $0.id == accountID }?.displayName
        case .messages: return "Nachrichten"
        }
    }

    private func unread(in folder: RailFolder) -> Int { model.ungelesen(inOrdner: folder.slotIDs) }

    // MARK: - Folder mutations

    /// Opening a folder of one service in the chat list also shows that service; a web page stays where it is (#72).
    private func toggleFolder(_ id: UUID) {
        let oeffnet = collapsedFolderIDs.contains(id)
        withAnimation(reorderAnimation) { layout.toggleCollapsed(id) }
        if oeffnet, model.selection == .inbox, let folder = folder(id) {
            model.inbox.oeffneOrdner(folder.slotIDs)
        }
    }

    private func startRename(_ id: UUID) {
        guard let folder = folder(id) else { return }
        renameFolderID = id
        renameText = folder.name
        isRenamePresented = true
    }

    private func commitRename() {
        defer { renameFolderID = nil }
        guard let id = renameFolderID else { return }
        layout.rename(id, to: renameText)
    }

    private func startLoginRename(_ network: Network, _ loginID: String) {
        renameLogin = ServiceLoginRef(network: network, loginID: loginID)
        loginRenameText = model.inbox.login(for: network, loginID: loginID)?.shortName ?? ""
        isLoginRenamePresented = true
    }

    private func commitLoginRename() {
        defer { renameLogin = nil }
        guard let entry = renameLogin, let loginID = entry.loginID,
              let login = model.inbox.login(for: entry.network, loginID: loginID) else { return }
        let name = loginRenameText
        Task { await model.inbox.renameLogin(login, to: name) }
    }

    /// Drag a service onto another one's middle: both become a folder. The name starts as the automatic one and
    /// follows the members until the user renames it.
    private func createFolder(containing slotIDs: [String]) {
        var ids: [String] = []
        for id in slotIDs where !ids.contains(id) { ids.append(id) }
        guard ids.count >= 2 else { return }
        // The folder takes the target's place, which needs a concrete order even on a fresh rail.
        persistEntries(orderedEntries())
        layout.createFolder(containing: ids)
        abgleich()
    }

    private func add(_ slotID: String, to folderID: UUID) {
        layout.add(slotID, to: folderID)
        abgleich()
    }

    private func removeSlot(_ slotID: String, from folderID: UUID) {
        layout.removeSlot(slotID, from: folderID)
        abgleich()
    }

    /// Drag a service out of a folder onto empty rail space: it becomes a single tile again, at the drop.
    /// `vorOrdner` is the line above its own folder: the entry at `ziel` is that folder, and the service lands
    /// before it instead of after its rows.
    private func pullOutOfFolder(_ slot: RailSlot, anZiel ziel: Int?, vorOrdner: Bool = false) {
        guard folderID(containing: slot.id) != nil else { return }
        persistEntries(orderedEntries())
        layout.detachFromFolder(slot.id, before: anchorEntry(at: ziel), vorEigenemOrdner: vorOrdner)
        abgleich()
    }

    /// Drop on the line between two members of an open folder: the service takes exactly that place, from outside
    /// or from another place of the same folder.
    private func einfuegen(_ slotID: String, in folderID: UUID, an index: Int) {
        layout.insert(slotID, into: folderID, at: index)
        abgleich()
    }

    /// The top-level entry a pulled-out service lands before; `nil` is the rail's end.
    private func anchorEntry(at index: Int?) -> String? {
        let entries = orderedEntries()
        guard let index, index >= 0, index < entries.count else { return nil }
        return entries[index].orderID
    }

    /// Context menu: services spread out again, either at the folder's place or at the end.
    private func dissolveFolder(_ id: UUID, atEnd: Bool) {
        layout.deleteFolder(id, atEnd: atEnd)
        abgleich()
    }

    /// Compact slider-style profile switch at the bottom of the rail.
    private var profileDots: some View {
        let preferences = model.inbox.preferences
        return HStack(spacing: 9) {
            ForEach(preferences.profiles) { profile in
                let isActive = preferences.activeProfileID == profile.id
                let isHovered = hoveredProfileID == profile.id
                Button {
                    withAnimation(ruhig ? nil : .spring(response: 0.3, dampingFraction: 0.7)) {
                        preferences.activeProfileID = isActive ? nil : profile.id
                    }
                } label: {
                    Circle()
                        .fill(isActive ? Theme.cyan : (isHovered ? Theme.textPrimary : Theme.textSecondary))
                        .frame(width: isActive ? 11 : 7, height: isActive ? 11 : 7)
                        .scaleEffect(isHovered ? 1.25 : 1)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(ruhig ? nil : .easeOut(duration: 0.15)) { hoveredProfileID = hovering ? profile.id : nil }
                }
                .help(profile.name.isEmpty ? "Unbenannt" : profile.name)
                .accessibilityLabel(profile.name.isEmpty ? "Unbenannt" : profile.name)
                .accessibilityIdentifier("rail.profile.\(profile.id)")
            }
        }
        .padding(.horizontal, 6)
        .background(GlitchForm(stufe: 3, ruhig: ruhig, rundung: 6).fill(Theme.bgRail))
        .overlay(alignment: .top) {
            if let id = hoveredProfileID,
               let profile = preferences.profiles.first(where: { $0.id == id }) {
                Text(profile.name.isEmpty ? "Unbenannt" : profile.name)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(GlitchForm(stufe: 2, ruhig: ruhig, rundung: 4).fill(Theme.bgElevated))
                    .overlay(GlitchForm(stufe: 2, ruhig: ruhig, rundung: 4).stroke(Theme.line))
                    .offset(y: -20)
                    .transition(.opacity.combined(with: .scale))
            }
        }
        .frame(height: 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rail.profiles")
    }

    // MARK: - Drag & drop

    /// What every row is in the raster, and with it the rows' tops and heights.
    private func raster(_ rows: [RailRow]) -> [RailRaster.Zeile] { RailAblage.raster(rows.map(ablageArt)) }

    /// The row under `y`; the gap below a row is no row.
    private func rowIndex(at y: CGFloat) -> Int? {
        let zeilen = raster(railRows())
        guard let (index, tiefe) = RailRaster.zeile(bei: y, in: zeilen) else { return nil }
        return tiefe <= RailRaster.hoehe(zeilen[index]) ? index : nil
    }

    /// The row and the part of its pitch under the pointer decide (`RailAblage.ziel`): an insertion line at a row
    /// edge, a highlighted folder that takes the service, or the held middle of a service for a new folder. The
    /// release performs exactly the last shown target. Only where nothing is shown does the release point decide,
    /// and a cancelled drag changes no stored state.
    private func railDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($dragLaeuft) { _, laeuft, _ in laeuft = true }
            .onChanged { value in
                guard !isSettling, !dragAbgebrochen else { return }
                if dragSource == nil, !beginDrag(at: value.startLocation) { return }
                guard let source = dragSource else { return }
                // Direct assignment (no animation): the tile follows the pointer 1:1.
                dragTranslation = value.translation
                aktualisiereZiel(source, value: value)
            }
            .onEnded { value in
                guard !dragAbgebrochen else {
                    // Escape already ended the drag; moving the pointer before the mouse came up must not restart it.
                    dragAbgebrochen = false
                    finishDrag()
                    return
                }
                guard !isSettling, let source = dragSource else { return }
                let istKind = if case .slot(let slot) = source { folderID(containing: slot.id) != nil } else { false }
                var setzen = true
                if let ziel = ablage {
                    // A shown target wins over the release point: shown = done.
                    setzen = ablegen(source, ziel, rows: railRows())
                } else if istKind, case .slot(let slot) = source, leavesFolder(value) {
                    // A folder child dragged out of its folder beside the column, above or below the stack leaves
                    // it and lands where it was dropped. Above the stack that is the rail's start, also when its
                    // own folder is the first entry.
                    withAnimation(reorderAnimation) {
                        pullOutOfFolder(slot, anZiel: ablageIndex(at: value.location.y), vorOrdner: value.location.y < 0)
                    }
                    finishDrag()
                    return
                } else if ausserhalbDerLeiste(value) {
                    // A release beside the rail column cancels the drag; a folder child moved clearly sideways
                    // already left its folder above.
                    finishDrag()
                    return
                } else if !istKind, let ziel = ablageZiel(y: value.location.y, source: source) {
                    // Nothing is drawn above and below the rows and on the tile's own row: the rail's start or end
                    // takes the tile, as before. On its own row the tile, like a folder member, only slides back.
                    reorder(source, toEntry: ziel)
                }
                // The drop is done: line and highlight go, only the tile still slides.
                zeige(nil, rows: [])
                // Slide from the pointer position into the reserved slot, then swap the floating
                // copy for the real tile at exactly that position.
                guard setzen, let slotIndex = currentDragRowIndex(), let reorderAnimation else {
                    finishDrag()
                    return
                }
                let ziel = CGSize(width: 0, height: RailRaster.oberkanten(raster(railRows()))[slotIndex] - dragOriginY)
                guard ziel != dragTranslation else {
                    finishDrag()
                    return
                }
                isSettling = true
                withAnimation(reorderAnimation, completionCriteria: .logicallyComplete) {
                    dragTranslation = ziel
                } completion: {
                    finishDrag()
                }
            }
    }

    /// Refreshes the shown target for the pointer. A member moved clearly beside the column or out of the rows
    /// leaves its folder at the release, and a pointer beside the rail otherwise cancels the drag, so neither may
    /// show a line or a highlighted folder that promises something else.
    private func aktualisiereZiel(_ source: RailDragSource, value: DragGesture.Value) {
        let rows = railRows()
        if ausserhalbDerLeiste(value) {
            zeige(nil, rows: rows)
            return
        }
        if case .slot(let slot) = source, folderID(containing: slot.id) != nil, leavesFolder(value, rows: rows) {
            zeige(nil, rows: rows)
            return
        }
        guard let quelle = ablageQuelle(source, rows: rows) else {
            zeige(nil, rows: rows)
            return
        }
        let ziel = RailAblage.ziel(y: value.location.y, zeilen: rows.map(ablageArt), quelle: quelle, bisher: ablage)
        zeige(ziel, rows: rows)
    }

    /// Draws a target: the line at a row edge, the highlighted folder head, or the line of a service whose middle
    /// is held for a new folder until the dwell arms the highlight.
    private func zeige(_ ziel: RailAblage.Ziel?, rows: [RailRow]) {
        ablage = ziel
        switch ziel {
        case .falten(let zeile, let unten):
            federAbbrechen()
            planeOrdner(rows[zeile], kante: unten ? .unten : .oben)
        case .ordner(let zeile):
            verweilAbbrechen()
            let row = rows[zeile]
            let schonGeplant = dropTarget == row && aufklappAufgabe != nil
            dropTarget = row
            dropKante = nil
            // An existing folder is a clear target: highlighted at once, no dwell. A closed one springs open when
            // held, so its members show for a place between them.
            dragMode = .merge
            ordnerBereit = true
            if case .folder(let id) = row, collapsedFolderIDs.contains(id) {
                if !schonGeplant { planeAufklappen(id) }
            } else {
                federAbbrechen()
            }
        case .linie(let zeile, let unten), .einfuegen(_, _, let zeile, let unten):
            verweilAbbrechen()
            federAbbrechen()
            dragMode = .reorder
            dropTarget = rows[zeile]
            dropKante = unten ? .unten : .oben
        case nil:
            verweilAbbrechen()
            federAbbrechen()
            dragMode = .reorder
            dropTarget = nil
            dropKante = nil
        }
    }

    /// Performs the shown target. True when something landed; the floating tile then settles into its new row.
    private func ablegen(_ source: RailDragSource, _ ziel: RailAblage.Ziel, rows: [RailRow]) -> Bool {
        switch ziel {
        case .ordner(let zeile):
            guard rows.indices.contains(zeile), case .folder(let id) = rows[zeile] else { return false }
            behalteGefedert(id)
            withAnimation(reorderAnimation) { merge(source, into: rows[zeile]) }
            return true
        case .falten(let zeile, let unten):
            guard rows.indices.contains(zeile) else { return false }
            // Only a middle third held for the dwell time folds; a short touch there lands at the shown line.
            guard ordnerBereit else { return platziere(source, zeile: zeile, unten: unten, rows: rows) }
            withAnimation(reorderAnimation) { merge(source, into: rows[zeile]) }
            return true
        case .linie(let zeile, let unten):
            return platziere(source, zeile: zeile, unten: unten, rows: rows)
        case .einfuegen(let ordner, let index, _, _):
            guard case .slot(let slot) = source else { return false }
            behalteGefedert(ordner)
            withAnimation(reorderAnimation) { einfuegen(slot.id, in: ordner, an: index) }
            return true
        }
    }

    /// A top-level place at a row edge. A folder member leaves its folder for it.
    private func platziere(_ source: RailDragSource, zeile: Int, unten: Bool, rows: [RailRow]) -> Bool {
        let entries = orderedEntries()
        guard rows.indices.contains(zeile),
              var entry = entryIndex(forRow: zeile, in: rows, entries: entries) else { return false }
        if unten { entry += 1 }
        if case .slot(let slot) = source, let eigener = folderID(containing: slot.id) {
            // The line under the row above its own folder is the place before that folder.
            let vorOrdner = entries.indices.contains(entry) && entries[entry].orderID == RailFolder.orderID(for: eigener)
            withAnimation(reorderAnimation) { pullOutOfFolder(slot, anZiel: entry, vorOrdner: vorOrdner) }
            return true
        }
        reorder(source, toEntry: entry)
        return true
    }

    /// What the drop arithmetic needs of a row. A member counts by its place in the stored folder, so a hidden
    /// member between two shown ones keeps its place.
    private func ablageArt(_ row: RailRow) -> RailAblage.Art {
        switch row {
        case .slot(let slot):
            return .dienst(beschriftet: beschriftung(slot) != nil)
        case .folder(let id):
            // A dragged folder shows no members and floats as its closed tile; its reserved row is a plain one.
            return .ordner(id, offen: !collapsedFolderIDs.contains(id) && dragSource != .folder(id))
        case .child(let id, let slot):
            return .kind(id, index: folder(id)?.slotIDs.firstIndex(of: slot.id) ?? 0,
                         beschriftet: beschriftung(slot) != nil)
        }
    }

    private func ablageQuelle(_ source: RailDragSource, rows: [RailRow]) -> RailAblage.Quelle? {
        guard let zeile = rows.firstIndex(where: isPlaceholder) else { return nil }
        switch source {
        case .slot(let slot): return .dienst(zeile: zeile, ordner: folderID(containing: slot.id))
        case .folder: return .ordner(zeile: zeile)
        }
    }

    /// Arms a new folder out of two services. The dwell timer starts once per target and is cancelled as soon as
    /// the pointer leaves the middle third, so a reorder can never turn into a folder by accident. Until then the
    /// line at `kante` shows where a quick release lands.
    private func planeOrdner(_ row: RailRow, kante: RailDropKante) {
        if !ordnerBereit { dropKante = kante }
        if dropTarget == row, verweilAufgabe != nil || ordnerBereit { return }
        verweilAufgabe?.cancel()
        dropTarget = row
        dropKante = kante
        dragMode = .reorder
        ordnerBereit = false
        verweilAufgabe = Task { @MainActor in
            try? await Task.sleep(for: RailAblage.ordnerVerweildauer)
            guard !Task.isCancelled, dragSource != nil, dropTarget == row else { return }
            dragMode = .merge
            ordnerBereit = true
        }
    }

    private func verweilAbbrechen() {
        verweilAufgabe?.cancel()
        verweilAufgabe = nil
        if dragMode == .merge { dragMode = .reorder }
        ordnerBereit = false
    }

    /// Spring-loading: a closed folder held under a dragged service opens.
    private func planeAufklappen(_ id: UUID) {
        aufklappAufgabe?.cancel()
        aufklappAufgabe = Task { @MainActor in
            try? await Task.sleep(for: RailAblage.aufklappVerweildauer)
            guard !Task.isCancelled, dragSource != nil, dropTarget == .folder(id),
                  collapsedFolderIDs.contains(id) else { return }
            gefedert.insert(id)
            withAnimation(reorderAnimation) { layout.toggleCollapsed(id) }
        }
    }

    private func federAbbrechen() {
        aufklappAufgabe?.cancel()
        aufklappAufgabe = nil
    }

    /// The folder that sprang open stays open when it takes the drop.
    private func behalteGefedert(_ id: UUID) {
        gefedert.remove(id)
    }

    /// A folder child leaves its folder below the last row, above the stack or clearly beside the column;
    /// a drop in the caption or in the 10 pt gap between two siblings keeps it.
    private func leavesFolder(_ value: DragGesture.Value, rows: [RailRow]? = nil) -> Bool {
        RailAblage.verlaesstOrdner(y: value.location.y, breite: value.translation.width,
                                   ende: RailRaster.ende(raster(rows ?? railRows())))
    }

    /// The pointer is beside the rail column, where a release cancels the drag.
    private func ausserhalbDerLeiste(_ value: DragGesture.Value) -> Bool {
        value.location.x < 0 || value.location.x > Theme.railWidth
    }

    /// The top-level row under the pointer, used as the pull-out destination; `nil` means the rail's end.
    private func ablageIndex(at y: CGFloat) -> Int? {
        let rows = railRows()
        guard !rows.isEmpty, y >= 0 else { return 0 }
        guard let (zeile, _) = RailRaster.zeile(bei: y, in: raster(rows)) else { return nil }
        return entryIndex(forRow: zeile, in: rows, entries: orderedEntries())
    }

    private func beginDrag(at location: CGPoint) -> Bool {
        guard let index = rowIndex(at: location.y) else { return false }
        let rows = railRows()
        // The row's top as it is drawn now, before the drag turns a folder's head into a plain row.
        dragOriginY = RailRaster.oberkanten(raster(rows))[index]
        switch rows[index] {
        case .slot(let slot): dragSource = .slot(slot)
        case .child(_, let slot): dragSource = .slot(slot)
        case .folder(let id): dragSource = .folder(id)
        }
        dragMode = .reorder
        return true
    }

    private func finishDrag(abgebrochen: Bool = false) {
        verweilAufgabe?.cancel()
        verweilAufgabe = nil
        dragSource = nil
        dragMode = .reorder
        dragOriginY = 0
        dragTranslation = .zero
        dropTarget = nil
        dropKante = nil
        ordnerBereit = false
        ablage = nil
        federAbbrechen()
        // A folder that only sprang open for this drag and did not take the drop closes again.
        let offen = gefedert.filter { folder($0) != nil && !collapsedFolderIDs.contains($0) }
        gefedert = []
        if !offen.isEmpty {
            withAnimation(reorderAnimation) { for id in offen { layout.toggleCollapsed(id) } }
        }
        isSettling = false
        dragAbgebrochen = abgebrochen
    }

    private func currentDragRowIndex() -> Int? {
        railRows().firstIndex { isPlaceholder($0) }
    }

    private func merge(_ source: RailDragSource, into target: RailRow) {
        guard case .slot(let slot) = source else { return }
        switch target {
        case .folder(let id):
            add(slot.id, to: id)
        case .child(let owner, _):
            add(slot.id, to: owner)
        case .slot(let other):
            if let owner = folderID(containing: other.id) {
                add(slot.id, to: owner)
            } else if other.id != slot.id {
                createFolder(containing: [other.id, slot.id])
            }
        }
    }

    /// The top-level entry index of a drop without a shown target: the rail's start above the rows, its end below
    /// them, and on a row the place its thirds name (the dragged tile's own row, which changes nothing).
    private func ablageZiel(y: CGFloat, source: RailDragSource) -> Int? {
        let rows = railRows()
        guard !rows.isEmpty else { return nil }
        let entries = orderedEntries()
        guard y >= 0 else { return 0 }
        guard let stelle = RailAblage.stelle(y: y, zeilen: rows.map(ablageArt)) else { return entries.count }
        // The lower third of the row's field, its caption and the gap below it are the place after it.
        let nach = stelle.bereich == .unten || stelle.bereich == .darunter
        guard var entry = entryIndex(forRow: stelle.zeile, in: rows, entries: entries) else { return nil }
        if nach { entry += 1 }
        return min(entry, entries.count)
    }

    private func reorder(_ source: RailDragSource, toEntry ziel: Int) {
        switch source {
        case .slot(let slot) where folderID(containing: slot.id) == nil:
            reorderEntry(slot.id, toEntry: ziel)
        case .folder(let id):
            reorderEntry(RailFolder.orderID(for: id), toEntry: ziel)
        default:
            break
        }
    }

    private func reorderEntry(_ orderID: String, toEntry ziel: Int) {
        var entries = orderedEntries()
        guard entries.count > 1, let from = entries.firstIndex(where: { $0.orderID == orderID }) else { return }
        var nach = min(max(ziel, 0), entries.count)
        if from < nach { nach -= 1 }
        guard nach != from else { return }
        let entry = entries.remove(at: from)
        entries.insert(entry, at: min(nach, entries.count))
        withAnimation(reorderAnimation) { persistEntries(entries) }
    }

    private func entryIndex(forRow row: Int, in rows: [RailRow], entries: [RailEntry]) -> Int? {
        var rowToEntry: [Int: Int] = [:]
        var current = -1
        for (index, rowItem) in rows.enumerated() {
            switch rowItem {
            case .slot(let slot):
                current = entries.firstIndex { $0.orderID == slot.id } ?? current
                rowToEntry[index] = current
            case .folder(let id):
                current = entries.firstIndex { $0.orderID == RailFolder.orderID(for: id) } ?? current
                rowToEntry[index] = current
            case .child:
                rowToEntry[index] = current
            }
        }
        return rowToEntry[row]
    }

    private func isPlaceholder(_ row: RailRow) -> Bool {
        guard let dragSource else { return false }
        switch (dragSource, row) {
        case (.slot(let dragged), .slot(let slot)),
             (.slot(let dragged), .child(_, let slot)):
            return dragged == slot
        case (.folder(let dragged), .folder(let id)):
            return dragged == id
        default:
            return false
        }
    }
}

// MARK: - Types

/// Top-level rail positions: a single slot or a folder header.
private enum RailEntry: Hashable {
    case slot(RailSlot)
    case folder(UUID)

    var orderID: String {
        switch self {
        case .slot(let slot): slot.id
        case .folder(let id): RailFolder.orderID(for: id)
        }
    }

}

/// Rendered row: a top-level slot, a folder header or an indented folder child.
private enum RailRow: Hashable {
    case slot(RailSlot)
    case folder(UUID)
    case child(folderID: UUID, slot: RailSlot)

    var key: String {
        switch self {
        case .slot(let slot): "slot:\(slot.id)"
        case .folder(let id): "folder:\(id.uuidString)"
        case .child(let folderID, let slot): "child:\(folderID.uuidString):\(slot.id)"
        }
    }

    /// True for the folder's header and its children.
    func liegt(in folderID: UUID?) -> Bool {
        switch self {
        case .folder(let id), .child(let id, _): id == folderID
        case .slot: false
        }
    }
}

private enum RailDragSource: Hashable {
    case slot(RailSlot)
    case folder(UUID)
}

/// Which edge of the target row the insertion line marks.
private enum RailDropKante: Equatable {
    case oben
    case unten
}

/// A service that is one confirmation away from being removed: the tile's two sides decide which choices the dialog
/// offers, so "remove" can never silently mean both.
private enum RailEntfernen: Identifiable {
    case dienst(kachel: DienstEintrag?, network: Network?, name: String, nativEntfernbar: Bool)

    var id: String {
        switch self {
        case .dienst(let kachel, let network, _, _):
            return "dienst:\(kachel?.id ?? network?.rawValue ?? "web")"
        }
    }

    var hatWeb: Bool {
        guard case .dienst(let kachel, _, _, _) = self else { return false }
        return kachel?.hatWeb == true
    }

    var hatNativ: Bool {
        guard case .dienst(let kachel, _, _, let entfernbar) = self else { return false }
        return entfernbar && kachel?.hatNativ == true
    }

    var hatBeideSeiten: Bool { hatWeb && hatNativ }

    var name: String {
        switch self {
        case .dienst(_, _, let name, _): name
        }
    }

    var hinweis: String {
        switch self {
        case .dienst(let kachel, let network, _, _):
            if hatBeideSeiten {
                return "Wähle die Seite, die entfernt werden soll. „Nur Web-Daten“ löscht die Web-Anmeldung und ihre "
                    + "Daten auf diesem Mac, die native Verbindung bleibt. „Nur native Anmeldung“ beendet die "
                    + "Bridge-Anmeldung und blendet ihre Chats aus; sie kommen zurück, wenn du dasselbe Konto neu "
                    + "verbindest. „Beides“ entfernt beide Seiten."
            }
            if kachel?.hatWeb == true {
                return "Die Anmeldung und alle Daten dieses Web-Kontos werden auf diesem Mac gelöscht."
            }
            let alle = kachel?.nativ?.loginID == nil
            let dienst = network?.displayName ?? "diesem Dienst"
            return "„Nur native Anmeldung abmelden“ beendet die Anmeldung bei \(dienst) und blendet die Chats "
                + (alle ? "aller Konten dieses Dienstes" : "dieses Kontos") + " aus. Sie kommen zurück, "
                + "wenn du " + (alle ? "dieselben Konten" : "dasselbe Konto") + " neu verbindest. Verlassen und "
                + "löschen kannst du sie über „Native Chats entfernen und Daten löschen …“ im Menü der Kachel."
        }
    }

    /// The deletion's own confirmation: it names the native side and says that a web side stays.
    var loeschHinweis: String {
        guard case .dienst(let kachel, let network, _, _) = self else { return "" }
        let dienst = network?.displayName ?? "diesem Dienst"
        let wer = kachel?.nativ?.loginID == nil ? "aller Konten von \(dienst)" : "dieses Kontos bei \(dienst)"
        return "Die Chats \(wer) werden verlassen und mit ihren Daten auf diesem Mac gelöscht; die Bridge-Anmeldung "
            + "endet. " + (kachel?.hatWeb == true ? "Die Web-Anmeldung dieser Kachel bleibt. " : "")
            + "Das lässt sich nicht rückgängig machen."
    }
}

private enum RailDragMode: Equatable {
    case reorder
    case merge
}

private struct AccountTile: View {
    @Environment(AppModel.self) private var model
    let account: Account
    var versatz: CGFloat = 0
    /// A contained service is drawn smaller; the row keeps its pitch.
    var groesse: CGFloat = Theme.tileSize
    /// The folder this tile lives in; VoiceOver names it after the service.
    var ordnerName: String? = nil
    /// The tile's unread number (its copies included); nil counts the session alone.
    var unread: Int? = nil
    var caption: String? = nil

    var body: some View {
        let session = model.session(for: account.id)
        RailButton(isSelected: model.selection == .account(account.id), unread: unread ?? session?.unreadCount ?? 0,
                   label: DienstKacheln.webName(account), versatz: versatz, blockID: account.id.uuidString,
                   caption: caption, ordnerName: ordnerName, kachelGroesse: groesse,
                   gedimmt: model.inbox.isEverythingSilenced()
                       || Network.allCases.first(where: { $0.serviceID == account.serviceID })
                           .map { model.inbox.isSilenced($0) } == true) {
            model.select(.account(account.id))
        } content: {
            AccountServiceTile(account: account, size: groesse)
                .opacity(session?.state == .sleeping ? 0.45 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if case .failed = session?.state {
                        Circle().fill(Theme.error).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Theme.bgRail, lineWidth: 2))
                    } else if session?.anmeldung == .abgemeldet {
                        // The service ended the session: the page shows its sign-in (#73).
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 7, weight: .heavy)).foregroundStyle(.white)
                            .frame(width: 12, height: 12)
                            .background(Circle().fill(Theme.error))
                            .overlay(Circle().stroke(Theme.bgRail, lineWidth: 2))
                            .help("Abgemeldet – Rechtsklick: Neu anmelden")
                            .accessibilityLabel("abgemeldet")
                    }
                }
                // Same corner as the web mark of a chat tile (`webMark`): the globe always sits top left, so the
                // unread count keeps the right corner (user report 9.11.2026: dot left on one tile, right on another).
                .overlay(alignment: .topLeading) {
                    Image(systemName: "globe")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(3)
                        .background(Circle().fill(Theme.bgRail))
                        .offset(x: -3)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottomLeading) {
                    if let netz = Network.allCases.first(where: { $0.serviceID == account.serviceID }),
                       model.inbox.isSilenced(netz) {
                        StummZeichen().offset(x: 3, y: -3)
                    }
                }
        }
    }
}

/// Rail entry with selection blocks and unread badge. Everything that shifts stays inside the label,
/// so the hit area remains the full row whatever the tile looks like.
struct RailButton<Content: View>: View {
    @State private var hovered = false
    let isSelected: Bool
    let unread: Int
    /// A quiet mark for unseen stories: no number, never part of the message badge.
    var statusPunkt = false
    let label: String
    /// Column offset of the design; gone in calm mode.
    var versatz: CGFloat = 0
    /// Identity of this tile in a rift.
    var blockID: String
    /// A line under the tile: the account's short name, or "alle Konten" for the whole service.
    var caption: String? = nil
    /// The folder this tile lives in; VoiceOver names it after the service.
    var ordnerName: String? = nil
    /// Picture size of the tile. A contained service is smaller than a standalone one, and its row with it.
    var kachelGroesse: CGFloat = Theme.tileSize
    /// The height the picture takes in the row when it is not the tile box or a contained service's picture: the
    /// cap of an open folder's head.
    var feldHoehe: CGFloat? = nil
    /// The head of an open folder.
    var imRahmen = false
    /// A silenced service keeps its number on the tile, but quiet: the app badge leaves it out.
    var gedimmt = false
    /// Keeps the empty caption line under a tile without a caption. Only the inbox above the rows does: a row of
    /// the rail ends with its tile then, as the raster counts it (`RailRaster.beschriftungszeile`).
    var leereZeileHalten = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }
    /// Centred in its line, a caption's baseline stands 2–2.5 pt above the line's lower edge (the font's descent),
    /// so a name read 12.5 pt above the next tile while two tiles stand 10 pt apart (#43, build 1582). Lowered by
    /// this much, the visible gap under a caption is the gap under a tile; the row keeps its height.
    private static var grundlinienVersatz: CGFloat { 2 }
    /// A contained service's row is as high as its smaller picture and its caption (`RailRaster`), so the gap to the
    /// next picture is the gap between two services.
    private var feld: CGFloat { feldHoehe ?? (kachelGroesse < 40 ? kachelGroesse : Theme.tileSize) }
    /// The caption line and its gap, or nothing for a tile without a caption (#43, build 1582: the empty line made
    /// the gap under a service 24 pt, under a folder's name 10 pt).
    private var beschriftungszeile: CGFloat {
        caption != nil || leereZeileHalten ? RailRaster.bildabstand + RailRaster.beschriftung : 0
    }
    /// Inside an open folder's frame a caption stays between the frame's side lines.
    private var beschriftungBreite: CGFloat {
        imRahmen || kachelGroesse < 40 ? RailOrdnerMasse.kachelMac + 16 : Theme.railWidth
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                content()
                    .scaleEffect(hovered && !isSelected ? 1.07 : 1)
                    .shadow(color: hovered ? Theme.cyan.opacity(0.35) : .clear, radius: 8)
                    .background { if isSelected && !ruhig { auswahlBloecke } }
                    .overlay(alignment: .topTrailing) {
                        if unread > 0 {
                            UnreadBadge(count: unread, groesse: kachelGroesse < 40 ? 15 : 18)
                                .opacity(gedimmt ? 0.45 : 1).offset(x: -2, y: 2)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if statusPunkt {
                            Circle().fill(Theme.cyan)
                                .frame(width: 7, height: 7)
                                .overlay(Circle().stroke(Theme.bgRail, lineWidth: 1.5))
                                .offset(x: 4, y: 4)
                                .accessibilityHidden(true)
                        }
                    }
                    .glitchVersatz(x: versatz)
                    .glitchBlock(id: "leiste.\(blockID)")
                    .frame(width: Theme.railWidth, height: feld)
                    .overlay(alignment: .leading) {
                        if isSelected {
                            Rectangle().fill(Theme.cyan).frame(width: 4, height: 24)
                        } else if hovered {
                            Rectangle().fill(Theme.textSecondary).frame(width: 4, height: 10)
                        }
                    }
                if beschriftungszeile > 0 {
                    Text(caption ?? "")
                        .font(.system(size: kachelGroesse < 40 ? 9 : 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? Theme.cyan : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 3)
                        .frame(width: beschriftungBreite, height: RailRaster.beschriftung)
                        .offset(y: Self.grundlinienVersatz)
                        .padding(.top, RailRaster.bildabstand)
                        .opacity(caption == nil ? 0 : 1)
                        .accessibilityHidden(true)
                }
            }
            // The full row stays the hit area: 68 pt wide, picture plus caption high. A contained service's row is
            // 46 pt high with a caption and 32 pt without, above the Mac minimum.
            .frame(width: Theme.railWidth, height: feld + beschriftungszeile)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlitchDruckStil())
        .onHover { hovered = $0 }
        .animation(ruhig ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: hovered)
        .animation(ruhig ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: isSelected)
        .help(label)
        .accessibilityLabel(zugangLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("rail.\(label)")
    }

    private var zugangLabel: String {
        var teile = [label]
        if let ordnerName { teile.append("im Ordner \(ordnerName)") }
        if unread > 0 { teile.append("\(unread) ungelesen") }
        if statusPunkt { teile.append("neue Storys") }
        return teile.joined(separator: ", ")
    }

    private var auswahlBloecke: some View {
        ZStack {
            GlitchForm.kachel(kachelGroesse).fill(Theme.magenta).glitchSichtversatz(CGSize(width: 3, height: 2))
            GlitchForm.kachel(kachelGroesse).fill(Theme.textPrimary).glitchSichtversatz(CGSize(width: -3, height: -2))
        }
        .frame(width: kachelGroesse, height: kachelGroesse)
        .allowsHitTesting(false)
    }
}

#if DEBUG
/// Debug and lab only: how often the rail's body and its `abgleich` ran. The lab start check reads them twice while
/// nothing changes; a growing count without input is an update loop.
enum RailLaborZaehler {
    static var koerper = 0
    static var abgleich = 0
    /// How often `AppModel.dienstKacheln` really built the tiles.
    static var kachelbauten = 0
}

/// Debug and lab only: body runs of the views a sync update can reach (`Scripts/sync-layouts-labor.sh`). A body that
/// runs for an update that changes nothing it shows is the waste the lab counts.
enum SyncLaborZaehler {
    static var koerper: [String: Int] = [:]
    static func zaehle(_ name: String) { koerper[name, default: 0] += 1 }
}
#endif
