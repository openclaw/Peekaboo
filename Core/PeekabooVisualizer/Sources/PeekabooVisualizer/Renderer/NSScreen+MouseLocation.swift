import AppKit

extension NSScreen {
    public static var mouseScreen: NSScreen {
        self.screen(containing: NSEvent.mouseLocation)
    }

    /// Get the screen that contains a specific point
    /// - Parameter point: The point to check
    /// - Returns: The screen containing the point, or the main screen as fallback
    public static func screen(containing point: CGPoint) -> NSScreen {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first!
    }
}
