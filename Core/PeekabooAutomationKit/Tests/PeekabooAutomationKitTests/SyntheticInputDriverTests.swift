@preconcurrency import AXorcist
import CoreGraphics
import Foundation
import struct PeekabooFoundation.DesktopActionFailure
import struct PeekabooFoundation.DesktopActionOutcome
import enum PeekabooFoundation.PeekabooError
import enum PeekabooFoundation.TypeAction
import PeekabooFoundationTestSupport
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct SyntheticInputDriverTests {
    @Test
    func `legacy exact click adapter refuses only a denied single left value policy`() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let target = ExactWindowPointerTarget(
            identity: WindowMutationIdentity(
                windowID: 42,
                ownerProcessIdentifier: 12345,
                ownerProcessStartIdentity: 1,
                capturedBounds: bounds),
            bounds: bounds)
        let cases: [(Bool, MouseButton, Int)] = [
            (false, .left, 1), (true, .left, 1), (false, .right, 1),
            (false, .middle, 1), (false, .left, 2), (false, .left, 3),
        ]
        for (allowed, button, count) in cases {
            let recorded = ClickRecordingSyntheticInputDriver()
            let driver: any SyntheticInputDriving = recorded
            if !allowed, button == .left, count == 1 {
                let failure = await #expect(throws: DesktopActionFailure.self) {
                    try await driver.click(
                        at: CGPoint(x: 10, y: 20),
                        button: button,
                        count: count,
                        target: target,
                        allowsAccessibilityValueDelivery: allowed)
                }
                #expect(failure?.outcome.state == .refused)
                #expect(failure?.localizedDescription.contains("cannot enforce") == true)
                #expect(recorded.targetedClickAttempts == 0)
                #expect(recorded.events.isEmpty)
            } else {
                _ = try await driver.click(
                    at: CGPoint(x: 10, y: 20),
                    button: button,
                    count: count,
                    target: target,
                    allowsAccessibilityValueDelivery: allowed)
                #expect(recorded.targetedClickAttempts == 1)
                #expect(recorded.events == [.targetedClick(
                    point: CGPoint(x: 10, y: 20),
                    button: button,
                    count: count,
                    targetProcessIdentifier: 12345,
                    targetWindowID: 42)])
            }
        }
    }

    @Test
    func `long press uses ordinary mouse pressure`() throws {
        let point = CGPoint(x: 12, y: 34)
        let events = try SyntheticInputDriver.makePressHoldEvents(at: point, button: .left)

        #expect(events.down.type == .leftMouseDown)
        #expect(events.up.type == .leftMouseUp)
        #expect(events.down.location == point)
        #expect(events.up.location == point)
        #expect(events.down.getDoubleValueField(.mouseEventPressure) == 1)
    }

    @Test
    func `long press yields and always releases after cancellation`() async throws {
        let recorder = PressHoldRecorder()
        let driver = SyntheticInputDriver(
            postEventAccessEvaluator: { true },
            eventPoster: { event in
                recorder.eventTypes.append(event.type)
            },
            holdSleeper: { duration in
                recorder.durations.append(duration)
                await Task.yield()
                throw CancellationError()
            })

        do {
            try await driver.pressHold(at: CGPoint(x: 12, y: 34), button: .left, duration: 1.2)
            Issue.record("Expected the hold to be cancelled")
        } catch is CancellationError {
            // Expected. The deferred mouse-up must still be posted.
        }

        #expect(recorder.durations == [1.2])
        #expect(recorder.eventTypes == [.leftMouseDown, .leftMouseUp])
    }

    @Test
    func `long press rejects missing event synthesizing permission before mouse down`() async throws {
        let recorder = PressHoldRecorder()
        let driver = SyntheticInputDriver(
            postEventAccessEvaluator: { false },
            eventPoster: { event in recorder.eventTypes.append(event.type) },
            holdSleeper: { _ in Issue.record("Denied long press must not start its hold") })

        do {
            try await driver.pressHold(at: CGPoint(x: 12, y: 34), button: .left, duration: 1.2)
            Issue.record("Expected Event Synthesizing permission error")
        } catch PeekabooError.permissionDeniedEventSynthesizing {
            // Expected.
        }

        #expect(recorder.eventTypes.isEmpty)
    }

    @Test
    func `click service uses injected synthetic driver`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        let service = ClickService(
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic)

        let result = try await service.click(
            target: .coordinates(CGPoint(x: 12, y: 34)),
            clickType: .double,
            snapshotId: nil)

        #expect(result.path == UIInputExecutionPath.synth)
        #expect(result.outcome.delivery == .init(mechanism: .globalEvents, mode: .foreground))
        #expect(result.outcome.dispatchState == .dispatched(unitCount: nil))
        #expect(synthetic.events == [
            .click(point: CGPoint(x: 12, y: 34), button: .left, count: 2),
        ])
    }

    @Test
    func `long press stays stationary for the native gesture interval`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        let service = ClickService(
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic)
        let point = CGPoint(x: 12, y: 34)

        let result = try await service.click(
            target: .coordinates(point),
            clickType: .longPress,
            snapshotId: nil)

        #expect(result.path == UIInputExecutionPath.synth)
        #expect(synthetic.events == [
            .move(point),
            .pressHold(point: point, button: .left, duration: 1.2),
        ])
    }

    @Test
    func `scroll service uses injected synthetic driver`() async throws {
        let synthetic = RecordingSyntheticInputDriver(currentLocation: CGPoint(x: 20, y: 40))
        let service = ScrollService(
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic)

        let result = try await service.scroll(ScrollRequest(
            direction: .down,
            amount: 2,
            target: nil,
            smooth: false,
            delay: 0,
            snapshotId: nil,
            foreground: true))

        #expect(result.path == UIInputExecutionPath.synth)
        #expect(synthetic.events == [
            .currentLocation,
            .scroll(deltaX: 0, deltaY: -50, at: CGPoint(x: 20, y: 40)),
            .scroll(deltaX: 0, deltaY: -50, at: CGPoint(x: 20, y: 40)),
        ])
    }

    @Test
    func `background scroll never falls back to synthetic pointer input`() async throws {
        let synthetic = RecordingSyntheticInputDriver(currentLocation: CGPoint(x: 20, y: 40))
        let service = ScrollService(
            inputPolicy: UIInputPolicy(defaultStrategy: .actionFirst),
            syntheticInputDriver: synthetic)

        do {
            try await service.scroll(ScrollRequest(
                direction: .down,
                amount: 3,
                target: nil,
                smooth: false,
                delay: 0,
                snapshotId: nil))
            Issue.record("Expected background scroll to fail closed")
        } catch let error as PeekabooError {
            #expect(error.localizedDescription.contains("target"))
        }

        #expect(synthetic.events.isEmpty)
    }

    @Test
    func `type service uses injected synthetic driver`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        let service = TypeService(
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic)

        let result = try await service.type(
            text: "ab",
            target: nil,
            clearExisting: true,
            typingDelay: 0,
            snapshotId: nil)

        #expect(result.path == UIInputExecutionPath.synth)
        #expect(synthetic.events == [
            .hotkey(keys: ["cmd", "a"], holdDuration: 0.1),
            .tapKey(.delete, modifiers: []),
            .type("a", delayPerCharacter: 0),
            .type("b", delayPerCharacter: 0),
        ])
    }

    @Test(arguments: [[TypeAction.text("ab")], [.text("a"), .key(.tab)], [.text("a"), .clear]])
    func `zero delay typing stops before the next stroke`(actions: [TypeAction]) async throws {
        let synthetic = RecordingSyntheticInputDriver()
        synthetic.onType = { withUnsafeCurrentTask { $0?.cancel() } }
        var posted: [CGEventType] = []
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in false },
            foregroundKeyEventPoster: { posted.append($0.type) })
        let operation = Task {
            try await service.typeActions(actions, cadence: .fixed(milliseconds: 0), snapshotId: nil)
        }

        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            _ = try await operation.value
        }
        #expect(error?.emittedUnitCount == 1)
        #expect(error?.delivery?.mechanism == .globalEvents)
        #expect(error?.retrySafe == false)
        #expect(synthetic.events == [.type("a", delayPerCharacter: 0)])
        #expect(posted.isEmpty)
    }

    @Test
    func `cancellation during a foreground key finishes key up and stops typing`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        var posted: [CGEventType] = []
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in false },
            foregroundKeyEventPoster: { event in
                posted.append(event.type)
                if event.type == .keyDown {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        let operation = Task {
            try await service.typeActions([.key(.tab), .text("b")], cadence: .fixed(milliseconds: 0), snapshotId: nil)
        }

        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            _ = try await operation.value
        }
        #expect(error?.emittedUnitCount == 1)
        #expect(posted == [.keyDown, .keyUp])
        #expect(synthetic.events.isEmpty)
    }

    @Test
    func `cancellation before the first foreground stroke posts nothing`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return false
            })
        let operation = Task {
            try await service.typeActions([.text("a")], cadence: .fixed(milliseconds: 0), snapshotId: nil)
        }

        await #expect(throws: CancellationError.self) {
            _ = try await operation.value
        }
        #expect(synthetic.events.isEmpty)
    }

    @Test(arguments: [false, true], [0, 60000])
    func `legacy typing preserves the accepted prefix on cancellation`(clear: Bool, delay: Int) async throws {
        let synthetic = RecordingSyntheticInputDriver()
        synthetic.onType = { withUnsafeCurrentTask { $0?.cancel() } }
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in false })
        let operation = Task {
            try await service.type(text: "ab", target: nil, clearExisting: clear, typingDelay: delay, snapshotId: nil)
        }

        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            _ = try await operation.value
        }
        #expect(error?.emittedUnitCount == (clear ? 3 : 1))
        #expect(error?.retrySafe == false)
        let prefix: [RecordingSyntheticInputDriver.Event] = clear ? [
            .hotkey(keys: ["cmd", "a"], holdDuration: 0.1),
            .tapKey(.delete, modifiers: []),
        ] : []
        #expect(synthetic.events == prefix + [.type("a", delayPerCharacter: 0)])
    }

    @Test(arguments: [false, true])
    func `cancellation during the final typing delay reports all emitted units`(useActions: Bool) async throws {
        let synthetic = RecordingSyntheticInputDriver()
        synthetic.onType = { withUnsafeCurrentTask { $0?.cancel() } }
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in false })
        let operation = Task {
            if useActions {
                _ = try await service.typeActions([.text("a")], cadence: .fixed(milliseconds: 60000), snapshotId: nil)
            } else {
                _ = try await service.type(
                    text: "a",
                    target: nil,
                    clearExisting: false,
                    typingDelay: 60000,
                    snapshotId: nil)
            }
        }

        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            try await operation.value
        }
        #expect(error?.emittedUnitCount == 1)
        #expect(error?.retrySafe == false)
        #expect(error?.delivery == .init(mechanism: .globalEvents, mode: .foreground))
        #expect(synthetic.events == [.type("a", delayPerCharacter: 0)])
    }

    @Test(arguments: [false, true])
    func `targeted cancellation retains the focus click and subsequent keyboard prefix`(
        cancelAfterTyping: Bool) async throws
    {
        let snapshotId = SnapshotReferenceFixtures.first.rawValue
        let element = DetectedElement(
            id: "B1",
            type: .button,
            label: "Search",
            bounds: CGRect(x: 20, y: 30, width: 100, height: 40))
        let snapshots = try await InMemorySnapshotManager.containing(ElementDetectionResult(
            snapshotId: snapshotId,
            screenshotPath: "fixture.png",
            elements: DetectedElements(buttons: [element]),
            metadata: DetectionMetadata(detectionTime: 0, elementCount: 1, method: "test")))
        let synthetic = RecordingSyntheticInputDriver()
        if cancelAfterTyping {
            synthetic.onType = { withUnsafeCurrentTask { $0?.cancel() } }
        } else {
            synthetic.onClick = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let policy = UIInputPolicy(defaultStrategy: .synthOnly)
        let resolver = RecordingTypeAutomationElementResolver()
        let service = TypeService(
            snapshotManager: snapshots,
            clickService: ClickService(
                snapshotManager: snapshots,
                inputPolicy: policy,
                syntheticInputDriver: synthetic,
                automationElementResolver: resolver),
            inputPolicy: policy,
            syntheticInputDriver: synthetic,
            automationElementResolver: resolver)
        let operation = Task {
            try await service.type(
                text: "a",
                target: "B1",
                clearExisting: true,
                typingDelay: 60000,
                snapshotId: snapshotId)
        }

        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            _ = try await operation.value
        }
        let keyboard: [RecordingSyntheticInputDriver.Event] = cancelAfterTyping ? [
            .hotkey(keys: ["cmd", "a"], holdDuration: 0.1),
            .tapKey(.delete, modifiers: []),
            .type("a", delayPerCharacter: 0),
        ] : []
        #expect(error?.emittedUnitCount == 1 + keyboard.count)
        #expect(error?.retrySafe == false)
        #expect(error?.delivery == .init(mechanism: .globalEvents, mode: .foreground))
        #expect(synthetic.events == [.click(point: CGPoint(x: 70, y: 50), button: .left, count: 1)] + keyboard)
    }

    @Test(arguments: [60000, 9_007_199_254_740_992, Int.max])
    func `long typing delays cancel after the first synthetic character`(milliseconds: Int) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("type-delay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let signal = AsyncStream<Void>.makeStream()
        let synthetic = RecordingSyntheticInputDriver()
        synthetic.onType = {
            signal.continuation.yield()
            signal.continuation.finish()
        }
        let service = TypeService(
            snapshotManager: InMemorySnapshotManager(),
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in false },
            desktopOperationExecutor: DesktopOperationExecutor(
                laneCoordinator: DesktopOperationLaneCoordinator(coordinationRootURL: root)))
        let operation = Task { @MainActor in
            defer { signal.continuation.finish() }
            return try await service.type(
                text: "ab",
                target: nil,
                clearExisting: false,
                typingDelay: milliseconds,
                snapshotId: nil)
        }

        for await _ in signal.stream {
            break
        }
        operation.cancel()
        let error = await #expect(throws: InputDeliveryIndeterminateError.self) {
            _ = try await operation.value
        }
        #expect(error?.emittedUnitCount == 1)
        #expect(error?.retrySafe == false)
        #expect(synthetic.events == [.type("a", delayPerCharacter: 0)])
    }

    @Test(arguments: [60000, 9_007_199_254_740_992, Int.max])
    func `long scroll delays cancel after the first synthetic tick`(milliseconds: Int) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scroll-delay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let signal = AsyncStream<Void>.makeStream()
        let point = CGPoint(x: 20, y: 40)
        let synthetic = RecordingSyntheticInputDriver(currentLocation: point)
        synthetic.onScroll = {
            signal.continuation.yield()
            signal.continuation.finish()
        }
        let service = ScrollService(
            snapshotManager: InMemorySnapshotManager(),
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            desktopOperationExecutor: DesktopOperationExecutor(
                laneCoordinator: DesktopOperationLaneCoordinator(coordinationRootURL: root)))
        let operation = Task { @MainActor in
            defer { signal.continuation.finish() }
            return try await service.scroll(ScrollRequest(
                direction: .down, amount: 2, delay: milliseconds, foreground: true))
        }

        for await _ in signal.stream {
            break
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await operation.value
        }
        #expect(synthetic.events == [
            .currentLocation,
            .scroll(deltaX: 0, deltaY: -50, at: point),
        ])
    }

    @Test
    func `zero delay pointer step cancels before the next point`() async throws {
        let operation = Task {
            try await GestureService.pauseBetweenSteps(for: .zero)
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) {
            try await operation.value
        }
    }

    @Test
    func `zero delay scroll cancels after the first synthetic tick`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scroll-zero-delay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let point = CGPoint(x: 20, y: 40)
        let synthetic = RecordingSyntheticInputDriver(currentLocation: point)
        synthetic.onScroll = {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let service = ScrollService(
            snapshotManager: InMemorySnapshotManager(),
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            desktopOperationExecutor: DesktopOperationExecutor(
                laneCoordinator: DesktopOperationLaneCoordinator(coordinationRootURL: root)))
        let operation = Task {
            try await service.scroll(ScrollRequest(
                direction: .down, amount: 2, delay: 0, foreground: true))
        }
        await #expect(throws: CancellationError.self) {
            _ = try await operation.value
        }
        #expect(synthetic.events == [
            .currentLocation,
            .scroll(deltaX: 0, deltaY: -50, at: point),
        ])
    }

    @Test
    func `type action security tracks only nonempty text delivered to a secure field`() {
        #expect(TypeService.actionTypesSensitiveText(.text("secret"), focusedElementIsSecure: true))
        #expect(!TypeService.actionTypesSensitiveText(.text(""), focusedElementIsSecure: true))
        #expect(!TypeService.actionTypesSensitiveText(.key(.tab), focusedElementIsSecure: true))
        #expect(!TypeService.actionTypesSensitiveText(.text("public"), focusedElementIsSecure: false))
    }

    @Test
    func `type actions sample security immediately before every text segment`() async throws {
        let synthetic = RecordingSyntheticInputDriver()
        var securitySamples = [false, true].makeIterator()
        let service = TypeService(
            inputPolicy: UIInputPolicy(defaultStrategy: .synthOnly),
            syntheticInputDriver: synthetic,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: { _ in securitySamples.next() ?? false })

        let summary = try await service.typeActionsTrackingSecureInput(
            [.text("public"), .text("secret")],
            cadence: .fixed(milliseconds: 0),
            snapshotId: nil,
            targetProcessIdentifier: nil)

        #expect(summary.typedIntoSecureField)
        #expect(summary.result.totalCharacters == 12)
        #expect(synthetic.events.compactMap { event -> String? in
            guard case let .type(text, _) = event else { return nil }
            return text
        }.joined() == "publicsecret")
    }
}

@MainActor
private final class PressHoldRecorder {
    var eventTypes: [CGEventType] = []
    var durations: [TimeInterval] = []
}

@MainActor
private final class RecordingSyntheticInputDriver: SyntheticInputDriving {
    enum Event: Equatable {
        case click(point: CGPoint, button: MouseButton, count: Int)
        case move(CGPoint)
        case currentLocation
        case pressHold(point: CGPoint, button: MouseButton, duration: TimeInterval)
        case scroll(deltaX: Double, deltaY: Double, at: CGPoint?)
        case type(String, delayPerCharacter: TimeInterval)
        case tapKey(SpecialKey, modifiers: CGEventFlags)
        case hotkey(keys: [String], holdDuration: TimeInterval)
    }

    private let location: CGPoint?
    private(set) var events: [Event] = []
    var onClick: (() -> Void)?
    var onType: (() -> Void)?
    var onScroll: (() -> Void)?

    init(currentLocation: CGPoint? = nil) {
        self.location = currentLocation
    }

    func click(at point: CGPoint, button: MouseButton, count: Int) throws -> DesktopActionOutcome {
        self.events.append(.click(point: point, button: button, count: count))
        self.onClick?()
        return Self.clickOutcome
    }

    func click(
        at point: CGPoint,
        button: MouseButton,
        count: Int,
        targetProcessIdentifier _: pid_t) async throws -> DesktopActionOutcome
    {
        self.events.append(.click(point: point, button: button, count: count))
        return Self.clickOutcome
    }

    func move(to point: CGPoint) throws {
        self.events.append(.move(point))
    }

    func currentLocation() -> CGPoint? {
        self.events.append(.currentLocation)
        return self.location
    }

    func pressHold(at point: CGPoint, button: MouseButton, duration: TimeInterval) async throws {
        self.events.append(.pressHold(point: point, button: button, duration: duration))
    }

    func scroll(deltaX: Double, deltaY: Double, at point: CGPoint?) throws {
        self.events.append(.scroll(deltaX: deltaX, deltaY: deltaY, at: point))
        self.onScroll?()
    }

    func type(_ text: String, delayPerCharacter: TimeInterval) throws {
        self.events.append(.type(text, delayPerCharacter: delayPerCharacter))
        self.onType?()
    }

    func tapKey(_ key: SpecialKey, modifiers: CGEventFlags) throws {
        self.events.append(.tapKey(key, modifiers: modifiers))
    }

    func hotkey(keys: [String], holdDuration: TimeInterval) throws {
        self.events.append(.hotkey(keys: keys, holdDuration: holdDuration))
    }

    private static let clickOutcome = DesktopActionOutcome.dispatchedUnverified(
        delivery: .init(mechanism: .globalEvents, mode: .foreground),
        evidence: .deliveryAccepted)
}
