import AppKit
import AXorcist
import Foundation
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

struct ElementTimeoutTests {
    @Test
    @MainActor
    func `Set messaging timeout on element`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        element.setMessagingTimeout(1.0)

        #expect(element.role() == AXRoleNames.kAXApplicationRole)
    }

    @Test
    @MainActor
    func `Windows with timeout returns windows`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let windows = element.windowsWithTimeout(timeout: 2.0)

        #expect(windows != nil)
        if let windowArray = windows {
            if windowArray.isEmpty {
                Issue.record("Finder windows call succeeded but returned 0 entries")
            }
        } else {
            Issue.record("Finder windows not accessible")
        }
    }

    @Test
    @MainActor
    func `Element children basic access`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let children = element.children()

        #expect(children != nil)
        if let childArray = children {
            if childArray.isEmpty {
                Issue.record("Finder reported zero AX children")
            }
        } else {
            Issue.record("Finder children not accessible")
        }
    }

    @Test
    @MainActor
    func `Element menu bar with timeout`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let menuBar = element.menuBarWithTimeout(timeout: 2.0)

        if let menuBarElement = menuBar {
            #expect(menuBarElement.role() == AXRoleNames.kAXMenuBarRole)
        }
    }

    @Test
    @MainActor
    func `Element focus basic access`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let focusedElement = element.focusedUIElement()

        if let focused = focusedElement {
            #expect(focused.role() != nil)
        }
    }

    @Test
    @MainActor
    func `Element attribute basic access`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let title = element.title()

        if let titleString = title {
            #expect(!titleString.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Multiple menu items with timeout`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        guard let menuBar = element.menuBarWithTimeout(timeout: 2.0) else {
            Issue.record("No menu bar found - skipping test")
            return
        }

        let menuItems = menuBar.children() ?? []

        if menuItems.isEmpty {
            Issue.record("Menu bar children enumeration returned no items")
        }

        for menuItem in menuItems {
            #expect(menuItem.role() != nil)
        }
    }

    @Test
    @MainActor
    func `Timeout configuration affects behavior`() {
        guard let finderApp = self.finderApplication() else {
            return
        }

        let element = finderApp.element

        let shortTimeout: Float = 0.1
        let longTimeout: Float = 3.0

        let startTime = Date()
        _ = element.windowsWithTimeout(timeout: shortTimeout)
        let shortDuration = Date().timeIntervalSince(startTime)

        #expect(shortDuration < 2.0)

        _ = element.windowsWithTimeout(timeout: longTimeout)
    }

    @MainActor
    private func finderApplication() -> AXApp? {
        guard let finder = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == "com.apple.finder" })
        else {
            Issue.record("Finder not running - skipping test")
            return nil
        }
        return AXApp(finder)
    }
}
