import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

/// A Bridge host admits each request separately, so another session's desktop lock can refuse a command's input after
/// its setup focus already ran. Stub services stand in for the host: no desktop input or real permission is involved.
@Suite(.serialized, .tags(.safe))
@MainActor
struct SetupFocusRefusalReceiptTests {
    enum Scenario: String, CaseIterable, Sendable {
        case coordinateClick
        case elementClick
        case drag
        case move
    }

    private static let lockCause = "DESKTOP_LOCK_REFUSAL:held_by_other"

    @Test(arguments: Scenario.allCases)
    func `a lock refusal after setup focus reports the focus and is not safe to retry`(
        scenario: Scenario
    ) async throws {
        let fixture = Fixture(focusOutcome: InputFocusFixtures.focusOutcome)

        let report = try await fixture.run(scenario)

        #expect(fixture.windows.focusCallCount == 1)
        #expect(fixture.automation.refusedInputCount == 1)
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == true)
        #expect(report.retrySafe == false)
        #expect(report.state == DesktopActionOutcome.State.indeterminate.rawValue)
        #expect(report.effect == "unverifiable")
        #expect(report.details == Self.lockCause)
        // The focus changed the desktop, so observations taken before it are stale.
        #expect(!fixture.snapshots.invalidationCutoffs.isEmpty)
    }

    @Test(arguments: Scenario.allCases)
    func `a lock refusal after a focus that changed nothing stays a retry safe refusal`(
        scenario: Scenario
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))

        let report = try await fixture.run(scenario)

        #expect(fixture.windows.focusCallCount == 1)
        #expect(fixture.automation.refusedInputCount == 1)
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        #expect(report.effect == "refused")
        #expect(report.details == Self.lockCause)
        #expect(fixture.snapshots.invalidationCutoffs.isEmpty)
    }

    @Test(arguments: Scenario.allCases)
    func `a lock refusal of the setup focus itself stays a retry safe refusal`(
        scenario: Scenario
    ) async throws {
        let fixture = Fixture(focusOutcome: InputFocusFixtures.focusOutcome)
        fixture.windows.focusError = Fixture.refusal

        let report = try await fixture.run(scenario)

        #expect(fixture.windows.focusCallCount == 1)
        #expect(fixture.automation.refusedInputCount == 0)
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        #expect(report.effect == "refused")
        #expect(report.details == Self.lockCause)
        #expect(fixture.snapshots.invalidationCutoffs.isEmpty)
    }

    private struct Report {
        let exitStatus: Int32
        let effect: String?
        let state: String?
        let details: String?
        let retrySafe: Bool?
        let mutationDispatched: Bool?
    }

    @MainActor
    private struct Fixture {
        static let refusal = DesktopLockError.heldByAnotherSession(remaining: .seconds(30))
            .preDispatchRefusal(route: .bridge)

        let automation: RefusingInputAutomationService
        let windows: SetupFocusWindowService
        let snapshots: StubSnapshotManager

        init(focusOutcome: DesktopActionOutcome) {
            self.automation = RefusingInputAutomationService(refusal: Fixture.refusal)
            self.windows = SetupFocusWindowService(focusOutcome: focusOutcome)
            self.snapshots = StubSnapshotManager()
        }

        func run(_ scenario: Scenario) async throws -> Report {
            let window = ["--window-id", String(InputFocusFixtures.windowID), "--foreground", "--json"]
            let arguments: [String] = switch scenario {
            case .coordinateClick: ["click", "--at", "30,40"]
            case .elementClick: try await ["click", "--on", "B1", "--snapshot", self.elementSnapshot()]
            case .drag: ["drag", "--from", "10,20", "--to", "30,40"]
            case .move: ["move", "--at", "30,40"]
            }
            let services = InputExecutionHostServices(
                host: .remote,
                base: TestServicesFactory.makePeekabooServices(
                    windows: self.windows,
                    snapshots: self.snapshots,
                    automation: self.automation
                )
            )

            let result = try await InProcessCommandRunner.runWithOwnedRuntime(arguments + window, services: services)

            let object = try #require(
                JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
            )
            let error = try #require(object["error"] as? [String: Any])
            return Report(
                exitStatus: result.exitStatus,
                effect: object["effect"] as? String,
                state: (object["outcome"] as? [String: Any])?["state"] as? String,
                details: error["details"] as? String,
                retrySafe: error["retry_safe"] as? Bool,
                mutationDispatched: error["mutation_dispatched"] as? Bool
            )
        }

        private func elementSnapshot() async throws -> String {
            let element = DetectedElement(
                id: "B1",
                type: .button,
                label: "Save",
                bounds: CGRect(x: 40, y: 60, width: 80, height: 30)
            )
            let snapshotID = try await self.snapshots.createSnapshot()
            try await self.snapshots.storeDetectionResult(snapshotId: snapshotID, result: ElementDetectionResult(
                snapshotId: snapshotID,
                screenshotPath: "/tmp/synthetic-setup-focus.png",
                elements: DetectedElements(buttons: [element]),
                metadata: DetectionMetadata(detectionTime: 0, elementCount: 1, method: "stub")
            ))
            self.automation.setWaitForElementResult(
                WaitForElementResult(found: true, element: element, waitTime: 0),
                for: .elementId("B1")
            )
            return snapshotID
        }
    }
}

/// Refuses every input the way a Bridge client reports a host's pre-dispatch refusal.
@MainActor
final class RefusingInputAutomationService: StubAutomationService {
    private let refusal: DesktopActionFailure
    private(set) var refusedInputCount = 0

    init(refusal: DesktopActionFailure) {
        self.refusal = refusal
        super.init()
    }

    override func click(target _: ClickTarget, clickType _: ClickType, snapshotId _: String?) async throws {
        try self.refuse()
    }

    override func drag(_: DragOperationRequest) async throws {
        try self.refuse()
    }

    override func moveMouse(
        to _: CGPoint,
        duration _: Int,
        steps _: Int,
        profile _: MouseMovementProfile
    ) async throws {
        try self.refuse()
    }

    private func refuse() throws {
        self.refusedInputCount += 1
        throw self.refusal
    }
}

@MainActor
private final class SetupFocusWindowService: StubWindowService, WindowManagementPinnedFocusActionResultProviding {
    private let focusOutcome: DesktopActionOutcome
    var focusError: (any Error)?
    private(set) var focusCallCount = 0

    init(focusOutcome: DesktopActionOutcome) {
        self.focusOutcome = focusOutcome
        super.init(windowsByApp: ["InputFixture": [InputFocusFixtures.window()]])
    }

    /// Coordinate clicks verify the focused window before dispatching.
    override func getFocusedWindow() async throws -> ServiceWindowInfo? {
        InputFocusFixtures.window()
    }

    @MainActor
    func focusWindowActionResult(target: WindowTarget) async throws -> UIAutomationActionResult<Void> {
        let windows = try await self.listWindows(target: target)
        guard let identity = windows.first?.mutationIdentity else {
            throw PeekabooError.windowNotFound(criteria: target.description)
        }
        return try await self.focusWindowActionResult(target: .windowId(identity.windowID), expectedIdentity: identity)
    }

    @MainActor
    func focusWindowActionResult(
        target _: WindowTarget,
        expectedIdentity _: WindowMutationIdentity
    ) async throws -> UIAutomationActionResult<Void> {
        self.focusCallCount += 1
        if let focusError {
            throw focusError
        }
        return try UIAutomationActionResult(
            payload: (),
            outcome: self.focusOutcome,
            targetIdentity: InputFocusFixtures.targetIdentity()
        )
    }
}
