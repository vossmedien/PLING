import Foundation
import Testing
@testable import MNAccess
@testable import MNMCP

/// Source-level contract. It is deliberately simple and fails on regression, not on style.
@Suite struct SourceContractTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MNMCPTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // MessingNoKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo
    }

    private func swiftFiles(_ relative: String) throws -> [(String, String)] {
        let directory = repoRoot.appendingPathComponent(relative, isDirectory: true)
        let files = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".swift") }
        return try files.map { file in
            (file, try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8))
        }
    }

    @Test func accessAndMCPDoNotImportTheSDK() throws {
        for module in ["MNAccess", "MNMCP"] {
            for (name, text) in try swiftFiles("Packages/MessingNoKit/Sources/\(module)") {
                #expect(!text.contains("import MatrixRustSDK"), "\(module)/\(name)")
                #expect(!text.contains("import MatrixSDKFFI"), "\(module)/\(name)")
                #expect(!text.contains("ConversationModel"), "\(module)/\(name)")
                #expect(!text.contains("selectRoom("), "\(module)/\(name)")
            }
        }
    }

    @Test func noWriteOrReceiptCallInTheReadModules() throws {
        let forbidden = ["markAsRead(", "setTyping(", "sendMessage(", "timeline.send(", "room.send(", "setRoomSubscriptions(",
                         "room.leave(", "room.join(", "/receipt", "/read_markers", "/send", "sendToDevice", "setUnreadFlag("]
        for module in ["MNAccess", "MNMCP"] {
            for (name, text) in try swiftFiles("Packages/MessingNoKit/Sources/\(module)") {
                for token in forbidden {
                    #expect(!text.contains(token), "\(module)/\(name) enthält \(token)")
                }
            }
        }
    }

    @Test func noNetworkInTheReadModulesOrTheHelper() throws {
        for module in ["MNAccess", "MNMCP"] {
            for (name, text) in try swiftFiles("Packages/MessingNoKit/Sources/\(module)") {
                #expect(!text.contains("URLSession"), "\(module)/\(name)")
                #expect(!text.contains("NWConnection"), "\(module)/\(name)")
                #expect(!text.contains("http://"), "\(module)/\(name)")
                #expect(!text.contains("https://"), "\(module)/\(name)")
            }
        }
        let helper = try String(contentsOf: repoRoot.appendingPathComponent("MCPHelper/main.swift"), encoding: .utf8)
        #expect(!helper.contains("URLSession"))
        #expect(!helper.contains("JSONDecoder"))
        #expect(!helper.contains("tools/call"))
        #expect(!helper.contains("http://"))
    }

    @Test func theReadPathHasNoLiveTimelineOrReceipt() throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent(
            "Packages/MessingNoKit/Sources/MNMatrix/InboxModel.swift"), encoding: .utf8)
        guard let start = text.range(of: "// MARK: - Read-only seam"),
              let end = text.range(of: "final class SyncStateListener") else {
            Issue.record("MCP-Abschnitt nicht gefunden")
            return
        }
        let seam = String(text[start.lowerBound..<end.lowerBound])
        for token in ["selectRoom(", "ConversationModel", "markAsRead", "setTyping(", "setUnreadFlag(",
                      "timeline()", "setRoomSubscriptions(", "/receipt", "/read_markers"] {
            #expect(!seam.contains(token), "MCP-Lesestelle enthält \(token)")
        }
        #expect(seam.contains("timelineWithConfiguration"))
        #expect(seam.contains("trackReadReceipts: .disabled"))
        #expect(seam.contains("reportUtds: false"))
    }

    @Test func theAdapterKnowsNoClientOrRoom() throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent(
            "Packages/MessingNoKit/Sources/MNMatrix/SilentReadAdapter.swift"), encoding: .utf8)
        #expect(!text.contains("import MatrixRustSDK"))
        #expect(text.range(of: "\\bClient\\b", options: .regularExpression) == nil)
        #expect(text.range(of: "\\bRoom\\b", options: .regularExpression) == nil)
    }

    @Test func capabilitiesAndToolsHaveNoWritePath() {
        #expect(Capability.writeCapabilities.isEmpty)
        let forbidden = ["send", "receipt", "typing", "join", "leave", "react", "delete", "edit", "profile", "login"]
        for capability in Capability.allCases {
            for token in forbidden {
                #expect(!capability.rawValue.lowercased().contains(token), "\(capability.rawValue) enthält \(token)")
            }
        }
        #expect(ToolName.allCases.count == 5)
        for tool in ToolName.allCases {
            for token in forbidden {
                #expect(!tool.rawValue.lowercased().contains(token), "\(tool.rawValue) enthält \(token)")
            }
        }
    }
}
