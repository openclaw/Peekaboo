import Darwin
import Foundation
import Testing
@testable import PeekabooAutomationKit

struct DesktopLaneRootTests {
    @Test
    func `physical root and test domain`() async throws {
        let home = try #require(getpwuid(geteuid())?.pointee.pw_dir)
        let physical = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent(".peekaboo", isDirectory: true).standardizedFileURL
        #expect(DesktopCoordinationRuntimeRoot.defaultURL == physical)

        let root = DesktopOperationLaneCoordinator.shared.coordinationRootURL
        try #require(root != physical)
        #expect(root.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory
            .standardizedFileURL)
        #expect(DesktopOperationLaneCoordinator().coordinationRootURL == root)
        let process = ApplicationProcessIdentity(processIdentifier: 101, processStartIdentity: 1001)
        try await DesktopOperationLaneCoordinator.shared.run(scope: .process(process), access: .write) {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("process-101-1001.lock").path))
        }
    }

    #if DEBUG
    @Test
    func `only installed runners can request command isolation`() {
        let developer = "/Applications/Xcode.app/Contents/Developer"
        let toolchain = "\(developer)/Toolchains/XcodeDefault.xctoolchain/usr"
        let driver = "\(toolchain)/bin/swift-test"
        let helper = "libexec/swift/pm/swiftpm-testing-helper"
        #expect(DesktopOperationLaneCoordinator.isTestRunner("\(toolchain)/\(helper)", driver: driver))
        #expect(DesktopOperationLaneCoordinator.isTestRunner("\(developer)/usr/bin/xctest", driver: driver))
        #expect(!DesktopOperationLaneCoordinator.isTestRunner("/tmp/swiftpm-testing-helper", driver: driver))
        #expect(!DesktopOperationLaneCoordinator.isTestRunner("/tmp/Other.xctest/Contents/MacOS/Other", driver: driver))
        #expect(!DesktopOperationLaneCoordinator.isTestRunner("/Applications/XcodeFake.app/\(helper)", driver: driver))
    }
    #endif

    @Test
    func `injected root takes precedence`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let window = DesktopOperationLaneCoordinatorTests.window(windowID: 41)
        try await coordinator.run(scope: .window(window), access: .write) {}
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.sorted() == [
            "global.lock", "global.turnstile.lock", "process-600-10.lock", "process-600-10.turnstile.lock",
            "window-600-10-41.lock", "window-600-10-41.turnstile.lock",
        ])
    }
}
