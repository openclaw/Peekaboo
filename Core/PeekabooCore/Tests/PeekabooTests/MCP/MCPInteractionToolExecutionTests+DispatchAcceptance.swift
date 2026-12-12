import Foundation
import MCP
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore

/// `click.accept_dispatched` as MCP offers it: only a returned `dispatched_unverified` outcome may become a normal
/// response.
extension MCPToolExecutionTests {
    @MainActor
    @Test(arguments: [("single", 1), ("middle", 3), ("triple", 7)])
    func `Click tool accepts unverified dispatch only on explicit opt in`(variant: String, units: Int) async throws {
        let scripted = UIAutomationOutcomeScript.Response.outcome(.dispatchedUnverified(
            delivery: .init(mechanism: .windowTargetedEvents, mode: .background),
            evidence: .deliveryAccepted,
            unitCount: .init(units)))
        let flags: [String: Any] = variant == "single" ? [:] : [variant: true]

        let omitted = try await self.clickExactWindow(scripted, flags)
        let declined = try await self.clickExactWindow(scripted, flags.merging(["accept_dispatched": false]) { $1 })
        let accepted = try await self.clickExactWindow(scripted, flags.merging(["accept_dispatched": true]) { $1 })

        #expect(omitted.response.isError)
        #expect(declined.response.isError)
        #expect(!accepted.response.isError)
        #expect(Self.text(of: omitted.response).contains("Click did not return a confirmed outcome."))
        #expect(Self.text(of: declined.response) == Self.text(of: omitted.response))
        #expect(Self.text(of: accepted.response).hasPrefix(
            "⚠️ Click dispatched but not verified; observe the target before retrying"))
        let receipt = Self.wireReceipt(accepted.response)
        #expect(receipt == Self.wireReceipt(omitted.response))
        #expect(receipt == Self.wireReceipt(declined.response))
        #expect(receipt["state"] == .string("dispatched_unverified"))
        #expect(receipt["effect"] == .string("unverifiable"))
        #expect(receipt["escalation"] == .string("observe_before_retry"))
        #expect(receipt["mutation_dispatched"] == .bool(true))
        #expect(receipt["retry_safe"] == .bool(false))
        #expect(receipt["requires_fresh_observation"] == .bool(true))
        #expect(receipt["dispatched_unit_count"] == .int(units))
        #expect(receipt["target_receipt"]?.objectValue?["window_id"] == .int(42))
        for attempt in [omitted, declined, accepted] {
            #expect(attempt.automation.targetedClickCalls.count == 1)
            #expect(attempt.automation.uiAutomationOutcomeScript.totalCallCount == 1)
        }
    }

    @MainActor
    @Test
    func `Click opt in keeps still running evidence on an accepted action`() async throws {
        let scripted = UIAutomationOutcomeScript.Response.outcome(.dispatchedUnverified(
            delivery: .init(mechanism: .accessibilityAction, mode: .background),
            evidence: .operationStillRunning))

        let omitted = try await self.clickExactWindow(scripted)
        let accepted = try await self.clickExactWindow(scripted, ["accept_dispatched": true])

        #expect(omitted.response.isError)
        #expect(!accepted.response.isError)
        let receipt = Self.wireReceipt(accepted.response)
        #expect(receipt == Self.wireReceipt(omitted.response))
        #expect(receipt["evidence"] == .string("operation_still_running"))
        #expect(receipt["retry_safe"] == .bool(false))
        #expect(receipt["escalation"] == .string("observe_before_retry"))
        #expect(accepted.automation.uiAutomationOutcomeScript.totalCallCount == 1)
    }

    @MainActor
    @Test
    func `Click tool direct call still refuses a non boolean accept dispatched`() async throws {
        let attempt = try await self.clickExactWindow(.outcome(.confirmedNoChange()), ["accept_dispatched": "true"])

        #expect(attempt.response.isError)
        try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .invalidRequest, in: attempt.response)
        #expect(Self.text(of: attempt.response).contains("accept_dispatched must be a boolean"))
        #expect(attempt.automation.targetedClickCalls.isEmpty)
        #expect(attempt.automation.uiAutomationOutcomeScript.totalCallCount == 0)
    }

    @MainActor
    @Test(arguments: [false, true])
    func `Click tool without the MCP offer refuses accept dispatched before dispatch`(value: Bool) async throws {
        let scripted = UIAutomationOutcomeScript.Response.outcome(.dispatchedUnverified(
            delivery: .init(mechanism: .windowTargetedEvents, mode: .background),
            evidence: .deliveryAccepted))

        let injected = try await self.clickExactWindow(scripted, ["accept_dispatched": value], offered: false)
        let strict = try await self.clickExactWindow(scripted, offered: false)
        let offered = try await self.clickExactWindow(scripted)

        #expect(injected.response.isError)
        try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .invalidRequest, in: injected.response)
        #expect(Self.text(of: injected.response).contains("accept_dispatched is not offered"))
        #expect(injected.automation.targetedClickCalls.isEmpty)
        #expect(injected.automation.uiAutomationOutcomeScript.totalCallCount == 0)
        // Without the argument, offering the option changes nothing.
        #expect(strict.response.isError)
        #expect(Self.text(of: strict.response) == Self.text(of: offered.response))
        #expect(Self.wireReceipt(strict.response) == Self.wireReceipt(offered.response))
        #expect(strict.automation.targetedClickCalls.count == 1)
    }

    @MainActor
    @Test(arguments: ["confirmed_change", "confirmed_no_change", "unreported"])
    func `Click opt in leaves confirmed and unreported outcomes unchanged`(kind: String) async throws {
        let outcome: DesktopActionOutcome? = switch kind {
        case "confirmed_change":
            .confirmedChange(delivery: .init(mechanism: .windowTargetedEvents, mode: .background))
        case "confirmed_no_change":
            .confirmedNoChange()
        default:
            nil
        }

        let omitted = try await self.clickExactWindow(.outcome(outcome))
        let accepted = try await self.clickExactWindow(.outcome(outcome), ["accept_dispatched": true])

        #expect(!omitted.response.isError)
        #expect(!accepted.response.isError)
        #expect(Self.statusLine(of: accepted.response) == Self.statusLine(of: omitted.response))
        let receipt = Self.wireReceipt(accepted.response)
        #expect(receipt == Self.wireReceipt(omitted.response))
        #expect(receipt["state"] == outcome.map { Value.string($0.state.rawValue) })
        if outcome == nil {
            #expect(receipt["effect"] == nil)
            #expect(receipt["mutation_dispatched"] == nil)
        }
        #expect(accepted.automation.targetedClickCalls.count == 1)
    }

    @MainActor
    @Test
    func `Click opt in invents no receipt for a provider without outcomes`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation,
            snapshotOwner: self.uiSnapshots.owner)

        let response = try await context.catalogClickTool().execute(arguments: ToolArguments(raw: [
            "coords": "40,50",
            "foreground": true,
            "accept_dispatched": true,
        ]))

        #expect(!response.isError)
        // Only the requested delivery mode is reported: no state, effect, or dispatch claim.
        #expect(Self.wireReceipt(response) == ["delivery_mode": .string("foreground")])
        #expect(Self.text(of: response).contains("receiver effect was not reported"))
        #expect(automation.clickCalls.count == 1)
    }

    /// The response text is rendered after dispatch, so a coordinate `Int` cannot hold must not trap there.
    /// The scripted host only records the point; nothing reaches a desktop.
    @MainActor
    @Test(arguments: [
        ("40.9,-0.5", "(40, 0)"),
        ("-40.9,12", "(-40, 12)"),
        ("9223372036854774784,-9223372036854775808", "(9223372036854774784, -9223372036854775808)"),
        ("9223372036854775808,-9223372036854777856", "(9.223372036854776e+18, -9.223372036854778e+18)"),
        ("1e20,-1e308", "(1e+20, -1e+308)"),
    ])
    func `Opted in foreground click renders coordinates without trapping`(
        coords: String,
        rendered: String) async throws
    {
        let automation = OutcomeMockAutomationService(
            accessibilityGranted: true,
            outcome: .dispatchedUnverified(
                delivery: .init(mechanism: .globalEvents, mode: .foreground),
                evidence: .deliveryAccepted))
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation,
            snapshotOwner: self.uiSnapshots.owner)
        let tool = try context.catalogClickTool()
        let click: [String: Any] = ["coords": coords, "foreground": true]

        let omitted = try await tool.execute(arguments: ToolArguments(raw: click))
        let accepted = try await tool.execute(
            arguments: ToolArguments(raw: click.merging(["accept_dispatched": true]) { $1 }))

        #expect(omitted.isError)
        #expect(Self.text(of: omitted).contains("Click did not return a confirmed outcome."))
        #expect(!accepted.isError)
        #expect(Self.text(of: accepted).contains(" at \(rendered) in "))
        #expect(Self.wireReceipt(accepted) == Self.wireReceipt(omitted))
        #expect(Self.wireReceipt(accepted)["state"] == .string("dispatched_unverified"))
        let point = coords.split(separator: ",").compactMap { Double($0) }.map(Value.double)
        #expect(accepted.meta?.objectValue?["click_location"] == .object(["x": point[0], "y": point[1]]))
        #expect(automation.clickCalls.count == 2)
    }

    @MainActor
    @Test(arguments: ClickUnacceptedResult.allCases)
    func `Click opt in preserves every other unconfirmed result`(result: ClickUnacceptedResult) async throws {
        let omitted = try await self.clickExactWindow(result.response)
        let accepted = try await self.clickExactWindow(result.response, ["accept_dispatched": true])

        #expect(omitted.response.isError)
        #expect(accepted.response.isError)
        #expect(Self.text(of: accepted.response) == Self.text(of: omitted.response))
        let receipt = Self.wireReceipt(accepted.response)
        #expect(receipt == Self.wireReceipt(omitted.response))
        #expect(receipt["state"] == .string(result.expectedState.rawValue))
        #expect(accepted.automation.uiAutomationOutcomeScript.totalCallCount == 1)
    }

    @MainActor
    @Test
    func `Click opt in cannot dispatch against stale targets or unsupported routes`() async throws {
        let automation = OutcomeMockAutomationService(
            accessibilityGranted: true,
            outcome: .dispatchedUnverified(
                delivery: .init(mechanism: .windowTargetedEvents, mode: .background),
                evidence: .deliveryAccepted))
        let snapshots = InMemorySnapshotManager()
        let (snapshot, window) = try await self.makeExactCoordinateSnapshot(in: snapshots)
        let snapshotID = await snapshot.id
        let movedWindow = ServiceWindowInfo(
            windowID: window.windowID,
            title: window.title,
            bounds: window.bounds.offsetBy(dx: 10, dy: 0),
            mutationIdentity: window.mutationIdentity)
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation,
            windows: PointerPolicyWindowService(window: movedWindow),
            snapshots: snapshots,
            snapshotOwner: self.uiSnapshots.owner)
        try await MCPToolTestHelpers.publishSnapshotMetadata(snapshot, in: context)
        let tool = try context.catalogClickTool()

        let moved = try await tool.execute(arguments: ToolArguments(raw: [
            "coords": "200,200",
            "snapshot": snapshotID,
            "accept_dispatched": true,
        ]))
        let missing = try await tool.execute(arguments: ToolArguments(raw: [
            "coords": "200,200",
            "snapshot": SnapshotReference.generate().rawValue,
            "accept_dispatched": true,
        ]))
        let unreferenced = try await tool.execute(arguments: ToolArguments(raw: [
            "coords": "200,200",
            "accept_dispatched": true,
        ]))
        automation.supportsStatelessClickVariants = false
        let unsupported = try await tool.execute(arguments: ToolArguments(raw: [
            "coords": "200,200",
            "snapshot": snapshotID,
            "middle": true,
            "accept_dispatched": true,
        ]))

        for response in [moved, missing, unreferenced] {
            try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .targetUnavailable, in: response)
        }
        try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .runtimeIncompatible, in: unsupported)
        #expect(automation.clickCalls.isEmpty)
        #expect(automation.targetedClickCalls.isEmpty)
        #expect(automation.uiAutomationOutcomeScript.totalCallCount == 0)
    }

    /// Clicks one fresh background exact-window snapshot through a provider scripted with `scripted`.
    @MainActor
    private func clickExactWindow(
        _ scripted: UIAutomationOutcomeScript.Response,
        _ arguments: [String: Any] = [:],
        offered: Bool = true) async throws
        -> (response: ToolResponse, automation: OutcomeMockAutomationService)
    {
        let automation = OutcomeMockAutomationService(accessibilityGranted: true, outcome: .confirmedNoChange())
        automation.uiAutomationOutcomeScript.setDefaultResponse(scripted)
        let snapshots = InMemorySnapshotManager()
        let (snapshot, window) = try await self.makeExactCoordinateSnapshot(in: snapshots)
        let snapshotID = await snapshot.id
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation,
            windows: PointerPolicyWindowService(window: window),
            snapshots: snapshots,
            snapshotOwner: self.uiSnapshots.owner)
        try await MCPToolTestHelpers.publishSnapshotMetadata(snapshot, in: context)
        var raw = arguments
        raw["coords"] = "200,200"
        raw["snapshot"] = snapshotID
        let tool: any MCPTool = try offered ? context.catalogClickTool() : ClickTool(context: context)
        let response = try await tool.execute(arguments: ToolArguments(raw: raw))
        return (response, automation)
    }

    /// The `_meta` a wire client receives for a click response.
    private static func wireReceipt(_ response: ToolResponse) -> [String: Value] {
        MCPToolResponseMetadataProjector.externalFields(from: response.meta, toolName: "click")
    }

    private static func text(of response: ToolResponse) -> String {
        response.content.compactMap { content in
            guard case let .text(text, _, _) = content else { return nil }
            return text
        }.joined(separator: "\n")
    }

    private static func statusLine(of response: ToolResponse) -> Substring? {
        self.text(of: response).split(separator: "\n").first
    }
}

extension MCPToolContext {
    /// `click` as the MCP catalog builds it, which is the one that offers `accept_dispatched`.
    @MainActor
    func catalogClickTool() throws -> any MCPTool {
        try #require(MCPToolCatalog.unfilteredTools(context: self).first { $0.name == "click" })
    }
}

enum ClickUnacceptedResult: String, CaseIterable, Sendable {
    case suspectedNoop, partial, indeterminate, refused
    case refusalError, lostResponseError, dispatchedFailureError, indeterminateDeliveryError

    var expectedState: DesktopActionOutcome.State {
        switch self {
        case .suspectedNoop: .suspectedNoop
        case .partial: .partial
        case .indeterminate, .lostResponseError, .indeterminateDeliveryError: .indeterminate
        case .refused, .refusalError: .refused
        case .dispatchedFailureError: .dispatchedUnverified
        }
    }

    @MainActor
    var response: UIAutomationOutcomeScript.Response {
        let delivery = DesktopActionOutcome.Delivery(mechanism: .windowTargetedEvents, mode: .background)
        return switch self {
        case .suspectedNoop:
            .outcome(.suspectedNoop(delivery: delivery))
        case .partial:
            .outcome(.partial(delivery: delivery))
        case .indeterminate:
            .outcome(.indeterminate(delivery: delivery, evidence: .responseLost))
        case .refused:
            .outcome(.refused(reason: .targetUnavailable))
        case .refusalError:
            .failure(DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "Synthetic click refusal"))
        case .lostResponseError:
            .failure(DesktopActionFailure.indeterminate(
                delivery: delivery,
                evidence: .responseLost,
                message: "Synthetic click response loss"))
        case .dispatchedFailureError:
            // A thrown failure is not a returned receipt: the opt-in must never convert it to success.
            .failure(DesktopActionFailure.dispatchedUnverified(
                delivery: delivery,
                evidence: .deliveryAccepted,
                message: "Synthetic post-dispatch validation failure",
                hint: "Observe the target before retrying this click."))
        case .indeterminateDeliveryError:
            .failure(InputDeliveryIndeterminateError(
                operation: .click,
                causeDescription: "Synthetic delivery loss"))
        }
    }
}
