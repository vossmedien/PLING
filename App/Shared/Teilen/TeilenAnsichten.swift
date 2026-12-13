import Contacts
import CoreLocation
import MapKit
import MNCore
import MNMatrix
import SwiftUI

// MARK: - Anhängen-Menü

/// The entries of the paperclip menu on Mac, built from the same capability rules as the cards. The lab shows
/// the same view, so the screenshot is the menu the composer opens.
public struct AnhangMenue: View {
    let netzwerk: Network
    let bridge: BridgeRoomFeatures?
    var onDatei: () -> Void = {}
    var onArt: (TeilenArt) -> Void = { _ in }

    public init(netzwerk: Network, bridge: BridgeRoomFeatures?, onDatei: @escaping () -> Void = {},
                onArt: @escaping (TeilenArt) -> Void = { _ in }) {
        self.netzwerk = netzwerk
        self.bridge = bridge
        self.onDatei = onDatei
        self.onArt = onArt
    }

    public var body: some View {
        Button { onDatei() } label: { Label("Datei oder Bild", systemImage: "doc") }
        Divider()
        ForEach(TeilenArt.allCases) { art in
            let faehigkeit = TeilenKatalog.faehigkeit(art, netzwerk: netzwerk, bridge: bridge)
            Button { onArt(art) } label: { Label(art.titel, systemImage: art.symbol) }
                .disabled(!faehigkeit.senden)
                .help(faehigkeit.empfehlung)
        }
    }
}

// MARK: - Gemeinsame Bausteine

/// A small heading above a card, so a contact, a place and a poll read as one family.
private struct TeilenKopf: View {
    let symbol: String
    let titel: String
    var farbe: Color = Theme.cyan

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(titel).font(.system(size: 10, weight: .heavy, design: .monospaced))
        }
        .foregroundStyle(farbe)
    }
}

/// One line of a received contact or a poll option, with a quiet divider that survives both themes.
private struct TeilenZeile: View {
    let symbol: String?
    let text: String
    var mono = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 14) }
            Text(text)
                .font(.system(size: 13, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Kontakt aus einem empfangenen Anhang

/// Reads the decrypted vCard of a received contact message and shows the card. Until the file is there the
/// card shows the name from the file name, so the row never looks empty.
public struct KontaktAusAnhangAnsicht: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let name: String
    @State private var karte: Kontaktkarte?
    @State private var geladen = false
    @State private var hinweis: String?

    public init(message: ChatMessage, conversation: ConversationModel, name: String) {
        self.message = message
        self.conversation = conversation
        self.name = name
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            KontaktKarteAnsicht(name: name, karte: karte, conversation: conversation, message: message) { karte in
                Task { hinweis = await KontaktZugriff.speichere(karte) }
            }
            if let hinweis {
                Text(hinweis).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .task {
            guard !geladen else { return }
            geladen = true
            guard case .file(let dateiname) = message.kind else { return }
            // The pinned SDK cannot stream a media fetch; an undeclared size would mean an unbounded download.
            guard KontaktAnhang.darfLaden(deklariert: message.mediaSize) else {
                hinweis = message.mediaSize == nil
                    ? "Die Kontaktkarte nennt keine Größe und wird nicht geladen."
                    : "Die Kontaktkarte ist zu groß (über \(Kontaktkarte.maxBytes / 1024) KB) und wird nicht geladen."
                return
            }
            // The declared size is checked again by the loader, and the real file size before it is persisted;
            // a sender that lies about `info.size` is caught by the second line.
            do {
                let url = try await conversation.medienDatei(
                    for: message,
                    fileName: dateiname.isEmpty ? "\(name).vcf" : dateiname,
                    maxBytes: Int64(Kontaktkarte.maxBytes))
                defer { try? FileManager.default.removeItem(at: url) }
                guard let daten = kleineDatei(url) else { return }
                guard let text = String(data: daten, encoding: .utf8) else { return }
                karte = Kontaktkarte.karte(aus: text)
            } catch MedienFehler.zuGross {
                hinweis = "Die Kontaktkarte ist zu groß (über \(Kontaktkarte.maxBytes / 1024) KB) und wird nicht geladen."
            } catch {
                hinweis = "Die Kontaktkarte konnte nicht geladen werden."
            }
        }
    }

    /// Reads at most the card's byte budget plus one byte. A file larger than the budget is refused before the
    /// parser sees it, so an unbounded vCard never becomes an unbounded string.
    private func kleineDatei(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let daten = (try? handle.read(upToCount: Kontaktkarte.maxBytes + 1)) ?? Data()
        return daten.count > Kontaktkarte.maxBytes ? nil : daten
    }
}

// MARK: - Kontaktkarte (empfangen)

/// A received vCard as a card: name, number, mail and the two actions that make sense without the service's
/// own app. The vCard is read from the decrypted attachment; until it is there the card shows the file name.
public struct KontaktKarteAnsicht: View {
    let name: String
    let karte: Kontaktkarte?
    let conversation: ConversationModel
    let message: ChatMessage
    /// Called when the user wants the card in the address book.
    var onHinzufuegen: ((Kontaktkarte) -> Void)?
    @Environment(\.openURL) private var openURL

    public init(name: String, karte: Kontaktkarte?, conversation: ConversationModel, message: ChatMessage,
                onHinzufuegen: ((Kontaktkarte) -> Void)? = nil) {
        self.name = name
        self.karte = karte
        self.conversation = conversation
        self.message = message
        self.onHinzufuegen = onHinzufuegen
    }

    private var angezeigterName: String {
        let roh = karte?.name.isEmpty == false ? karte!.name : name
        let sauber = Fremdtext.saeubere(roh, grenze: Fremdtext.kontaktGrenze)
        return sauber.isEmpty ? "Kontakt" : sauber
    }

    private var angezeigteFirma: String {
        Fremdtext.saeubere(karte?.organisation ?? "", grenze: Fremdtext.kontaktGrenze)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TeilenKopf(symbol: "person.crop.circle.fill", titel: "KONTAKT")
            HStack(spacing: 10) {
                Circle()
                    .fill(Theme.cyan.opacity(0.16))
                    .frame(width: 42, height: 42)
                    .overlay(Text(monogramm).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.cyan))
                VStack(alignment: .leading, spacing: 2) {
                    Text(angezeigterName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    if !angezeigteFirma.isEmpty {
                        Text(angezeigteFirma).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if let karte {
                ForEach(karte.telefon.prefix(3), id: \.self) { nummer in
                    TeilenZeile(symbol: "phone.fill", text: nummer, mono: true)
                }
                ForEach(karte.email.prefix(2), id: \.self) { adresse in
                    TeilenZeile(symbol: "envelope.fill", text: adresse)
                }
                if karte.telefonWeitere > 0 {
                    Text("und \(karte.telefonWeitere) weitere \(karte.telefonWeitere == 1 ? "Nummer" : "Nummern")")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if karte.emailWeitere > 0 {
                    Text("und \(karte.emailWeitere) weitere \(karte.emailWeitere == 1 ? "Adresse" : "Adressen")")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            } else {
                Text("Karte wird geladen …").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    aktionen
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    aktionen
                }
            }
        }
        .padding(10)
        .frame(minWidth: 240, maxWidth: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("kontakt.karte")
    }

    /// The two actions the card offers; a horizontal row falls back to a column when the card is narrow.
    @ViewBuilder private var aktionen: some View {
        if let karte, !karte.istLeer {
            Button {
                onHinzufuegen?(karte)
            } label: {
                Label("Zu Kontakten", systemImage: "person.crop.circle.badge.plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("kontakt.hinzufuegen")
        }
        if let nummer = karte?.telefon.first, !nummer.isEmpty {
            Button {
                // The bridge has no "open chat with this number"; the system Messages app does. It is named
                // in the help text so nobody expects the bridge to carry it.
                let sauber = nummer.filter { $0.isNumber || $0 == "+" }
                if let url = URL(string: "sms:\(sauber)") { openURL(url) }
            } label: {
                Label("Nachricht schreiben", systemImage: "message")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Öffnet die Nachrichten-App dieses Geräts mit dieser Nummer.")
            .accessibilityIdentifier("kontakt.nachricht")
        }
    }

    private var monogramm: String {
        let teile = angezeigterName.split(separator: " ").prefix(2)
        let buchstaben = teile.compactMap { $0.first }.map(String.init).joined()
        return buchstaben.isEmpty ? "?" : buchstaben.uppercased()
    }
}

// MARK: - Standortkarte (empfangen)

/// A received `m.location` as a map with a pin. A tap opens Apple Maps; the coordinate stays readable for
/// clients that only carry the text fallback.
public struct StandortKarteAnsicht: View {
    let geoURI: String
    let beschreibung: String
    @Environment(\.openURL) private var openURL

    public init(geoURI: String, beschreibung: String = "") {
        self.geoURI = geoURI
        self.beschreibung = beschreibung
    }

    private var punkt: GeoPunkt? { GeoPunkt.parse(geoURI) }

    /// The description comes from another account: cleaned and capped once, then used for the pin, the caption
    /// and the Maps label alike, so all three show the same text.
    private var anzeige: String { Fremdtext.saeubere(beschreibung, grenze: Fremdtext.standortGrenze) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            TeilenKopf(symbol: "mappin.and.ellipse", titel: "STANDORT")
            if let punkt {
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: punkt.breite, longitude: punkt.laenge),
                    span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))) {
                    Marker(anzeige.isEmpty ? "Standort" : anzeige,
                           coordinate: CLLocationCoordinate2D(latitude: punkt.breite, longitude: punkt.laenge))
                        .tint(Theme.cyan)
                }
                .frame(width: 280, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay {
                    Button {
                        if let url = punkt.kartenURL(titel: anzeige) { openURL(url) }
                    } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Standort in Karten öffnen")
                }
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        if let url = punkt.kartenURL(titel: anzeige) { openURL(url) }
                    } label: {
                        Label("In Karten öffnen", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.bgElevated.opacity(0.92)))
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .accessibilityIdentifier("standort.karten")
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let url = punkt.kartenURL(titel: anzeige) { openURL(url) }
                }
                .accessibilityIdentifier("standort.karte")
                if !anzeige.isEmpty {
                    Text(anzeige).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                }
                Text(punkt.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
            } else {
                Text(anzeige.isEmpty ? "Standort" : anzeige)
                    .font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                Text("Der Standort lässt sich aus dieser Nachricht nicht als Karte lesen.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(10)
        .frame(minWidth: 240, maxWidth: 320, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
    }
}

// MARK: - Umfragekarte (empfangen)

/// A poll with its options, the own vote and the results. Results of an undisclosed poll stay hidden until the
/// reader voted (or the poll ended); the voted state is always visible so "Stimme ändern" works.
public struct UmfrageKarteAnsicht: View {
    let message: ChatMessage
    let conversation: ConversationModel
    /// Ending needs `m.poll.end`; the caller passes the room's capability.
    let beendenErlaubt: Bool
    @State private var fehler: String?

    public init(message: ChatMessage, conversation: ConversationModel, beendenErlaubt: Bool = false) {
        self.message = message
        self.conversation = conversation
        self.beendenErlaubt = beendenErlaubt
    }

    private var umfrage: Umfrage? { message.umfrage }
    private var eigene: [String] { umfrage?.eigeneStimmen(conversation.eigeneID) ?? [] }
    private var beendet: Bool { umfrage?.istBeendet() ?? false }
    private var sichtbar: Bool { umfrage?.ergebnisseSichtbar(fuer: conversation.eigeneID) ?? true }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                TeilenKopf(symbol: "chart.bar.doc.horizontal.fill", titel: "UMFRAGE")
                Spacer(minLength: 4)
                if beendet {
                    Text("BEENDET").font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.line))
                        .foregroundStyle(Theme.textSecondary)
                } else if let umfrage, umfrage.verdeckt {
                    Image(systemName: "eye.slash").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                        .help("Ergebnisse bleiben verborgen, bis du abgestimmt hast.")
                }
            }
            if let umfrage {
                Text(umfrage.frage).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 5) {
                    ForEach(umfrage.optionen) { option in
                        Zeile(option: option, umfrage: umfrage)
                    }
                }
                HStack(spacing: 6) {
                    Text(umfrage.mehrfach ? "Mehrfachauswahl · höchstens \(umfrage.maxAuswahl)" : "Eine Antwort")
                    if umfrage.abstimmende > 0, sichtbar {
                        Text("· \(umfrage.abstimmende) \(umfrage.abstimmende == 1 ? "Stimme" : "Stimmen")")
                    }
                    Spacer(minLength: 0)
                    if let fehler {
                        Text(fehler).foregroundStyle(Theme.error)
                    }
                }
                .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                if sichtbar == false {
                    Text("Die Ergebnisse siehst du, sobald du abgestimmt hast.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                }
                if beendenErlaubt, message.isOwn, !beendet {
                    Button("Umfrage beenden") {
                        Task { await conversation.endPoll(message) }
                    }
                    .buttonStyle(.borderless).font(.system(size: 11, weight: .semibold))
                    .accessibilityIdentifier("umfrage.beenden")
                }
            } else {
                Text(message.body.isEmpty ? "Umfrage" : message.body)
                    .font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
            }
        }
        .padding(10)
        .frame(minWidth: 260, maxWidth: 360, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .accessibilityIdentifier("umfrage.karte")
    }

    private func Zeile(option: Umfrage.Option, umfrage: Umfrage) -> some View {
        let gewaehlt = eigene.contains(option.id)
        let zahl = umfrage.stimmenzahl(option.id)
        let anteil = umfrage.anteil(option.id)
        return Button {
            fehler = nil
            switch umfrage.stimmwechsel(option.id, eigene: eigene) {
            case .auswahl(let neu):
                if neu != eigene {
                    Task { await conversation.votePoll(message, optionID: option.id) }
                }
            case .zuViele(let max):
                fehler = "Höchstens \(max)"
            case .beendet:
                fehler = "Beendet"
            }
        } label: {
            ZStack(alignment: .leading) {
                if sichtbar, umfrage.abstimmende > 0 {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Theme.cyan.opacity(gewaehlt ? 0.22 : 0.10))
                            .frame(width: max(6, geo.size.width * anteil))
                    }
                }
                HStack(spacing: 7) {
                    Image(systemName: gewaehlt ? (umfrage.mehrfach ? "checkmark.square.fill" : "largecircle.fill.circle")
                                               : (umfrage.mehrfach ? "square" : "circle"))
                        .font(.system(size: 12))
                        .foregroundStyle(gewaehlt ? Theme.cyan : Theme.textSecondary)
                    Text(option.text).font(.system(size: 13, weight: gewaehlt ? .semibold : .regular))
                        .foregroundStyle(Theme.textPrimary).lineLimit(2)
                    Spacer(minLength: 4)
                    if sichtbar, umfrage.abstimmende > 0 {
                        Text("\(zahl)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.bgElevated))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(gewaehlt ? Theme.cyan.opacity(0.7) : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(beendet)
        .opacity(beendet ? 0.85 : 1)
        .accessibilityLabel("\(option.text)\(gewaehlt ? ", gewählt" : "")")
        .accessibilityIdentifier("umfrage.option.\(option.id)")
    }
}

// MARK: - Kontakt auswählen und senden

/// Reads the address book only when the sheet opens and asks for access on first use. Fields can be removed
/// before sending: a phone number or a mail address leaves the app only when its switch is on.
public struct KontaktSendenAnsicht: View {
    let onSenden: (Kontaktkarte) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var zugriff: Zugriff = .unbekannt
    @State private var kontakte: [KontaktEintrag] = []
    @State private var suche = ""
    @State private var gewaehlt: KontaktEintrag?
    @State private var mitName = true
    @State private var mitTelefon = true
    @State private var mitMail = true
    @State private var mitFirma = true
    @State private var sendet = false
    @State private var fehler: String?

    public init(onSenden: @escaping (Kontaktkarte) async -> Bool) {
        self.onSenden = onSenden
    }

    enum Zugriff { case unbekannt, erlaubt, verweigert, fehler(String) }

    public var body: some View {
        VStack(spacing: 0) {
            Kopf(titel: gewaehlt == nil ? "Kontakt senden" : "Kontakt prüfen") {
                if gewaehlt != nil { gewaehlt = nil } else { dismiss() }
            }
            Divider().overlay(Theme.line)
            inhalt
            Divider().overlay(Theme.line)
            fuss
        }
        .frame(minWidth: 380, idealWidth: 420, minHeight: 420, idealHeight: 520)
        .background(Theme.bgBase)
        .task {
            guard case .unbekannt = zugriff else { return }
            zugriff = await KontaktZugriff.frage()
            if case .erlaubt = zugriff { kontakte = KontaktZugriff.laden() }
        }
    }

    @ViewBuilder private var inhalt: some View {
        switch zugriff {
        case .unbekannt:
            ProgressView("Adressbuch wird geöffnet …").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .verweigert:
            VStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").font(.system(size: 28)).foregroundStyle(Theme.textSecondary)
                Text("Kein Zugriff aufs Adressbuch").font(.system(size: 14, weight: .semibold))
                Text("Erlaube den Zugriff in den Systemeinstellungen unter Datenschutz & Sicherheit → Kontakte. Pling liest nur den Kontakt, den du auswählst, und sendet nur die Felder, die du stehen lässt.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
        case .fehler(let text):
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.error).padding(20)
        case .erlaubt:
            if let kontakt = gewaehlt { felder(kontakt) } else { liste }
        }
    }

    private var liste: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                TextField("Kontakt suchen", text: $suche).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
            .padding(.horizontal, 12).padding(.top, 8)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(gefiltert) { kontakt in
                        Button { gewaehlt = kontakt } label: {
                            HStack(spacing: 10) {
                                Circle().fill(Theme.cyan.opacity(0.14)).frame(width: 30, height: 30)
                                    .overlay(Text(monogramm(kontakt)).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.cyan))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(kontakt.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                                    if let nummer = kontakt.karte.telefon.first {
                                        Text(nummer).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("kontakt.auswahl.\(kontakt.id)")
                    }
                    if gefiltert.isEmpty {
                        Text("Kein Kontakt gefunden.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary).padding(12)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }

    private func felder(_ kontakt: KontaktEintrag) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Circle().fill(Theme.cyan.opacity(0.16)).frame(width: 44, height: 44)
                        .overlay(Text(monogramm(kontakt)).font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.cyan))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kontakt.name).font(.system(size: 15, weight: .semibold))
                        if !kontakt.karte.organisation.isEmpty {
                            Text(kontakt.karte.organisation).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Text("Diese Felder gehen mit:").font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                Schalter(text: kontakt.name, wert: $mitName, symbol: "person")
                ForEach(kontakt.karte.telefon, id: \.self) { nummer in
                    Schalter(text: nummer, wert: $mitTelefon, symbol: "phone", mono: true)
                }
                ForEach(kontakt.karte.email, id: \.self) { adresse in
                    Schalter(text: adresse, wert: $mitMail, symbol: "envelope")
                }
                if !kontakt.karte.organisation.isEmpty {
                    Schalter(text: kontakt.karte.organisation, wert: $mitFirma, symbol: "building.2")
                }
                if kontakt.karte.telefon.isEmpty, kontakt.karte.email.isEmpty {
                    Text("Dieser Kontakt hat keine Nummer und keine Mailadresse; es geht nur der Name.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if let fehler { Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var gefiltert: [KontaktEintrag] {
        let q = suche.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return kontakte }
        return kontakte.filter { $0.name.lowercased().contains(q) || $0.karte.telefon.contains { $0.contains(q) } }
    }

    private var fuss: some View {
        HStack {
            if gewaehlt == nil {
                Text("\(kontakte.count) Kontakte").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            } else {
                Button("Zurück") { gewaehlt = nil }.buttonStyle(.borderless)
            }
            Spacer()
            if gewaehlt != nil {
                Button(sendet ? "Wird gesendet …" : "Senden") { sende() }
                    .buttonStyle(.borderedProminent).tint(Theme.cyan)
                    .disabled(sendet || !hatEtwasGewaehlt)
                    .accessibilityIdentifier("kontakt.senden")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var hatEtwasGewaehlt: Bool {
        guard let kontakt = gewaehlt else { return false }
        return (mitName && !kontakt.name.isEmpty) || (mitTelefon && !kontakt.karte.telefon.isEmpty)
            || (mitMail && !kontakt.karte.email.isEmpty) || (mitFirma && !kontakt.karte.organisation.isEmpty)
    }

    private func sende() {
        guard let kontakt = gewaehlt else { return }
        fehler = nil
        var karte = Kontaktkarte()
        if mitName { karte.vorname = kontakt.karte.vorname; karte.nachname = kontakt.karte.nachname }
        if mitTelefon { karte.telefon = kontakt.karte.telefon }
        if mitMail { karte.email = kontakt.karte.email }
        if mitFirma { karte.organisation = kontakt.karte.organisation }
        if karte.istLeer {
            fehler = "Ohne Name, Nummer und Mail bleibt kein Kontakt übrig."
            return
        }
        sendet = true
        Task {
            if await onSenden(karte) {
                sendet = false
                dismiss()
            } else {
                sendet = false
                fehler = "Der Kontakt konnte nicht gesendet werden."
            }
        }
    }

    private func monogramm(_ kontakt: KontaktEintrag) -> String {
        let buchstaben = kontakt.name.split(separator: " ").prefix(2).compactMap { $0.first }.map(String.init).joined()
        return buchstaben.isEmpty ? "?" : buchstaben.uppercased()
    }
}

private struct Schalter: View {
    let text: String
    @Binding var wert: Bool
    let symbol: String
    var mono = false

    var body: some View {
        Toggle(isOn: $wert) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 14)
                Text(text).font(.system(size: 13, design: mono ? .monospaced : .default)).foregroundStyle(Theme.textPrimary)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }
}

private struct Kopf: View {
    let titel: String
    let schliessen: () -> Void

    var body: some View {
        HStack {
            Text(titel).font(.system(size: 14, weight: .semibold))
            Spacer()
            Button(action: schliessen) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                .accessibilityLabel("Schließen")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

/// One address-book entry with the fields this app may send.
struct KontaktEintrag: Identifiable, Hashable {
    let id: String
    let name: String
    let karte: Kontaktkarte
}

/// Address book access and reading. Every call is gated by the system's permission; the app reads only what the
/// send sheet needs, and only the chosen entry leaves the device.
enum KontaktZugriff {
    static func frage() async -> KontaktSendenAnsicht.Zugriff {
        let store = CNContactStore()
        do {
            let erlaubt = try await store.requestAccess(for: .contacts)
            return erlaubt ? .erlaubt : .verweigert
        } catch {
            return .fehler("Das Adressbuch ließ sich nicht öffnen: \(error.localizedDescription)")
        }
    }

    static func laden() -> [KontaktEintrag] {
        let store = CNContactStore()
        let schluessel = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                          CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactIdentifierKey]
        let anfrage = CNContactFetchRequest(keysToFetch: schluessel as [CNKeyDescriptor])
        anfrage.sortOrder = .userDefault
        var eintraege: [KontaktEintrag] = []
        do {
            try store.enumerateContacts(with: anfrage) { kontakt, _ in
                let name = [kontakt.givenName, kontakt.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let anzeige = name.isEmpty ? kontakt.organizationName : name
                guard !anzeige.isEmpty else { return }
                let karte = Kontaktkarte(
                    vorname: kontakt.givenName,
                    nachname: kontakt.familyName,
                    telefon: kontakt.phoneNumbers.map { $0.value.stringValue },
                    email: kontakt.emailAddresses.map { $0.value as String },
                    organisation: kontakt.organizationName)
                eintraege.append(KontaktEintrag(id: kontakt.identifier, name: anzeige, karte: karte))
            }
        } catch {
            return []
        }
        return eintraege.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Writes a received card into the address book, asking for access first. The sentence says exactly what happened.
    static func speichere(_ karte: Kontaktkarte) async -> String {
        let store = CNContactStore()
        do {
            guard try await store.requestAccess(for: .contacts) else {
                return "Kein Zugriff aufs Adressbuch. Erlaube ihn in den Systemeinstellungen."
            }
            let neuer = CNMutableContact()
            neuer.givenName = karte.vorname
            neuer.familyName = karte.nachname
            neuer.organizationName = karte.organisation
            neuer.phoneNumbers = karte.telefon.map {
                CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
            }
            neuer.emailAddresses = karte.email.map {
                CNLabeledValue(label: CNLabelWork, value: $0 as NSString)
            }
            let anfrage = CNSaveRequest()
            anfrage.add(neuer, toContainerWithIdentifier: nil)
            try store.execute(anfrage)
            return "„\(karte.name)“ steht jetzt in den Kontakten."
        } catch {
            return "Der Kontakt ließ sich nicht speichern: \(error.localizedDescription)"
        }
    }
}

// MARK: - Standort wählen und senden

/// The current position (only while the sheet is open) or a point tapped on the map, with a preview before sending.
public struct StandortSendenAnsicht: View {
    let onSenden: (GeoPunkt, String) async -> Bool
    /// Opened by a shortcut (A-41): asks for the current position at once instead of waiting for the button.
    let ortetSofort: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var holfer = StandortHolfer()
    @State private var punkt: GeoPunkt?
    @State private var beschreibung = ""
    @State private var kamera: MapCameraPosition = .automatic
    @State private var sendet = false
    @State private var fehler: String?

    public init(ortetSofort: Bool = false, onSenden: @escaping (GeoPunkt, String) async -> Bool) {
        self.ortetSofort = ortetSofort
        self.onSenden = onSenden
    }

    public var body: some View {
        VStack(spacing: 0) {
            Kopf(titel: "Standort senden") { dismiss() }
            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        holfer.frageStandort()
                    } label: {
                        Label(holfer.laeuft ? "Standort wird gesucht …" : "Aktueller Standort",
                              systemImage: "location.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(holfer.laeuft)
                    .accessibilityIdentifier("standort.aktuell")
                    if let text = holfer.fehler {
                        Text(text).font(.system(size: 11)).foregroundStyle(Theme.error)
                    }
                    Spacer(minLength: 0)
                }
                MapReader { leser in
                    Map(position: $kamera) {
                        if let punkt {
                            Marker(beschreibung.isEmpty ? "Standort" : beschreibung,
                                   coordinate: CLLocationCoordinate2D(latitude: punkt.breite, longitude: punkt.laenge))
                                .tint(Theme.cyan)
                        }
                    }
                    .onTapGesture { ort in
                        if let koordinate = leser.convert(ort, from: .local),
                           let neu = GeoPunkt(breite: koordinate.latitude, laenge: koordinate.longitude) {
                            punkt = neu
                        }
                    }
                    .frame(height: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    .accessibilityIdentifier("standort.waehlen")
                }
                Text(punkt == nil ? "Tippe auf die Karte, um einen Punkt zu wählen."
                                  : "Punkt: \(punkt!.text)")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                TextField("Beschreibung (optional), z. B. „Treffpunkt“", text: $beschreibung)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
                    .accessibilityIdentifier("standort.beschreibung")
                if let fehler { Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error) }
            }
            .padding(12)
            Divider().overlay(Theme.line)
            HStack {
                Spacer()
                Button(sendet ? "Wird gesendet …" : "Senden") { sende() }
                    .buttonStyle(.borderedProminent).tint(Theme.cyan)
                    .disabled(punkt == nil || sendet)
                    .accessibilityIdentifier("standort.senden")
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .frame(minWidth: 380, idealWidth: 440, minHeight: 430, idealHeight: 520)
        .background(Theme.bgBase)
        .onChange(of: holfer.standort) { _, neu in
            // The user asked for the current place: it replaces a point picked on the map, also when it is the
            // same coordinate as before (the helper clears its value before every request).
            guard let neu else { return }
            punkt = neu
            kamera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: neu.breite, longitude: neu.laenge),
                                                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        }
        .onAppear { if ortetSofort { holfer.frageStandort() } }
        .onDisappear { holfer.beende() }
    }

    private func sende() {
        guard let punkt else { return }
        sendet = true
        fehler = nil
        Task {
            if await onSenden(punkt, beschreibung) {
                sendet = false
                dismiss()
            } else {
                sendet = false
                fehler = "Der Standort konnte nicht gesendet werden."
            }
        }
    }
}

/// One `CLLocationManager` per open sheet. It asks for "while using" only and stops as soon as the sheet closes;
/// the coordinate never leaves the app until the user taps Senden.
@MainActor @Observable
final class StandortHolfer: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var standort: GeoPunkt?
    var laeuft = false
    var fehler: String?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func frageStandort() {
        fehler = nil
        laeuft = true
        // A repeated tap must replace the pin even when the fix is identical: clear first, the delegate fills it.
        standort = nil
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            laeuft = false
            fehler = "Standortzugriff nicht erlaubt. Systemeinstellungen → Datenschutz & Sicherheit → Standortdienste."
        default:
            manager.requestLocation()
        }
    }

    func beende() {
        manager.stopUpdatingLocation()
        laeuft = false
    }

    /// The status as the pure rule sees it.
    private var freigabe: StandortFreigabe {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: .erlaubt
        case .denied, .restricted: .verweigert
        default: .unbekannt
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // The manager stays on the main actor; only the value of the status crosses into the task.
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                // Only a tap on "Aktueller Standort" starts a fix. The callback also fires when the sheet opens
                // with a permission already granted; locating then would send nothing, but would still reveal
                // the position to the app without the user asking.
                if StandortRegel.startetOrtung(laeuft: self.laeuft, freigabe: self.freigabe) {
                    self.manager.requestLocation()
                }
            case .denied, .restricted:
                if self.laeuft { self.fehler = "Standortzugriff nicht erlaubt." }
                self.laeuft = false
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let ort = locations.last else { return }
        let punkt = GeoPunkt(breite: ort.coordinate.latitude, laenge: ort.coordinate.longitude)
        Task { @MainActor in
            self.standort = punkt
            self.laeuft = false
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.laeuft = false
            self.fehler = "Der Standort ließ sich nicht ermitteln."
        }
    }
}

// MARK: - Umfrage erstellen

/// Question, 2…12 answers, multiple choice and – where the service takes it – hidden results.
public struct UmfrageErstellenAnsicht: View {
    let netzwerk: Network
    let bridge: BridgeRoomFeatures?
    let onSenden: (String, [String], Bool, Bool) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var frage = ""
    @State private var optionen = ["", ""]
    @State private var mehrfach = false
    @State private var verdeckt = false
    @State private var sendet = false
    @State private var fehler: String?

    public init(netzwerk: Network, bridge: BridgeRoomFeatures?,
                onSenden: @escaping (String, [String], Bool, Bool) async -> Bool) {
        self.netzwerk = netzwerk
        self.bridge = bridge
        self.onSenden = onSenden
    }

    private var maxOptionen: Int { TeilenKatalog.maxOptionen(netzwerk, bridge: bridge) }
    private var verdecktErlaubt: Bool {
        bridge?.pollHiddenVotes ?? TeilenKatalog.kannVerdeckteUmfrage(netzwerk)
    }

    public var body: some View {
        VStack(spacing: 0) {
            Kopf(titel: "Umfrage erstellen") { dismiss() }
            Divider().overlay(Theme.line)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Frage", text: $frage, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
                        .accessibilityIdentifier("umfrage.frage")
                    Text("Antworten").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                    ForEach(optionen.indices, id: \.self) { index in
                        HStack(spacing: 6) {
                            Circle().fill(Theme.bgElevated).frame(width: 22, height: 22)
                                .overlay(Text("\(index + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary))
                            TextField("Antwort \(index + 1)", text: $optionen[index])
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.bgElevated))
                                .accessibilityIdentifier("umfrage.option.feld.\(index)")
                            if optionen.count > 2 {
                                Button { optionen.remove(at: index) } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(Theme.textSecondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Antwort \(index + 1) entfernen")
                            }
                        }
                    }
                    if optionen.count < maxOptionen {
                        Button {
                            optionen.append("")
                        } label: {
                            Label("Antwort hinzufügen", systemImage: "plus.circle")
                        }
                        .buttonStyle(.borderless).font(.system(size: 12, weight: .semibold))
                        .accessibilityIdentifier("umfrage.option.hinzufuegen")
                    }
                    Toggle("Mehrere Antworten möglich", isOn: $mehrfach)
                        .toggleStyle(.switch).controlSize(.small)
                        .accessibilityIdentifier("umfrage.mehrfach")
                    if verdecktErlaubt {
                        Toggle("Ergebnisse erst nach der Abgabe zeigen", isOn: $verdeckt)
                            .toggleStyle(.switch).controlSize(.small)
                    } else {
                        Text("\(netzwerk.displayName) überträgt verdeckte Umfragen nicht; die Ergebnisse sind sofort sichtbar.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    Text("Bis zu \(maxOptionen) Antworten; die Bridge gibt die Umfrage an \(netzwerk.displayName) weiter.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    if let fehler { Text(fehler).font(.system(size: 12)).foregroundStyle(Theme.error) }
                }
                .padding(14)
            }
            Divider().overlay(Theme.line)
            HStack {
                Spacer()
                Button(sendet ? "Wird gesendet …" : "Umfrage senden") { sende() }
                    .buttonStyle(.borderedProminent).tint(Theme.cyan)
                    .disabled(sendet || frage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("umfrage.senden")
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .frame(minWidth: 380, idealWidth: 440, minHeight: 460, idealHeight: 560)
        .background(Theme.bgBase)
    }

    private func sende() {
        let sauber = optionen.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let problem = Umfrage.pruefe(frage: frage, optionen: sauber, maxAuswahl: mehrfach ? max(2, sauber.count) : 1) {
            fehler = problem.rawValue
            return
        }
        sendet = true
        fehler = nil
        Task {
            if await onSenden(frage, sauber, mehrfach, verdecktErlaubt && verdeckt) {
                sendet = false
                dismiss()
            } else {
                sendet = false
                fehler = "Die Umfrage konnte nicht gesendet werden."
            }
        }
    }
}
