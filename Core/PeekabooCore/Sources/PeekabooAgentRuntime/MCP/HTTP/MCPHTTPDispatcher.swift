import Foundation
import MCP
import os.log
import TachikomaMCP

/// Serves modern MCP calls (`2026-07-28`) on top of a `PeekabooMCPServer`'s tool registry and context.
///
/// The dispatch is stateless and mirrors the stdio path: the same tool registry, argument validation,
/// tool context and `CallTool.Result` shaping. It does **not** route through the SDK's `Server`, because
/// the pinned swift-sdk speaks the legacy `initialize` lifecycle (`2025-11-25`): its server would emit a
/// legacy result, negotiate to an older revision, and drop the `resultType`/`ttlMs`/`cacheScope` a modern
/// client requires. Only the modern protocol details live here.
///
/// Call ownership is not this type's concern: the connection handler admits calls through
/// `MCPHTTPCallSlots`, and `PeekabooMCPServer` tracks the execution lifetime for both stdio and HTTP, so
/// teardown never releases the browser/snapshot context while a call is still running.
public final class MCPHTTPDispatcher: Sendable {
    private let server: PeekabooMCPServer
    private let toolRegistry: MCPToolRegistry
    private let serverName: String
    private let serverVersion: String
    /// Cooperative per-call deadline. Overridable so a test can drive the real HTTP path with a short
    /// deadline instead of waiting two minutes; production keeps the server default.
    private let callDeadline: Duration?
    private let logger = Logger(subsystem: "boo.peekaboo.mcp", category: "http")

    public init(
        server: PeekabooMCPServer,
        toolRegistry: MCPToolRegistry,
        serverName: String,
        serverVersion: String,
        callDeadline: Duration? = nil)
    {
        self.server = server
        self.toolRegistry = toolRegistry
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.callDeadline = callDeadline
    }

    struct Outcome: Sendable {
        let body: Data
        let status: Int
    }

    /// Answers one admitted JSON-RPC request. Never throws: protocol and tool failures become JSON-RPC
    /// errors, so a bug in one call cannot take the endpoint down.
    func handle(_ message: MCPJSONRPCMessage) async -> Outcome {
        guard case let .request(_, method) = message.kind else {
            return Outcome(
                body: message.errorResponse(
                    code: MCPHTTPProtocol.invalidRequestCode,
                    message: "Invalid Request: no request id"),
                status: 400)
        }
        do {
            switch method {
            case "server/discover":
                return Outcome(body: message.response(result: self.discoverResult()), status: 200)
            case "tools/list":
                return await Outcome(body: message.response(result: self.toolsListResult()), status: 200)
            case "tools/call":
                let call = try Self.toolCall(message: message)
                let fields = if let callDeadline = self.callDeadline {
                    try await self.server.runHTTPToolCall(
                        toolName: call.name,
                        arguments: call.arguments,
                        deadline: callDeadline)
                } else {
                    try await self.server.runHTTPToolCall(
                        toolName: call.name,
                        arguments: call.arguments)
                }
                return Outcome(body: message.response(result: fields), status: 200)
            case "resources/list":
                return Outcome(
                    body: message.response(result: Self.listResult(key: "resources", items: [])),
                    status: 200)
            case "ping":
                return Outcome(body: message.response(result: ["resultType": .string("complete")]), status: 200)
            case "initialize":
                // A modern server has no `initialize`; say so explicitly rather than serve a legacy session.
                return Outcome(
                    body: message.errorResponse(
                        code: MCPHTTPProtocol.methodNotFoundCode,
                        message: "Method not found: this endpoint speaks MCP \(MCPHTTPProtocol.version) only. " +
                            "Legacy initialize is not supported over HTTP; use stdio for legacy clients.",
                        data: ["supported": .array([.string(MCPHTTPProtocol.version)])]),
                    status: 404)
            default:
                return Outcome(
                    body: message.errorResponse(
                        code: MCPHTTPProtocol.methodNotFoundCode,
                        message: "Method not found: \(method)"),
                    status: 404)
            }
        } catch let error as MCPCallDeadlineExpired {
            // A cooperative deadline, not an internal fault: keep the diagnostic the operator needs and
            // do not imply the call is safe to repeat (the unfinished worker may already have acted).
            return Outcome(
                body: message.errorResponse(
                    code: MCPHTTPProtocol.internalErrorCode,
                    message: error.errorDescription ?? "Tool call exceeded the HTTP deadline",
                    data: ["expired": .bool(true), "reason": .string("deadline")]),
                status: 500)
        } catch is CancellationError {
            return Outcome(
                body: message.errorResponse(
                    code: MCPHTTPProtocol.internalErrorCode,
                    message: "Request cancelled: the client closed the connection or the server stopped " +
                        "serving before this call finished"),
                status: 500)
        } catch let error as MCP.MCPError {
            return Outcome(
                body: message.errorResponse(code: error.code, message: error.errorDescription ?? "\(error)"),
                status: error.code == MCPHTTPProtocol.methodNotFoundCode ? 404 : 400)
        } catch {
            self.logger.error("MCP HTTP call failed: \(String(describing: error), privacy: .public)")
            return Self.unexpectedFailure(message: message)
        }
    }

    static func unexpectedFailure(message: MCPJSONRPCMessage) -> Outcome {
        Outcome(
            body: message.errorResponse(
                code: MCPHTTPProtocol.internalErrorCode,
                message: "Internal error while handling the request. Check server logs for details. " +
                    "For a tool call, verify its outcome before retrying; it may already have changed state."),
            status: 500)
    }

    // MARK: - Results

    private func discoverResult() -> [String: Value] {
        [
            "resultType": .string("complete"),
            "supportedVersions": .array([.string(MCPHTTPProtocol.version)]),
            "capabilities": .object(["tools": .object([:])]),
            "_meta": .object([
                MCPHTTPProtocol.serverInfoMetaKey: .object([
                    "name": .string(self.serverName),
                    "version": .string(self.serverVersion),
                ]),
            ]),
            "instructions": .string(
                "Peekaboo desktop automation. One authenticated principal shares this " +
                    "process's screen-recording/accessibility authority, browser session and snapshots."),
            "ttlMs": .int(MCPHTTPProtocol.cacheTTLMilliseconds),
            "cacheScope": .string(MCPHTTPProtocol.cacheScope),
        ]
    }

    private func toolsListResult() async -> [String: Value] {
        let registry = self.toolRegistry
        let tools: [MCP.Tool] = await MainActor.run {
            registry.toolInfos()
        }
        return Self.listResult(key: "tools", items: tools.map(Self.toolEntry))
    }

    private static func toolEntry(_ tool: MCP.Tool) -> Value {
        var fields: [String: Value] = [
            "name": .string(tool.name),
            "inputSchema": tool.inputSchema,
        ]
        if let description = tool.description {
            fields["description"] = .string(description)
        }
        if let title = tool.title {
            fields["title"] = .string(title)
        }
        return .object(fields)
    }

    private static func listResult(key: String, items: [Value]) -> [String: Value] {
        [
            "resultType": .string("complete"),
            key: .array(items),
            "ttlMs": .int(MCPHTTPProtocol.cacheTTLMilliseconds),
            "cacheScope": .string(MCPHTTPProtocol.cacheScope),
        ]
    }

    private struct ToolCall {
        let name: String
        let arguments: [String: Value]
    }

    private static func toolCall(message: MCPJSONRPCMessage) throws -> ToolCall {
        guard let params = message.params else {
            throw MCP.MCPError.invalidParams("tools/call params must be an object")
        }
        guard let name = params["name"]?.stringValue, !name.isEmpty else {
            throw MCP.MCPError.invalidParams("tools/call requires a nonempty string name")
        }
        let arguments: [String: Value]
        switch params["arguments"] {
        case nil, .some(.null):
            arguments = [:]
        case let .some(.object(object)):
            arguments = object
        default:
            throw MCP.MCPError.invalidParams("Tool '\(name)' arguments must be an object")
        }
        return ToolCall(name: name, arguments: arguments)
    }
}
