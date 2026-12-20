import Foundation

public enum BackgroundOnlyPolicy {
    public static let environmentKey = "PEEKABOO_BACKGROUND_ONLY"
    public static let refusalMessage = "PEEKABOO_BACKGROUND_ONLY is enabled: foreground delivery (activation, cursor movement, global keyboard/mouse events) is refused."
    public static let refusalHint = "Use background delivery (element token, window id, snapshot) or unset PEEKABOO_BACKGROUND_ONLY."

    public static var isEnabled: Bool {
        self.isEnabled(in: ProcessInfo.processInfo.environment)
    }

    public static func isEnabled(in environment: [String: String]) -> Bool {
        guard let raw = environment[self.environmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else { return false }
        return ["1", "true", "yes", "on"].contains(raw)
    }
}
