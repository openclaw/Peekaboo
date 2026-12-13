import Darwin
import Foundation

struct TerminalCapabilities {
    /// Whether stdin is connected to a terminal and can drive an interactive input loop.
    let isInputInteractive: Bool
    let isInteractive: Bool
    let supportsColors: Bool
    let supportsTrueColor: Bool
    let width: Int
    let height: Int
    let termType: String?
    let isCI: Bool
    let isPiped: Bool

    var recommendedOutputMode: OutputMode {
        if !self.isInteractive || self.isCI || self.isPiped {
            return .minimal
        }

        // Prefer enhanced output when color is available
        return self.supportsColors ? .enhanced : .compact
    }
}

enum TerminalDetector {
    @TaskLocal
    static var standardOutputFileDescriptor: Int32?

    static func detectCapabilities() -> TerminalCapabilities {
        let isInputInteractive = self.isInteractiveTerminal(STDIN_FILENO)
        let outputFileDescriptor = self.standardOutputFileDescriptor ?? STDOUT_FILENO
        let isInteractive = self.isInteractiveTerminal(outputFileDescriptor)
        let (width, height) = self.getTerminalDimensions(outputFileDescriptor)
        let termType = ProcessInfo.processInfo.environment["TERM"]
        let isCI = self.isCIEnvironment()
        let isPiped = self.isPipedOutput(outputFileDescriptor)

        let supportsColors = self.detectColorSupport(termType: termType, isInteractive: isInteractive)
        let supportsTrueColor = self.detectTrueColorSupport()
        return TerminalCapabilities(
            isInputInteractive: isInputInteractive,
            isInteractive: isInteractive,
            supportsColors: supportsColors,
            supportsTrueColor: supportsTrueColor,
            width: width,
            height: height,
            termType: termType,
            isCI: isCI,
            isPiped: isPiped
        )
    }

    private static func isInteractiveTerminal(_ outputFileDescriptor: Int32) -> Bool {
        isatty(outputFileDescriptor) != 0
    }

    private static func isPipedOutput(_ outputFileDescriptor: Int32) -> Bool {
        isatty(outputFileDescriptor) == 0
    }

    private static func isCIEnvironment() -> Bool {
        let ciVariables = [
            "CI", "CONTINUOUS_INTEGRATION",
            "GITHUB_ACTIONS", "GITHUB_WORKSPACE",
            "GITLAB_CI", "GITLAB_USER_LOGIN",
            "TRAVIS", "TRAVIS_BUILD_ID",
            "CIRCLECI", "CIRCLE_BUILD_NUM",
            "JENKINS_URL", "BUILD_NUMBER",
            "BUILDKITE", "BUILDKITE_BUILD_ID",
            "AZURE_PIPELINES", "TF_BUILD",
            "BITBUCKET_COMMIT", "BITBUCKET_BUILD_NUMBER",
            "DRONE", "DRONE_BUILD_NUMBER",
            "SEMAPHORE", "SEMAPHORE_BUILD_NUMBER",
        ]

        let env = ProcessInfo.processInfo.environment
        return ciVariables.contains { env[$0] != nil }
    }

    private static func getTerminalDimensions(_ outputFileDescriptor: Int32) -> (width: Int, height: Int) {
        var windowSize = winsize()

        guard ioctl(outputFileDescriptor, TIOCGWINSZ, &windowSize) == 0 else {
            let width = Int(ProcessInfo.processInfo.environment["COLUMNS"] ?? "80") ?? 80
            let height = Int(ProcessInfo.processInfo.environment["LINES"] ?? "24") ?? 24
            return (width, height)
        }

        return (
            width: Int(windowSize.ws_col),
            height: Int(windowSize.ws_row)
        )
    }

    private static func detectColorSupport(termType: String?, isInteractive: Bool) -> Bool {
        guard isInteractive else { return false }

        // Method 1: Check COLORTERM environment variable (most reliable)
        if let colorTerm = ProcessInfo.processInfo.environment["COLORTERM"] {
            return !colorTerm.isEmpty
        }

        if let term = termType {
            let colorTermPatterns = [
                "color", "256color", "truecolor", "24bit",
                "xterm-256", "screen-256", "tmux-256",
            ]

            if colorTermPatterns.contains(where: term.contains) {
                return true
            }

            let colorTerminals = [
                "xterm", "screen", "tmux", "rxvt", "konsole",
                "gnome", "mate", "xfce", "terminology", "kitty",
                "alacritty", "iterm", "hyper", "vscode",
            ]

            if colorTerminals.contains(where: term.contains) {
                return true
            }
        }

        #if os(macOS)
        // macOS Terminal.app and most modern terminals support colors
        return true
        #else
        // Conservative fallback for other platforms
        return termType != "dumb" && termType != nil
        #endif
    }

    private static func detectTrueColorSupport() -> Bool {
        let env = ProcessInfo.processInfo.environment

        if let colorTerm = env["COLORTERM"] {
            return colorTerm.contains("truecolor") || colorTerm.contains("24bit")
        }

        if let term = env["TERM"] {
            let trueColorTerminals = [
                "iterm", "kitty", "alacritty", "wezterm",
                "hyper", "vscode", "gnome-terminal",
            ]
            return trueColorTerminals.contains(where: term.contains)
        }

        #if os(macOS)
        // Most modern macOS terminals support true color
        return true
        #else
        return false
        #endif
    }

    static func shouldForceOutputMode() -> OutputMode? {
        let env = ProcessInfo.processInfo.environment

        if let mode = env["PEEKABOO_OUTPUT_MODE"] {
            switch mode.lowercased() {
            case "minimal", "simple": return .minimal
            case "compact": return .compact
            case "enhanced", "rich", "tui", "full": return .enhanced
            default: break
            }
        }

        if env["NO_COLOR"] != nil {
            return .minimal
        }

        if env["FORCE_COLOR"] != nil || env["CLICOLOR_FORCE"] != nil {
            return .enhanced
        }

        return nil
    }
}

extension OutputMode {
    var description: String {
        switch self {
        case .minimal:
            "Minimal (no colors, CI-friendly)"
        case .compact:
            "Compact (colors and icons)"
        case .enhanced:
            "Enhanced (rich formatting and progress)"
        case .quiet:
            "Quiet (results only)"
        case .verbose:
            "Verbose (debug information)"
        }
    }

    var supportsColors: Bool {
        switch self {
        case .minimal, .quiet:
            false
        case .compact, .enhanced, .verbose:
            true
        }
    }
}
