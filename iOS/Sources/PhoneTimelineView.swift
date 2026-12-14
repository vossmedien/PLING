import MNCore
import MNMatrix
import SwiftUI
import UIKit

/// Cheap change signal for the row block in the chat: a new row changes the count, a replaced newest row changes
/// the id. Comparing the whole row array in every body pass would cost O(rows) in a chat with 10 000 rows.
private struct PhoneReihenStand: Equatable {
    let anzahl: Int
    let neueste: String?
    /// Delivery order: an older page and a live message change both, and only this signal tells them apart.
    let gelieferteAnzahl: Int
    let neuesteGeliefert: String?
}

/// Combined scroll-geometry snapshot for `PhoneTimelineView` so SwiftUI runs one observer per scroll frame instead of three.
private struct PhoneScrollGeometrie: Equatable {
    let unten: CGFloat
    let ungefuellt: Bool
    let sichtbareHoehe: CGFloat
    let lage: ChatFolgen.Lage

    init(_ geometrie: ScrollGeometry) {
        unten = geometrie.contentSize.height - geometrie.visibleRect.maxY
        ungefuellt = ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: geometrie.contentSize.height,
                                                  sichtbar: geometrie.visibleRect.height)
        sichtbareHoehe = geometrie.visibleRect.height
        lage = ChatFolgen.Lage(geometrie)
    }
}

/// Isolated timeline for the iPhone chat: observes only `conversation` and scroll/focus state — never `eingabe` and
/// never `inbox.rooms`.
struct PhoneTimelineView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var ruhigeBewegung
    /// The shared viewer: an attachment's tap opens it, its long press opens the reactions (Nachtrag 2).
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?
    @GlitchFensterAktiv private var fensterAktiv

    let conversation: ConversationModel
    let createdHere: Bool
    let focusEventID: String?
    let blasenAnker: BlasenAnkerSpeicher
    let bruecke: PhoneChatBruecke
    @Binding var fokusOffen: Bool
    @Binding var scrollTarget: String?
    let reaktionsregel: (ChatMessage) -> Reaktionsregel
    let onAntworte: (ChatMessage) -> Void
    let onOeffneOverlay: (ChatMessage, Nachrichtengruppe) -> Void
    let onReagiere: (String, ChatMessage) -> Void
    let onZuNeuesten: () -> Void
    let onInfoFuer: (ChatMessage) -> Void

    /// The message a notification led to has been laid out; the jump may stop.
    @State private var fokusErreicht = false
    /// Briefly tinted after the jump.
    @State private var hervorgehoben: String?
    /// One announcement per open chat, not one per re-layout.
    @State private var fokusAngesagt = false
    /// Real width of the message column; the album shrinks with it instead of using the screen width.
    @State private var spaltenBreite: CGFloat = 0
    @State private var nutzerRollt = false
    /// Messages that just arrived while this chat was open; their text builds up once.
    @State private var bewegung: Set<String> = []
    /// Row ids of the last snapshot, so history paging and the first load are no arrivals.
    @State private var letzteZeilen: [String] = []
    /// The one rule for the end of the chat (ChatEnde, shared with the Mac): whether it follows its newest message,
    /// decided from the scroll position, and what the jump button counts.
    @State private var ende = ChatEnde()
    /// Keeps the topmost visible row in place while the reader holds the position (`Leseanker`).
    @State private var anker = Leseankerstand()
    /// Where the chat stands when it opens (`ChatStartposition`, shared with the Mac).
    @State private var start = ChatStartposition()
    @State private var markenkorrektur = 0
    /// The model `start` decided for. „Zu den neuesten Nachrichten“ swaps the model inside this view: the live chat
    /// that replaces the detached window opens like any chat, at its marker or its end.
    @State private var startModell: ObjectIdentifier?
    /// Distance from the content end to the really visible area, used while the newest row is not laid out.
    @State private var inhaltUnten: CGFloat = 0
    /// The loaded rows do not fill the visible area: nothing to scroll, so older pages load without a scroll.
    @State private var ungefuellt = false
    /// The jump button after its delay (ChatSichtbarkeit.knopfVerzoegerung).
    @State private var knopfSichtbar = false
    @State private var sprung = 0
    /// Message that just left the composer; its bubble edges fly in once.
    @State private var ankunftID: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !conversation.reachedStart {
                        ProgressView().frame(maxWidth: .infinity).padding(8)
                            // Only while the reader scrolls up, or while the rows cannot be scrolled at all
                            // (ChatSichtbarkeit.aelterLaden); at open this must not page the history.
                            .task(id: "\(conversation.rows.count)-\(conversation.isLoadingOlder)-\(nutzerRollt)-\(ungefuellt)") {
                                // A failed page does not retry by itself: offline, the task would page again at once forever.
                                guard ChatSichtbarkeit.sentinelLaedt(nutzerRollt: nutzerRollt, ungefuellt: ungefuellt,
                                                                     seiteGescheitert: conversation.aeltereSeiteGescheitert) else { return }
                                ende.aeltereSeite(unten: inhaltUnten)
                                await conversation.loadOlder()
                            }
                    }
                    if conversation.reachedStart, !conversation.isLoadingOlder {
                        // The same wording as on the Mac: an empty bridged room says why, a bridged room
                        // at its start says that older messages are not on the server.
                        if conversation.zeilen.isEmpty {
                            Text(ChatLeertext.text(network: conversation.summary?.network,
                                                   createdHere: createdHere,
                                                   language: conversation.overviewLanguage))
                                .font(.footnote).foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(20)
                                .accessibilityIdentifier("chat.kein-verlauf")
                        } else if let anfang = ChatLeertext.anfang(network: conversation.summary?.network,
                                                                   createdHere: createdHere,
                                                                   language: conversation.overviewLanguage) {
                            Text(anfang)
                                .font(.caption).foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 8)
                                .accessibilityIdentifier("chat.verlauf-anfang")
                                .onAppear { laborFolgen("anfang-hinweis") }
                        }
                    }
                    ForEach(conversation.albumZeilen) { eintrag in
                        switch eintrag.inhalt {
                        case .einzeln(let zeile):
                            rowView(zeile)
                                .id(zeile.id)
                                .leseankerZeile(zeile.id, anker)
                                .onAppear { merkeFokusErreicht(zeile.row) }
                        case .album(let gruppe, let zeile):
                            let albumGruppe = zeile.gruppe ?? TimelineGruppierung.info(fuer: gruppe.nachrichten[0], vorherige: nil)
                            let eigene = gruppe.nachrichten.last?.angezeigtEigen ?? false
                            // The album stretches its row; an own album's arrow stands at the album, not the row.
                            let albumAnfang = max(0, spaltenBreite - PhoneAlbumBubble.albumBreite(spaltenBreite: spaltenBreite)
                                                    - AlbumRasterLayout.kontur)
                            PhoneAlbumBubble(nachrichten: gruppe.nachrichten, gruppe: zeile.gruppe,
                                             conversation: conversation, spaltenBreite: spaltenBreite)
                                .background {
                                    if let letzte = gruppe.nachrichten.last {
                                        BlasenAnker(id: letzte.id, speicher: blasenAnker)
                                    }
                                }
                                // The album is one row: the same pointer bar as a single message, on its
                                // last picture (the one that carries reactions and caption).
                                .overlay(alignment: eigene ? .topTrailing : .topLeading) {
                                    if let letzte = gruppe.nachrichten.last {
                                        PhoneHoverLeiste(zeileID: zeile.id, message: letzte,
                                                         conversation: conversation, blasenAnker: nil,
                                                         reaktionsregel: reaktionsregel,
                                                         onReagiere: { onReagiere($0, letzte) },
                                                         onAlle: { onOeffneOverlay(letzte, albumGruppe) })
                                    }
                                }
                                .modifier(HoverRegelModifier(zeile: zeile.id, conversation: conversation))
                                .modifier(AntwortWischModifier(aktiv: gruppe.nachrichten.last?.eventID != nil,
                                                               onAntwort: {
                                                                   if let letzte = gruppe.nachrichten.last {
                                                                       onAntworte(letzte)
                                                                   }
                                                               },
                                                               eigen: eigene, freiraum: PhoneConversationView.zeilenEinzug,
                                                               pfeilAnfang: albumAnfang))
                                .zeilenrand(fuer: albumGruppe,
                                            reaktionen: !(gruppe.nachrichten.last?.reactions.isEmpty ?? true))
                                .id(zeile.id)
                                .leseankerZeile(zeile.id, anker)
                                .onAppear { merkeFokusErreicht(gruppe) }
                                .background {
                                    ForEach(gruppe.nachrichten.dropFirst(), id: \.id) { message in
                                        Color.clear.frame(width: 1, height: 1).id(message.id)
                                    }
                                }
                        }
                    }
                    if let tipp = conversation.tippText {
                        TippBlase(text: tipp).id("tippt")
                    }
                    ForEach(conversation.ausgang.sichtbare(conversation.roomID, rows: conversation.rows)) { eintrag in
                        PhoneSendeZeile(eintrag: eintrag, conversation: conversation)
                            .id("sende-\(eintrag.id.uuidString)")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { spaltenBreite = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, neu in spaltenBreite = neu }
                    }
                }
                .padding(.horizontal, PhoneConversationView.zeilenEinzug).padding(.vertical, 8)
                .background(alignment: .top) {
                    LesepositionHaltenPhone(stand: anker, haelt: ende.haelt).frame(width: 0, height: 0)
                        .onChange(of: ObjectIdentifier(conversation), initial: true) { nativLesen() }
                }
                // A short chat stands at the bottom by layout, not through an alignment anchor (`verlaufUnten`).
                .verlaufUnten()
                // The anchor rule measures rows in the whole content, spacer included (`Leseankerstand.raum`).
                .coordinateSpace(.named(Leseankerstand.raum))
            }
            // The same anchors as on the Mac: opens at the end, a size change keeps the offset and the shared
            // anchor rule keeps the read row in place (`Leseanker`); a following chat is kept at its end below.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(nil, for: .sizeChanges)
            .onScrollGeometryChange(for: PhoneScrollGeometrie.self) { PhoneScrollGeometrie($0) } action: { alt, neu in
                let initial = alt == neu
                if initial || alt.unten != neu.unten {
                    inhaltUnten = neu.unten
                    sichtbarkeitAktualisieren(unten: neu.unten)
                }
                if initial || alt.ungefuellt != neu.ungefuellt {
                    ungefuellt = neu.ungefuellt
                }
                if initial || alt.lage != neu.lage {
                    start.bewegung(versatz: neu.lage.versatz - alt.lage.versatz, wachstum: neu.lage.inhalt - alt.lage.inhalt)
                    // UIKit moves the offset for the keyboard before SwiftUI lays out: no reader scrolled away here.
                    if ende.folgt && !nutzerRollt && neu.sichtbareHoehe + ChatFolgen.ruhe < alt.sichtbareHoehe {
                        ende.ansEnde()
                        proxy.scrollTo("bottom", anchor: .bottom)
                    } else if ende.lage(neu.lage, neueste: conversation.rows.last?.id), !conversation.isFocused,
                       !(conversation.startetAnMarke && conversation.markeAusstehend) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            .onChange(of: sprung) { proxy.scrollTo("bottom", anchor: .bottom) }
            .glitchScrollwaechter()
            // A row sliding under a resting pointer keeps no bar; only the reader's own gesture counts.
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    conversation.zeilenauswahl.gescrollt()
                }
            }
            .background {
                ZStack {
                    ThemeChatMuster()
                    GlitchSchlieren()
                    GlitchRissLinien()
                    GlitchLichtband()
                }
            }
            // The lazy stack also estimates row heights in a read chat. Settle at its end on open (#95). Rows that do not
            // fill the view have no other place: SwiftUI scrolls them past their end for a marker at the top (#107).
            .modifier(ChatAmEndeHalten(aktiv: conversation.focusEventID == nil && !conversation.isFocused,
                                       offen: start.offen, zeilen: conversation.rows.count, proxy: proxy,
                                       ziel: conversation.startetAnMarke && !ungefuellt ? "read-marker" : "bottom",
                                       anker: conversation.startetAnMarke && !ungefuellt ? .top : .bottom,
                                       korrektur: markenkorrektur, chat: ObjectIdentifier(conversation),
                                       amEnde: .constant(false), nutzerRollt: $nutzerRollt, leserUebernimmt: {
                                           start.abschliessen()
                                           Task { await conversation.leserUebernimmt() }
                                       },
                                       gehalten: {
                                           guard conversation.startetAnMarke else { ende.ansEnde(); return }
                                           start.gelandet()
                                           sichtbarkeitAktualisieren()
                                           if !conversation.amEndeSichtbar { ende.loslassen() }
                                           conversation.markeErreicht()
                                       }))
            .overlay(alignment: .bottom) {
                if knopfSichtbar, !conversation.isFocused {
                    SprungZurNeuesten(neue: ende.neue { conversation.neueNachrichten(ab: $0) }) { springeAnsEnde() }
                        .padding(.bottom, 12)
                        .shadow(radius: 6)
                        .transition(.opacity)
                }
            }
            .task(id: ende.knopfZeigen(unten: inhaltUnten, nutzerRollt: nutzerRollt)) {
                // The button waits a moment and fades in: a short nudge up or a growing row must not flash it.
                let zeigen = ende.knopfZeigen(unten: inhaltUnten, nutzerRollt: nutzerRollt)
                if zeigen {
                    try? await Task.sleep(for: ChatSichtbarkeit.knopfVerzoegerung)
                    if Task.isCancelled { return }
                }
                withAnimation(.easeOut(duration: 0.18)) { knopfSichtbar = zeigen }
            }
            .onAppear {
                // Back into the chat that stayed open: `open()` does not run again. Whether the newest row is
                // visible is decided by the measurement alone.
                if phase == .active, conversation.focusEventID == (fokusOffen ? focusEventID : nil) {
                    Task { await conversation.markRead() }
                }
            }
            .task(id: "fokus-\(conversation.rows.count)") {
                // Rows arrive in batches and the lazy stack only lays out what it reaches, so the jump repeats
                // per batch until the message is there, instead of a single `scrollTo` that can land nowhere.
                // The read receipt waits for the landing (`fokusGelandet`): before it the list stands at
                // its bottom anchor while older pages load.
                guard conversation.focusEventID != nil, !conversation.sprungAufgegeben, !nutzerRollt else { return }
                if fokusErreicht { await conversation.fokusGelandet(); return }
                var rundenNachErreichen = 0
                for _ in 0..<40 {
                    if nutzerRollt || conversation.sprungAufgegeben || Task.isCancelled { return }
                    if let zeile = fokusZeile() { proxy.scrollTo(zeile, anchor: .center) }
                    if fokusErreicht {
                        rundenNachErreichen += 1
                        if rundenNachErreichen >= 3 {
                            await conversation.fokusGelandet()
                            return
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
            .overlay(alignment: .bottom) {
                if conversation.isFocused {
                    Button {
                        fokusOffen = false
                        onZuNeuesten()
                    } label: {
                        Label("Zu den neuesten Nachrichten", systemImage: "arrow.down.to.line")
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().fill(Theme.cyan))
                    }
                    .buttonStyle(.plain).padding(.bottom, 10)
                    .accessibilityIdentifier("timeline.jumpLatest")
                }
            }
            // A chat reopened from its remembered rows is built with them: no change of rows to decide on.
            .onAppear { entscheideStart() }
            .onChange(of: conversation.startetAnMarke) { entscheideStart() }
            .onChange(of: PhoneReihenStand(anzahl: conversation.rows.count, neueste: conversation.rows.last?.id,
                                           gelieferteAnzahl: conversation.geliefert.count,
                                           neuesteGeliefert: conversation.geliefert.last?.id)) { alt, neu in
                if startModell == ObjectIdentifier(conversation), conversation.startetAnMarke,
                   start.markeVerschoben(vorher: alt.gelieferteAnzahl, jetzt: neu.gelieferteAnzahl,
                                        letzteVorher: alt.neuesteGeliefert, letzteJetzt: neu.neuesteGeliefert,
                                        nutzerRollt: nutzerRollt) {
                    ende.loslassen()
                    markenkorrektur += 1
                }
                entscheideStart()
                let angekommen = NeueNachrichtenRegel.eingetroffen(vorher: letzteZeilen,
                                                                  jetzt: conversation.geliefert)
                letzteZeilen = conversation.geliefert.map(\.id)
                if !angekommen.isEmpty, conversation.imVordergrund, !GlitchSystem.shared.tipptGerade {
                    bewegung.formUnion(angekommen)
                    Task {
                        try? await Task.sleep(for: .milliseconds(900))
                        bewegung.subtract(angekommen)
                    }
                }
                // An own message always brings the chat to its end, even from far above. A direct PUT send
                // creates no local echo; its remembered event id counts as this device's message.
                if ende.zeilen(neuesteVorher: alt.neueste, jetzt: conversation.rows,
                               eigeneEreignisse: conversation.eigeneEreignisse) {
                    nutzerRollt = false
                    start.abschliessen()
                    conversation.markeErreicht()
                    sprung += 1
                }
                if bruecke.sendeErwartet, case .message(let last)? = conversation.rows.last, last.isOwn {
                    bruecke.sendeErwartet = false
                    ankunftID = last.id
                }
                // Only a row that really arrived: the swap into the detached window replaces every row.
                if !angekommen.isEmpty {
                    GlitchSystem.shared.nachrichtEingegangen(fensterLebendig: fensterAktiv)
                }
                // Layout, a glitch frame or a growing row may settle a moment after the id changes: re-measure once.
                Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    sichtbarkeitAktualisieren()
                }
                // Only what the user can actually see counts as read (bridges forward receipts to senders).
                if phase == .active { Task { await conversation.markRead() } }
            }
            .onChange(of: phase) { _, neu in
                if neu == .active { Task { await conversation.markRead() } }
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                start.abschliessen()
                ende.loslassen()
                proxy.zeigeImChat(target, in: conversation) { sichtbarkeitAktualisieren() }
                scrollTarget = nil
            }
            #if DEBUG
            // Lab only: a photographed state without a UI test. `MN_DEBUG_HOCH` scrolls away from the end like a reader,
            // no automatic follow (row `MN_DEBUG_HOCH_ZEILE`); `MN_DEBUG_INFO` opens the reader list of the newest own message.
            .task(id: "labor-foto-\(conversation.rows.count)") {
                let env = ProcessInfo.processInfo.environment
                guard env["MN_DEBUG_HOCH"] == "1" || env["MN_DEBUG_INFO"] == "1" || env["MN_DEBUG_ANIMATION"] == "1" else { return }
                try? await Task.sleep(for: .seconds(2))
                if env["MN_DEBUG_HOCH"] == "1", conversation.rows.count > 8,
                   let alt = conversation.rows.first(where: { $0.id == env["MN_DEBUG_HOCH_ZEILE"] })
                       ?? conversation.rows.dropLast(min(25, conversation.rows.count - 1)).last {
                    start.abschliessen(); ende.loslassen()
                    proxy.scrollTo(alt.id, anchor: .top)
                }
                if env["MN_DEBUG_INFO"] == "1",
                   let eigene = conversation.rows.reversed().compactMap({ row -> ChatMessage? in
                       if case .message(let message) = row, message.isOwn, !message.readBy.isEmpty { return message }
                       return nil
                   }).first {
                    onInfoFuer(eigene)
                }
                if env["MN_DEBUG_ANIMATION"] == "1",
                   let letzte = conversation.rows.last(where: { row in
                       if case .message(let message) = row { return !message.angezeigtEigen }
                       return false
                   }) {
                    bewegung.insert(letzte.id)
                }
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .messingnoZeigeImChat)) { note in
                if let id = note.object as? String { scrollTarget = id }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ zeile: ChatZeile) -> some View {
        switch zeile.row {
        case .day(let date):
            Text(date.dayLabel).font(.caption).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10).padding(.vertical, 3).background(Capsule().fill(Theme.bgSurface))
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        case .readMarker:
            HStack(spacing: 8) {
                Rectangle().fill(Theme.cyan.opacity(0.4)).frame(height: 1)
                Text(conversation.newMessagesLabel ?? "Neue Nachrichten")
                    .font(.caption2.weight(.semibold)).foregroundStyle(Theme.cyan).fixedSize()
                    .accessibilityIdentifier("timeline.newMessages")
                Rectangle().fill(Theme.cyan.opacity(0.4)).frame(height: 1)
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(conversation.newMessagesLabel ?? "Neue Nachrichten")
        case .message(let message):
            let gruppe = zeile.gruppe ?? TimelineGruppierung.info(fuer: message, vorherige: nil)
            VStack(alignment: message.angezeigtEigen ? .trailing : .leading, spacing: NachrichtenDarstellung.nameAbstand) {
                if gruppe.zeigtAbsender {
                    Text(message.senderName).font(.caption.bold())
                        .foregroundStyle(Color.dynamisch(ChatAkzent.farbe(fuer: message.senderID)))
                        .glitchTextGrund()
                }
                PhoneNachrichtBlase(message: message, gruppe: gruppe, conversation: conversation,
                                    animiert: bewegung.contains(message.id), ankunft: message.id == ankunftID)
                    .background {
                        if hervorhebung(message) {
                            RoundedRectangle(cornerRadius: 16).fill(Theme.cyan.opacity(0.14)).padding(-4)
                                .accessibilityIdentifier("chat.fokus")
                        }
                    }
                    // Size only for iPad hover placement (does not fire while scrolling); global rect is queried on
                    // demand via `BlasenAnker` only when the long-press overlay opens.
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { groesse in
                        blasenAnker.groessen[message.id] = groesse
                    }
                    .background(BlasenAnker(id: message.id, speicher: blasenAnker))
                    // Long press and tap in one exclusive gesture: a hold opens the overlay above the chat, a
                    // quick tap opens the viewer of an attachment. Separate onTap/onLongPress modifiers would let
                    // the long press swallow the tap (Nachtrag 2).
                    .gesture(
                        LongPressGesture(minimumDuration: 0.35)
                            .onEnded { _ in onOeffneOverlay(message, gruppe) }
                            .exclusively(before: TapGesture().onEnded {
                                if PhoneNachrichtBlase.isMedia(message) { medien?.oeffnen(message, in: conversation) }
                            })
                    )
                    // After the bubble's gesture: holding a chip names who reacted instead of opening the overlay (#106).
                    .reaktionsAbzeichen(message, eigen: message.angezeigtEigen, in: conversation)
                    // iPad with a pointer: the same bar as on the Mac, with the same delay, placement and grace
                    // (HoverRegelModifier, HoverLeisteHalter). Touch never produces a hover event, so an iPhone
                    // keeps the long press alone.
                    .overlay(alignment: leistenAusrichtung(message)) {
                        PhoneHoverLeiste(zeileID: message.id, message: message,
                                         conversation: conversation, blasenAnker: blasenAnker,
                                         reaktionsregel: reaktionsregel,
                                         onReagiere: { onReagiere($0, message) },
                                         onAlle: { onOeffneOverlay(message, gruppe) })
                    }
                    .modifier(HoverRegelModifier(zeile: message.id, conversation: conversation))
                    // VoiceOver reaches both gestures as actions on the message's own elements.
                    .accessibilityAction(named: "Antworten") { onAntworte(message) }
                    .accessibilityAction(named: "Reagieren") { onOeffneOverlay(message, gruppe) }
                    #if DEBUG
                    // Lab only: opens this row's overlay the way a long press does, e.g. `MN_DEBUG_OVERLAY=e2`.
                    .task(id: "lab-overlay-\(message.id)") {
                        guard ProcessInfo.processInfo.environment["MN_DEBUG_OVERLAY"] == message.id else { return }
                        try? await Task.sleep(for: .seconds(2.5))
                        onOeffneOverlay(message, gruppe)
                    }
                    #endif
            }
            // The swipe modifier lays the row out full width itself (gesture over the whole row) and, for an own
            // bubble, keeps the arrow at the bubble instead of the row's edge.
            .modifier(AntwortWischModifier(aktiv: message.eventID != nil, onAntwort: { onAntworte(message) },
                                           eigen: message.angezeigtEigen, freiraum: PhoneConversationView.zeilenEinzug,
                                           laborVersatz: laborWischVersatz(message)))
            .anrufHinweis(message, room: conversation.summary)
            .padding(.top, NachrichtenDarstellung.oben(fuer: gruppe))
            .padding(.bottom, NachrichtenDarstellung.unten(fuer: gruppe, reaktionen: !message.reactions.isEmpty))
        }
    }

    private func leistenAusrichtung(_ message: ChatMessage) -> Alignment {
        let breite = blasenAnker.groessen[message.id]?.width ?? 0
        return message.angezeigtEigen || breite >= Leistenlage.breite ? .topTrailing : .topLeading
    }

    private func fokusZeile() -> String? {
        guard let fokus = conversation.focusEventID else { return nil }
        return conversation.rows.first { if case .message(let m) = $0 { m.eventID == fokus } else { false } }?.id
    }

    /// Hides the button as soon as the newest row lies inside the really visible area (composer and keyboard
    /// excluded by `visibleRect`) and shows it only while content remains below.
    private func sichtbarkeitAktualisieren(unten gemessenesUnten: CGFloat? = nil) {
        // When SwiftUI's geometry handler just delivered a fresh distance, trust it over pre-scroll scroll-view
        // bounds; deferred and native-scroll checks keep reading the native scroll view first (issue #26).
        let unten = gemessenesUnten ?? anker.sichtUnten() ?? inhaltUnten
        let sichtbar = ChatSichtbarkeit.neuesteSichtbar(unten: unten)
        if conversation.amEndeSichtbar != sichtbar { conversation.amEndeSichtbar = sichtbar }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_GEOMETRIE"] == "1" {
            print("labor.sichtbarkeit sichtbar=\(sichtbar) unten=\(unten) swiftui=\(inhaltUnten)")
        }
        #endif
        if sichtbar, phase == .active { Task { await conversation.markRead() } }
    }

    private func nativLesen() {
        anker.gerollt = { [weak anker, weak conversation] in
            guard let anker, let conversation, let unten = anker.sichtUnten() else { return }
            let sichtbar = ChatSichtbarkeit.neuesteSichtbar(unten: unten)
            guard sichtbar != conversation.amEndeSichtbar else { return }
            conversation.amEndeSichtbar = sichtbar
            if sichtbar, UIApplication.shared.applicationState == .active { Task { await conversation.markRead() } }
        }
    }

    private func merkeFokusErreicht(_ row: TimelineRow) {
        if case .message(let message) = row { merkeFokusErreicht(AlbumGruppe([message])) }
    }

    private func merkeFokusErreicht(_ gruppe: AlbumGruppe) {
        guard !fokusErreicht, let fokus = conversation.focusEventID,
              FokusZeitleiste.landetAuf(gruppe, fokus: fokus, aufgegeben: conversation.sprungAufgegeben) else { return }
        fokusErreicht = true
        hervorgehoben = fokus
        if !fokusAngesagt {
            fokusAngesagt = true
            UIAccessibility.post(notification: .announcement, argument: "Mitteilung geöffnet")
        }
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard hervorgehoben == fokus else { return }
            if ruhigeBewegung { hervorgehoben = nil } else { withAnimation(.easeOut(duration: 0.6)) { hervorgehoben = nil } }
        }
    }

    private func hervorhebung(_ message: ChatMessage) -> Bool {
        guard let eventID = message.eventID else { return false }
        if eventID == hervorgehoben { return true }
        return eventID == conversation.focusEventID && !conversation.fromNotification
    }

    private func entscheideStart() {
        if startModell != ObjectIdentifier(conversation) {
            startModell = ObjectIdentifier(conversation)
            start = ChatStartposition()
        }
        switch start.zeilen(leer: conversation.rows.isEmpty, fokus: conversation.focusEventID != nil,
                            startetAnMarke: conversation.startetAnMarke) {
        case .ansEnde:
            ende.ansEnde()
            sprung += 1
        case .loslassen:
            ende.loslassen()
        case .nichts:
            break
        }
    }

    private func springeAnsEnde() {
        nutzerRollt = false
        start.abschliessen()
        conversation.markeErreicht()
        ende.ansEnde()
        sprung += 1
    }

    /// Lab only (`MN_DEBUG_WISCH=<Textstück>:<Punkte>`): one row stands in a fixed swipe state for the picture.
    private func laborWischVersatz(_ message: ChatMessage) -> CGFloat? {
        #if DEBUG
        guard let wert = ProcessInfo.processInfo.environment["MN_DEBUG_WISCH"],
              let trenner = wert.lastIndex(of: ":"), let punkte = Double(wert[wert.index(after: trenner)...]),
              message.body.contains(wert[..<trenner]) else { return nil }
        return CGFloat(punkte)
        #else
        return nil
        #endif
    }
}
