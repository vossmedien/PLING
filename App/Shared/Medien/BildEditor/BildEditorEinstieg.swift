import MNCore
import SwiftUI

/// One picture on its way into the editor: the attachment as it stands now, the original behind it and the layers
/// of an earlier edit, so editing again continues instead of drawing over a flattened copy.
struct BildEditorAuftrag: Identifiable {
    let id = UUID()
    let aktuell: URL
    let original: URL
    var start = BildBearbeitung()
}

extension View {
    /// Presents the editor for an order: full screen on the iPhone, a large sheet on the Mac.
    func bildEditor(_ auftrag: Binding<BildEditorAuftrag?>, kopieHinweis: Bool = false,
                    onFertig: @escaping (BildEditorAuftrag, BildEditorErgebnis) -> Void) -> some View {
        #if os(iOS)
        fullScreenCover(item: auftrag) { eintrag in
            BildEditorBlatt.fuer(eintrag, auftrag: auftrag, kopieHinweis: kopieHinweis, onFertig: onFertig)
        }
        #else
        sheet(item: auftrag) { eintrag in
            BildEditorBlatt.fuer(eintrag, auftrag: auftrag, kopieHinweis: kopieHinweis, onFertig: onFertig)
        }
        #endif
    }
}

extension BildEditorBlatt {
    fileprivate static func fuer(_ eintrag: BildEditorAuftrag, auftrag: Binding<BildEditorAuftrag?>, kopieHinweis: Bool,
                                 onFertig: @escaping (BildEditorAuftrag, BildEditorErgebnis) -> Void) -> BildEditorBlatt {
        BildEditorBlatt(url: eintrag.original, originalname: eintrag.original.lastPathComponent, start: eintrag.start,
                        kopieHinweis: kopieHinweis) { ergebnis in
            auftrag.wrappedValue = nil
            onFertig(eintrag, ergebnis)
        } onAbbrechen: {
            auftrag.wrappedValue = nil
        }
    }
}

/// Whether a file can be edited, asked once per file: the answer opens the file, and views ask on every pass.
@MainActor
enum BildBearbeitbar {
    private static var bekannt: [URL: Bool] = [:]

    static func ist(_ url: URL) -> Bool {
        if let antwort = bekannt[url] { return antwort }
        if bekannt.count > 200 { bekannt.removeAll() }
        let antwort = BildExport.istBearbeitbar(url)
        bekannt[url] = antwort
        return antwort
    }
}

/// The pen button of an attachment row.
struct BildBearbeitenKnopf: View {
    /// Only one row carries ⌘E.
    var kuerzel = true
    let aktion: () -> Void

    var body: some View {
        Button(action: aktion) {
            Image(systemName: "pencil.tip.crop.circle").font(.system(size: 17))
                .foregroundStyle(Theme.cyan)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #else
                .frame(minWidth: 26, minHeight: 26)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(kuerzel ? KeyboardShortcut("e", modifiers: .command) : nil)
        .help(kuerzel ? "Bild bearbeiten (⌘E)" : "Bild bearbeiten")
        .accessibilityLabel("Bild bearbeiten")
        .accessibilityIdentifier("anhang.bearbeiten")
    }
}
