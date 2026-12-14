// swift-tools-version:6.0
import PackageDescription

// Shared core for the macOS app (and the iOS companion). UI lives in the app targets.
let package = Package(
    name: "MessingNoKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "MNCore", targets: ["MNCore"]),
        .library(name: "MNWeb", targets: ["MNWeb"]),
        .library(name: "MNMatrix", targets: ["MNMatrix"]),
        .library(name: "MNNotify", targets: ["MNNotify"]),
        // The notification extension's way into this device's crypto store: shared place and one SDK read per push.
        .library(name: "MNPushAbruf", targets: ["MNPushAbruf"]),
        .library(name: "MNAccess", targets: ["MNAccess"]),
        .library(name: "MNMCP", targets: ["MNMCP"]),
        .library(name: "MNAsk", targets: ["MNAsk"]),
        // Cockpit chat: contract, sender policy, relay fence, engine and its own store. No SDK, no network.
        .library(name: "MNCockpit", targets: ["MNCockpit"]),
        // Lab only: fake cockpit, fake homeserver transport and invented conversations. Never linked by an app.
        .library(name: "MNCockpitLab", targets: ["MNCockpitLab"]),
        // Cockpit chat over Matrix: trust facts, SAS coupling, the service account and the room transport.
        .library(name: "MNCockpitMatrix", targets: ["MNCockpitMatrix"]),
        // The Mac service core and its local socket (macOS only).
        .library(name: "MNCockpitDienst", targets: ["MNCockpitDienst"]),
        .library(name: "MNGif", targets: ["MNGif"]),
        // App Intents for Shortcuts and Siri on Mac and iPhone (A-40). Resolves chats only through `SiriVerzeichnis`.
        .library(name: "MNIntents", targets: ["MNIntents"]),
        // Chat overview: counts and unanswered questions, pure code. No model, no network.
        .library(name: "MNSummary", targets: ["MNSummary"]),
        // Stage 2a search index: SQLite FTS5, sealed on disk, key in the keychain. No SDK, no network.
        .library(name: "MNSearch", targets: ["MNSearch"]),
        // Lab harness only: the measurement of time to first frame for a large film.
        .library(name: "VideoStromLabor", targets: ["VideoStromLabor"]),
        // Test and lab only: the shared throw-away UserDefaults suite. The app targets never link it.
        .library(name: "MNTestSupport", targets: ["MNTestSupport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/matrix-org/matrix-rust-components-swift", exact: "26.11.11"),
    ],
    targets: [
        .target(name: "MNCore", resources: [.copy("Resources/emoji-katalog.json"),
                                            .copy("Resources/emoji-kuerzel.json"),
                                            .process("Resources/PlingyTexte.xcstrings"),
                                            .process("Resources/BotKnopfTexte.xcstrings"),
                                            .process("Resources/PlingyTexteFlug.xcstrings"),
                                            .process("Resources/PlingyTexteAbwehr.xcstrings"),
                                            .process("Resources/PlingyTexteDurchbruch.xcstrings"),
                                            .process("Resources/PlingyTexteSchwarm.xcstrings"),
                                            .process("Resources/PlingyTexteDuell.xcstrings"),
                                            .process("Resources/PlingyTexteGewoelbe.xcstrings"),
                                            .process("Resources/PlingyTexteTurmwacht.xcstrings"),
                                            .process("Resources/PlingyTexteKartenzug.xcstrings"),
                                            .process("Resources/ChatlisteTexte.xcstrings")]),
        .target(name: "MNWeb", dependencies: ["MNCore"], resources: [.copy("Resources/werbeblocker-regeln.json")]),
        // Rules and the silent read port. No SDK, no MCP transport: the iPhone can use this module too.
        .target(name: "MNAccess"),
        // The in-app assistant: window, prefilter, sections, encrypted history. No SDK and no model framework.
        .target(name: "MNAsk", dependencies: ["MNAccess"]),
        // No SDK, no model, no network: the overview rules both apps and the tests use.
        .target(name: "MNSummary"),
        // The persistent search index core (SQLite FTS5, AES-GCM sealed file). No SDK, no model, no network.
        .target(name: "MNSearch", dependencies: ["MNAccess"]),
        // Corpus harness only: compares the expected overview with the actual one, no model.
        .executableTarget(name: "MNSummaryBench", dependencies: ["MNSummary"], path: "SummaryBench"),
        .target(name: "MNMCP", dependencies: ["MNAccess"]),
        // The cockpit chat's rules and its Mac service core. Shared by the app and the helper executable.
        .target(name: "MNCockpit", dependencies: ["MNAccess"]),
        .target(name: "MNCockpitLab", dependencies: ["MNCockpit", "MNAccess"]),
        // The SDK side of the cockpit chat; no MNMatrix, so the service binary does not carry the app's inbox.
        .target(name: "MNCockpitMatrix", dependencies: ["MNCockpit", "MNAccess",
                                                        .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")]),
        .target(name: "MNCockpitDienst", dependencies: ["MNCockpitMatrix", "MNCockpit", "MNAccess", "MNMCP"]),
        .target(name: "MNMatrix", dependencies: ["MNCore", "MNWeb", "MNAccess", "MNSummary", "MNCockpit", "MNCockpitMatrix", "MNPushAbruf", .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")]),
        .target(name: "MNPushAbruf", dependencies: [.product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")]),
        .target(name: "MNNotify", dependencies: ["MNCore"]),
        .target(name: "MNGif"),
        .target(name: "MNIntents", dependencies: ["MNMatrix", "MNAccess", "MNNotify"]),
        // Test-only helper shared by the package test targets: relative measurements instead of wall-clock bounds.
        .target(name: "MNTestSupport", path: "TestSupport"),
        // Bench harness only: the absolute row-build budget, run by Scripts/perf/zeilenaufbau-budget.sh.
        .executableTarget(name: "ZeilenaufbauBench", dependencies: ["MNMatrix"], path: "Lab/ZeilenaufbauBench"),
        // Lab harness only: drives the real InboxModel against a disposable homeserver. Not part of any app.
        .executableTarget(name: "MCPLab", dependencies: ["MNMatrix", "MNAccess", "MNMCP", "MNTestSupport"], path: "Lab/MCPLab",
                          swiftSettings: [.define("LABOR")]),
        // The cockpit chat's Mac service. Product target: no lab flags, no fake transport.
        .executableTarget(name: "PlingCockpitDienst",
                          dependencies: ["MNCockpitDienst", "MNCockpitMatrix", "MNCockpit", "MNAccess"], path: "Dienst"),
        // Lab only: the real service core and SDK against a disposable Tuwunel with invented accounts.
        .executableTarget(name: "CockpitMatrixLab",
                          dependencies: ["MNCockpitDienst", "MNCockpitMatrix", "MNCockpit", "MNCockpitLab", "MNAccess",
                                         "MNMCP", .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")],
                          path: "Lab/CockpitMatrixLab", swiftSettings: [.define("LABOR")]),
        // Lab only: the socket's signature checks with real Developer ID signatures and the LaunchAgent path under
        // a lab bundle ID (Scripts/cockpit-lab/signatur-labor.sh).
        .executableTarget(name: "CockpitSignaturLab", dependencies: ["MNCockpitDienst", "MNCockpit"],
                          path: "Lab/CockpitSignaturLab"),
        // Lab only: the same engine against a fake homeserver and a fake cockpit over the real stdio path.
        .executableTarget(name: "PlingCockpitDienstLabor", dependencies: ["MNCockpit", "MNCockpitLab"],
                          path: "DienstLabor"),
        // Lab harness only: bridge deletions and leaves against a disposable homeserver, no real account.
        .executableTarget(name: "ChatRemovalLab", dependencies: ["MNMatrix", "MNTestSupport"], path: "Lab/ChatRemovalLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: measures time to first frame for a large film before and after streaming.
        .target(name: "VideoStromLabor", dependencies: ["MNCore"], path: "Lab/VideoStromLabor",
                swiftSettings: [.define("LABOR")]),
        .executableTarget(name: "VideoStromLab", dependencies: ["VideoStromLabor"], path: "Lab/VideoStromLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: proves the row identity across two timeline instances of one invented room.
        .executableTarget(name: "ZeitleistenIdentitaetLab",
                          dependencies: ["MNMatrix", .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")],
                          path: "Lab/ZeitleistenIdentitaetLab", swiftSettings: [.define("LABOR")]),
        // Lab harness only: proves the own-device signature against a disposable homeserver, no real account.
        .executableTarget(name: "GeraetesignaturLab", dependencies: ["MNMatrix", .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift"), "MNTestSupport"], path: "Lab/GeraetesignaturLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: two devices of one invented account prove the automatic key rescue, UTD before and
        // decrypted after, on a disposable homeserver.
        .executableTarget(name: "SchluesselRettungLab", dependencies: ["MNMatrix", "MNTestSupport"], path: "Lab/SchluesselRettungLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: two clients of one account on a disposable homeserver, proves the device settings sync.
        .executableTarget(name: "GeraetesyncLab", dependencies: ["MNMatrix", "MNCore", "MNNotify", "MNTestSupport"], path: "Lab/GeraetesyncLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: an encrypted push read from the app's store by the extension's code, invented accounts.
        .executableTarget(name: "PushVorschauLab", dependencies: ["MNMatrix", "MNAccess", "MNPushAbruf", "MNTestSupport",
                                                                  .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")],
                          path: "Lab/PushVorschauLab", swiftSettings: [.define("LABOR")]),
        // Lab harness only: proves the login attribution against a disposable homeserver, no real account.
        .executableTarget(name: "MehrfachLab", dependencies: ["MNMatrix"], path: "Lab/MehrfachLab"),
        // Lab harness only: proves the logout cleanup against a disposable homeserver, no real account.
        .executableTarget(name: "AbmeldenLab", dependencies: ["MNMatrix", "MNTestSupport"], path: "Lab/AbmeldenLab"),
        // Lab harness only: large attachments against the fake homeserver, no real account or message.
        .executableTarget(name: "GrosseAnhaengeLab", dependencies: ["MNMatrix", "MNCore", "MNTestSupport"], path: "Lab/GrosseAnhaengeLab",
                          swiftSettings: [.define("LABOR")]),
        // Lab harness only: a voice message leaves with its waveform, against the fake homeserver, no real account.
        .executableTarget(name: "SprachWelleLab", dependencies: ["MNMatrix", "MNCore", "MNTestSupport"], path: "Lab/SprachWelleLab"),
        // Lab harness only: re-login, bridge errors, the Discord sign-in window and logout-by-hiding against an
        // invented bridge on loopback. No real account, service or token.
        .executableTarget(name: "NeuVerbindenLab", dependencies: ["MNMatrix", "MNTestSupport"], path: "Lab/NeuVerbindenLab"),
        // Lab harness only: the X and LinkedIn sign-in windows against invented bridges and pages on loopback.
        .executableTarget(name: "CookieAnmeldungLab", dependencies: ["MNMatrix"], path: "Lab/CookieAnmeldungLab"),
        .testTarget(name: "MNCoreTests", dependencies: ["MNTestSupport", "MNCore"]),
        .testTarget(name: "MNWebTests", dependencies: ["MNTestSupport", "MNWeb"]),
        .testTarget(name: "MNMatrixTests", dependencies: ["MNMatrix", "MNAccess", "MNTestSupport", "MNCockpit", "MNCockpitMatrix",
                                                          .product(name: "MatrixRustSDK", package: "matrix-rust-components-swift")]),
        .testTarget(name: "MNAccessTests", dependencies: ["MNAccess", "MNTestSupport"]),
        .testTarget(name: "MNAskTests", dependencies: ["MNTestSupport", "MNAsk", "MNAccess"]),
        .testTarget(name: "MNSearchTests", dependencies: ["MNSearch", "MNAccess"]),
        .testTarget(name: "MNSummaryTests", dependencies: ["MNSummary", "MNTestSupport"],
                    resources: [.copy("Corpus")]),
        .testTarget(name: "MNMCPTests", dependencies: ["MNTestSupport", "MNMCP", "MNAccess"]),
        .testTarget(name: "MNCockpitTests", dependencies: ["MNTestSupport", "MNCockpit", "MNCockpitLab", "MNAccess"]),
        .testTarget(name: "MNIntentsTests", dependencies: ["MNTestSupport", "MNIntents", "MNMatrix", "MNAccess"]),
        .testTarget(name: "MNGifTests", dependencies: ["MNTestSupport", "MNGif"]),
        .testTarget(name: "MNNotifyTests", dependencies: ["MNTestSupport", "MNNotify", "MNCore", "MNMatrix"]),
        .testTarget(name: "MNPushAbrufTests", dependencies: ["MNTestSupport", "MNPushAbruf"]),
        .testTarget(name: "MNTestSupportTests", dependencies: ["MNTestSupport"]),
    ]
)
