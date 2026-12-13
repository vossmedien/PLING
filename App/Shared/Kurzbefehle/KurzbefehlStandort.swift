import MNIntents
import MNMatrix
import SwiftUI

/// A-41: the open chat takes a "Standort senden" request from a shortcut once and shows the app's own sheet. The
/// sheet locates only while it is open and sends only after the tap on Senden, so the usage text stays true.
private struct KurzbefehlStandortBlatt: ViewModifier {
    let roomID: String
    let senden: (GeoPunkt, String) async -> Bool
    @State private var zeigt = false

    func body(content: Content) -> some View {
        content
            .onChange(of: KurzbefehlAuftraege.shared.standortRaum, initial: true) {
                if KurzbefehlAuftraege.shared.nimmStandort(fuer: roomID) { zeigt = true }
            }
            .sheet(isPresented: $zeigt) { StandortSendenAnsicht(ortetSofort: true, onSenden: senden) }
    }
}

extension View {
    func kurzbefehlStandort(roomID: String, senden: @escaping (GeoPunkt, String) async -> Bool) -> some View {
        modifier(KurzbefehlStandortBlatt(roomID: roomID, senden: senden))
    }
}
