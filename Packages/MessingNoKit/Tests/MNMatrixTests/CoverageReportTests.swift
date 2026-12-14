import Foundation
import Testing
import MNAccess
@testable import MNMatrix

@Suite struct CoverageReportTests {
    @Test func stage0PrintsOnlyNumbers() {
        let status = PortStatus(appVersion: "1.0", startedAt: Date(timeIntervalSince1970: 0),
                                stores: [.crypto: 1024, .eventCache: 2048],
                                roomsByNetwork: ["whatsapp": 4, "signal": 2], roomsTotal: 6, unreadableRooms: 1)
        let report = CoverageReport(status: status)
        let text = report.lines.joined(separator: "\n")
        #expect(text.contains("crypto"))
        #expect(text.contains("Räume: 6"))
        #expect(text.contains("whatsapp 4"))
        #expect(!text.contains("!"))
        #expect(!text.contains("Hallo"))
    }
}
