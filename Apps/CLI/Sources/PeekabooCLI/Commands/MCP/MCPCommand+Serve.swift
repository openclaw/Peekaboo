//
//  MCPCommand+Serve.swift
//  PeekabooCLI
//

import Commander
import Darwin
import Foundation
import Logging
import PeekabooCore

extension MCPCommand {
    /// Start MCP server
    @MainActor
    struct Serve {
        static let commandDescription = CommandDescription(
            commandName: "serve",
            abstract: "Start Peekaboo as an MCP server",
            discussion: """
            Starts Peekaboo as an MCP server, exposing all its tools via the
            Model Context Protocol. This allows AI clients like Claude to use
            Peekaboo's automation capabilities. The server is background-only by default;
            pass --allow-foreground to authorize foreground actions and browser user activation for this server process.
            --allow-temporary-clipboard separately permits bounded temporary paste to exact snapshots without
            authorizing foreground UI or persistent clipboard writes.

            USAGE WITH CLAUDE CODE:
              claude mcp add peekaboo -- peekaboo mcp

            USAGE WITH MCP INSPECTOR:
              npx @modelcontextprotocol/inspector peekaboo mcp serve

            HTTP (MCP 2026-07-28 Streamable HTTP, POST /mcp):
              peekaboo mcp serve --transport http --port 8767

            HTTP always requires a bearer token. Set PEEKABOO_MCP_HTTP_TOKEN or create
            ~/.peekaboo/mcp-http-token (mode 0600, first line). The token is never read from argv.
            One endpoint serves one trusted principal: every client shares this process's desktop
            authority, browser session and snapshots. --host is 127.0.0.1 by default; a non-loopback
            bind requires native TLS: set PEEKABOO_MCP_HTTP_TLS_CERT and PEEKABOO_MCP_HTTP_TLS_KEY
            to PEM file paths. TLS is optional for loopback; configure both variables to enable it.
            The endpoint speaks only 2026-07-28; legacy clients should keep using stdio.
            """
        )

        @Option(help: "Transport type: stdio (default) or http (MCP 2026-07-28 Streamable HTTP)")
        var transport: String = "stdio"

        @Option(help: "TCP port for --transport http (ignored for stdio)")
        var port: Int = 8080

        @Option(help: "Bind address (default 127.0.0.1). Non-loopback addresses require TLS.")
        var host: String = "127.0.0.1"

        /// Only meaningful for a wildcard bind (0.0.0.0/::); repeatable, or `PEEKABOO_MCP_HTTP_ALLOWED_HOSTS`.
        var allowHosts: [String] = []

        @Flag(
            name: .customLong("allow-foreground"),
            help: "Authorize foreground/global UI and browser user activation for this MCP server"
        )
        var allowForeground = false

        @Flag(
            name: .customLong("allow-temporary-clipboard"),
            help: "Allow bounded temporary clipboard paste to exact snapshots; UI remains background-only"
        )
        var allowTemporaryClipboard = false

        var browserHandoff: String?
        var runtimeOptions = CommandRuntimeOptions()

        @MainActor
        mutating func run(using runtime: CommandRuntime) async throws {
            var localDaemon: PeekabooDaemon?
            let signalState = MCPServeSignalState()
            let signalRegistration = CaptureActionSignalCoordinator.shared.register { signalNumber in
                signalState.cancelServeTaskForSignal(signalNumber)
            }
            defer { CaptureActionSignalCoordinator.shared.unregister(signalRegistration) }
            do {
                // Resolve and validate the transport (including the HTTP token) before starting the
                // desktop daemon, so a misconfigured endpoint fails fast without touching TCC state.
                let resolved: ResolvedTransport
                do {
                    resolved = try Self.resolve(
                        transport: self.transport,
                        host: self.host,
                        port: self.port,
                        allowHosts: self.allowHosts
                    )
                } catch let error as TransportResolutionError {
                    runtime.logger.setJsonOutputMode(runtime.configuration.jsonOutput)
                    if runtime.configuration.jsonOutput {
                        outputError(
                            message: error.message,
                            code: error.code,
                            hint: error.hint,
                            logger: runtime.logger
                        )
                    } else {
                        fputs("Error: \(error.message)\n", stderr)
                    }
                    throw ExitCode.failure
                }
                if runtime.services is RemotePeekabooServices {
                    runtime.logger.debug("MCP: using remote Bridge host; skipping local daemon startup")
                } else {
                    let daemon = PeekabooDaemon(configuration: .embeddedMCP())
                    localDaemon = daemon
                    try await daemon.startChecked()
                }

                let mutationCoordinator = runtime.toolSnapshotMutationCoordinator
                let toolContext = Self.makeToolContext(
                    services: runtime.services,
                    snapshotMutationCoordinator: mutationCoordinator,
                    executionAuthority: MCPToolExecutionAuthority(
                        basePolicy: self.allowForeground ? .foregroundAllowed : .backgroundOnly,
                        temporaryClipboardPasteGranted: self.allowTemporaryClipboard
                    ),
                    capturePreflightRefusal: runtime.toolCapturePreflightRefusal
                )
                let browserHandoff = runtime.browserHandoffReceiptBundleData.map {
                    BrowserMCPHandoffGrant(payload: $0)
                }
                // Server initialization opens the authenticated remote scope before tools are registered or served.
                let server = try await PeekabooMCPServer(
                    toolContext: toolContext,
                    browserHandoff: browserHandoff
                )
                try await Self.serveWithSignalCancellation(
                    state: signalState,
                    server: server,
                    resolved: resolved
                )
                await Self.stopLocalDaemon(localDaemon)
            } catch let exitCode as ExitCode {
                await Self.stopLocalDaemon(localDaemon)
                throw exitCode
            } catch is CancellationError {
                await Self.stopLocalDaemon(localDaemon)
                if signalState.receivedSignalNumber != nil {
                    return
                }
                throw CancellationError()
            } catch {
                await Self.stopLocalDaemon(localDaemon)
                runtime.logger.error("Failed to start MCP server: \(error)")
                throw ExitCode.failure
            }
        }

        func validateBeforeRuntime() throws {
            if self.browserHandoff != nil {
                guard self.runtimeOptions.browserHandoffReceiptBundleData != nil else {
                    throw BrowserHandoffCLIInputError.invalidReceipt("receipt was not loaded before runtime creation")
                }
                guard self.runtimeOptions.preferRemote,
                      !self.runtimeOptions.remoteIsolationRequested,
                      self.runtimeOptions.bridgeSocketPath != nil
                else {
                    throw BrowserHandoffCLIInputError.localExecutionRefused
                }
            }
        }

        private static func stopLocalDaemon(_ daemon: PeekabooDaemon?) async {
            guard let daemon, await daemon.requestStop() else { return }
            await daemon.waitUntilStopped()
        }

        private static func serveWithSignalCancellation(
            state: MCPServeSignalState,
            server: PeekabooMCPServer,
            resolved: ResolvedTransport
        ) async throws {
            let serveTask = Task {
                switch resolved {
                case .stdio:
                    try await server.serve(transport: .stdio)
                case let .http(configuration, token, tls):
                    try await server.serve(
                        httpConfiguration: configuration,
                        bearerToken: token,
                        tls: tls,
                        onListening: { boundPort in
                            let endpoint = configuration.endpointURLString(boundPort: boundPort, secure: tls != nil)
                            fputs("Peekaboo MCP HTTP listening on \(endpoint)\n", stderr)
                        }
                    )
                }
            }
            state.store(serveTask)
            defer { state.clear() }
            try await withTaskCancellationHandler {
                try await serveTask.value
            } onCancel: {
                serveTask.cancel()
            }
        }

        static func makeToolContext(
            services: any PeekabooServiceProviding,
            snapshotMutationCoordinator: (any MCPToolSnapshotMutationCoordinating)?,
            executionAuthority: MCPToolExecutionAuthority = .backgroundOnly,
            capturePreflightRefusal: MCPToolCapturePreflightRefusal? = nil
        ) -> MCPToolContext {
            let snapshotExecutionGate: MCPToolSnapshotExecutionGate
            if let agent = services.agent as? PeekabooAgentService {
                agent.configureSnapshotMutationCoordinator(snapshotMutationCoordinator)
                agent.configureCapturePreflightRefusal(capturePreflightRefusal)
                snapshotExecutionGate = agent.snapshotExecutionGate
            } else {
                snapshotExecutionGate = MCPToolSnapshotExecutionGate()
            }

            return MCPToolContext(
                services: services,
                snapshotMutationCoordinator: snapshotMutationCoordinator,
                snapshotExecutionGate: snapshotExecutionGate,
                executionAuthority: executionAuthority,
                capturePreflightRefusal: capturePreflightRefusal
            )
        }

        /// Transport resolved from the raw flags: stdio, or a fully-validated HTTP endpoint.
        enum ResolvedTransport {
            case stdio
            case http(MCPHTTPConfiguration, MCPHTTPBearerToken, MCPHTTPTLS?)
        }

        struct TransportResolutionError: Error {
            let message: String
            let code: ErrorCode
            let hint: String?

            init(_ message: String, code: ErrorCode, hint: String? = nil) {
                self.message = message
                self.code = code
                self.hint = hint
            }
        }

        /// - Parameters:
        ///   - bearerToken: credential source for the HTTP transport. Injected so resolution is
        ///     testable without a real `PEEKABOO_MCP_HTTP_TOKEN` or `~/.peekaboo/mcp-http-token`; the
        ///     CLI always uses the process environment and token file.
        typealias BearerTokenLoader = () throws -> MCPHTTPBearerToken

        static func resolve(
            transport: String,
            host: String,
            port: Int,
            allowHosts: [String],
            bearerToken: BearerTokenLoader = { try MCPHTTPBearerToken.load() },
            tls: (MCPHTTPConfiguration) throws -> MCPHTTPTLS? = { try MCPHTTPTLS.load(for: $0) }
        )
            throws -> ResolvedTransport {
            switch transport.lowercased() {
            case "stdio":
                return .stdio
            case "http":
                // Explicit flags override the environment allowlist only when given.
                let hosts = allowHosts.isEmpty
                    ? MCPHTTPConfiguration.allowedHostsFromEnvironment()
                    : allowHosts
                do {
                    let configuration = try MCPHTTPConfiguration(host: host, port: port, allowedHosts: hosts)
                    let token = try bearerToken()
                    return try .http(configuration, token, tls(configuration))
                } catch let error as MCPHTTPConfiguration.ValidationError {
                    throw TransportResolutionError(
                        error.errorDescription ?? "\(error)",
                        code: .VALIDATION_ERROR,
                        hint: error.isHostAllowlistError
                            ? "Pass --allow-host <authority> once per accepted Host."
                            : nil
                    )
                } catch let error as MCPHTTPBearerToken.LoadError {
                    throw TransportResolutionError(
                        error.errorDescription ?? "\(error)",
                        code: .VALIDATION_ERROR,
                        hint: "Set PEEKABOO_MCP_HTTP_TOKEN or create the 0600 token file."
                    )
                } catch let error as MCPHTTPTLS.LoadError {
                    throw TransportResolutionError(
                        error.errorDescription ?? "Invalid TLS configuration.",
                        code: .VALIDATION_ERROR,
                        hint: "Provide a matching PEM certificate chain and unencrypted private key."
                    )
                }
            case "sse":
                throw TransportResolutionError(
                    "Transport 'sse' is not implemented.",
                    code: .VALIDATION_ERROR,
                    hint: "Use stdio or http."
                )
            default:
                throw TransportResolutionError(
                    "Invalid transport '\(transport)'.",
                    code: .INVALID_ARGUMENT,
                    hint: "Use stdio, http, or sse."
                )
            }
        }
    }
}

/// Holds the in-flight MCP serve task so a termination signal can cancel it.
///
/// The coordinator delivers signals on its own queue while the registration is
/// active, which replaces the default terminate disposition. Cancelling the
/// serve task drives the existing serving cancellation path: the server stops
/// accepting calls, cancels active tool tasks, awaits their cleanup, and
/// releases the tool context before the caller stops the local daemon.
///
/// That drain waits for every active tool without a deadline, and the coordinator keeps both signals
/// ignored while it is registered. A repeated signal therefore terminates immediately, so a stalled
/// cleanup can still be interrupted from the terminal instead of requiring SIGKILL.
final class MCPServeSignalState: @unchecked Sendable {
    private let lock = NSLock()
    private let forceTerminate: @Sendable (Int32) -> Void
    private nonisolated(unsafe) var serveTask: Task<Void, any Error>?
    private nonisolated(unsafe) var signalNumber: Int32?

    init(forceTerminate: @escaping @Sendable (Int32) -> Void = MCPServeSignalState.terminateWithDefaultAction) {
        self.forceTerminate = forceTerminate
    }

    nonisolated var receivedSignalNumber: Int32? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.signalNumber
    }

    nonisolated func cancelServeTaskForSignal(_ number: Int32) {
        self.lock.lock()
        let isRepeat = self.signalNumber != nil
        if !isRepeat {
            self.signalNumber = number
        }
        let task = self.serveTask
        self.lock.unlock()
        if isRepeat {
            self.forceTerminate(number)
            return
        }
        task?.cancel()
    }

    /// Restores the signal's default disposition and re-delivers it, ending the process with that signal.
    nonisolated static func terminateWithDefaultAction(_ number: Int32) {
        Darwin.signal(number, SIG_DFL)
        Darwin.kill(getpid(), number)
        // Dispatch worker threads block signals, so another thread takes it asynchronously. Fall back to
        // the shell's 128+N convention if delivery has not ended the process yet.
        usleep(200_000)
        Darwin._exit(128 + number)
    }

    func store(_ task: Task<Void, any Error>) {
        self.lock.lock()
        self.serveTask = task
        let pending = self.signalNumber
        self.lock.unlock()
        if pending != nil {
            task.cancel()
        }
    }

    func clear() {
        self.lock.lock()
        self.serveTask = nil
        self.lock.unlock()
    }
}

@MainActor
extension MCPCommand.Serve: ParsableCommand {}
extension MCPCommand.Serve: AsyncRuntimeCommand {}
extension MCPCommand.Serve: PreRuntimeValidatingCommand {}
extension MCPCommand.Serve: RuntimeOptionsConfigurable {}

extension MCPCommand.Serve: CommanderBindableCommand {
    mutating func applyCommanderValues(_ values: CommanderBindableValues) throws {
        if let transportOption = values.singleOption("transport") {
            self.transport = transportOption
        }
        if let portOption = try values.decodeOption("port", as: Int.self) {
            self.port = portOption
        }
        if let hostOption = values.singleOption("host"), !hostOption.isEmpty {
            self.host = hostOption
        }
        self.allowHosts = values.optionValues("allowHosts").filter { !$0.isEmpty }
        self.allowForeground = values.flag("allowForeground")
        self.allowTemporaryClipboard = values.flag("allowTemporaryClipboard")
        self.browserHandoff = values.singleOption("browserHandoff")
    }
}
