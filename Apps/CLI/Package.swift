// swift-tools-version: 6.2
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let infoPlistPath = ProcessInfo.processInfo.environment["PEEKABOO_CLI_INFO_PLIST_PATH"] ??
    packageDirectory.appendingPathComponent("Sources/Resources/Info.plist").path

let concurrencyBaseSettings: [SwiftSetting] = [
    .enableExperimentalFeature("StrictConcurrency"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("RetroactiveConformances"),
]

let cliConcurrencySettings = concurrencyBaseSettings + [
    .defaultIsolation(MainActor.self),
]

let swiftTestingSettings = cliConcurrencySettings + [
    .enableExperimentalFeature("SwiftTesting"),
]

let includeAutomationTests = ProcessInfo.processInfo.environment["PEEKABOO_INCLUDE_AUTOMATION_TESTS"] == "true"

var targets: [Target] = [
    .target(
        name: "PeekabooCLI",
        dependencies: [
            .product(name: "Commander", package: "Commander"),
            .product(name: "MCP", package: "swift-sdk"),
            .product(name: "Spinner", package: "Spinner"),
            .product(name: "TauTUI", package: "TauTUI"),
            .product(name: "PeekabooCore", package: "PeekabooCore"),
            .product(name: "PeekabooBridge", package: "PeekabooCore"),
            .product(name: "PeekabooVisualizer", package: "PeekabooVisualizer"),
            .product(name: "Tachikoma", package: "Tachikoma"),
            .product(name: "TachikomaMCP", package: "Tachikoma"),
            .product(name: "Swiftdansi", package: "Swiftdansi"),
        ],
        path: "Sources/PeekabooCLI",
        swiftSettings: cliConcurrencySettings),
    .executableTarget(
        name: "PeekabooExec",
        dependencies: [
            "PeekabooCLI",
        ],
        path: "Sources/PeekabooExec",
        swiftSettings: cliConcurrencySettings,
        linkerSettings: [
            .unsafeFlags([
                "-Xlinker", "-sectcreate",
                "-Xlinker", "__TEXT",
                "-Xlinker", "__info_plist",
                "-Xlinker", infoPlistPath,
                // Ensure LC_UUID is generated for macOS 26 compatibility
                "-Xlinker", "-random_uuid",
            ]),
        ]),
    .executableTarget(
        name: "PeekabooCertificationController",
        dependencies: [
            .product(name: "PeekabooBridge", package: "PeekabooCore"),
            .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
            .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
        ],
        path: "Sources/PeekabooCertificationController",
        swiftSettings: concurrencyBaseSettings,
        linkerSettings: [
            .linkedFramework("Security"),
            .unsafeFlags([
                "-Xlinker", "-sectcreate",
                "-Xlinker", "__TEXT",
                "-Xlinker", "__info_plist",
                "-Xlinker", infoPlistPath,
                "-Xlinker", "-random_uuid",
            ]),
        ]),
    .testTarget(
        name: "CoreCLITests",
        dependencies: [
            "PeekabooCLI",
            .product(name: "PeekabooAgentRuntimeTestSupport", package: "PeekabooCore"),
            .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
            .product(name: "PeekabooBridgeTestSupport", package: "PeekabooCore"),
            .product(name: "PeekabooAutomationKitTestSupport", package: "PeekabooAutomationKit"),
            .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            .product(name: "PeekabooFoundationTestSupport", package: "PeekabooFoundation"),
            .product(name: "PeekabooAutomation", package: "PeekabooCore"),
            .product(name: "PeekabooAgentRuntime", package: "PeekabooCore"),
            .product(name: "PeekabooBridge", package: "PeekabooCore"),
            .product(name: "PeekabooCore", package: "PeekabooCore"),
        ],
        path: "Tests/CoreCLITests",
        resources: [
            .copy("Fixtures"),
        ],
        swiftSettings: swiftTestingSettings),
    .testTarget(
        name: "CLIRuntimeTests",
        dependencies: [
            "PeekabooCLI",
            .product(name: "PeekabooBridgeTestSupport", package: "PeekabooCore"),
            .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
            .product(name: "Subprocess", package: "swift-subprocess"),
        ],
        path: "Tests/CLIRuntimeTests",
        swiftSettings: swiftTestingSettings),
    .testTarget(
        name: "CertificationControllerTests",
        dependencies: [
            "PeekabooCertificationController",
            .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
            .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
        ],
        path: "Tests/CertificationControllerTests",
        swiftSettings: swiftTestingSettings),
]

if includeAutomationTests {
    targets.append(
        .testTarget(
            name: "CLIAutomationTests",
            dependencies: [
                "PeekabooCLI",
                .product(name: "PeekabooBridge", package: "PeekabooCore"),
                .product(name: "PeekabooAutomationKit", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooAutomationKitTestSupport", package: "PeekabooAutomationKit"),
                .product(name: "PeekabooFoundation", package: "PeekabooFoundation"),
                .product(name: "PeekabooFoundationTestSupport", package: "PeekabooFoundation"),
                .product(name: "PeekabooCore", package: "PeekabooCore"),
                .product(name: "PeekabooAgentRuntime", package: "PeekabooCore"),
                .product(name: "PeekabooAutomation", package: "PeekabooCore"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "Swiftdansi", package: "Swiftdansi"),
            ],
            path: "Tests/CLIAutomationTests",
            resources: [
                .process("__snapshots__"),
            ],
            swiftSettings: swiftTestingSettings)
    )
}



// Xcode derives intermediate paths from the package and executable product names.
// Keep this project distinct from Peekaboo.xcodeproj even on case-insensitive volumes.
let package = Package(
    name: "PeekabooCLIPackage",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(
            name: "peekaboo",
            targets: ["PeekabooExec"]),
        .executable(
            name: "peekaboo-certification-controller",
            targets: ["PeekabooCertificationController"]),
    ],
    dependencies: [
        .package(path: "../../Commander"),
        // Pin swift-sdk#276's capability decoder until it is included in a tagged SDK. Its fork rebases the
        // branch, so re-pin to the PR's current head if this revision ever stops resolving.
        .package(
            url: "https://github.com/modelcontextprotocol/swift-sdk.git",
            revision: "6f02d8e7b5c0795698f5a90366f2081ebc91530d"),
        .package(url: "https://github.com/dominicegginton/Spinner", from: "2.2.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0"),
        .package(path: "../../TauTUI"),
        .package(path: "../../Core/PeekabooFoundation"),
        .package(path: "../../Core/PeekabooAutomationKit"),
        .package(path: "../../Core/PeekabooVisualizer"),
        .package(path: "../../Core/PeekabooCore"),
        .package(path: "../../Tachikoma"),
        .package(path: "../../Swiftdansi"),
    ],
    targets: targets,
    swiftLanguageModes: [.v6])
