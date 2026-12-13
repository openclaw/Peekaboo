import AppKit
import CoreGraphics
import PeekabooAutomationKitTestSupport
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

@Suite(.enabled(if: TestEnvironment.runAutomationScenarios))
struct WindowIdentityUtilitiesTests {
    // MARK: - WindowIdentityService Tests

    @Test
    @MainActor
    func `WindowIdentityService initialization`() {
        _ = WindowIdentityService()
    }

    @Test
    @MainActor
    func `getWindowInfo with invalid ID returns nil`() throws {
        let absentID = try AutomationTestFixtures.absentWindowID()
        let service = WindowIdentityService()

        #expect(service.getWindowInfo(windowID: 0) == nil)
        #expect(service.getWindowInfo(windowID: absentID) == nil)
    }

    @Test
    @MainActor
    func `windowExists with invalid ID`() throws {
        let absentID = try AutomationTestFixtures.absentWindowID()
        let service = WindowIdentityService()

        #expect(service.windowExists(windowID: 0) == false)
        #expect(service.windowExists(windowID: absentID) == false)
    }

    @Test
    @MainActor
    func `isWindowOnScreen with invalid ID`() throws {
        let absentID = try AutomationTestFixtures.absentWindowID()
        let service = WindowIdentityService()

        let zero = service.isWindowOnScreen(windowID: 0)
        let absent = service.isWindowOnScreen(windowID: absentID)

        // We only require consistency between calls so we can detect regressions without depending on OS internals.
        #expect(zero == absent)
    }

    @Test
    @MainActor
    func `getWindows for Finder`() {
        let service = WindowIdentityService()

        let runningApps = NSWorkspace.shared.runningApplications
        guard let finder = runningApps.first(where: { $0.bundleIdentifier == "com.apple.finder" }) else {
            Issue.record("Finder not found")
            return
        }

        let windows = service.getWindows(for: finder)

        for window in windows {
            #expect(window.windowID > 0)
            #expect(window.ownerPID == finder.processIdentifier)
            #expect(window.applicationName == "Finder")
            #expect(window.bundleIdentifier == "com.apple.finder")
        }
    }

    @Test
    @MainActor
    func `invalid windows do not surface public identity info`() throws {
        let absentID = try AutomationTestFixtures.absentWindowID()
        let service = WindowIdentityService()

        #expect(service.windowExists(windowID: 0) == false)
        #expect(service.getWindowInfo(windowID: 0) == nil)
        #expect(service.windowExists(windowID: absentID) == false)
        #expect(service.getWindowInfo(windowID: absentID) == nil)
    }

    // MARK: - WindowIdentityInfo Tests

    @Test
    func `WindowIdentityInfo initialization`() {
        let info = WindowIdentityInfo(
            windowID: 12345,
            title: "Test Window",
            bounds: CGRect(x: 100, y: 200, width: 800, height: 600),
            ownerPID: 1234,
            applicationName: "TestApp",
            bundleIdentifier: "com.test.app",
            layer: 0,
            alpha: 1.0,
            axIdentifier: "test-ax-id")

        #expect(info.windowID == 12345)
        #expect(info.title == "Test Window")
        #expect(info.bounds.origin.x == 100)
        #expect(info.bounds.origin.y == 200)
        #expect(info.bounds.size.width == 800)
        #expect(info.bounds.size.height == 600)
        #expect(info.ownerPID == 1234)
        #expect(info.applicationName == "TestApp")
        #expect(info.bundleIdentifier == "com.test.app")
        #expect(info.windowLayer == 0)
        #expect(info.alpha == 1.0)
        #expect(info.axIdentifier == "test-ax-id")
    }

    @Test
    func `WindowIdentityInfo isMainWindow`() {
        let mainWindow = WindowIdentityInfo(
            windowID: 1,
            title: "Main",
            bounds: .zero,
            ownerPID: 1,
            applicationName: "App",
            bundleIdentifier: nil,
            layer: 0,
            alpha: 1.0,
            axIdentifier: nil)

        #expect(mainWindow.isMainWindow == true)

        let notMainWindow = WindowIdentityInfo(
            windowID: 2,
            title: "Not Main",
            bounds: .zero,
            ownerPID: 1,
            applicationName: "App",
            bundleIdentifier: nil,
            layer: 5,
            alpha: 0.5,
            axIdentifier: nil)

        #expect(notMainWindow.isMainWindow == false)
    }

    @Test
    func `WindowIdentityInfo isDialog`() {
        let dialogWindow = WindowIdentityInfo(
            windowID: 1,
            title: "Dialog",
            bounds: .zero,
            ownerPID: 1,
            applicationName: "App",
            bundleIdentifier: nil,
            layer: 10,
            alpha: 1.0,
            axIdentifier: nil)

        #expect(dialogWindow.isDialog == true)

        let notDialogWindow = WindowIdentityInfo(
            windowID: 2,
            title: "Not Dialog",
            bounds: .zero,
            ownerPID: 1,
            applicationName: "App",
            bundleIdentifier: nil,
            layer: 0,
            alpha: 1.0,
            axIdentifier: nil)

        #expect(notDialogWindow.isDialog == false)

        let systemWindow = WindowIdentityInfo(
            windowID: 3,
            title: "System",
            bounds: .zero,
            ownerPID: 1,
            applicationName: "App",
            bundleIdentifier: nil,
            layer: 1001,
            alpha: 1.0,
            axIdentifier: nil)

        #expect(systemWindow.isDialog == false)
    }

    // MARK: - Integration Tests

    @Test
    @MainActor
    func `getWindowInfo for real window`() async throws {
        let identityService = WindowIdentityService()
        let windowService = WindowManagementService()

        let windows = try await windowService.listWindows(
            target: .frontmost)

        if let firstWindow = windows.first,
           firstWindow.windowID > 0
        {
            let windowInfo = identityService.getWindowInfo(windowID: CGWindowID(firstWindow.windowID))

            if let info = windowInfo {
                #expect(info.windowID == CGWindowID(firstWindow.windowID))

                if let infoTitle = info.title,
                   !infoTitle.isEmpty,
                   !firstWindow.title.isEmpty
                {
                    let mismatchMessage =
                        "Window title mismatch (WindowIdentityService returned \"\(infoTitle)\", " +
                        "WindowManagementService returned \"\(firstWindow.title)\")"
                    #expect(
                        infoTitle == firstWindow.title ||
                            infoTitle.contains(firstWindow.title) ||
                            firstWindow.title.contains(infoTitle),
                        Comment(rawValue: mismatchMessage))
                }
                #expect(info.ownerPID > 0)
            }
        }
    }

    @Test
    @MainActor
    func `getWindows can round trip through public identity info`() {
        let service = WindowIdentityService()

        let runningApps = NSWorkspace.shared.runningApplications
        guard let finder = runningApps.first(where: { $0.bundleIdentifier == "com.apple.finder" }) else {
            Issue.record("Finder not found")
            return
        }

        let windows = service.getWindows(for: finder)

        if let firstWindow = windows.first {
            let info = service.getWindowInfo(windowID: firstWindow.windowID)
            #expect(info?.windowID == firstWindow.windowID)
            #expect(info?.ownerPID == finder.processIdentifier)
        }
    }
}
