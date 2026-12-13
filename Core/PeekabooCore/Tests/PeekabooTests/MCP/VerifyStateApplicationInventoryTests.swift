import Foundation
import MCP
import PeekabooAutomationKit
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

@Suite(.serialized)
@MainActor
struct VerifyStateApplicationInventoryTests {
    private let warning = "Process-generation identity was unavailable for PID 1271"

    private func unpinnedApplication(
        name: String = "Helper",
        bundleIdentifier: String? = nil) -> ServiceApplicationInfo
    {
        ServiceApplicationInfo(
            processIdentifier: 1271,
            bundleIdentifier: bundleIdentifier,
            name: name,
            metadataWarnings: [self.warning])
    }

    @Test(arguments: ["verify state test", "com.test.VerifyState"])
    func `Unrelated missing generation allows stable exact app verification`(identifier: String) async throws {
        let fixture = VerifyStateFixture()
        let applications = VerifyStateApplicationService(
            applications: [self.unpinnedApplication(), fixture.application],
            windows: [fixture.window],
            applicationStatus: .partial,
            applicationWarnings: [self.warning])
        let context = await fixture.context(results: [], applications: applications)
        let response = try await fixture.tool(context: context).execute(arguments: ToolArguments(raw: [
            "app": identifier,
            "predicates": [["kind": "window_exists", "expected": true]],
            "timeout_ms": 500,
        ]))

        #expect(response.meta?.objectValue?["status"] == .string("satisfied"))
        #expect(response.meta?.objectValue?["stable_samples"] == .int(2))
        #expect(applications.listApplicationsCallCount == 2)
        #expect(applications.listWindowsCallCount == 2)
    }

    @Test(arguments: ["name", "bundle", "global", "omitted"])
    func `Possible matches and unexplained partial inventory block verification`(scenario: String) async throws {
        let fixture = VerifyStateFixture()
        let other = self.unpinnedApplication(
            name: scenario == "name" ? fixture.application.name.uppercased() : "Helper",
            bundleIdentifier: scenario == "bundle" ? fixture.application.bundleIdentifier : "com.test.Helper")
        var warnings = [self.warning]
        if scenario == "global" {
            warnings.append("Workspace enumeration interrupted")
        }
        let applications = VerifyStateApplicationService(
            applications: scenario == "omitted" ? [fixture.application] : [fixture.application, other],
            windows: [fixture.window],
            applicationStatus: .partial,
            applicationWarnings: warnings)
        let context = await fixture.context(results: [], applications: applications)
        let identifier = scenario == "bundle" ? "com.test.VerifyState" : fixture.application.name
        let response = try await fixture.tool(context: context).execute(arguments: ToolArguments(raw: [
            "app": identifier,
            "window_id": fixture.window.windowID,
            "predicates": [["kind": "window_exists", "expected": true]],
            "timeout_ms": 100,
            "stable_samples": 1,
        ]))

        #expect(response.meta?.objectValue?["status"] == .string("unknown"))
        #expect(response.meta?.objectValue?["stable_samples"] == .int(0))
    }

    @Test(arguments: ["confirmed", "wrongOwner", "unavailable", "negative", "indexed", "multiple"])
    func `Only a freshly confirmed sole window proves plain existence without AX enrichment`(
        scenario: String) async throws
    {
        let fixture = VerifyStateFixture()
        let ids = scenario == "multiple" ? [707, 708] : [707]
        let app = ServiceApplicationInfo(
            processIdentifier: fixture.application.processIdentifier,
            processStartIdentity: 1,
            bundleIdentifier: fixture.application.bundleIdentifier,
            name: fixture.application.name,
            windowCount: ids.count,
            windowIDs: ids)
        let applications = VerifyStateApplicationService(
            applications: [app],
            windows: [fixture.window],
            windowStatus: .partial,
            warnings: ["Accessibility window enrichment was incomplete"])
        let context = await fixture.context(results: [], applications: applications)
        let tool = fixture.tool(context: context, windowOwnerProcessIdentifierProvider: { id in
            guard id == 707, scenario != "unavailable" else { return nil }
            return scenario == "wrongOwner" ? 4343 : 4242
        })
        var arguments: [String: Any] = [
            "app": app.name,
            "predicates": [["kind": "window_exists", "expected": scenario != "negative"]],
            "timeout_ms": 500,
        ]
        if scenario == "indexed" {
            arguments["window_index"] = 0
        }
        let response = try await tool.execute(arguments: ToolArguments(raw: arguments))

        let confirmed = scenario == "confirmed"
        #expect(response.meta?.objectValue?["status"] == .string(confirmed ? "satisfied" : "unknown"))
        #expect(response.meta?.objectValue?["stable_samples"] == .int(confirmed ? 2 : 0))
        if confirmed {
            #expect(response.meta?.objectValue?["window_id"] == .int(fixture.window.windowID))
            #expect(applications.listWindowsCallCount == 0)
        }
    }

    @Test(arguments: [1271, 4242])
    func `Missing native generation requires inventory evidence of PID absence`(pid: Int) async throws {
        let fixture = VerifyStateFixture()
        let applications = VerifyStateApplicationService(
            applications: [self.unpinnedApplication()],
            windows: [],
            applicationStatus: .partial,
            applicationWarnings: [self.warning])
        let context = await fixture.context(results: [], applications: applications)
        let tool = fixture.tool(context: context, processStartIdentityProvider: { _ in nil })
        let response = try await tool.execute(arguments: ToolArguments(raw: [
            "pid": pid,
            "predicates": [["kind": "window_exists", "expected": false]],
            "timeout_ms": 100,
            "stable_samples": 1,
        ]))

        let expected = pid == 1271 ? "unknown" : "satisfied"
        #expect(response.meta?.objectValue?["status"] == .string(expected))
        #expect(applications.findApplicationIdentifiers.isEmpty)
    }
}
