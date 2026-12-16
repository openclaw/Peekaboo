import Foundation
import MCP
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import os.log

/// Serves the modern MCP Streamable HTTP endpoint (`POST /mcp`) over SwiftNIO.
///
/// One process, one endpoint, one JSON response per request. The server is single-principal by design:
/// every authenticated client shares this process's screen-capture and accessibility authority, its
/// browser session and its snapshot owner. It is an endpoint for one trusted operator, not a
/// multi-tenant gateway, and it runs the same tool context/mutation gate as stdio.
public final class MCPHTTPServer: Sendable {
    private let configuration: MCPHTTPConfiguration
    private let policy: MCPHTTPRequestPolicy
    private let dispatcher: MCPHTTPDispatcher
    private let tls: MCPHTTPTLS?
    private let logger = Logger(subsystem: "boo.peekaboo.mcp", category: "http.server")
    private let lifecycle = MCPHTTPLifecycle()

    public init(
        configuration: MCPHTTPConfiguration,
        bearerToken: MCPHTTPBearerToken,
        dispatcher: MCPHTTPDispatcher,
        tls: MCPHTTPTLS? = nil)
    {
        self.configuration = configuration
        self.policy = MCPHTTPRequestPolicy(token: bearerToken, configuration: configuration)
        self.dispatcher = dispatcher
        self.tls = tls
    }

    /// Links this listener to the server generation whose calls it answers.
    public func setGeneration(_ generation: UUID) async {
        await self.lifecycle.setGeneration(generation)
    }

    /// Stops the listener and asks it to stop admitting work. Safe from any task, including a cancel handler.
    public func stop() async {
        await self.lifecycle.stop()
    }

    /// Runs until the calling task is cancelled or `stop()` is called, then stops admitting work and closes
    /// the listener. In-flight calls are drained by `PeekabooMCPServer`, not here.
    ///
    /// - Parameter onListening: called once with the bound port (useful when `port` is 0 in tests).
    public func run(onListening: (@Sendable (UInt16) -> Void)? = nil) async throws {
        try await self.run(slots: MCPHTTPCallSlots(), onListening: onListening)
    }

    func run(slots: MCPHTTPCallSlots, onListening: (@Sendable (UInt16) -> Void)?) async throws {
        let tls = self.tls
        guard self.configuration.isLoopback || tls != nil else { throw MCPHTTPTLS.LoadError.required }
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let policy = self.policy
        let dispatcher = self.dispatcher
        let lifecycle = self.lifecycle
        let logger = self.logger

        // Client pools can reconnect in a burst. Leave room in the listen queue for those connections.
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 512)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                if let tls {
                    do {
                        try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls.context))
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }
                let handler = MCPHTTPConnectionHandler(
                    policy: policy,
                    slots: slots,
                    dispatcher: dispatcher,
                    lifecycle: lifecycle,
                    logger: logger)
                return channel.pipeline.configureHTTPServerPipeline(
                    withPipeliningAssistance: false, withErrorHandling: false)
                    .flatMap {
                        channel.pipeline.addHandler(handler)
                    }
            }

        let channel: any Channel
        do {
            channel = try await bootstrap.bind(host: self.configuration.bindHost, port: self.configuration.port).get()
        } catch {
            try? await group.shutdownGracefully()
            throw MCPError.executionFailed(
                "Failed to bind \(self.configuration.host):\(self.configuration.port): \(error)")
        }

        await lifecycle.attach(channel: channel, slots: slots)
        let boundPort = channel.localAddress?.port.map(UInt16.init) ?? UInt16(self.configuration.port)
        let endpoint = self.configuration.endpointURLString(boundPort: boundPort, secure: tls != nil)
        self.logger.notice(
            "MCP HTTP listening on \(endpoint, privacy: .public); wildcard=\(self.configuration.isWildcard)")
        onListening?(boundPort)

        await withTaskCancellationHandler {
            try? await channel.closeFuture.get()
        } onCancel: {
            Task { await lifecycle.stop() }
        }
        await lifecycle.stop()
        try? await group.shutdownGracefully()
    }
}

/// Small coordination object so `stop()` can close a listener that is created later by `run()`.
actor MCPHTTPLifecycle {
    private var generation: UUID?
    private var channel: (any Channel)?
    private var slots: MCPHTTPCallSlots?
    private var stopped = false

    func setGeneration(_ generation: UUID) {
        self.generation = generation
    }

    func attach(channel: any Channel, slots: MCPHTTPCallSlots) {
        self.channel = channel
        self.slots = slots
        if self.stopped {
            slots.refuse()
            channel.close(promise: nil)
        }
    }

    func currentGeneration() -> UUID? {
        self.generation
    }

    func stop() {
        guard !self.stopped else { return }
        self.stopped = true
        self.slots?.refuse()
        self.channel?.close(promise: nil)
    }
}
