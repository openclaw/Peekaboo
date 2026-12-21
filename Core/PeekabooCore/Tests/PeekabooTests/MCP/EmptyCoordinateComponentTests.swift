import CoreGraphics
import PeekabooAutomationKit
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

struct EmptyCoordinateComponentTests {
    @Test(arguments: ["1,,2", ",1,2", "1,2,", "1,2,3"])
    func `move and drag reject an empty coordinate component`(_ raw: String) async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let moveError = #expect(throws: CoordinateParseError.self) {
            try MoveTool(context: context).parseCoordinates(raw, parameterName: "coordinates")
        }
        let dragError = #expect(throws: CoordinateParseError.self) {
            try DragTool(context: context).parseCoordinates(raw, parameterName: "from")
        }
        #expect(moveError?.message == "Invalid coordinates format. Use 'x,y' (e.g., '100,200') or 'center'")
        #expect(dragError?.message == "Invalid from coordinates format. Use 'x,y' (e.g., '100,200')")
    }

    @Test(arguments: ["1,", ",2", ","])
    func `move and drag report a missing number in a two-field pair`(_ raw: String) async {
        let context = await MCPToolTestHelpers.makeContext()
        let moveError = #expect(throws: CoordinateParseError.self) {
            try MoveTool(context: context).parseCoordinates(raw, parameterName: "coordinates")
        }
        let dragError = #expect(throws: CoordinateParseError.self) {
            try DragTool(context: context).parseCoordinates(raw, parameterName: "from")
        }
        #expect(moveError?.message == "Invalid coordinates. Both x and y must be valid numbers")
        #expect(dragError?.message == "Invalid from coordinates. Both x and y must be valid numbers")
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
        #expect(response.meta?.objectValue?["refusal_reason"] == .string("invalid_request"))
        let moved = await MainActor.run { automation.lastMoveTarget }
        #expect(moved == nil)
    }

    @Test
    func `center move without a display is not a coordinate error`() async throws {
        let automation = await MainActor.run { MockAutomationService(accessibilityGranted: true) }
        let screens = await MainActor.run { EmptyPrimaryScreenService() }
        let context = await MCPToolTestHelpers.makeContext(automation: automation, screens: screens)
        let response = try await MoveTool(context: context).execute(arguments: ToolArguments(raw: [
            "center": true,
            "foreground": true,
        ]))

        guard case let .text(message, _, _) = response.content.first else {
            Issue.record("Move response had no text")
            return
        }
        #expect(response.isError)
        #expect(message.contains("main screen"))
        #expect(message.contains("Pass coordinates"))
        #expect(message.contains("connect a display"))
        #expect(!message.contains("Invalid coordinates"))
        #expect(response.meta?.objectValue?["refusal_reason"] == .string("target_unavailable"))
        let moved = await MainActor.run { automation.lastMoveTarget }
        #expect(moved == nil)
    }
}

@MainActor
private final class EmptyPrimaryScreenService: ScreenServiceProtocol {
    func listScreens() -> [ScreenInfo] {
        []
    }

    func screenContainingWindow(bounds _: CGRect) -> ScreenInfo? {
        nil
    }

    func screen(at _: Int) -> ScreenInfo? {
        nil
    }

    var primaryScreen: ScreenInfo? {
        nil
    }
}
