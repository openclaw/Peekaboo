@available(macOS 14.0, *)
public enum VisionToolDefinitions {
    public static let see = PeekabooToolCommandDescription(
        commandName: "see",
        abstract: "Capture and analyze UI elements for automation",
        discussion: """
        Captures a screenshot and analyzes UI elements for automation.
        Returns UI element map with Peekaboo IDs.
        """)
}

@available(macOS 14.0, *)
public enum UIAutomationToolDefinitions {
    public static let click = PeekabooToolCommandDescription(
        commandName: "click",
        abstract: "Click on UI elements or coordinates",
        discussion: """
        Clicks on UI elements or coordinates. Supports element queries,
        specific IDs from `see`, or coordinates. CLI coordinate
        clicks are target-window-relative when app/window target flags are supplied.
        Background delivery is the default; pass `--foreground` for focused foreground clicks.
        Background coordinates require `--snapshot` from a fresh exact-window `see`.
        """)
}
