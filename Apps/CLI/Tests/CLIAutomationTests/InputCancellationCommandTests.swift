import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

#if !PEEKABOO_SKIP_AUTOMATION
@Suite(.serialized, .tags(.safe))
@MainActor
struct InputCancellationCommandTests {
    @Test(arguments: [
        ["type", "ab"],
        ["press", "cmd+a", "--hold", "1s"],
        ["scroll", "--direction", "down", "--amount", "2"],
        ["drag", "--from", "10,20", "--to", "30,40"],
        ["move", "--at", "30,40"],
    ])
    func `cancelling a command reaches the suspended provider and preserves accepted input`(
        arguments: [String]
    ) async throws {
        let automation = SuspendedInputService()
        let context = TestServicesFactory.makeAutomationTestContext(automation: automation)
        let command = Task {
            defer { automation.entered.continuation.finish() }
            return try await InProcessCommandRunner.runWithOwnedRuntime(
                arguments + ["--foreground", "--json", "--no-remote"],
                services: context.services
            )
        }

        for await resume in automation.entered.stream {
            command.cancel()
            resume.resume()
        }
        let result = try await command.value
        #expect(automation.observedCancellation)
        #expect(automation.acceptedUnits == 1)
        #expect(result.exitStatus != 0)
        let response = try JSONDecoder().decode(JSONResponse.self, from: Data(result.combinedOutput.utf8))
        #expect(response.outcome?.state == .indeterminate)
        #expect(response.outcome?.dispatchState.mutationDispatched == true)
        #expect(response.outcome?.dispatchState.unitCount == .one)
        #expect(response.outcome?.retrySafety == .unsafe)
    }

    @Test
    func `process typing preserves cancellation and the pinned identity`() async throws {
        let automation = SuspendedInputService()
        let identity = InputFocusFixtures.identity().processIdentity
        let command = Task {
            defer { automation.entered.continuation.finish() }
            return try await AutomationServiceBridge.typeActions(
                automation: automation,
                request: TypeActionsRequest(actions: [.key(.tab)], cadence: .fixed(milliseconds: 0), snapshotId: nil),
                expectedProcessIdentity: identity
            )
        }

        for await resume in automation.entered.stream {
            command.cancel()
            resume.resume()
        }
        let failure = await #expect(throws: DesktopActionFailure.self) {
            _ = try await command.value
        }
        #expect(automation.targetedTypeActionsCalls.first?.expectedProcessIdentity == identity)
        #expect(automation.observedCancellation)
        #expect(automation.acceptedUnits == 1)
        #expect(failure?.outcome.retrySafety == .unsafe)
    }
}

@MainActor
private final class SuspendedInputService: StubAutomationService {
    let entered = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
    private(set) var observedCancellation = false
    private(set) var acceptedUnits = 0

    private func dispatch() async throws {
        self.acceptedUnits += 1
        await withCheckedContinuation { self.entered.continuation.yield($0) }
        self.observedCancellation = Task.isCancelled
        if self.observedCancellation {
            throw DesktopActionFailure.indeterminate(
                delivery: self.targetedTypeActionsCalls.isEmpty
                    ? .init(mechanism: .globalEvents, mode: .foreground)
                    : .init(mechanism: .processTargetedEvents, mode: .background),
                evidence: .completionUnknown,
                unitCount: .one,
                message: "Cancelled after one input unit"
            )
        }
        self.acceptedUnits += 1
    }

    override func typeActions(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?
    ) async throws -> TypeResult {
        try await self.dispatch()
        return try await super.typeActions(actions, cadence: cadence, snapshotId: snapshotId)
    }

    override func hotkey(keys _: String, holdDuration _: Int) async throws {
        try await self.dispatch()
    }

    override func scroll(_ request: ScrollRequest) async throws {
        try await self.dispatch()
    }

    override func drag(_ request: DragOperationRequest) async throws {
        try await self.dispatch()
    }

    override func moveMouse(
        to _: CGPoint,
        duration _: Int,
        steps _: Int,
        profile _: MouseMovementProfile
    ) async throws {
        try await self.dispatch()
    }
}
#endif
