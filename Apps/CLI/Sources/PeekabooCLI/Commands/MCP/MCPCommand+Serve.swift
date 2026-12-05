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
            """
        )

        @Option(help: "Transport type (stdio; HTTP/SSE are reserved but not implemented)")
        var transport: String = "stdio"

        @Option(help: "Reserved port for future HTTP/SSE transport support")
        var port: Int = 8080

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
                guard let transportType = Self.transportType(named: self.transport) else {
                    runtime.logger.setJsonOutputMode(runtime.configuration.jsonOutput)
                    let message = "Invalid transport '\(self.transport)'. Use stdio, http, or sse."
                    if runtime.configuration.jsonOutput {
                        outputError(message: message, code: .INVALID_ARGUMENT, logger: runtime.logger)
                    } else {
                        fputs("Error: \(message)\n", stderr)
                    }
                    throw ExitCode.failure
                }

                guard transportType == .stdio else {
                    runtime.logger.setJsonOutputMode(runtime.configuration.jsonOutput)
                    let message = "Transport '\(self.transport)' is not implemented. Use stdio."
                    if runtime.configuration.jsonOutput {
                        outputError(message: message, code: .VALIDATION_ERROR, logger: runtime.logger)
                    } else {
                        fputs("Error: \(message)\n", stderr)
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
                    capturePreflightRefusal: runtime.toolCapturePreflightRefusal,
                    desktopLock: Self.desktopLockAuthority(
                        services: runtime.services,
                        mutationTracker: runtime.interactionMutationTracker
                    )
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
                    transportType: transportType,
                    port: self.port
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
            transportType: TransportType,
            port: Int
        ) async throws {
            let serveTask = Task {
                try await server.serve(transport: transportType, port: port)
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
            capturePreflightRefusal: MCPToolCapturePreflightRefusal? = nil,
            desktopLock: MCPDesktopLockAuthority? = nil
        ) -> MCPToolContext {
            let snapshotExecutionGate: MCPToolSnapshotExecutionGate
            if let agent = services.agent as? PeekabooAgentService {
                agent.configureSnapshotMutationCoordinator(snapshotMutationCoordinator)
                agent.configureCapturePreflightRefusal(capturePreflightRefusal)
                snapshotExecutionGate = agent.snapshotExecutionGate
            } else {
                snapshotExecutionGate = MCPToolSnapshotExecutionGate()
            }

            var context = MCPToolContext(
                services: services,
                snapshotMutationCoordinator: snapshotMutationCoordinator,
                snapshotExecutionGate: snapshotExecutionGate,
                executionAuthority: executionAuthority,
                capturePreflightRefusal: capturePreflightRefusal
            )
            context.desktopLock = desktopLock
            return context
        }

        /// Lease authority for this server process, only where its route offers the lock.
        static func desktopLockAuthority(
            services: any PeekabooServiceProviding,
            mutationTracker: InteractionMutationTracker
        ) -> MCPDesktopLockAuthority? {
            self.offersDesktopLock(services: services, mutationTracker: mutationTracker)
                ? mutationTracker.desktopLockAuthority
                : nil
        }

        /// Whether a route enforces the lease against the serving process: local services behind the caller barrier,
        /// or a Bridge host that checks each peer's kernel identity. A catalog listing asks without taking authority.
        static func offersDesktopLock(
            services: any PeekabooServiceProviding,
            mutationTracker: InteractionMutationTracker
        ) -> Bool {
            if services.executionHost == .remote,
               (services as? RemotePeekabooServices)?.supportsDesktopLockAdmission != true {
                return false
            }
            return mutationTracker.identifiesDesktopLockSession
        }

        static func transportType(named name: String) -> PeekabooCore.TransportType? {
            switch name.lowercased() {
            case "stdio": .stdio
            case "http": .http
            case "sse": .sse
            default: nil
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
        self.allowForeground = values.flag("allowForeground")
        self.allowTemporaryClipboard = values.flag("allowTemporaryClipboard")
        self.browserHandoff = values.singleOption("browserHandoff")
    }
}
