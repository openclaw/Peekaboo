import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

struct MenuBarFocusVerificationTests {
    @Test
    @MainActor
    func `verification preserves cancellation from focused-window polling`() async throws {
        let verifier = MenuBarClickVerifier(services: PeekabooServices())
        let target = MenuBarVerifyTarget(item: MenuBarItemInfo(title: nil, index: 0, rawOwnerPID: -1))
        let task = Task { @MainActor in
            try await verifier.verifyClick(
                target: target,
                preFocus: nil,
                clickLocation: nil,
                timeout: 0.01
            )
        }

        // The first popover poll sleeps for 100 ms. Cancel during the following
        // focused-window poll, which historically converted cancellation to nil.
        try await Task.sleep(for: .milliseconds(150), clock: .suspending)
        let cancelledAt = Date()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(Date().timeIntervalSince(cancelledAt) < 0.5)
    }

    @Test
    func `a matching bundle and name cannot override the selected PID`() {
        let other = ServiceApplicationInfo(processIdentifier: 22, bundleIdentifier: "com.example.extra", name: "Extra")
        #expect(!MenuBarClickVerifier.frontmostMatchesTarget(
            frontmost: other,
            ownerPID: 11,
            ownerName: "Extra",
            bundleIdentifier: "com.example.extra"
        ))
    }

    @Test
    func `matches by PID`() {
        let frontmost = ServiceApplicationInfo(
            processIdentifier: 200,
            bundleIdentifier: "com.trimmy.app",
            name: "Trimmy",
            bundlePath: nil,
            isActive: true,
            isHidden: false,
            windowCount: 1
        )

        let matches = MenuBarClickVerifier.frontmostMatchesTarget(
            frontmost: frontmost,
            ownerPID: 200,
            ownerName: nil,
            bundleIdentifier: nil
        )

        #expect(matches)
    }

    @Test
    func `matches by bundle identifier`() {
        let frontmost = ServiceApplicationInfo(
            processIdentifier: 201,
            bundleIdentifier: "com.trimmy.app",
            name: "Trimmy",
            bundlePath: nil,
            isActive: true,
            isHidden: false,
            windowCount: 1
        )

        let matches = MenuBarClickVerifier.frontmostMatchesTarget(
            frontmost: frontmost,
            ownerPID: nil,
            ownerName: nil,
            bundleIdentifier: "com.trimmy.app"
        )

        #expect(matches)
    }

    @Test
    func `matches by owner name`() {
        let frontmost = ServiceApplicationInfo(
            processIdentifier: 202,
            bundleIdentifier: nil,
            name: "Trimmy",
            bundlePath: nil,
            isActive: true,
            isHidden: false,
            windowCount: 1
        )

        let matches = MenuBarClickVerifier.frontmostMatchesTarget(
            frontmost: frontmost,
            ownerPID: nil,
            ownerName: "trimmy",
            bundleIdentifier: nil
        )

        #expect(matches)
    }

    @Test
    func `rejects mismatched target`() {
        let frontmost = ServiceApplicationInfo(
            processIdentifier: 203,
            bundleIdentifier: "com.apple.Safari",
            name: "Safari",
            bundlePath: nil,
            isActive: true,
            isHidden: false,
            windowCount: 2
        )

        let matches = MenuBarClickVerifier.frontmostMatchesTarget(
            frontmost: frontmost,
            ownerPID: 999,
            ownerName: "Trimmy",
            bundleIdentifier: "com.trimmy.app"
        )

        #expect(!matches)
    }

    @Test
    func `selected generation and status window take precedence over raw fields`() throws {
        let target = try Self.pinnedTarget()
        #expect(target.ownerPID == 11)
        #expect(target.statusWindowID == 777)
        #expect(target.ownerStartIdentity == 110)
        for generation: UInt64? in [nil, 111, 110] {
            let owner = ServiceApplicationInfo(
                processIdentifier: 11, processStartIdentity: generation, bundleIdentifier: nil, name: "Extra"
            )
            let matches = MenuBarClickVerifier.frontmostMatchesTarget(
                frontmost: owner, ownerPID: target.ownerPID, ownerName: target.ownerName,
                bundleIdentifier: target.bundleIdentifier, ownerStartIdentity: target.ownerStartIdentity
            )
            #expect(matches == (generation == 110))
        }
    }

    @Test
    func `owner fallback requires a visible ordinary window of the selected generation`() throws {
        let target = try Self.pinnedTarget()
        func window(
            id: CGWindowID = 1, pid: pid_t = 11, generation: UInt64? = 110,
            layer: Int = 0, onScreen: Bool = true, alpha: CGFloat = 1
        ) -> SystemWindowIdentity {
            SystemWindowIdentity(
                windowID: id, ownerProcessIdentifier: pid, ownerProcessStartIdentity: generation,
                title: "Extra Menu", bounds: Self.bounds, layer: layer, alpha: alpha,
                isOnScreen: onScreen, sharingState: nil
            )
        }
        #expect(!target.matchesOwnerWindow(window(id: 777, layer: 25, onScreen: false)))
        #expect(!target.matchesOwnerWindow(window(id: 777)))
        #expect(!target.matchesOwnerWindow(window(layer: 25)))
        #expect(!target.matchesOwnerWindow(window(onScreen: false)))
        #expect(!target.matchesOwnerWindow(window(alpha: 0)))
        #expect(!target.matchesOwnerWindow(window(pid: 22)))
        #expect(!target.matchesOwnerWindow(window(generation: 111)))
        #expect(!target.matchesOwnerWindow(window(generation: nil)))
        #expect(target.matchesOwnerWindow(window()))
    }

    @Test
    func `only another window of the owner can verify as a popover`() throws {
        let target = try Self.pinnedTarget()
        #expect(!target.matchesPopover(.init(windowId: 777, ownerPID: 11, bounds: Self.bounds)))
        #expect(!target.matchesPopover(.init(windowId: 2, ownerPID: 22, bounds: Self.bounds)))
        #expect(target.matchesPopover(.init(windowId: 2, ownerPID: 11, bounds: Self.bounds)))
    }

    @Test
    func `unavailable focus is not a window change`() {
        let owner = ServiceApplicationInfo(processIdentifier: 11, bundleIdentifier: nil, name: "Extra")
        let before = MenuBarFocusSnapshot(appPID: 11, windowId: 1)
        let renamed = ServiceWindowInfo(windowID: 1, title: "Renamed", bounds: Self.bounds)
        #expect(!MenuBarClickVerifier.focusDidChange(
            preFocus: before, frontmost: owner, focused: renamed, statusWindowID: nil
        ))
        let after = ServiceWindowInfo(windowID: 2, title: "After", bounds: Self.bounds)
        #expect(!MenuBarClickVerifier.focusDidChange(
            preFocus: before, frontmost: owner, focused: nil, statusWindowID: nil
        ))
        #expect(!MenuBarClickVerifier.focusDidChange(
            preFocus: nil, frontmost: owner, focused: after, statusWindowID: nil
        ))
        #expect(!MenuBarClickVerifier.focusDidChange(
            preFocus: before, frontmost: owner, focused: after, statusWindowID: 2
        ))
        #expect(MenuBarClickVerifier.focusDidChange(
            preFocus: before, frontmost: owner, focused: after, statusWindowID: nil
        ))
    }

    private static let bounds = CGRect(x: 10, y: 20, width: 300, height: 150)

    private static func pinnedTarget() throws -> MenuBarVerifyTarget {
        let evidence = try DesktopSelectedLeafEvidence(
            kind: .menuBarItem, normalizedSelector: "0", matchKind: .index,
            selectedTargetReceipt: .init(processIdentifier: 11, processStartIdentity: 110, windowID: 777),
            selectedIndex: 0, selectedTitle: "Extra", selectedRole: "AXStatusItem",
            selectedFrame: self.bounds, candidateSetSHA256: String(repeating: "a", count: 64), candidateCount: 1
        )
        return MenuBarVerifyTarget(item: MenuBarItemInfo(
            title: "Extra", index: 0, ownerName: "Extra", rawWindowID: 999, rawOwnerPID: 22,
            selectionEvidence: evidence
        ))
    }
}
