import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooBridge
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

    /// What the observations for a drag's two endpoints did.
    enum EndpointRefreshes: String, Sendable {
        case focusedThenUnchanged, unchangedThenFocused, focusedThenRefused
    }

    /// The capture commands that focus a target before capturing. `capture video` reads a file and focuses nothing.
    enum CaptureRoute: String, CaseIterable, Sendable {
        case live, action
    }

    fileprivate static let lockCause = "DESKTOP_LOCK_REFUSAL:held_by_other"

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

    @Test(arguments: [RefreshScenario.click, .drag, .move])
    func `a refused input after a refresh that changed nothing leaves the fresh snapshot for the next command`(
        scenario: RefreshScenario
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.outcome = .confirmedNoChange(route: .bridge)
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let refused = try await fixture.run(scenario)
        let fresh = try #require(fixture.observation.publishedSnapshotIDs.last)

        #expect(refused.mutationDispatched == false)
        #expect(refused.retrySafe == true)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == fresh)

        let retried = try await fixture.run(scenario)

        // The retry finds its element in the snapshot the refused command published.
        #expect(fixture.observation.requestCount == 1, Comment(rawValue: retried.output))
        #expect(fixture.refusedInputCount == 2, Comment(rawValue: retried.output))
        #expect(retried.retrySafe == true)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == fresh)
    }

    @Test
    func `a drag whose two endpoint refreshes changed nothing leaves the last snapshot for the next command`()
    async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.outcome = .confirmedNoChange(route: .bridge)
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let refused = try await fixture.dragBetweenMissingElements()
        let fresh = try #require(fixture.observation.publishedSnapshotIDs.last)

        #expect(fixture.observation.publishedSnapshotIDs.count == 2)
        #expect(fixture.refusedInputCount == 1, Comment(rawValue: refused.output))
        #expect(refused.mutationDispatched == false)
        #expect(refused.retrySafe == true)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == fresh)

        let retried = try await fixture.dragBetweenMissingElements()

        #expect(fixture.observation.requestCount == 2, Comment(rawValue: retried.output))
        #expect(fixture.refusedInputCount == 2, Comment(rawValue: retried.output))
        #expect(await fixture.snapshots.getMostRecentSnapshot() == fresh)
    }

    @Test
    func `a drag refused at its second endpoint refresh leaves the first snapshot for the next command`()
    async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.script = [.success(.confirmedNoChange(route: .bridge)), .failure(Fixture.refusal)]
        fixture.observation.outcome = .confirmedNoChange(route: .bridge)
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let refused = try await fixture.dragBetweenMissingElements()
        let first = try #require(fixture.observation.publishedSnapshotIDs.first)

        #expect(fixture.observation.publishedSnapshotIDs.count == 1)
        #expect(fixture.refusedInputCount == 0)
        #expect(refused.mutationDispatched == false)
        #expect(refused.retrySafe == true)
        #expect(refused.details == Self.lockCause)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == first)

        _ = try await fixture.dragBetweenMissingElements()

        // Only the second endpoint is observed again.
        #expect(fixture.observation.requestCount == 3)
        #expect(fixture.observation.publishedSnapshotIDs.count == 2)
    }

    @Test(arguments: [EndpointRefreshes.focusedThenUnchanged, .unchangedThenFocused, .focusedThenRefused])
    func `a drag keeps its mark when either endpoint refresh may have changed the desktop`(
        refreshes: EndpointRefreshes
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        let unchanged = DesktopActionOutcome.confirmedNoChange(route: .bridge)
        let focused = fixture.observation.outcome
        fixture.observation.script = switch refreshes {
        case .focusedThenUnchanged: [.success(focused), .success(unchanged)]
        case .unchangedThenFocused: [.success(unchanged), .success(focused)]
        case .focusedThenRefused: [.success(focused), .failure(Fixture.refusal)]
        }
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.dragBetweenMissingElements()

        #expect(fixture.observation.requestCount == 2, Comment(rawValue: report.output))
        #expect(report.mutationDispatched == true)
        #expect(report.retrySafe == false)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == nil)
    }

    fileprivate struct Report {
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
    fileprivate struct Fixture {
        static let refusal = DesktopLockError.heldByAnotherSession(remaining: .seconds(30))
            .preDispatchRefusal(route: .bridge)

        let automation: RefusingInputAutomationService
        /// `set-value` reaches input only through a host that can return a verifiable result.
        let elementAutomation = OutcomeStubAutomationService()
        let windows: SetupFocusWindowService
        let snapshots: StubSnapshotManager
        let observation: RefreshingObservationService
        let screenCapture = StubScreenCaptureService()
        /// This user's own snapshots, which a command on a selected Bridge route invalidates too.
        let localSnapshots = StubSnapshotManager()
        /// Exists only if `capture action` released its child command.
        let childMarker = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-capture-focus-child-\(UUID().uuidString)")

        init(focusOutcome: DesktopActionOutcome) {
            self.automation = RefusingInputAutomationService(refusal: Fixture.refusal)
            self.elementAutomation.uiAutomationOutcomeScript.appendFailure(Fixture.refusal, for: .setValue)
            self.windows = SetupFocusWindowService(focusOutcome: focusOutcome)
            let snapshots = StubSnapshotManager()
            self.snapshots = snapshots
            self.observation = RefreshingObservationService(snapshots: snapshots) { snapshotID, publication in
                // The first observation finds `B2`; a later one also finds `B3`.
                Fixture.detection(snapshotID: snapshotID, elementIDs: publication == 1 ? ["B2"] : ["B2", "B3"])
            }
        }

        func dragBetweenMissingElements() async throws -> Report {
            try await self.run(arguments: ["drag", "--from", "B2", "--to", "B3"], automation: self.automation)
        }

        func capture(_ route: CaptureRoute, focus: String, durationMilliseconds: Int = 3000) async throws -> Report {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-capture-focus-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let output = directory.appendingPathComponent("output").path
            let target = ["--mode", "window", "--app", "InputFixture", "--capture-focus", focus, "--path", output]
            let arguments = switch route {
            case .live:
                ["capture", "live"] + target + ["--duration", "\(durationMilliseconds)ms", "--json"]
            case .action:
                ["capture", "action"] + target
                    + ["--json", "--", "/usr/bin/touch", self.childMarker.path]
            }
            return try await self.execute(arguments: arguments, automation: self.automation)
        }

        /// `see --web-focus` on a selected Bridge route, which also invalidates this user's local snapshots.
        func seeWithWebFocus() async throws -> Report {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-see-web-focus-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            return try await self.execute(
                arguments: [
                    "see", "--app", "InputFixture", "--web-focus",
                    "--path", directory.appendingPathComponent("see.png").path, "--json",
                ],
                automation: self.automation,
                selectedRemoteSocketPath: directory.appendingPathComponent("absent.sock").path
            )
        }

        var refusedInputCount: Int {
            self.automation.refusedInputCount
                + self.elementAutomation.uiAutomationOutcomeScript.callCount(for: .setValue)
        }

        /// The latest snapshot holds only `B1`, so a command naming `B2` or `B3` observes again.
        func publishSnapshotWithoutTheElement() async throws -> String {
            let snapshotID = try await self.snapshots.createSnapshot()
            try await self.snapshots.storeDetectionResult(
                snapshotId: snapshotID,
                result: Self.detection(snapshotID: snapshotID, elementIDs: ["B1"])
            )
            let observed = Self.detection(snapshotID: snapshotID, elementIDs: ["B2", "B3"]).elements
            for elementID in ["B2", "B3"] {
                self.automation.setWaitForElementResult(
                    WaitForElementResult(found: true, element: observed.findById(elementID), waitTime: 0),
                    for: .elementId(elementID)
                )
            }
            return snapshotID
        }

        private static func detection(snapshotID: String, elementIDs: [String]) -> ElementDetectionResult {
            let elements = elementIDs.enumerated().map { index, elementID in
                DetectedElement(
                    id: elementID,
                    type: .button,
                    label: "Save",
                    bounds: CGRect(x: 40 + index * 120, y: 60, width: 80, height: 30)
                )
            }
            return ElementDetectionResult(
                snapshotId: snapshotID,
                screenshotPath: "/tmp/synthetic-setup-focus.png",
                elements: DetectedElements(buttons: elements),
                metadata: DetectionMetadata(
                    detectionTime: 0,
                    elementCount: elements.count,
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
            let window = ["--window-id", String(InputFocusFixtures.windowID), "--foreground", "--json"]
            return try await self.execute(arguments: arguments + window, automation: automation)
        }

        private func execute(
            arguments: [String],
            automation: StubAutomationService,
            selectedRemoteSocketPath: String? = nil
        ) async throws -> Report {
            // A foreground element click checks that the snapshot's application is frontmost.
            let application = ServiceApplicationInfo(
                processIdentifier: InputFocusFixtures.processIdentifier,
                processStartIdentity: InputFocusFixtures.processStartIdentity,
                bundleIdentifier: nil,
                name: "InputFixture"
            )
            let services = InputExecutionHostServices(
                host: .remote,
                base: TestServicesFactory.makePeekabooServices(
                    applications: StubApplicationService(applications: [application]),
                    windows: self.windows,
                    snapshots: self.snapshots,
                    automation: automation,
                    screenCapture: self.screenCapture
                ),
                desktopObservation: self.observation
            )

            let result = try await InProcessCommandRunner.runWithOwnedRuntime(
                arguments,
                services: services,
                authenticatedHostIdentity: Self.captureHostIdentity(),
                selectedRemoteSocketPath: selectedRemoteSocketPath,
                localSnapshots: self.localSnapshots
            )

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

        /// `capture action` runs only against a host with a signed identity; this one is synthetic.
        private static func captureHostIdentity() throws -> PeekabooBridgeAuthenticatedHostIdentity {
            try PeekabooBridgeAuthenticatedHostIdentity(
                processIdentifier: getpid(),
                processStartIdentity: #require(SystemIdentityResolver.processStartIdentity(getpid())),
                signingIdentifier: "boo.peekaboo.tests",
                teamIdentifier: "Y5PE65HELJ",
                codeSignatureHash: String(repeating: "a", count: 40),
                sourceCommit: String(repeating: "b", count: 40),
                bundleShortVersion: "4.2.3",
                bundleVersion: "1"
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

extension SetupFocusRefusalReceiptTests {
    @Test(arguments: CaptureRoute.allCases, ["auto", "foreground"])
    func `a lock refusal of capture focus stays retry safe and keeps the published snapshot`(
        route: CaptureRoute,
        focus: String
    ) async throws {
        let fixture = Fixture(focusOutcome: InputFocusFixtures.focusOutcome)
        fixture.windows.focusError = Fixture.refusal
        let published = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.capture(route, focus: focus)

        #expect(fixture.windows.focusCallCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        // `capture live` is not an action command, so its envelope carries neither an effect nor a cause.
        #expect(report.effect == (route == .action ? "refused" : nil))
        #expect(report.details == (route == .action ? Self.lockCause : nil))
        #expect(fixture.screenCapture.captureVisualizerModes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.childMarker.path))
        #expect(fixture.snapshots.invalidationCutoffs.isEmpty)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == published)
    }

    @Test(arguments: CaptureRoute.allCases)
    func `a capture focus that may have dispatched keeps the mark and is not safe to retry`(
        route: CaptureRoute
    ) async throws {
        let fixture = Fixture(focusOutcome: InputFocusFixtures.focusOutcome)
        fixture.windows.focusError = DesktopActionFailure.indeterminate(
            route: .bridge,
            evidence: .completionUnknown,
            message: "The host may have focused the window.",
            hint: "Observe the target before retrying."
        )
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.capture(route, focus: "foreground")

        #expect(fixture.windows.focusCallCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == true)
        #expect(report.retrySafe == false)
        #expect(!FileManager.default.fileExists(atPath: fixture.childMarker.path))
        #expect(!fixture.snapshots.invalidationCutoffs.isEmpty)
    }

    @Test
    func `a live capture that fails after its focus still reports the dispatch`() async throws {
        let fixture = Fixture(focusOutcome: InputFocusFixtures.focusOutcome)
        fixture.screenCapture.captureWindowByIdHandler = { _, _ in
            throw PeekabooError.operationError(message: "The capture fixture produces no frame.")
        }
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.capture(.live, focus: "foreground", durationMilliseconds: 300)

        #expect(fixture.windows.focusCallCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1, Comment(rawValue: report.output))
        #expect(report.mutationDispatched == true)
        #expect(report.retrySafe == false)
        #expect(!fixture.snapshots.invalidationCutoffs.isEmpty)
    }
}

extension SetupFocusRefusalReceiptTests {
    /// What went wrong with a `see --web-focus` observation that may already have acted.
    enum UncertainObservation: String, CaseIterable, Sendable {
        case uncertainFailure, failureAfterFocus, refusalAfterRecordedDispatch
    }

    @Test
    func `a Bridge refusal of see web focus keeps every published snapshot`() async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        fixture.observation.refusal = Fixture.refusal
        let published = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.seeWithWebFocus()

        #expect(fixture.observation.requestCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(report.mutationDispatched == false)
        #expect(report.retrySafe == true)
        #expect(report.effect == "refused")
        #expect(report.details == Self.lockCause)
        #expect(fixture.snapshots.invalidationCutoffs.isEmpty)
        #expect(fixture.localSnapshots.invalidationCutoffs.isEmpty)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == published)
        // The refused request's own pending snapshot is gone.
        #expect(try await fixture.snapshots.listSnapshots().map(\.id) == [published])
    }

    @Test(arguments: UncertainObservation.allCases)
    func `a see web focus that may have acted still invalidates host and local snapshots`(
        observation: UncertainObservation
    ) async throws {
        let fixture = Fixture(focusOutcome: .confirmedNoChange(route: .bridge))
        switch observation {
        case .uncertainFailure:
            fixture.observation.refusal = DesktopActionFailure.indeterminate(
                route: .bridge,
                evidence: .completionUnknown,
                message: "The host may have focused web content.",
                hint: "Observe the target before retrying."
            )
        case .failureAfterFocus:
            // The stub observation saves no screenshot, so publication fails after the reported focus.
            break
        case .refusalAfterRecordedDispatch:
            fixture.observation.recordsDispatchBeforeRefusing = true
            fixture.observation.refusal = Fixture.refusal
        }
        _ = try await fixture.publishSnapshotWithoutTheElement()

        let report = try await fixture.seeWithWebFocus()

        #expect(fixture.observation.requestCount == 1, Comment(rawValue: report.output))
        #expect(report.exitStatus == 1)
        #expect(!fixture.snapshots.invalidationCutoffs.isEmpty)
        #expect(!fixture.localSnapshots.invalidationCutoffs.isEmpty)
        #expect(await fixture.snapshots.getMostRecentSnapshot() == nil)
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
    /// An earlier step of the same observation that reported a dispatch before the failure arrives.
    var recordsDispatchBeforeRefusing = false
    /// Consumed one per request before `outcome` and `refusal` apply.
    var script: [Result<DesktopActionOutcome, DesktopActionFailure>] = []
    private(set) var requestCount = 0
    private(set) var publishedSnapshotIDs: [String] = []
    private let snapshots: StubSnapshotManager
    private let detection: (String, Int) -> ElementDetectionResult

    init(snapshots: StubSnapshotManager, detection: @escaping (String, Int) -> ElementDetectionResult) {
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
        let reported: DesktopActionOutcome
        if !self.script.isEmpty {
            reported = try self.script.removeFirst().get()
        } else if let refusal {
            if self.recordsDispatchBeforeRefusing {
                DesktopObservationActionProgressContext.record(
                    UIAutomationActionResult(payload: (), outcome: self.outcome)
                )
            }
            throw refusal
        } else {
            reported = self.outcome
        }
        let snapshotID = try #require(request.output.snapshotID)
        self.publishedSnapshotIDs.append(snapshotID)
        let elements = self.detection(snapshotID, self.publishedSnapshotIDs.count)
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
            outcome: reported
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
