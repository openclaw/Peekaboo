import Foundation
import MCP
import os.log
import PeekabooAutomation
import TachikomaMCP

/// Transport types supported by the MCP server
public enum TransportType: CustomStringConvertible, Sendable {
    case stdio
    case http
    case sse

    public nonisolated var description: String {
        switch self {
        case .stdio: "stdio"
        case .http: "http"
        case .sse: "sse"
        }
    }
}

/// Peekaboo MCP Server implementation
public actor PeekabooMCPServer {
    @TaskLocal private static var toolCallServingGeneration: UUID?

    /// Cooperative deadline for one HTTP tool call. Reaching it cancels the call and answers the client,
    /// but teardown still waits for the call to actually finish before releasing the tool context.
    static let httpCallDeadline: Duration = .seconds(120)

    private enum StrictCallTool: MCP.Method {
        typealias Parameters = Value
        typealias Result = CallTool.Result

        static let name = CallTool.name
    }

    private struct ToolCallRequest {
        let name: String
        let arguments: [String: Value]

        init(params: Value) throws {
            guard case let .object(fields) = params else {
                throw MCP.MCPError.invalidParams("tools/call params must be an object")
            }
            guard case let .string(name)? = fields["name"], !name.isEmpty else {
                throw MCP.MCPError.invalidParams("tools/call requires a nonempty string name")
            }
            self.name = name

            switch fields["arguments"] {
            case nil:
                self.arguments = [:]
            case let .object(arguments):
                self.arguments = arguments
            default:
                throw MCP.MCPError.invalidParams("Tool '\(name)' arguments must be an object")
            }
        }
    }

    private let server: Server
    private let toolRegistry: MCPToolRegistry
    private let logger: os.Logger
    private let toolContext: MCPToolContext
    private var servingGeneration: UUID?
    /// True for the HTTP serving lifecycle, whose lifecycle markers are observable by a process harness.
    private var tracesHTTPLifecycle = false
    /// True once the shutdown marker has been emitted for this serving lifecycle, so it is emitted once.
    private var shutdownAnnounced = false
    private var startupTask: Task<Void, any Error>?
    private var shutdownTask: Task<Void, Never>?
    private var acceptsToolCalls = false
    private var activeToolCalls: [UUID: Task<CallTool.Result, any Error>] = [:]
    private let serverVersion = PeekabooMCPVersion.current

    public init(
        browserHandoff: BrowserMCPHandoffGrant? = nil,
        toolFilters: ToolFilters = ToolFiltering.currentFilters()) async throws
    {
        self.logger = os.Logger(subsystem: "boo.peekaboo.mcp", category: "server")
        self.toolRegistry = await MCPToolRegistry()
        let context = try await MainActor.run {
            try MCPToolContext.makeDefaultIfConfigured()
        }
        let prepared = try await Self.prepareToolContext(
            context,
            browserHandoff: browserHandoff,
            toolFilters: toolFilters,
            logger: self.logger)
        self.toolContext = prepared.context
        self.server = Self.makeServer(name: PeekabooMCPVersion.serverName, version: PeekabooMCPVersion.current)

        await self.setupHandlers()
        await self.registerAllTools(selection: prepared.selection)
    }

    public init(
        toolContext: MCPToolContext,
        browserHandoff: BrowserMCPHandoffGrant? = nil,
        toolFilters: ToolFilters = ToolFiltering.currentFilters()) async throws
    {
        self.logger = os.Logger(subsystem: "boo.peekaboo.mcp", category: "server")
        self.toolRegistry = await MCPToolRegistry()
        let prepared = try await Self.prepareToolContext(
            toolContext,
            browserHandoff: browserHandoff,
            toolFilters: toolFilters,
            logger: self.logger)
        self.toolContext = prepared.context
        self.server = Self.makeServer(name: PeekabooMCPVersion.serverName, version: PeekabooMCPVersion.current)

        await self.setupHandlers()
        await self.registerAllTools(selection: prepared.selection)
    }

    private static func prepareToolContext(
        _ context: MCPToolContext,
        browserHandoff: BrowserMCPHandoffGrant?,
        toolFilters: ToolFilters,
        logger: os.Logger) async throws -> (context: MCPToolContext, selection: MCPToolCatalog.Selection)
    {
        let inputPolicy = await self.runtimeInputPolicy(for: context)
        let selection = await MainActor.run {
            MCPToolCatalog.selection(
                context: context,
                inputPolicy: inputPolicy,
                filters: toolFilters,
                log: { message in
                    logger.notice("\(message, privacy: .public)")
                })
        }
        let browserContext = if selection.contains("browser") || browserHandoff != nil {
            try await context.openingBrowserSession(
                named: "mcp:\(UUID().uuidString.lowercased())",
                handoff: browserHandoff)
        } else {
            context
        }
        return (
            browserContext.replacingSnapshotOwner(with: MCPToolSnapshotOwner()),
            selection)
    }

    private static func makeServer(name: String, version: String) -> Server {
        // Initialize the official MCP Server
        Server(
            name: name,
            version: version,
            capabilities: Server.Capabilities(
                prompts: .init(listChanged: false),
                resources: .init(subscribe: false, listChanged: false),
                tools: .init(listChanged: true)))
    }

    private func setupHandlers() async {
        // Tool list handler
        await self.server.withMethodHandler(ListTools.self) { [weak self] _ in
            guard let self else { return ListTools.Result(tools: []) }

            let tools = await self.toolRegistry.toolInfos()
            return ListTools.Result(tools: tools)
        }

        // Tool call handler
        await self.server.withMethodHandler(StrictCallTool.self) { [weak self] params in
            guard let self else {
                throw MCP.MCPError.methodNotFound("Server deallocated")
            }

            guard let generation = Self.toolCallServingGeneration else {
                throw MCP.MCPError.internalError("MCP request has no serving lifetime")
            }
            return try await self.handleToolCall(params, generation: generation)
        }

        // Resources list handler (empty for now, but prevents inspector errors)
        await self.server.withMethodHandler(ListResources.self) { _ in
            // Return empty resources list
            ListResources.Result(resources: [], nextCursor: nil)
        }

        // Resources read handler (returns error for now)
        await self.server.withMethodHandler(ReadResource.self) { params in
            throw MCP.MCPError.invalidParams("Resource '\(params.uri)' not found")
        }
    }

    private func handleToolCall(_ parameters: Value, generation: UUID) async throws -> CallTool.Result {
        guard self.acceptsToolCalls, self.servingGeneration == generation else {
            throw MCP.MCPError.internalError("MCP server is shutting down")
        }
        let request = try ToolCallRequest(params: parameters)
        let execution = Task { try await self.executeToolCall(name: request.name, arguments: request.arguments) }
        return try await self.trackActiveCall(execution, deadline: nil)
    }

    /// Runs one HTTP `tools/call` through the same ownership as stdio.
    ///
    /// Registered in `activeToolCalls` for its whole lifetime, so `stopServing` cancels and **awaits** it
    /// before the browser/snapshot context is released — a stuck call keeps teardown waiting rather than
    /// tearing down underneath it. `deadline` is cooperative: on expiry the call is cancelled and the
    /// caller gets a timeout error, but the entry stays registered until the call actually finishes, so a
    /// call stuck in a non-cancellable operation still blocks teardown (the operator can force it with a
    /// second signal, which exits the process).
    func runHTTPToolCall(
        toolName: String,
        arguments: [String: Value],
        deadline: Duration = PeekabooMCPServer.httpCallDeadline) async throws -> [String: Value]
    {
        guard self.acceptsToolCalls else {
            throw MCP.MCPError.internalError("MCP server is shutting down")
        }
        let execution = Task {
            try await self.executeToolCall(
                name: toolName,
                arguments: arguments,
                trace: self.tracesHTTPLifecycle)
        }
        let result = try await self.trackActiveCall(execution, deadline: deadline, toolName: toolName)
        return Self.toolResultFields(result, toolName: toolName)
    }

    /// Registers a call and waits for it (optionally racing a cooperative deadline). The registry entry
    /// is removed only when the **underlying** worker finishes, independent of the response path, so
    /// `stopServing` always drains the real work before the tool context is released.
    private func trackActiveCall(
        _ execution: Task<CallTool.Result, any Error>,
        deadline: Duration?,
        toolName: String? = nil) async throws -> CallTool.Result
    {
        let id = UUID()
        self.activeToolCalls[id] = execution
        // Removal watcher: an unstructured task that waits for the *worker*, not the response path, so it
        // stays registered and drains even when the response already timed out. Never cancelled by us.
        Task { [weak self] in
            _ = try? await execution.value
            await self?.removeActiveCall(id)
        }
        return try await withTaskCancellationHandler {
            try await Self.waitResult(execution, deadline: deadline, toolName: toolName)
        } onCancel: {
            execution.cancel()
        }
    }

    private static func waitResult(
        _ execution: Task<CallTool.Result, any Error>,
        deadline: Duration?,
        toolName: String?) async throws -> CallTool.Result
    {
        guard let deadline else {
            return try await execution.value
        }
        switch try await MCPCallDeadline.race(deadline: deadline, work: { try await execution.value }) {
        case let .finished(result):
            return result
        case .timedOut:
            // The inner race worker only awaited `execution`; ask the real worker to stop here. It stays
            // registered in `activeToolCalls` until it actually finishes, so shutdown still drains it.
            execution.cancel()
            throw MCPCallDeadlineExpired(toolName: toolName, deadline: deadline)
        }
    }

    private func removeActiveCall(_ id: UUID) {
        self.activeToolCalls[id] = nil
    }

    private func executeToolCall(
        name: String,
        arguments: [String: Value],
        trace: Bool = false) async throws -> CallTool.Result
    {
        try Task.checkCancellation()
        guard let tool = await self.toolRegistry.tool(named: name) else {
            throw MCP.MCPError.invalidParams("Tool '\(name)' not found")
        }
        try Task.checkCancellation()
        let toolArguments = ToolArguments(value: .object(arguments))
        do {
            try MCPToolArgumentValidator.validateClosedProperties(tool: tool, arguments: toolArguments)
        } catch let error as MCPToolArgumentSchemaError {
            throw MCP.MCPError.invalidParams(
                "Invalid arguments for tool '\(name)': \(error.localizedDescription)")
        }
        // The marker is emitted immediately before the tool body runs, after validation, so a harness can
        // observe "this call is executing" rather than "this call was admitted". Only the catalog tool
        // name is traced: never arguments, results, or request metadata.
        if trace {
            MCPHTTPTrace.emit(.callStart, [("tool", name)])
        }
        let response: ToolResponse
        do {
            response = try await self.toolContext.execute(tool: tool, arguments: toolArguments)
        } catch {
            if trace, error is CancellationError || Task.isCancelled {
                MCPHTTPTrace.emit(.callCancelled, [("tool", name)])
            }
            throw error
        }
        if trace {
            MCPHTTPTrace.emit(.callEnd, [("tool", name)])
        }
        return Self.callToolResult(from: response, toolName: name)
    }

    /// Flattens a tool result into the JSON object an HTTP response carries.
    private static func toolResultFields(_ result: CallTool.Result, toolName: String) -> [String: Value] {
        var fields: [String: Value] = [:]
        if let encoded = try? JSONEncoder().encode(result),
           case let .object(object) = (try? JSONDecoder().decode(Value.self, from: encoded))
        {
            fields = object
        }
        fields["resultType"] = .string("complete")
        return fields
    }

    static func callToolResult(from response: ToolResponse, toolName: String? = nil) -> CallTool.Result {
        let fields = MCPToolResponseMetadataProjector.externalFields(from: response.meta, toolName: toolName)
        let metadata = fields.isEmpty ? nil : Metadata(additionalFields: fields)

        return CallTool.Result(
            content: response.content,
            isError: response.isError,
            _meta: metadata)
    }

    private func startServing(transport: any Transport, generation: UUID) async throws {
        let startup = Task {
            try await Self.$toolCallServingGeneration.withValue(generation) {
                try await self.server.start(transport: transport)
            }
        }
        self.startupTask = startup
        try await startup.value
    }

    private func stopServing(generation: UUID? = nil) async {
        if let generation, self.servingGeneration != generation {
            return
        }
        if let shutdownTask = self.shutdownTask {
            await shutdownTask.value
            return
        }
        self.acceptsToolCalls = false
        let calls = Array(self.activeToolCalls.values)
        self.announceShutdown(activeCalls: calls.count)
        for call in calls {
            call.cancel()
        }
        let startup = self.startupTask
        startup?.cancel()
        let tracesHTTPLifecycle = self.tracesHTTPLifecycle
        let shutdown = Task {
            // A cancelled connect can still complete; finish startup before disconnecting its SDK session.
            _ = try? await startup?.value
            await self.server.stop()
            // SDK shutdown does not own incoming tool tasks. Keep their context alive until they drain.
            for call in calls {
                _ = try? await call.value
            }
            // `drained` = the calls active when shutdown began have all finished. `scanned` is how many
            // were waited for; it is not a claim that they completed their work (they were cancelled).
            if tracesHTTPLifecycle {
                MCPHTTPTrace.emit(.drained, [("scanned", "\(calls.count)")])
            }
        }
        self.shutdownTask = shutdown
        await shutdown.value
    }

    private func registerAllTools(selection: MCPToolCatalog.Selection) async {
        let context = self.toolContext
        let nativeTools = await MainActor.run {
            MCPToolCatalog.tools(context: context, selection: selection)
        }

        await self.toolRegistry.register(nativeTools)

        let toolCount = await self.toolRegistry.allTools().count
        self.logger.info("Registered \(toolCount) tools")
    }

    private static func runtimeInputPolicy(for context: MCPToolContext) async -> UIInputPolicy {
        await MainActor.run {
            if let automation = context.automation as? UIAutomationService {
                return automation.inputPolicy
            }

            return ConfigurationManager.shared.getUIInputPolicy()
        }
    }

    /// Runs a caller-supplied worker through the same ownership/deadline path as an HTTP tool call, so
    /// tests can gate and inspect cancellation resistance without a real GUI tool.
    func runHTTPWorkerForTesting(
        deadline: Duration?,
        work: @escaping @Sendable () async throws -> CallTool.Result) async throws -> CallTool.Result
    {
        let execution = Task { try await work() }
        return try await self.trackActiveCall(execution, deadline: deadline)
    }

    func activeCallCountForTesting() -> Int {
        self.activeToolCalls.count
    }

    func isServingForTesting() -> Bool {
        self.servingGeneration != nil
    }

    func registeredToolNamesForTesting() async -> [String] {
        await self.toolRegistry.allTools().map(\.name).sorted()
    }

    func snapshotExecutionGateForTesting() -> MCPToolSnapshotExecutionGate {
        self.toolContext.snapshotExecutionGate
    }

    func snapshotOwnerForTesting() -> MCPToolSnapshotOwner {
        self.toolContext.uiSnapshots.owner
    }

    func browserClientForTesting() -> any BrowserMCPClientProviding {
        self.toolContext.browser
    }

    func startForTesting(transport: any Transport) async throws {
        let generation = UUID()
        self.servingGeneration = generation
        self.acceptsToolCalls = true
        try await self.startServing(transport: transport, generation: generation)
    }

    @discardableResult
    func stopForTesting() async -> Bool {
        await self.stopServing()
        let released = await self.releaseToolContextForTeardown()
        self.servingGeneration = nil
        self.startupTask = nil
        self.shutdownTask = nil
        return released
    }

    private func releaseToolContextForTeardown() async -> Bool {
        var cleanupConfirmed = await self.toolContext.releaseSnapshotOwner()
        if !cleanupConfirmed {
            cleanupConfirmed = await self.toolContext.releaseSnapshotOwner()
        }
        return cleanupConfirmed
    }

    /// Serves over one of the built-in transports.
    ///
    /// `stdio` uses the long-lived SDK server. `.http` and `.sse` are refused here: HTTP is served by
    /// `serve(httpConfiguration:bearerToken:)` from the CLI, and SSE (the 2024-11-05 transport) is not
    /// implemented.
    public func serve(transport: TransportType, port: Int = 8080) async throws {
        self.logger.info("Starting Peekaboo MCP server on \(transport) transport, version: \(self.serverVersion)")
        try await self.run {
            switch transport {
            case .stdio:
                EOFDrainingTransport(wrapping: StdioTransport())
            case .http:
                // The modern HTTP endpoint is served by `serve(httpConfiguration:bearerToken:)`; this
                // built-in path only knows the SDK's stdio transport.
                throw MCPError.notImplemented("HTTP transport is served by serve(httpConfiguration:bearerToken:)")
            case .sse:
                throw MCPError.notImplemented("SSE server transport not yet implemented")
            }
        }
    }

    /// Serves the modern MCP Streamable HTTP endpoint (`POST /mcp`, revision `2026-07-28`).
    ///
    /// The principal is the logged-in desktop user: every authenticated client shares this process's
    /// TCC authority, browser session and snapshot owner. Calls go through the same tool registry,
    /// context and call ownership as stdio; the legacy `initialize` lifecycle is not offered over HTTP.
    /// The endpoint runs until the calling task is cancelled, then stops accepting work, closes its
    /// listener and drains before releasing the tool context.
    /// - Parameters:
    ///   - httpConfiguration: validated bind address and Host allowlist.
    ///   - bearerToken: the credential every request must present.
    ///   - onListening: called once with the bound port (useful when `port` is 0).
    public func serve(
        httpConfiguration: MCPHTTPConfiguration,
        bearerToken: MCPHTTPBearerToken,
        tls: MCPHTTPTLS? = nil,
        onListening: (@Sendable (UInt16) -> Void)? = nil) async throws
    {
        try await self.serve(
            httpConfiguration: httpConfiguration,
            bearerToken: bearerToken,
            tls: tls,
            callDeadline: nil,
            trace: MCPHTTPTrace.isEnabled(in: ProcessInfo.processInfo.environment),
            onListening: onListening)
    }

    /// Serving entry point with a test seam for the call deadline and the lifecycle trace.
    ///
    /// `callDeadline: nil` keeps `httpCallDeadline`; a test passes a short duration to drive the real
    /// HTTP path without waiting two minutes. `trace` prints `MCPHTTPTrace` markers; the public entry
    /// derives it from `PEEKABOO_MCP_HTTP_TRACE`, so the library default stays silent.
    func serve(
        httpConfiguration: MCPHTTPConfiguration,
        bearerToken: MCPHTTPBearerToken,
        tls: MCPHTTPTLS? = nil,
        callDeadline: Duration?,
        trace: Bool,
        slots: MCPHTTPCallSlots = MCPHTTPCallSlots(),
        onListening: (@Sendable (UInt16) -> Void)? = nil) async throws
    {
        self.logger.info(
            "Starting Peekaboo MCP server on modern HTTP transport, version: \(self.serverVersion)")
        let dispatcher = MCPHTTPDispatcher(
            server: self,
            toolRegistry: self.toolRegistry,
            serverName: PeekabooMCPVersion.serverName,
            serverVersion: self.serverVersion,
            callDeadline: callDeadline)
        let httpServer = MCPHTTPServer(
            configuration: httpConfiguration,
            bearerToken: bearerToken,
            dispatcher: dispatcher,
            tls: tls)
        self.tracesHTTPLifecycle = trace
        defer { self.tracesHTTPLifecycle = false }
        try await self.runServing(
            stopping: { await httpServer.stop() },
            body: { generation in
                await httpServer.setGeneration(generation)
                try await httpServer.run(slots: slots, onListening: onListening)
            })
    }

    /// Stops accepting work and drains one generation after its transport has finished.
    ///
    /// Shared by every transport so a call can never outlive the context it uses. `trackActiveCall`
    /// removes an entry only once the call actually completes, so a scheduled tool stuck in a
    /// non-cancellable operation keeps teardown waiting here; a second signal at the CLI exits the process.
    private func drainGeneration(_ generation: UUID) async {
        await self.stopServing(generation: generation)
    }

    /// Serves over a transport supplied by the host process.
    ///
    /// For hosts that embed the server instead of spawning the CLI — an application that
    /// links `PeekabooCore` and speaks MCP over a connection it owns. The lifecycle is the
    /// one `serve(transport:port:)` gives the built-in stdio transport: the server runs
    /// until the transport completes, and the tool context is released on the way out,
    /// on success and on failure alike.
    public func serve(transport: any Transport) async throws {
        self.logger.info("Starting Peekaboo MCP server on a host transport, version: \(self.serverVersion)")
        try await self.runServing(stopping: {}, body: { generation in
            try await self.startServing(transport: transport, generation: generation)
            await self.server.waitUntilCompleted()
        })
    }

    /// One serving lifecycle for every transport: claim the server, run until cancellation/return,
    /// drain in-flight calls, then release the tool context.
    private func runServing(
        stopping: @escaping @Sendable () async -> Void,
        body: (UUID) async throws -> Void) async throws
    {
        guard self.servingGeneration == nil else {
            throw MCPError.executionFailed("MCP server is already serving a transport")
        }
        let generation = UUID()
        self.servingGeneration = generation
        self.acceptsToolCalls = true
        defer {
            self.servingGeneration = nil
            self.startupTask = nil
            self.shutdownTask = nil
            self.shutdownAnnounced = false
        }
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await body(generation)
                try Task.checkCancellation()
            } onCancel: {
                Task { [stopping] in
                    await self.announceShutdown()
                    await stopping()
                    await self.drainGeneration(generation)
                }
            }
        } catch {
            await self.drainGeneration(generation)
            let released = await self.releaseToolContextForTeardown()
            // Even a cancelled serve releases the context; say so only when it really was released.
            if released {
                self.emitTeardown()
            } else {
                self.logger.error("Browser session cleanup remains pending after MCP server failure")
            }
            throw error
        }
        await self.drainGeneration(generation)
        let cleanupConfirmed = await self.releaseToolContextForTeardown()
        // The marker means the tool context was actually released. A failed release is reported through
        // the thrown error (and the logger), never as a completed teardown.
        if cleanupConfirmed {
            self.emitTeardown()
        }
        guard cleanupConfirmed else {
            throw MCPError.executionFailed(
                "Browser session cleanup remains pending after MCP server teardown")
        }
    }

    private func emitTeardown() {
        guard self.tracesHTTPLifecycle else { return }
        MCPHTTPTrace.emit(.teardown)
    }

    /// Emits the shutdown marker once per serving lifecycle.
    ///
    /// Called from both the signal-cancellation handler (before the listener closes) and
    /// `stopServing` (before it cancels active calls), so the marker always precedes the cancellations
    /// it causes, whichever path initiates shutdown. Only the first call prints.
    private func announceShutdown(activeCalls: Int? = nil) {
        guard self.tracesHTTPLifecycle, !self.shutdownAnnounced else { return }
        self.shutdownAnnounced = true
        let count = activeCalls ?? self.activeToolCalls.count
        MCPHTTPTrace.emit(.shutdown, [("active-calls", "\(count)")])
    }

    /// Serves the built-in stdio transport; kept as `run` for the transport-factory call sites.
    private func run(makingTransport: () throws -> any Transport) async throws {
        // The factory runs inside the serving lifecycle so a transport that refuses (e.g. `.http`
        // through this built-in path) still drains and releases the tool context on the way out.
        try await self.runServing(stopping: {}, body: { generation in
            try await self.startServing(transport: makingTransport(), generation: generation)
            await self.server.waitUntilCompleted()
        })
    }
}

// MARK: - Supporting Types

public enum MCPError: LocalizedError {
    case notImplemented(String)
    case toolNotFound(String)
    case invalidArguments(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .notImplemented(feature):
            "\(feature) is not yet implemented"
        case let .toolNotFound(tool):
            "Tool '\(tool)' not found"
        case let .invalidArguments(details):
            "Invalid arguments: \(details)"
        case let .executionFailed(message):
            "Execution failed: \(message)"
        }
    }
}
