import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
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

    /// Commands that observe again when their latest snapshot lacks the element they name.
    enum RefreshScenario: String, CaseIterable, Sendable {
        case click, drag, move, scroll, setValue

        /// `click`, `drag`, and `move` take their invalidation mark back; the others keep the older conservative one.
        var withdrawsItsMark: Bool {
            switch self {
            case .click, .drag, .move: true
            case .scroll, .setValue: false
            }
        }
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

    @Test(arguments: RefreshScenario.allCases)
    func `a lock refusal after a refresh that focused web content is not safe to retry`(
        scenario: RefreshScenario
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.run(scenario)

        #expect(fixture.observation.requestCount == 1)
        #expect(fixture.refusedInputCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == true)
        #expect(report.retrySafe == false)
        #expect(report.details == Self.lockCause)
        // Only the observation ran; no click or pointer input is claimed.
        #expect(report.deliveryMechanism == DesktopActionOutcome.Delivery.Mechanism.capturePipeline.rawValue)
    }

    @Test(arguments: RefreshScenario.allCases)
    func `a lock refusal after a refresh that changed nothing stays a retry safe refusal`(
        scenario: RefreshScenario
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.outcome = .confirmedNoChange(route: .bridge)
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.run(scenario)

        #expect(fixture.observation.requestCount == 1)
        #expect(fixture.refusedInputCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        #expect(report.details == Self.lockCause)
    }

    @Test(arguments: RefreshScenario.allCases)
    func `a lock refusal of the refresh itself stays retry safe and keeps the published snapshot`(
        scenario: RefreshScenario
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.refusal = Fixture.refusal
        let published = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.run(scenario)

        #expect(fixture.observation.requestCount == 1)
        #expect(fixture.refusedInputCount == 0)
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        #expect(report.details == Self.lockCause)
        #expect(try await fixture.snapshots.listSnapshots().map(\.id) == [published])
        if scenario.withdrawsItsMark {
            #expect(fixture.snapshots.invalidationCutoffs.isEmpty)
            #expect(await fixture.snapshots.getMostRecentSnapshot() == published)
        }
    }

    private struct Report {
        let exitStatus: Int32
        let effect: String?
        let state: String?
        let deliveryMechanism: String?
        let details: String?
        let retrySafe: Bool?
        let mutationDispatched: Bool?
        let output: String
    }

    @MainActor
    private struct Fixture {
        static let refusal = DesktopLockError.heldByAnotherSession(remaining: .seconds(30))
            .preDispatchRefusal(route: .bridge)

        let automation: RefusingInputAutomationService
        /// `set-value` reaches input only through a host that can return a verifiable result.
        let elementAutomation = OutcomeStubAutomationService()
        let windows: SetupFocusWindowService
        let snapshots: StubSnapshotManager
        let observation: RefreshingObservationService

        init(focusOutcome: DesktopActionOutcome) {
            self.automation = RefusingInputAutomationService(refusal: Fixture.refusal)
            self.elementAutomation.uiAutomationOutcomeScript.appendFailure(Fixture.refusal, for: .setValue)
            self.windows = SetupFocusWindowService(focusOutcome: focusOutcome)
            let snapshots = StubSnapshotManager()
            self.snapshots = snapshots
            self.observation = RefreshingObservationService(snapshots: snapshots) { snapshotID in
                Fixture.detection(snapshotID: snapshotID, elementID: "B2")
            }
        }

        var refusedInputCount: Int {
            self.automation.refusedInputCount
                + self.elementAutomation.uiAutomationOutcomeScript.callCount(for: .setValue)
        }

        /// The latest snapshot holds only `B1`, so a command naming `B2` observes again.
        func publishSnapshotWithoutTheElement() async throws -> String {
            let snapshotID = try await self.snapshots.createSnapshot()
            try await self.snapshots.storeDetectionResult(
                snapshotId: snapshotID,
                result: Self.detection(snapshotID: snapshotID, elementID: "B1")
            )
            self.automation.setWaitForElementResult(
                WaitForElementResult(
                    found: true,
                    element: Self.detection(snapshotID: snapshotID, elementID: "B2").elements.findById("B2"),
                    waitTime: 0
                ),
                for: .elementId("B2")
            )
            return snapshotID
        }

        private static func detection(snapshotID: String, elementID: String) -> ElementDetectionResult {
            let element = DetectedElement(
                id: elementID,
                type: .button,
                label: "Save",
                bounds: CGRect(x: 40, y: 60, width: 80, height: 30)
            )
            return ElementDetectionResult(
                snapshotId: snapshotID,
                screenshotPath: "/tmp/synthetic-setup-focus.png",
                elements: DetectedElements(buttons: [element]),
                metadata: DetectionMetadata(
                    detectionTime: 0,
                    elementCount: 1,
                    method: "stub",
                    windowContext: WindowContext(
                        applicationName: "InputFixture",
                        applicationProcessId: InputFocusFixtures.processIdentifier,
                        applicationProcessStartIdentity: InputFocusFixtures.processStartIdentity,
                        windowTitle: "Input Fixture",
                        windowID: InputFocusFixtures.windowID,
                        windowBounds: InputFocusFixtures.bounds,
                        windowMutationIdentity: InputFocusFixtures.identity()
                    )
                )
            )
        }

        func run(_ scenario: RefreshScenario) async throws -> Report {
            let arguments: [String] = switch scenario {
            case .click: ["click", "--on", "B2"]
            case .drag: ["drag", "--from", "B2", "--to", "30,40"]
            case .move: ["move", "--on", "B2"]
            case .scroll: ["scroll", "--direction", "down", "--on", "B2"]
            case .setValue: ["set-value", "updated", "--on", "B2"]
            }
            return try await self.run(
                arguments: arguments,
                automation: scenario == .setValue ? self.elementAutomation : self.automation
            )
        }

        func run(_ scenario: Scenario) async throws -> Report {
            let arguments: [String] = switch scenario {
            case .coordinateClick: ["click", "--at", "30,40"]
            case .elementClick: try await ["click", "--on", "B1", "--snapshot", self.elementSnapshot()]
            case .drag: ["drag", "--from", "10,20", "--to", "30,40"]
            case .move: ["move", "--at", "30,40"]
            }
            return try await self.run(arguments: arguments, automation: self.automation)
        }

        private func run(arguments: [String], automation: StubAutomationService) async throws -> Report {
            // A foreground element click checks that the snapshot's application is frontmost.
            let application = ServiceApplicationInfo(
                processIdentifier: InputFocusFixtures.processIdentifier,
                processStartIdentity: InputFocusFixtures.processStartIdentity,
                bundleIdentifier: nil,
                name: "InputFixture"
            )
            let window = ["--window-id", String(InputFocusFixtures.windowID), "--foreground", "--json"]
            let services = InputExecutionHostServices(
                host: .remote,
                base: TestServicesFactory.makePeekabooServices(
                    applications: StubApplicationService(applications: [application]),
                    windows: self.windows,
                    snapshots: self.snapshots,
                    automation: automation
                ),
                desktopObservation: self.observation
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
                deliveryMechanism: (object["outcome"] as? [String: Any])?["delivery_mechanism"] as? String,
                details: error["details"] as? String,
                retrySafe: error["retry_safe"] as? Bool,
                mutationDispatched: error["mutation_dispatched"] as? Bool,
                output: result.stdout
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

    override func scroll(_: ScrollRequest) async throws {
        try self.refuse()
    }

    private func refuse() throws {
        self.refusedInputCount += 1
        throw self.refusal
    }
}

/// Observes again the way a host does for a missing element: publishes it into the reserved snapshot and reports
/// what the observation did to the desktop, by default a web-content focus.
@MainActor
private final class RefreshingObservationService: DesktopObservationActionResultProviding {
    var outcome = DesktopActionOutcome.dispatchedUnverified(
        route: .bridge,
        delivery: .init(mechanism: .capturePipeline, mode: .foreground),
        evidence: .deliveryAccepted,
        unitCount: .one
    )
    var refusal: DesktopActionFailure?
    private(set) var requestCount = 0
    private let snapshots: StubSnapshotManager
    private let detection: (String) -> ElementDetectionResult

    init(snapshots: StubSnapshotManager, detection: @escaping (String) -> ElementDetectionResult) {
        self.snapshots = snapshots
        self.detection = detection
    }

    func observe(_ request: DesktopObservationRequest) async throws -> DesktopObservationResult {
        try await self.observeActionResult(request).payload
    }

    func observeActionResult(
        _ request: DesktopObservationRequest
    ) async throws -> UIAutomationActionResult<DesktopObservationResult> {
        self.requestCount += 1
        if let refusal {
            throw refusal
        }
        let snapshotID = try #require(request.output.snapshotID)
        let elements = self.detection(snapshotID)
        try await self.snapshots.storeDetectionResult(snapshotId: snapshotID, result: elements)
        return UIAutomationActionResult(
            payload: DesktopObservationResult(
                target: ResolvedObservationTarget(kind: .frontmost),
                capture: CaptureResult(
                    imageData: Data(),
                    metadata: CaptureMetadata(size: CGSize(width: 1, height: 1), mode: .frontmost)
                ),
                elements: elements,
                diagnostics: DesktopObservationDiagnostics()
            ),
            outcome: self.outcome
        )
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
