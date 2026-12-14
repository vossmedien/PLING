import Foundation
import Testing
@testable import MNCore

@Suite struct MedienNeuversuchTests {
    /// "Erneut laden" must start a new attempt: the view's load task is keyed on `kennung`, and an unchanged key
    /// would leave the failed task in place.
    @Test func erneutLadenStartetEinenNeuenVersuch() {
        var versuch = MedienNeuversuch()
        #expect(versuch.kennung == 0)
        versuch.erneut()
        #expect(versuch.kennung == 1)
        versuch.erneut()
        #expect(versuch.kennung == 2)
        // Two placeholders do not share their attempts.
        let zweiter = MedienNeuversuch()
        #expect(zweiter.kennung == 0)
    }
}
