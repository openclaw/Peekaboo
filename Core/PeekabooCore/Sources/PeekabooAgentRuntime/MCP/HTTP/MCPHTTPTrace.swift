import Foundation

/// Opt-in lifecycle markers for the HTTP MCP transport.
///
/// This is off unless the CLI explicitly enables it (`PEEKABOO_MCP_HTTP_TRACE=1`), because the markers
/// would otherwise add stderr noise and expose tool names to every deployment. A process-level harness
/// uses them to observe that a call actually started and was cancelled, rather than sleeping and hoping.
///
/// Markers go to standard error because `os.Logger` output lands in unified logging, which a harness
/// cannot attach to reliably. Each line carries only an event name, a catalog tool name and a count —
/// never the bearer token, request metadata, or tool arguments and results.
///
/// Contract:
/// - `call-start tool=<name>` — the tool body is about to run (admitted *and* executing).
/// - `call-end tool=<name>` — the call returned a result to the client.
/// - `call-cancelled tool=<name>` — a running call observed cancellation (client disconnect or shutdown).
/// - `shutdown active-calls=<n>` — the serving lifecycle is stopping; emitted once, before admission
///   stops and before the listener/sockets close, so it precedes the cancellations it causes.
/// - `drained scanned=<n>` — every call that was active when shutdown began has finished (returned), so
///   the tool context can be released. `scanned` is how many were waited for; it does not claim they
///   completed their work (they were cancelled).
/// - `teardown-complete` — the tool context was actually released; never emitted when cleanup failed.
enum MCPHTTPTrace {
    /// Enables the lifecycle markers for the CLI: `PEEKABOO_MCP_HTTP_TRACE=1`. Unset means silent, so a
    /// normal deployment never writes tool names to stderr.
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

    /// Field values are already safe by construction: tool names come from the catalog and counts are
    /// integers. Newlines are stripped so one event can never forge another line.
    static func emit(_ event: Event, _ fields: [(String, String)] = []) {
        var line = "peekaboo-mcp-http event=\(event.rawValue)"
        for (key, value) in fields {
            let sanitized = value
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            line += " \(key)=\(sanitized)"
        }
        line += "\n"
        // One short write per event; the lock keeps concurrent calls from interleaving half lines.
        Self.lock.lock()
        defer { Self.lock.unlock() }
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static let lock = NSLock()
}
