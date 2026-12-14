import Foundation
import Testing
@testable import MNMatrix

@Suite struct NachrichtStatusTests {
    @Test func gesendetIstEinHakenOhneQuittung() {
        #expect(NachrichtStatus.ableiten(sendeZustand: .sent, hatEreignis: true, leser: 0) == .gesendet)
    }

    @Test func zugestelltNurMitEigenemSignal() {
        #expect(NachrichtStatus.ableiten(sendeZustand: .sent, hatEreignis: true, leser: 0, zugestellt: true) == .zugestellt)
        // No signal: Matrix has no delivery receipt, so the message stays at one check.
        #expect(NachrichtStatus.ableiten(sendeZustand: .sent, hatEreignis: true, leser: 0) == .gesendet)
    }

    @Test func gelesenSchlaegtZugestellt() {
        #expect(NachrichtStatus.ableiten(sendeZustand: .sent, hatEreignis: true, leser: 2, zugestellt: true) == .gelesen)
    }

    @Test func fehlschlagUndUnterwegs() {
        #expect(NachrichtStatus.ableiten(sendeZustand: .failed, hatEreignis: true, leser: 0) == .fehlgeschlagen)
        #expect(NachrichtStatus.ableiten(sendeZustand: .sending, hatEreignis: false, leser: 0) == .wirdGesendet)
        #expect(NachrichtStatus.ableiten(sendeZustand: .sent, hatEreignis: false, leser: 0) == .wirdGesendet)
    }

    @Test func jedeFormHatEinenVorlesetext() {
        let alle: [NachrichtStatus] = [.wirdGesendet, .gesendet, .zugestellt, .gelesen, .fehlgeschlagen]
        #expect(Set(alle.map(\.vorlesen)).count == alle.count)
    }
}
