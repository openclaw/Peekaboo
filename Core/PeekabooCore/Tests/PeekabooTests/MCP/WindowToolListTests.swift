import Foundation
import MCP
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomationKit

@MainActor
struct WindowToolListTests {
    typealias Status = UnifiedToolOutput<ServiceWindowListData>.Summary.Status

    @Test(arguments: [
        (Status.success, [String]()),
        (.partial, ["Window enumeration timed out"]),
        (.partial, []),
        (.failed, ["Application appears to have terminated"]),
    ])
    func `empty inventory`(status: Status, warnings: [String]) async throws {
        let (text, result) = try await self.list([], status: status, warnings: warnings)
        #expect(result.isError == (status == .failed))
        #expect(text.contains("No windows found") == (status == .success))
        #expect(text.contains("[ok]") == (status == .success))
        #expect(text.contains("Partial") == (status == .partial))
        for warning in warnings {
            #expect(text.contains(warning))
        }
        #expect(result._meta?["inventory_status"] == .string(status.rawValue))
        #expect(result._meta?["warnings"] == .array(warnings.map(Value.string)))
        #expect(result._meta?["windows"] == .array([]))
    }

    @Test
    func `partial inventory retains rows and warnings`() async throws {
        let window = ServiceWindowInfo(
            windowID: 99, title: "Document", bounds: .zero, observationCapability: .combinedEligible)
        let warnings = ["AX timed out", "Another window was omitted"]
        let (text, result) = try await self.list([window], status: .partial, warnings: warnings)
        #expect(result.isError == false)
        #expect(text.contains("Partial"))
        #expect(text.contains("Document"))
        #expect(text.contains("combined_eligible"))
        for warning in warnings {
            #expect(text.contains(warning))
        }
        #expect(result._meta?["inventory_status"] == .string("partial"))
        #expect(result._meta?["warnings"] == .array(warnings.map(Value.string)))
        #expect(result._meta?["windows"]?.arrayValue?.first?.objectValue?["window_id"] == .int(99))
    }

    @Test
    func `visibility requires native and geometric evidence`() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let missingVisibility = SystemIdentityResolver.windowIsOnScreen([:])
        let windows = [
            ServiceWindowInfo(windowID: 1, title: "Visible", bounds: bounds),
            ServiceWindowInfo(windowID: 2, title: "Other Space", bounds: bounds, isOnScreen: false),
            ServiceWindowInfo(windowID: 3, title: "Minimized", bounds: bounds, isMinimized: true),
            ServiceWindowInfo(windowID: 4, title: "Outside", bounds: bounds, isOffScreen: true),
            ServiceWindowInfo(windowID: 5, title: "No visibility key", bounds: bounds, isOnScreen: missingVisibility),
        ]
        let (text, _) = try await self.list(windows, status: .success)
        #expect(text.contains("ID: 1, ON-SCREEN"))
        for id in 2...5 {
            #expect(text.contains("ID: \(id), OFF-SCREEN"))
        }
    }

    private func list(
        _ windows: [ServiceWindowInfo],
        status: Status,
        warnings: [String] = []) async throws -> (String, CallTool.Result)
    {
        let service = WindowListService(windowsByIdentifier: ["Fixture": windows])
        service.listStatus = status
        service.warnings = warnings
        let context = await MCPToolTestHelpers.makeContext(applications: service)
        let response = try await WindowTool(context: context).execute(arguments: ToolArguments(raw: [
            "action": "list",
            "app": "Fixture",
        ]))
        #expect(service.listWindowsRequests.count == 1)
        let result = PeekabooMCPServer.callToolResult(from: response, toolName: "window")
        guard case let .text(text, _, _) = result.content.first else {
            Issue.record("Expected window list text")
            return ("", result)
        }
        return (text, result)
    }
}

private final class WindowListService: MockApplicationService {
    var listStatus: WindowToolListTests.Status = .success
    var warnings: [String] = []

    override func listWindows(for appIdentifier: String, timeout: Float?) async throws
        -> UnifiedToolOutput<ServiceWindowListData>
    {
        let output = try await super.listWindows(for: appIdentifier, timeout: timeout)
        return UnifiedToolOutput(
            data: output.data,
            summary: .init(brief: "Fixture", status: self.listStatus),
            metadata: .init(duration: 0, warnings: self.warnings))
    }
}
