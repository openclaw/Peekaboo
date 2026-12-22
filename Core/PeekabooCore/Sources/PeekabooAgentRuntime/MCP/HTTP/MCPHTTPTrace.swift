import Foundation

enum MCPHTTPTrace {
    static let environmentVariable = "PEEKABOO_MCP_HTTP_TRACE"

    static func isEnabled(in environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let raw = environment[self.environmentVariable] else { return false }
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes", "on":
            return true
        default:
            return false
        }
    }

    enum Event: String {
        case callStart = "call-start"
        case callEnd = "call-end"
        case callCancelled = "call-cancelled"
        case shutdown
        case drained
        case teardown = "teardown-complete"
    }

    static func emit(_ event: Event, _ fields: [(String, String)] = []) {
        var line = "peekaboo-mcp-http event=\(event.rawValue)"
        for (key, value) in fields {
            let sanitized = value
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            line += " \(key)=\(sanitized)"
        }
        line += "\n"
        Self.lock.lock()
        defer { Self.lock.unlock() }
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static let lock = NSLock()
}
