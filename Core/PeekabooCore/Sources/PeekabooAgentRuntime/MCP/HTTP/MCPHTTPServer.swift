import Foundation
import MCP
import NIOCore
import NIOHTTP1
import NIOPosix
import os.log

final class MCPHTTPServer: Sendable {
    private let configuration: MCPHTTPConfiguration
    private let bearerToken: MCPHTTPBearerToken
    private let dispatcher: MCPHTTPDispatcher
    private let logger = Logger(subsystem: "boo.peekaboo.mcp", category: "http.server")
    private let lifecycle = MCPHTTPLifecycle()

    init(
        configuration: MCPHTTPConfiguration,
        bearerToken: MCPHTTPBearerToken,
        dispatcher: MCPHTTPDispatcher)
    {
        self.configuration = configuration
        self.bearerToken = bearerToken
        self.dispatcher = dispatcher
    }

    func stop() async {
        await self.lifecycle.stop()
    }

    func run(slots: MCPHTTPCallSlots, onListening: (@Sendable (UInt16) -> Void)?) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let token = self.bearerToken
        let dispatcher = self.dispatcher
        let lifecycle = self.lifecycle

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 512)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                let handler = MCPHTTPConnectionHandler(
                    policy: MCPHTTPRequestPolicy(token: token, port: channel.localAddress?.port),
                    slots: slots,
                    dispatcher: dispatcher,
                    lifecycle: lifecycle)
                return channel.eventLoop.makeCompletedFuture {
                    var limits = NIOHTTPDecoderLimitConfiguration()
                    limits.maxHeaderFieldCount = 100
                    limits.maxHeaderListSize = 16 * 1024
                    let decoder = ByteToMessageHandler(
                        HTTPRequestDecoder(limitConfiguration: limits),
                        maximumBufferSize: limits.maxHeaderListSize)
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(handler.inputGate)
                    try pipeline.addHandler(HTTPResponseEncoder())
                    try pipeline.addHandler(decoder)
                    try pipeline.addHandler(NIOHTTPResponseHeadersValidator())
                    try pipeline.addHandler(handler)
                }
            }

        let channel: any Channel
        do {
            channel = try await bootstrap.bind(to: SocketAddress(
                ipAddress: self.configuration.host,
                port: self.configuration.port)).get()
        } catch {
            try? await group.shutdownGracefully()
            throw MCPError.executionFailed(
                "Failed to bind \(self.configuration.host):\(self.configuration.port): \(error)")
        }

        await lifecycle.attach(channel: channel, slots: slots)
        let boundPort = channel.localAddress?.port.map(UInt16.init) ?? UInt16(self.configuration.port)
        let endpoint = self.configuration.endpointURLString(boundPort: boundPort)
        self.logger.notice(
            "MCP HTTP listening on \(endpoint, privacy: .public)")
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

actor MCPHTTPLifecycle {
    private var channel: (any Channel)?
    private var slots: MCPHTTPCallSlots?
    private var stopped = false

    func attach(channel: any Channel, slots: MCPHTTPCallSlots) {
        self.channel = channel
        self.slots = slots
        if self.stopped {
            slots.refuse()
            channel.close(promise: nil)
        }
    }

    var isRunning: Bool {
        !self.stopped
    }

    func submitResponse(_ submit: @Sendable () -> Void) {
        guard !self.stopped else { return }
        submit()
    }

    func stop() {
        guard !self.stopped else { return }
        self.stopped = true
        self.slots?.refuse()
        self.channel?.close(promise: nil)
    }
}
