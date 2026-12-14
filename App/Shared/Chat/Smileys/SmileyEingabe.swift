import MNCore
import SwiftUI
#if os(macOS)
import AppKit
import Carbon.HIToolbox
#endif
#if os(iOS)
import UIKit
#endif

/// The conversion state of one composer field. It keeps only the last replacement, so Backspace right after it can
/// restore the typed shortcut, and the open `:name` suggestions while the user types.
@Observable
final class SmileyFeld {
    private(set) var letzte: SmileyWandler.Ersetzung?
    private(set) var vorschlaege: [EmojiVorschlag] = []
    private(set) var offenesKuerzel: String?
    private(set) var auswahl = 0

    var zeigtVorschlaege: Bool { !vorschlaege.isEmpty }

    /// Marked text of an active IME composition is never rewritten. On the iPhone the binding commits the
    /// composition first; on the Mac the field editor tells us directly.
    var imMarkiertenText: Bool {
        #if os(macOS)
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView { return textView.hasMarkedText() }
        #endif
        return false
    }

    #if os(macOS)
    /// Marked text that belongs to an input method (Japanese, Chinese, …): Return commits it and must not send.
    /// Under a plain keyboard layout marked text is a pending dead key (`´`) or an inline prediction; no input method
    /// would take Return then, and the field would end editing with the whole line selected instead (#28).
    static func imeKomposition(_ imMarkiertenText: Bool) -> Bool {
        guard imMarkiertenText,
              let quelle = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let zeiger = TISGetInputSourceProperty(quelle, kTISPropertyInputSourceType) else { return imMarkiertenText }
        let art = Unmanaged<CFString>.fromOpaque(zeiger).takeUnretainedValue()
        return !CFEqual(art, kTISTypeKeyboardLayout)
    }

    /// Marked letters are visible before SwiftUI updates the binding. Commit only
    /// the editor of the target room before reading the text for the send button.
    static func sendetext(_ text: String, aktiv: Bool, editor: NSTextView?) -> String {
        var entwurf = text
        if let editor, editor.hasMarkedText() {
            beendeMarkierung(in: editor)
            entwurf = editor.string
        }
        return aktiv ? SmileyWandler.umwandeln(entwurf, ende: true).text : entwurf
    }

    /// SwiftUI can coalesce a marking commit and the draft reset in the same event.
    /// Keep the native field in sync before the next character is typed.
    static func zeigeLeerenEntwurf(in editor: NSTextView) {
        editor.string = ""
        editor.didChangeText()
        (editor.delegate as? NSTextField)?.invalidateIntrinsicContentSize()
    }

    /// Commit pending dead keys without replacing the typed character with the newline.
    static func beendeMarkierung(in editor: NSTextView) {
        let bereich = editor.markedRange()
        let markiert = (editor.string as NSString).substring(with: bereich)
        editor.insertText(markiert, replacementRange: bereich)
        editor.inputContext?.discardMarkedText()
    }
    #endif

    /// Applies one change of the field: restores the shortcut after a Backspace, discards a stale undo as soon as
    /// anything else is typed, and converts only the shortcut directly at the caret when the change grew by one
    /// trailing boundary. Pasting, dictation and marked IME text stay untouched.
    func aendern(alt: String, neu: String, text: inout String, aktiv: Bool, imMarkiertenText: Bool) {
        switch SmileyRueckgaengig.schritt(alt: alt, neu: neu, letzte: letzte) {
        case .wiederherstellen(let kuerzel):
            letzte = nil
            vorschlaege = []
            text = kuerzel
            return
        case .verwerfen:
            letzte = nil
        case .behalten:
            break
        }
        guard aktiv, !imMarkiertenText, SmileyEingabeRegel.istAbschluss(alt: alt, neu: neu) else { return }
        let ergebnis = SmileyWandler.umwandeln(text, nurAmEnde: true)
        if ergebnis.hatErsetzt {
            letzte = ergebnis.letzte
            text = ergebnis.text
        }
    }

    /// Cmd+Z restores the shortcut of the last automatic replacement.
    func cmdZ(_ text: inout String) -> Bool {
        guard let letzte else { return false }
        self.letzte = nil
        text = letzte.rueckgaengig
        aktualisiereVorschlaege(fuer: text)
        return true
    }

    /// The short names and keywords behind a trailing `:dau`. Empty as soon as the token is closed or left.
    func aktualisiereVorschlaege(fuer text: String) {
        guard let kuerzel = SmileyWandler.offenesKuerzel(in: text) else {
            if offenesKuerzel != nil || zeigtVorschlaege || auswahl != 0 { schliesseVorschlaege() }
            return
        }
        let neu = SmileyWandler.vorschlaege(fuer: kuerzel)
        offenesKuerzel = kuerzel
        vorschlaege = neu
        auswahl = 0
    }

    /// A busy window may still show suggestions for the previous token.
    func abgleichen(mit text: String) {
        guard zeigtVorschlaege, SmileyWandler.offenesKuerzel(in: text) != offenesKuerzel else { return }
        aktualisiereVorschlaege(fuer: text)
    }

    func bewege(_ schritt: Int) {
        guard !vorschlaege.isEmpty else { return }
        auswahl = (auswahl + schritt + vorschlaege.count) % vorschlaege.count
    }

    /// Replaces `:dau` with the chosen emoji and a space, like Slack does. The suggestion is a manual pick, so it is
    /// not registered as an automatic replacement to undo.
    @discardableResult
    func uebernehme(_ vorschlag: EmojiVorschlag, in text: inout String) -> Bool {
        guard let kuerzel = offenesKuerzel,
              let bereich = text.range(of: ":" + kuerzel, options: .backwards),
              bereich.upperBound == text.endIndex else { return false }
        text.replaceSubrange(bereich, with: vorschlag.emoji + " ")
        letzte = nil
        schliesseVorschlaege()
        return true
    }

    func schliesseVorschlaege() {
        vorschlaege = []
        offenesKuerzel = nil
        auswahl = 0
    }
}

/// Attaches the automatic conversion, the `:name` suggestions and their keyboard control to a composer field. One
/// modifier for Mac and iPhone, so both follow the same rule and the same undo behaviour.
struct SmileysUmwandlung: ViewModifier {
    @Binding var text: String
    var aktiv: Bool
    /// Whether the composer field owns the keyboard focus. Only then does the Mac monitor take Return and Tab.
    var feldFokussiert: Bool = true
    /// The normal macOS chat opts into Return-to-send. Other fields, including iPhone, keep line breaks.
    var beiReturnSenden: (() -> Void)?

    @State private var feld = SmileyFeld()
    #if os(macOS)
    @State private var tasten = ComposerTasten(feldFokussiert: false)
    @State private var fenster: NSWindow?
    /// The background view behind the composer field, so the monitor can tell the composer's field editor apart from
    /// other fields in the same window.
    @State private var melder: NSView?
    @State private var monitor: Any?
    #endif

    func body(content: Content) -> some View {
        content
            .onChange(of: text) { alt, neu in
                #if os(iOS)
                // A vertical TextField has already inserted the software keyboard's newline.
                // Keep it in place, including the native selection and undo state.
                if feld.zeigtVorschlaege, !UIResponder.eingabeMarkiert(),
                   ComposerReturn.eingefuegterUmbruch(alt: alt, neu: neu) {
                    feld.abgleichen(mit: alt)
                    if feld.zeigtVorschlaege {
                        var entwurf = alt
                        if feld.uebernehme(feld.vorschlaege[feld.auswahl], in: &entwurf) {
                            text = entwurf
                            return
                        }
                    }
                }
                #endif
                feld.aendern(alt: alt, neu: neu, text: &text, aktiv: aktiv,
                             imMarkiertenText: feld.imMarkiertenText)
                feld.aktualisiereVorschlaege(fuer: text)
            }
            .onChange(of: aktiv) { _, an in
                guard !an else { return }
                feld.schliesseVorschlaege()
            }
            .overlay(alignment: .topLeading) { vorschlagsLeiste.zIndex(50) }
            #if os(macOS)
            .background(FensterMelder(melden: { ansicht in
                fenster = ansicht.window
                melder = ansicht.window == nil ? nil : ansicht
            }, aktualisiere: {
                tasten.feldFokussiert = feldFokussiert
                tasten.beiReturnSenden = beiReturnSenden
            }))
            .onChange(of: feldFokussiert, initial: true) { _, neu in
                tasten.feldFokussiert = neu
            }
            .onAppear {
                tasten.feldFokussiert = feldFokussiert
                tasten.beiReturnSenden = beiReturnSenden
                installiereMonitor()
                // The Mac composer's field appears with its chat's draft already in it (13.11.2026: the draft used
                // to arrive one step later, as a change). A draft that ends in an open `:name` shows its list.
                feld.aktualisiereVorschlaege(fuer: text)
            }
            .onDisappear(perform: entferneMonitor)
            #else
            .onKeyPress(.downArrow) { feld.bewege(1); return .handled }
            .onKeyPress(.upArrow) { feld.bewege(-1); return .handled }
            .onKeyPress(.tab) { uebernehme() }
            .onKeyPress(keys: [KeyEquivalent("b")], phases: .down) { press in
                guard press.modifiers.contains(.command), formatiereIOS(.fett) else { return .ignored }
                return .handled
            }
            .onKeyPress(keys: [KeyEquivalent("i")], phases: .down) { press in
                guard press.modifiers.contains(.command), formatiereIOS(.kursiv) else { return .ignored }
                return .handled
            }
            .onKeyPress(keys: [KeyEquivalent("x")], phases: .down) { press in
                guard press.modifiers.contains([.command, .shift]), formatiereIOS(.durchgestrichen) else { return .ignored }
                return .handled
            }
            .onKeyPress(keys: [KeyEquivalent("e"), KeyEquivalent("c")], phases: .down) { press in
                guard press.modifiers.contains([.command, .shift]) || press.modifiers.contains(.command),
                      formatiereIOS(.code) else { return .ignored }
                return .handled
            }
            .onKeyPress(keys: [.return], phases: .down) { press in
                returnGedrueckt(shift: press.modifiers.contains(.shift))
            }
            .onKeyPress(.escape) {
                guard feld.zeigtVorschlaege else { return .ignored }
                feld.schliesseVorschlaege()
                return .handled
            }
            .onKeyPress(keys: [KeyEquivalent("z")], phases: .down) { press in
                guard press.modifiers.contains(.command), feld.cmdZ(&text) else { return .ignored }
                return .handled
            }
            #endif
    }

    #if os(macOS)
    /// Keep focus live while the same window switches between chats and search fields.
    private func installiereMonitor() {
        guard monitor == nil else { return }
        let tasten = self.tasten
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === fenster else { return event }
            switch event.keyCode {
            case 48: // Tab
                guard tasten.feldFokussiert, feld.zeigtVorschlaege else { return event }
                _ = uebernehme()
                return nil
            case 36, 76: // Return
                let editor = event.window?.firstResponder as? NSTextView
                // Another text field in the window (search, …) keeps its own Return even while the flag lags.
                let composer = istComposerEditor(editor)
                let fremdesFeld = editor?.delegate is NSTextField && !composer
                let imFeld = !fremdesFeld && (tasten.feldFokussiert || composer)
                // The suggestion list may still belong to text typed before the last view update.
                if imFeld { feld.abgleichen(mit: text) }
                let kombi = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if !kombi.isEmpty && kombi != [.shift] { return event }
                switch ComposerReturn.entscheide(shift: event.modifierFlags.contains(.shift), feldFokussiert: imFeld,
                                                 vorschlaegeOffen: feld.zeigtVorschlaege,
                                                 imMarkiertenText: SmileyFeld.imeKomposition(feld.imMarkiertenText),
                                                 sendetBeiReturn: tasten.beiReturnSenden != nil && kombi.isEmpty) {
                case .vorschlagUebernehmen:
                    _ = uebernehme()
                    return nil
                case .senden:
                    if !event.isARepeat { tasten.beiReturnSenden?() }
                    return nil
                case .zeilenumbruch:
                    guard let editor else { return event }
                    if editor.hasMarkedText() { SmileyFeld.beendeMarkierung(in: editor) }
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                    return nil
                case .durchlassen:
                    return event
                }
            case 125: // Arrow down
                guard tasten.feldFokussiert, feld.zeigtVorschlaege else { return event }
                feld.bewege(1)
                return nil
            case 126: // Arrow up
                guard tasten.feldFokussiert, feld.zeigtVorschlaege else { return event }
                feld.bewege(-1)
                return nil
            case 53: // Escape
                guard feld.zeigtVorschlaege else { return event }
                feld.schliesseVorschlaege()
                return nil
            case 6 where event.modifierFlags.contains(.command): // ⌘Z
                guard tasten.feldFokussiert, feld.cmdZ(&text) else { return event }
                return nil
            case 11 where event.modifierFlags.contains(.command): // ⌘B
                guard tasten.feldFokussiert, formatiere(.fett) else { return event }
                return nil
            case 34 where event.modifierFlags.contains(.command): // ⌘I
                guard tasten.feldFokussiert, formatiere(.kursiv) else { return event }
                return nil
            case 7 where event.modifierFlags.contains([.command, .shift]): // ⌘⇧X
                guard tasten.feldFokussiert, formatiere(.durchgestrichen) else { return event }
                return nil
            case 14 where event.modifierFlags.contains(.command): // ⌘E
                guard tasten.feldFokussiert, formatiere(.code) else { return event }
                return nil
            case 8 where event.modifierFlags.contains([.command, .shift]): // ⌘⇧C
                guard tasten.feldFokussiert, formatiere(.code) else { return event }
                return nil
            default:
                return event
            }
        }
    }

    private func entferneMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        tasten.beiReturnSenden = nil
    }

    /// Whether the field editor edits the composer field: its text field lies inside the composer's background view.
    private func istComposerEditor(_ editor: NSTextView?) -> Bool {
        guard let feld = editor?.delegate as? NSTextField, feld.window != nil, let melder, melder.window === feld.window
        else { return false }
        let rahmen = melder.convert(melder.bounds, to: nil)
        return rahmen.contains(feld.convert(NSPoint(x: feld.bounds.midX, y: feld.bounds.midY), to: nil))
    }


    /// Applies one format shortcut to the selection in the real field editor and keeps it selected.
    private func formatiere(_ art: ComposerFormat.Art) -> Bool {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        let (neu, auswahl) = ComposerFormat.anwenden(art, auf: text, auswahl: textView.selectedRange())
        text = neu
        DispatchQueue.main.async { textView.setSelectedRange(auswahl) }
        return true
    }
    #endif

    #if os(iOS)
    /// Keyboard events that reach the modifier are hardware key presses.
    private func returnGedrueckt(shift: Bool) -> KeyPress.Result {
        feld.abgleichen(mit: text)
        switch ComposerReturn.entscheide(shift: shift, feldFokussiert: true,
                                         vorschlaegeOffen: feld.zeigtVorschlaege,
                                         imMarkiertenText: UIResponder.eingabeMarkiert()) {
        case .vorschlagUebernehmen: return uebernehme()
        case .senden: return .ignored
        case .zeilenumbruch:
            // UIKit may interpret insertText("\n") as another Return. Change the
            // draft at the active selection and restore the caret after the edit.
            guard let editor = UIResponder.ersterEingabeResponder() as? UITextInput,
                  let bereich = editor.selectedTextRange else { return .ignored }
            let start = editor.offset(from: editor.beginningOfDocument, to: bereich.start)
            let laenge = editor.offset(from: bereich.start, to: bereich.end)
            guard let auswahl = Range(NSRange(location: start, length: laenge), in: text) else { return .ignored }
            feld.schliesseVorschlaege()
            text.replaceSubrange(auswahl, with: "\n")
            DispatchQueue.main.async {
                guard (editor as? UIView)?.isFirstResponder == true,
                      let ende = editor.position(from: editor.beginningOfDocument, offset: start + 1) else { return }
                editor.selectedTextRange = editor.textRange(from: ende, to: ende)
            }
            return .handled
        case .durchlassen: return .ignored
        }
    }

    /// The iPhone has no field-editor handle in SwiftUI, so the shortcut reads the focused text field itself and
    /// puts the selection back after the binding change. Same rule and same markers as the Mac.
    private func formatiereIOS(_ art: ComposerFormat.Art) -> Bool {
        guard let feld = UIResponder.aktuellesTextfeld(), let bereich = feld.selectedTextRange else { return false }
        let start = feld.offset(from: feld.beginningOfDocument, to: bereich.start)
        let laenge = feld.offset(from: bereich.start, to: bereich.end)
        let (neu, auswahl) = ComposerFormat.anwenden(art, auf: text,
                                                     auswahl: NSRange(location: start, length: laenge))
        text = neu
        DispatchQueue.main.async {
            if let anfang = feld.position(from: feld.beginningOfDocument, offset: auswahl.location),
               let ende = feld.position(from: anfang, offset: auswahl.length) {
                feld.selectedTextRange = feld.textRange(from: anfang, to: ende)
            }
        }
        return true
    }
    #endif

    /// A small list above the field while the user types `:dau`. The tap targets carry stable identifiers for the lab.
    @ViewBuilder private var vorschlagsLeiste: some View {
        if feld.zeigtVorschlaege {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(feld.vorschlaege.enumerated()), id: \.element.id) { index, vorschlag in
                    Button { uebernehme(vorschlag) } label: {
                        HStack(spacing: 8) {
                            Text(vorschlag.emoji).font(.system(size: 16))
                            Text(vorschlag.beschriftung)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5)
                            .fill(index == feld.auswahl ? Theme.selection : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Vorschlag \(vorschlag.beschriftung)")
                    .accessibilityIdentifier("composer.smiley.vorschlag.\(index)")
                }
            }
            .padding(4)
            .frame(width: 210)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .offset(y: -CGFloat(feld.vorschlaege.count) * 34 - 10)
            .transition(.opacity)
        }
    }

    private func uebernehme() -> KeyPress.Result {
        guard let vorschlag = feld.vorschlaege.indices.contains(feld.auswahl)
                ? feld.vorschlaege[feld.auswahl] : nil else { return .ignored }
        return feld.uebernehme(vorschlag, in: &text) ? .handled : .ignored
    }

    private func uebernehme(_ vorschlag: EmojiVorschlag) {
        _ = feld.uebernehme(vorschlag, in: &text)
    }
}

extension View {
    /// Multiline fields without smiley suggestions (assistant and quick reply).
    func umbruchImNachrichtenfeld(beiReturnSenden: (() -> Void)? = nil) -> some View {
        #if os(macOS)
        onKeyPress(keys: [.return], phases: .down) { press in
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                  !SmileyFeld.imeKomposition(editor.hasMarkedText()) else { return .ignored }
            let kombi = press.modifiers.intersection([.command, .option, .control, .shift])
            guard kombi.isEmpty || kombi == [.shift] else { return .ignored }
            if editor.hasMarkedText() { SmileyFeld.beendeMarkierung(in: editor) }
            if kombi.isEmpty, let beiReturnSenden {
                beiReturnSenden()
                return .handled
            }
            editor.insertText("\n", replacementRange: editor.selectedRange())
            return .handled
        }
        #else
        self
        #endif
    }

    /// Automatic smiley conversion plus `:name` suggestions for a composer field.
    func smileysUmwandeln(_ text: Binding<String>, aktiv: Bool, feldFokussiert: Bool = true,
                           beiReturnSenden: (() -> Void)? = nil) -> some View {
        modifier(SmileysUmwandlung(text: text, aktiv: aktiv, feldFokussiert: feldFokussiert,
                                   beiReturnSenden: beiReturnSenden))
    }
}

#if os(macOS)
/// Reports a view once it is attached to a window (or leaves it), so a key monitor can stay in that window only.
struct FensterMelder: NSViewRepresentable {
    let melden: (NSView) -> Void
    var aktualisiere: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = MelderView()
        view.melden = melden
        aktualisiere?()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        aktualisiere?()
    }

    final class MelderView: NSView {
        var melden: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            melden?(self)
        }
    }
}
#endif

#if os(iOS)
/// Finds the text field that currently owns the keyboard, so a hardware format shortcut can use its selection.
private extension UIResponder {
    static func aktuellesTextfeld() -> UITextField? {
        for szene in UIApplication.shared.connectedScenes {
            guard let fensterSzene = szene as? UIWindowScene else { continue }
            for fenster in fensterSzene.windows {
                if let treffer = fenster.erstesTextfeld() { return treffer }
            }
        }
        return nil
    }

    /// The view that really owns the keyboard. SwiftUI's vertical composer field is a `UITextView`, so a search for
    /// `UITextField` alone misses it and the composer would treat every Return as if the field were not focused.
    static func ersterEingabeResponder() -> UIView? {
        for szene in UIApplication.shared.connectedScenes {
            guard let fensterSzene = szene as? UIWindowScene else { continue }
            for fenster in fensterSzene.windows {
                if let treffer = fenster.ersteEingabe() { return treffer }
            }
        }
        return nil
    }

    /// Whether the field that owns the keyboard is in an input-method composition. Return belongs to the input
    /// method until it commits, so the composer must not take that key.
    static func eingabeMarkiert() -> Bool {
        (ersterEingabeResponder() as? UITextInput)?.markedTextRange != nil
    }
}

private extension UIView {
    func ersteEingabe() -> UIView? {
        if isFirstResponder, self is UITextInput { return self }
        for kind in subviews {
            if let treffer = kind.ersteEingabe() { return treffer }
        }
        return nil
    }

    func erstesTextfeld() -> UITextField? {
        if let feld = self as? UITextField, feld.isFirstResponder { return feld }
        for kind in subviews {
            if let treffer = kind.erstesTextfeld() { return treffer }
        }
        return nil
    }
}
#endif
