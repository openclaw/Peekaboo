import Testing
@testable import PeekabooAgentRuntime

@Suite("Tool formatter registry")
struct ToolFormatterRegistryTests {
    @Test
    func `current and historical tool names resolve to their bound formatter`() throws {
        let registry = ToolFormatterRegistry()
        let families: [(BaseToolFormatter.Type, [String])] = [
            (ApplicationToolFormatter.self, [
                "app", "list", "launch_app", "list_apps", "quit_app", "focus_app", "hide_app", "unhide_app",
                "switch_app",
            ]),
            (VisionToolFormatter.self, ["see", "image", "capture", "screenshot", "window_capture", "analyze"]),
            (UIAutomationToolFormatter.self, [
                "click", "type", "paste", "scroll", "hotkey", "press", "move", "drag", "swipe",
            ]),
            (MenuSystemToolFormatter.self, [
                "menu", "dialog", "dock", "menu_click", "list_menus", "dialog_input", "dialog_click",
            ]),
            (SystemToolFormatter.self, [
                "browser", "permissions", "sleep", "agent", "shell", "wait", "clipboard",
                "copy_to_clipboard", "paste_from_clipboard",
            ]),
            (DockToolFormatter.self, ["list_dock", "dock_click", "dock_launch"]),
            (WindowToolFormatter.self, [
                "window", "space", "focus_window", "resize_window", "list_windows", "minimize_window",
                "maximize_window", "list_screens", "list_spaces", "switch_space", "move_window_to_space",
            ]),
            (ElementToolFormatter.self, [
                "set_value", "select_text", "action", "perform_action", "find_element", "list_elements",
                "focused", "inspect_ui", "verify_state",
            ]),
            (CommunicationToolFormatter.self, ["done", "task_completed", "need_more_information", "need_info"]),
        ]

        #expect(families.flatMap(\.1).sorted() == ToolType.allCases.map(\.rawValue).sorted())
        for (expectedType, names) in families {
            for name in names {
                let tool = try #require(ToolType(rawValue: name))
                let formatter = registry.formatter(for: tool)
                #expect(type(of: formatter) == expectedType, "\(name)")
                #expect(formatter.toolType == tool)
                let named = try #require(registry.formatter(for: name))
                #expect(named as AnyObject === formatter as AnyObject, "\(name)")
            }
        }
        #expect(registry.formatter(for: "unknown_tool") == nil)
    }

    @Test
    func `routes dock tools to dock formatter`() {
        let registry = ToolFormatterRegistry()

        #expect(registry.formatter(for: .listDock).formatResultSummary(result: ["count": 3]) == "→ 3 items")
        #expect(
            registry.formatter(for: .dockLaunch).formatResultSummary(result: ["app": "Preview"]) ==
                "→ launched Preview from dock")
    }

    @Test
    func `routes system tools to system formatter`() {
        let registry = ToolFormatterRegistry()

        #expect(
            registry.formatter(for: .copyToClipboard).formatResultSummary(result: ["text": "hello"]) ==
                "→ Copied to clipboard \"hello\"")
        #expect(registry.formatter(for: .shell).formatResultSummary(result: ["exitCode": 0, "command": "pwd"]) ==
            "→ Success \"pwd\"")
    }

    @Test
    func `formats pointer movement tool summaries`() {
        let registry = ToolFormatterRegistry()

        #expect(
            registry.formatter(for: .drag).formatResultSummary(result: [
                "from": ["description": "element A"],
                "to": ["x": 300.0, "y": 400.0],
                "profile": "human",
                "distance": 123.4,
                "duration": 500.0,
                "steps": 20.0,
            ]) ==
                "→ Dragged from element A to (300, 400) [human profile, 123.4px, 500ms, 20 steps]")

        #expect(
            registry.formatter(for: .swipe).formatResultSummary(result: [
                "direction": "left",
                "from": ["x": 400.0, "y": 200.0],
                "to": ["x": 200.0, "y": 200.0],
                "profile": "linear",
                "distance": 200.0,
                "duration": 500.0,
                "steps": 10.0,
            ]) ==
                "→ Swiped left from (400, 200) to (200, 200) [linear profile, 200.0px, 500ms, 10 steps]")

        #expect(
            registry.formatter(for: .move).formatResultSummary(result: [
                "target_description": "center of screen",
                "smooth": false,
            ]) ==
                "→ Moved cursor to center of screen [instant]")
    }
}
