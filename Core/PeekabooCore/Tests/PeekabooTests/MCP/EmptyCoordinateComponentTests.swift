import CoreGraphics
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

struct EmptyCoordinateComponentTests {
    @Test(arguments: ["1,,2", ",1,2", "1,2,", "1,2,3"])
    func `move and drag reject an empty coordinate component`(_ raw: String) async throws {
        let context = await MCPToolTestHelpers.makeContext()
        #expect(throws: CoordinateParseError.self) {
            try MoveTool(context: context).parseCoordinates(raw, parameterName: "coordinates")
        }
        #expect(throws: CoordinateParseError.self) {
            try DragTool(context: context).parseCoordinates(raw, parameterName: "from")
        }
    }

    @Test
    func `move and drag keep spaces around a finite pair`() async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let moved = try MoveTool(context: context).parseCoordinates(" -5.5 , 20 ", parameterName: "coordinates")
        let dragged = try DragTool(context: context).parseCoordinates(" -5.5 , 20 ", parameterName: "to")
        #expect(moved == CGPoint(x: -5.5, y: 20))
        #expect(dragged == CGPoint(x: -5.5, y: 20))
    }

    @Test
    func `click rejects an empty coordinate component before dispatch`() async throws {
        let automation = await MainActor.run { MockAutomationService(accessibilityGranted: true) }
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let response = try await ClickTool(context: context).execute(arguments: ToolArguments(raw: [
            "coords": "1,,2",
            "foreground": true,
        ]))

        guard case let .text(message, _, _) = response.content.first else {
            Issue.record("Click response had no text")
            return
        }
        #expect(response.isError)
        #expect(message.contains("Invalid coordinates"))
        let clicks = await MainActor.run { (automation.clickCalls, automation.targetedClickCalls) }
        #expect(clicks.0.isEmpty)
        #expect(clicks.1.isEmpty)
    }

    @Test
    func `move returns the coordinate format error before dispatch`() async throws {
        let automation = await MainActor.run { MockAutomationService(accessibilityGranted: true) }
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let response = try await MoveTool(context: context).execute(arguments: ToolArguments(raw: [
            "coordinates": "1,,2",
            "foreground": true,
        ]))

        guard case let .text(message, _, _) = response.content.first else {
            Issue.record("Move response had no text")
            return
        }
        #expect(response.isError)
        #expect(message.contains("Invalid coordinates"))
        #expect(message.contains("x,y"))
        let moved = await MainActor.run { automation.lastMoveTarget }
        #expect(moved == nil)
    }
}
