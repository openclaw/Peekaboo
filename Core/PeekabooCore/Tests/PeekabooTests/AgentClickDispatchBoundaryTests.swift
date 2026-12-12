import Foundation
import MCP
import PeekabooAgentRuntimeTestSupport
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import Tachikoma
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooCore

/// `click.accept_dispatched` is offered by the MCP catalog only. The built-in Agent click keeps its strict contract.
@Suite(AuthorityTestIsolation())
@MainActor
struct AgentClickDispatchBoundaryTests {
    @Test
    func `Native Agent click keeps its schema while the MCP catalog offers dispatch acceptance`() throws {
        let service = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services())
        let native = service.createClickTool()
        let context = service.makeToolContext()
        let strict = ClickTool(context: context)
        let catalog = try context.catalogClickTool()

        #expect(native.parameters.properties.keys.sorted() == [
            "background", "coordinate_reference", "coordinate_space", "coords", "double", "foreground", "middle",
            "modifiers", "on", "pid", "query", "right", "snapshot", "triple", "wait_for",
        ])
        #expect(native.description == strict.description)
        #expect(!native.description.contains("accept_dispatched"))

        let strictProperties = try Self.properties(strict.inputSchema)
        var catalogProperties = try Self.properties(catalog.inputSchema)
        let acceptance = try #require(catalogProperties.removeValue(forKey: "accept_dispatched")?.objectValue)
        #expect(acceptance["type"] == .string("boolean"))
        #expect(acceptance["default"] == .bool(false))
        #expect(catalogProperties == strictProperties)
        #expect(catalog.description != strict.description)
        #expect(catalog.description.replacingOccurrences(
            of: "\nAn accepted but unverified click without modifiers is an error unless accept_dispatched is true.",
            with: "") == strict.description)
    }

    @Test(arguments: [false, true])
    func `Native Agent click cannot opt in through raw arguments`(value: Bool) async throws {
        let fixture = try await MCPSnapshotMutationTestFixture.make()
        fixture.automation.uiAutomationOutcomeScript.setDefaultOutcome(.dispatchedUnverified(
            delivery: .init(mechanism: .windowTargetedEvents, mode: .background),
            evidence: .deliveryAccepted,
            unitCount: .one))
        let service = try Self.agent(over: fixture)
        let owner = MCPToolSnapshotOwner()
        await fixture.publishUISnapshot(into: MCPToolUISnapshotStore(owner: owner))
        let click = PeekabooAgentService.$toolConstructionSnapshotOwner.withValue(owner) {
            service.createClickTool()
        }
        let ordinary: [String: AnyAgentToolValue] = [
            "on": AnyAgentToolValue(string: "T1"),
            "snapshot": AnyAgentToolValue(string: fixture.snapshotID),
            "wait_for": AnyAgentToolValue(int: 0),
        ]
        let injected = ordinary.merging(["accept_dispatched": AnyAgentToolValue(bool: value)]) { $1 }
        let reads = fixture.targetInventoryReads

        // Direct invocation skips the runner's preflight, so the tool boundary has to refuse on its own.
        let direct = try await Self.failure(of: click, arguments: injected)
        #expect(direct.message.contains("accept_dispatched"))
        #expect(direct.metadata?.objectValue?["state"]?.stringValue == "refused")
        #expect(direct.metadata?.objectValue?["mutation_dispatched"]?.boolValue == false)

        let run = try await Self.runnerResult(of: injected, click: click, service: service)
        #expect(run.isError)
        #expect(run.failure?.message.contains("accept_dispatched") == true)
        #expect(run.failure?.metadata?.objectValue?["mutation_dispatched"]?.boolValue == false)

        #expect(fixture.targetInventoryReads == reads)
        #expect(fixture.coordinator.prepareCount == 0)
        #expect(fixture.snapshots.beginCalls.isEmpty)
        #expect(fixture.automation.mutationCalls == 0)

        // Control: the same probes see an ordinary click, which still reports unverified dispatch as an error.
        let unverified = try await Self.runnerResult(of: ordinary, click: click, service: service)
        #expect(unverified.isError)
        #expect(unverified.failure?.metadata?.objectValue?["state"]?.stringValue == "dispatched_unverified")
        #expect(fixture.targetInventoryReads > reads)
        #expect(fixture.coordinator.prepareCount == 1)
        #expect(fixture.automation.mutationCalls == 1)
    }

    /// An Agent service whose native tools reach the fixture's scripted desktop.
    private static func agent(over fixture: MCPSnapshotMutationTestFixture) throws -> PeekabooAgentService {
        let base = AuthorityTestSupport.services()
        let services = PeekabooServices(
            logging: base.logging,
            screenCapture: base.screenCapture,
            applications: fixture.applications,
            automation: fixture.automation,
            windows: fixture.windows,
            menu: base.menu,
            dock: base.dock,
            dialogs: base.dialogs,
            snapshots: fixture.snapshots,
            files: base.files,
            clipboard: base.clipboard,
            permissions: base.permissions,
            audioInput: base.audioInput,
            browser: base.browser,
            configuration: base.configuration,
            screens: base.screens)
        return try AuthorityTestSupport.agent(services: services, snapshotMutationCoordinator: fixture.coordinator)
    }

    private static func failure(
        of tool: AgentTool,
        arguments: [String: AnyAgentToolValue]) async throws -> AgentToolExecutionFailure
    {
        var failure: AgentToolExecutionFailure?
        do {
            _ = try await tool.execute(AgentToolArguments(arguments), context: ToolExecutionContext())
        } catch let error as AgentToolExecutionFailure {
            failure = error
        }
        return try #require(failure, "Expected the Agent click to fail")
    }

    private static func runnerResult(
        of arguments: [String: AnyAgentToolValue],
        click: AgentTool,
        service: PeekabooAgentService) async throws -> AgentToolResult
    {
        let context = PeekabooAgentService.ToolHandlingContext(
            model: .anthropic(.sonnet45),
            tools: [click],
            eventHandler: nil,
            sessionId: "agent-click-boundary")
        var messages: [ModelMessage] = []
        let step = try await service.handleToolCalls(
            stepText: "",
            toolCalls: [AgentToolCall(id: "agent-click", name: "click", arguments: arguments)],
            context: context,
            currentMessages: &messages,
            stepIndex: 0)
        return try #require(step.toolResults.first)
    }

    private static func properties(_ schema: Value) throws -> [String: Value] {
        try #require(schema.objectValue?["properties"]?.objectValue)
    }
}
