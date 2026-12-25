// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AtumDesign",
    platforms: [.macOS(.v13), .iOS("26.0")],
    products: [.library(name: "AtumDesign", targets: ["AtumDesign"]),
               .library(name: "AtumExtensionCore", targets: ["AtumExtensionCore"]),
               .library(name: "AtumNativeAPI", targets: ["AtumNativeAPI"]),
               .library(name: "AtumRichText", targets: ["AtumRichText"]),
               .library(name: "AtumDrive", targets: ["AtumDrive"]),
               .library(name: "AtumChat", targets: ["AtumChat"]),
               .library(name: "AtumVoiceNote", targets: ["AtumVoiceNote"]),
               .library(name: "AtumTelemetry", targets: ["AtumTelemetry"])],
    dependencies: [
        .package(url: "https://github.com/element-hq/swift-ogg.git", exact: "0.0.4"),
        .package(url: "https://github.com/vector-im/opus-swift", exact: "0.8.4"),
        .package(url: "https://github.com/vector-im/ogg-swift.git", exact: "0.8.3"),
        // Matrix `org.matrix.custom.html` parsing for the chat (AtumRichText only, MIT).
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.4")
    ],
    targets: [
        .target(name: "AtumDesign", path: ".", exclude: ["StoreKit", "Tests", "App", "AppTests", "Notifications", "Share", "Shared", "ShareTests", "UITests", "Widgets", "WidgetsTests", "Sources/AtumExtensionCore", "Sources/AtumNativeAPI", "Sources/AtumRichText", "Sources/AtumDrive", "Sources/AtumChat", "Sources/AtumVoiceNote", "Sources/AtumVoiceNoteOpus", "ExportOptions.plist", "project.yml", "AtumMobile.xcodeproj", "DerivedData", "sdk-baseline.json", "Vendor/AtumKitIcons"],
                sources: ["Sources/AtumDesign"], resources: [.copy("Vendor/AtumDesign")]),
        // Minimal shared core for iOS extensions (NSE, Share, Widgets):
        // Apple system frameworks only, zero third-party deps, zero resource bundles.
        .target(name: "AtumExtensionCore", path: "Sources/AtumExtensionCore"),
        .target(name: "AtumNativeAPI", dependencies: ["AtumExtensionCore", "AtumChat"], path: "Sources/AtumNativeAPI",
                resources: [.process("Resources")]),
        // Matrix HTML → the chat's native blocks. App-only: the extensions
        // link AtumExtensionCore and never carry the HTML parser or app copy bundles.
        .target(name: "AtumRichText", dependencies: ["AtumNativeAPI", .product(name: "SwiftSoup", package: "SwiftSoup")],
                path: "Sources/AtumRichText"),
        .target(name: "AtumDrive", dependencies: ["AtumNativeAPI"],
                path: "Sources/AtumDrive", resources: [.copy("Resources/DriveStageACopy.json")]),
        // Pure chat core of the revamp (plan §2.2): no SDK, no SwiftUI, no UIKit.
        .target(name: "AtumChat", dependencies: ["AtumExtensionCore"], path: "Sources/AtumChat",
                resources: [.process("Resources")]),
        .target(name: "AtumVoiceNoteOpus", dependencies: [
            .product(name: "YbridOpus", package: "opus-swift"),
            .product(name: "YbridOgg", package: "ogg-swift")
        ]),
        .target(name: "AtumVoiceNote", dependencies: ["AtumChat", "AtumVoiceNoteOpus",
            .product(name: "SwiftOGG", package: "swift-ogg")]),
        .target(name: "AtumTelemetry", path: "Sources/AtumTelemetry"),
        .testTarget(name: "AtumDesignTests", dependencies: ["AtumDesign", "AtumExtensionCore", "AtumNativeAPI", "AtumChat"], path: "Tests",
                    exclude: ["AtumChat", "AtumDrive", "AtumExtensionCore", "AtumRichText", "AtumTelemetry", "AtumVoiceNote"],
                    resources: [.copy("Fixtures/phone-enrollment"), .copy("Fixtures/model-choice-v1.3"),
                                .copy("Fixtures/native-catalog.json"),
                                .copy("Fixtures/provider-auth-v1"),
                                .copy("Fixtures/provider-deletion-v1"),
                                .copy("Fixtures/provider-native-v1"),
                                .copy("Fixtures/provider-push-v1"),
                                .copy("Fixtures/provider-turns-v1"),
                                .copy("Fixtures/agent-home-v2.5"),
                                .copy("Fixtures/live-platform-2026-10-28"),
                                .copy("Fixtures/company-workspace-v1.1"),
                                .copy("Fixtures/company-private-cos"),
                                .copy("Fixtures/company-workspace-v1.5"),
                                .copy("Fixtures/company-workspace-v1.2"),
                                .copy("Fixtures/company-workspace-v1.3-capabilities"),
                                .copy("Fixtures/mobile-drive-v1"),
                                .copy("Fixtures/mobile-drive-v2"),
                                .copy("Fixtures/drive-write-v1"),
                                .copy("Fixtures/opencloud-drive-graph"),
                                .copy("Fixtures/store-v1.1"), .copy("Fixtures/plan-readiness"),
                                .copy("Fixtures/look-pack-v1"), .copy("Fixtures/look-pack-v1.3"),
                                .copy("Fixtures/app-catalog-v1.2"),
                                .copy("Fixtures/native-auth-http-v1"),
                                .copy("Fixtures/work-phone-v1"),
                                .copy("Fixtures/mobile-native-api-v1.6"),
                                .copy("Fixtures/work-route-v1.7"),
                                .copy("Fixtures/chat-memory-v1"),
                                .copy("Fixtures/contacts-v1"),
                                .copy("Fixtures/company-bot-profile-v1"),
                                .copy("Fixtures/company-workspace-theme-v1"),
                                .copy("Fixtures/company-store-v1"),
                                .copy("Fixtures/company-board-v1.1"),
                                .copy("Fixtures/voice-transcript-v1"),
                                .copy("Fixtures/calls-v1")]),
        .testTarget(name: "AtumExtensionCoreTests", dependencies: ["AtumExtensionCore"], path: "Tests/AtumExtensionCore"),
        .testTarget(name: "AtumChatTests", dependencies: ["AtumChat", "AtumExtensionCore"], path: "Tests/AtumChat",
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "AtumVoiceNoteTests", dependencies: ["AtumVoiceNote", "AtumChat"], path: "Tests/AtumVoiceNote"),
        .testTarget(name: "AtumDriveTests", dependencies: ["AtumDrive", "AtumNativeAPI"],
                    path: "Tests/AtumDrive"),
        .testTarget(name: "AtumRichTextTests", dependencies: ["AtumRichText", "AtumNativeAPI"],
                    path: "Tests/AtumRichText"),
        .testTarget(name: "AtumTelemetryTests", dependencies: ["AtumTelemetry"],
                    path: "Tests/AtumTelemetry")
    ]
)
