import Foundation
import PeekabooCore
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

@MainActor
@Suite(.serialized, .tags(.safe))
struct ClickCommandElementFocusTests {
    enum FocusAfterWait: CaseIterable {
        case unchanged, sibling, unknown, conflictingPID, legacyAppMismatch, autoFocusDisabled
    }

    @Test(arguments: FocusAfterWait.allCases)
    func `Foreground element click checks focused window after waiting`(focus: FocusAfterWait) async throws {
        let windows = InputFocusWindowService(focusOutcome: InputFocusFixtures.focusOutcome)
        let application = ServiceApplicationInfo(
            processIdentifier: InputFocusFixtures.processIdentifier,
            processStartIdentity: InputFocusFixtures.processStartIdentity,
            bundleIdentifier: nil,
            name: "InputFixture"
        )
        let context = TestServicesFactory.makeAutomationTestContext(
            applications: StubApplicationService(applications: [application]),
            windows: windows
        )
        let snapshotID = try await context.snapshots.createSnapshot()
        let element = DetectedElement(
            id: "B1",
            type: .button,
            label: "Save",
            bounds: CGRect(x: 50, y: 70, width: 120, height: 40)
        )
        let window = InputFocusFixtures.window()
        let detection = ElementDetectionResult(
            snapshotId: snapshotID,
            screenshotPath: "/tmp/fixture.png",
            elements: DetectedElements(buttons: [element]),
            metadata: DetectionMetadata(
                detectionTime: 0,
                elementCount: 1,
                method: "stub",
                windowContext: focus == .legacyAppMismatch ? WindowContext(applicationName: "Other") : WindowContext(
                    applicationName: application.name,
                    applicationProcessId: application.processIdentifier,
                    windowTitle: window.title,
                    windowID: window.windowID,
                    windowBounds: window.bounds,
                    windowMutationIdentity: window.mutationIdentity
                )
            )
        )
        try await context.snapshots.storeDetectionResult(snapshotId: snapshotID, result: detection)
        windows.focusedWindow = window
        context.automation.waitForElementProvider = { _, _, _ in
            windows.focusedWindow = switch focus {
            case .unchanged, .conflictingPID, .legacyAppMismatch: window
            case .sibling, .autoFocusDisabled: InputFocusFixtures.window(windowID: window.windowID + 1)
            case .unknown: nil
            }
            return WaitForElementResult(found: true, element: element, waitTime: 0)
        }

        var arguments = ["click", "--snapshot", snapshotID, "--foreground", "--json"]
        arguments += focus == .unknown ? ["Save"] : ["--on", "B1"]
        if focus == .autoFocusDisabled {
            arguments.append("--no-auto-focus")
        } else if focus == .conflictingPID {
            arguments += ["--pid", String(application.processIdentifier + 1)]
        } else if focus == .legacyAppMismatch {
            arguments += ["--pid", String(application.processIdentifier)]
        }
        let result = try await InProcessCommandRunner.run(
            arguments,
            services: InputExecutionHostServices(host: .remote, base: context.services)
        )

        let expectedFocus = focus == .autoFocusDisabled ? [] : [window.windowID]
        #expect(windows.pinnedFocusCalls.map(\.1.windowID) == expectedFocus)
        #expect(context.automation.waitForElementCalls.count == 1)
        #expect(context.automation.targetedClickCalls.isEmpty)
        if focus == .unchanged || focus == .autoFocusDisabled {
            #expect(result.exitStatus == 0, Comment(rawValue: result.stdout))
            #expect(context.automation.clickCalls.count == 1)
        } else {
            #expect(result.exitStatus == 1)
            let diagnostic = switch focus {
            case .conflictingPID: "PID \(application.processIdentifier + 1)"
            case .legacyAppMismatch: "Target app 'Other'"
            default: "Target window \(window.windowID)"
            }
            #expect(result.combinedOutput.contains(diagnostic))
            #expect(context.automation.clickCalls.isEmpty)
        }
    }
}

#if !PEEKABOO_SKIP_AUTOMATION
@Suite(
    .serialized,
    .tags(.automation),
    .enabled(if: CLITestEnvironment.runAutomationRead)
)
struct ClickCommandFocusTests {
    private func runPeekabooCommand(
        _ arguments: [String],
        allowedExitStatuses: Set<Int32> = [0]
    ) async throws -> CommandRunResult {
        try await InProcessCommandRunner.runShared(arguments, allowedExitCodes: allowedExitStatuses)
    }

    @Test
    func `click help shows focus options`() async throws {
        let result = try await self.runPeekabooCommand(["click", "--help"])
        let output = result.combinedOutput

        #expect(output.contains("--foreground"))
        #expect(output.contains("--no-auto-focus"))
        #expect(output.contains("--focus-timeout"))
        #expect(output.contains("--focus-retry-count"))
        #expect(output.contains("--space-switch"))
        #expect(output.contains("--bring-to-current-space"))
    }

    // Snapshot-based click behavior is validated in opt-in end-to-end suites.
}
#endif
