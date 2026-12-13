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

        let path = try #require(ProcessInfo.processInfo.environment["PEEKABOO_DESKTOP_LANE_ROOT_FOR_TESTS"])
        #if DEBUG
        #expect(DesktopCoordinationRuntimeRoot.laneURL(testRoot: nil) == physical)
        #expect(DesktopCoordinationRuntimeRoot.laneURL(testRoot: "relative") == physical)
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        try #require(root != physical)
        try #require(DesktopOperationLaneCoordinator.shared.coordinationRootURL == root)
        #expect(DesktopOperationLaneCoordinator().coordinationRootURL == root)
        let process = ApplicationProcessIdentity(processIdentifier: 101, processStartIdentity: 1001)
        try await DesktopOperationLaneCoordinator.shared.run(scope: .process(process), access: .write) {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("process-101-1001.lock").path))
        }
        #else
        #expect(path != physical.path)
        #expect(DesktopOperationLaneCoordinator().coordinationRootURL == physical)
        #endif
    }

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
