// swift-tools-version: 6.2

import Foundation
import PackageDescription

let approachableConcurrencySettings: [SwiftSetting] = [
    .enableExperimentalFeature("StrictConcurrency"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let coreTargetSettings = approachableConcurrencySettings + [
    .unsafeFlags(["-parse-as-library"]),
]

let includeAutomationTests = ProcessInfo.processInfo.environment["PEEKABOO_INCLUDE_AUTOMATION_TESTS"] == "true"
let testTargetSettings: [SwiftSetting] = {
    var base = approachableConcurrencySettings + [.enableExperimentalFeature("SwiftTesting")]
    if includeAutomationTests {
        base.append(.define("PEEKABOO_INCLUDE_AUTOMATION_TESTS"))
    }
    return base
}()

let package = Package(
    name: "PeekabooCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "PeekabooAutomation",
            targets: ["PeekabooAutomation"]),
        .library(
            name: "PeekabooAgentRuntime",
            targets: ["PeekabooAgentRuntime"]),
        .library(
            name: "PeekabooBridge",
            targets: ["PeekabooBridge"]),
        // Test-only support products. Production targets do not depend on or link these modules.
        .library(
            name: "PeekabooBridgeTestSupport",
            targets: ["PeekabooBridgeTestSupport"]),
        .library(
            name: "PeekabooAgentRuntimeTestSupport",
            targets: ["PeekabooAgentRuntimeTestSupport"]),
        .library(
            name: "PeekabooCore",
            targets: ["PeekabooCore"]),
    ],
    dependencies: [
        .package(path: "../PeekabooAutomationKit"),
        .package(path: "../PeekabooFoundation"),
        .package(path: "../PeekabooProtocols"),
        .package(path: "../PeekabooExternalDependencies"),
        .package(path: "../PeekabooVisualizer"),
        .package(path: "../../Tachikoma"),
        // Pin swift-sdk#276's capability decoder until it is included in a tagged SDK. Its fork rebases the
        // branch, so re-pin to the PR's current head if this revision ever stops resolving.
        .package(
            url: "https://github.com/modelcontextprotocol/swift-sdk.git",
            revision: "6f02d8e7b5c0795698f5a90366f2081ebc91530d"),
        .package(url: "https://github.com/apple/swift-configuration", from: "1.0.0"),
        // HTTP transport for `peekaboo mcp serve --transport http` (PeekabooAgentRuntime only).
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.38.1"),
    ],
    targets: [
        .target(
            name: "PeekabooAutomation",
            dependencies: [
                .product(name: "PeekabooVisualizer", package: "PeekabooVisualizer"),
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
                .product(name: "PeekabooProtocols", package: "PeekabooProtocols"),
                .product(name: "PeekabooExternalDependencies", package: "PeekabooExternalDependencies"),
                .product(name: "Tachikoma", package: "Tachikoma"),
                .product(name: "TachikomaAudio", package: "Tachikoma"),
                .product(name: "TachikomaMCP", package: "Tachikoma"),
                .product(name: "Configuration", package: "swift-configuration"),
            ],
            path: "Sources/PeekabooAutomation",
            exclude: [
                "Services/README.md",
            ],
            swiftSettings: coreTargetSettings),
        .target(
            name: "PeekabooAgentRuntimeTestSupport",
            dependencies: [
                "PeekabooAgentRuntime",
                "PeekabooAutomation",
                "PeekabooCore",
                .product(name: "PeekabooFoundationTestSupport", package: "PeekabooFoundation"),
                .product(name: "Tachikoma", package: "Tachikoma"),
            ],
            path: "Sources/PeekabooAgentRuntimeTestSupport",
            swiftSettings: approachableConcurrencySettings),
        .testTarget(
            name: "PeekabooAutomationTests",
            dependencies: [
                "PeekabooAutomation",
                "PeekabooCore",
                "PeekabooBridgeTestSupport",
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            ],
            path: "Tests/PeekabooAutomationTests",
            swiftSettings: testTargetSettings),
        .target(
            name: "PeekabooBridge",
            dependencies: [
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            ],
            path: "Sources/PeekabooBridge",
            swiftSettings: coreTargetSettings,
            linkerSettings: [.linkedLibrary("bsm")]),
        .testTarget(
            name: "PeekabooBridgeTests",
            dependencies: [
                "PeekabooBridge",
                "PeekabooBridgeTestSupport",
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            ],
            path: "Tests/PeekabooBridgeTests",
            swiftSettings: testTargetSettings),
        .target(
            name: "PeekabooBridgeTestSupport",
            dependencies: [
                .target(name: "PeekabooBridge"),
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooAutomationKitTestSupport", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            ],
            path: "Sources/PeekabooBridgeTestSupport",
            swiftSettings: approachableConcurrencySettings),
        .target(
            name: "PeekabooAgentRuntime",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .target(name: "PeekabooAutomation"),
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooVisualizer", package: "PeekabooVisualizer"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
                .product(name: "PeekabooProtocols", package: "PeekabooProtocols"),
                .product(name: "PeekabooExternalDependencies", package: "PeekabooExternalDependencies"),
                .product(name: "Tachikoma", package: "Tachikoma"),
                .product(name: "TachikomaMCP", package: "Tachikoma"),
                .product(name: "Configuration", package: "swift-configuration"),
            ],
            path: "Sources/PeekabooAgentRuntime",
            exclude: [
                "Agent/Tools/README.md",
            ],
            swiftSettings: coreTargetSettings),
        .testTarget(
            name: "PeekabooAgentRuntimeTests",
            dependencies: [
                "PeekabooAgentRuntime",
                "PeekabooAgentRuntimeTestSupport",
                "PeekabooCore",
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
                .product(name: "PeekabooFoundationTestSupport", package: "PeekabooFoundation"),
                .product(name: "PeekabooAutomationKitTestSupport", package: "PeekabooAutomationKit"),
            ],
            path: "Tests/PeekabooAgentRuntimeTests",
            swiftSettings: testTargetSettings),
        .target(
            name: "PeekabooCore",
            dependencies: [
                .target(name: "PeekabooAutomation"),
                .target(name: "PeekabooAgentRuntime"),
                .target(name: "PeekabooBridge"),
                .product(name: "PeekabooVisualizer", package: "PeekabooVisualizer"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
                .product(name: "PeekabooProtocols", package: "PeekabooProtocols"),
                .product(name: "PeekabooExternalDependencies", package: "PeekabooExternalDependencies"),
                .product(name: "Tachikoma", package: "Tachikoma"),
                .product(name: "TachikomaMCP", package: "Tachikoma"),
                .product(name: "TachikomaAudio", package: "Tachikoma"),
                .product(name: "Configuration", package: "swift-configuration"),
            ],
            exclude: [
                "README.md",
            ],
            swiftSettings: coreTargetSettings),
        .testTarget(
            name: "PeekabooTests",
            dependencies: [
                "PeekabooCore",
                "PeekabooAgentRuntimeTestSupport",
                "PeekabooAutomation",
                "PeekabooAgentRuntime",
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooVisualizer", package: "PeekabooVisualizer"),
                "PeekabooFoundation",
                .product(name: "PeekabooFoundationTestSupport", package: "PeekabooFoundation"),
                "PeekabooProtocols",
                "PeekabooBridgeTestSupport",
                .product(name: "PeekabooAutomationKitTestSupport", package: "PeekabooAutomationKit"),
            ],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: testTargetSettings),
    ],
    swiftLanguageModes: [.v6])
