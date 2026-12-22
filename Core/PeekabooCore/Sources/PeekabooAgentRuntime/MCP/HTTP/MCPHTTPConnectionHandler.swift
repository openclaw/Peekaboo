import Foundation
import MCP
import NIOCore
import NIOHTTP1

final class MCPHTTPInputGate: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    var discarding = false

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if !self.discarding {
            context.fireChannelRead(data)
        }
    }
}

final class MCPHTTPConnectionHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    static let requestHeadTimeout: TimeAmount = .seconds(10)
    static let requestBodyTimeout: TimeAmount = .seconds(15)
    static let idleTimeout: TimeAmount = .seconds(30)
    static let maximumQueuedRequests = 16

    private struct PendingRequest {
        let head: HTTPRequestHead
        let body: Data

        var keepAlive: Bool {
            self.head.isKeepAlive && !self.head.headers.contains(name: "upgrade")
        }
    }

    private let policy: MCPHTTPRequestPolicy
    private let slots: MCPHTTPCallSlots
    private let dispatcher: MCPHTTPDispatcher
    private let lifecycle: MCPHTTPLifecycle

    private var closing = false
    private var connectionGranted = false

    private var assembling: HTTPRequestHead?
    private var assemblingBody = Data()
    private var pendingContinue = false

    private var queue: [PendingRequest] = []
    private var processing = false
    private var callTask: Task<Void, Never>?
    private var deadline: Scheduled<Void>?
    private var bodyDeadline: Scheduled<Void>?
    private var activeBodyBytes = 0
    private var inputClosed = false
    private var resetMonitor: RepeatedTask?

    let inputGate = MCPHTTPInputGate()
    private var terminalRejection: MCPHTTPResponse?

    init(
        policy: MCPHTTPRequestPolicy,
        slots: MCPHTTPCallSlots,
        dispatcher: MCPHTTPDispatcher,
        lifecycle: MCPHTTPLifecycle)
    {
        self.policy = policy
        self.slots = slots
        self.dispatcher = dispatcher
        self.lifecycle = lifecycle
    }

    // MARK: - Channel lifecycle

    func channelActive(context: ChannelHandlerContext) {
        guard self.slots.acceptConnection() else {
            self.closing = true
            context.close(promise: nil)
            return
        }
        self.connectionGranted = true
        self.armIdleDeadline(Self.requestHeadTimeout, context: context)
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.transitionToClosing(context: context)
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.transitionToClosing(context: context)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        self.inputClosed = true
        self.monitorResetWhileDraining(context: context)
        self.cancelDeadline()
        if self.assembling != nil {
            self.reject(.text("Bad Request: incomplete request", status: 400), context: context)
        } else {
            self.pump(context: context)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if self.inputGate.discarding, case ByteToMessageDecoderError.dataReceivedInErrorState = error {
            return
        }
        if error is HTTPParserError || error is ByteToMessageDecoderError.PayloadTooLargeError {
            self.reject(.text("Bad Request: malformed HTTP", status: 400), context: context)
        } else {
            self.transitionToClosing(context: context)
        }
    }

    // MARK: - Request assembly

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !self.closing else { return }
        switch self.unwrapInboundIn(data) {
        case let .head(head):
            guard !self.inputGate.discarding else { return }
            guard self.assembling == nil else {
                self.reject(.text("Bad Request: incomplete previous request", status: 400), context: context)
                return
            }
            let request = MCPHTTPRequest(
                method: head.method.rawValue,
                target: head.uri,
                version: head.version.description,
                headers: head.headers.map { (name: $0.name, value: $0.value) },
                body: Data())
            if var refusal = self.policy.admitHead(request) {
                if head.method == .HEAD {
                    refusal.body = Data()
                }
                self.reject(refusal, context: context)
                return
            }
            let length = request.header("content-length").flatMap(Int.init) ?? 0
            if length > MCPHTTPRequestPolicy.maximumBodyBytes {
                self.reject(.text("Payload Too Large", status: 413), context: context)
                return
            }
            guard self.queue.count < Self.maximumQueuedRequests else {
                self.reject(.text("Service Unavailable: too many queued requests", status: 503), context: context)
                return
            }
            if let expectation = request.header("expect") {
                guard !request.hasDuplicate("expect"), expectation.lowercased() == "100-continue" else {
                    self.reject(.text("Expectation Failed", status: 417), context: context)
                    return
                }
                self.pendingContinue = head
                    .version == .http1_1 && (length > 0 || request.header("transfer-encoding") != nil)
            }
            self.assembling = head
            self.cancelDeadline()
            if self.pendingContinue {
                self.pump(context: context)
                return
            }
            self.armBodyDeadline(context: context)

        case let .body(buffer):
            guard !self.inputGate.discarding, self.assembling != nil else { return }
            if self.pendingContinue {
                self.pendingContinue = false
                self.armBodyDeadline(context: context)
            }
            guard self.assemblingBody.count + buffer.readableBytes <= MCPHTTPRequestPolicy.maximumBodyBytes
            else {
                self.reject(.text("Payload Too Large", status: 413), context: context)
                return
            }
            guard self.slots.reserveBodyBytes(buffer.readableBytes) else {
                self.reject(.text("Service Unavailable: body budget exhausted", status: 503), context: context)
                return
            }
            self.assemblingBody.append(contentsOf: buffer.readableBytesView)

        case .end:
            guard !self.inputGate.discarding, let head = self.assembling else { return }
            self.pendingContinue = false
            self.cancelBodyDeadline()
            let request = PendingRequest(head: head, body: self.assemblingBody)
            self.queue.append(request)
            if !request.keepAlive {
                self.inputGate.discarding = true
            }
            self.assembling = nil
            self.assemblingBody = Data()
            self.pump(context: context)
        }
    }

    // MARK: - Sequential processing

    private func pump(context: ChannelHandlerContext) {
        guard !self.closing, !self.processing else { return }
        guard !self.queue.isEmpty else {
            if let rejection = self.terminalRejection {
                self.terminalRejection = nil
                self.processing = true
                self.deliver(rejection, keepAlive: false, context: context)
                return
            }
            if self.inputClosed {
                self.transitionToClosing(context: context)
            } else if self.pendingContinue {
                self.pendingContinue = false
                self.armBodyDeadline(context: context)
                let head = HTTPResponseHead(version: .http1_1, status: .continue)
                context.writeAndFlush(self.wrapOutboundOut(.head(head)), promise: nil)
            } else if self.assembling == nil {
                self.armIdleDeadline(Self.idleTimeout, context: context)
            }
            return
        }
        self.cancelDeadline()
        self.processing = true
        let request = self.queue.removeFirst()
        self.activeBodyBytes = request.body.count
        self.handle(request, context: context)
    }

    private func handle(_ request: PendingRequest, context: ChannelHandlerContext) {
        let head = request.head
        let httpRequest = MCPHTTPRequest(
            method: head.method.rawValue,
            target: head.uri,
            version: head.version.description,
            headers: head.headers.map { (name: $0.name, value: $0.value) },
            body: request.body)

        switch self.policy.evaluateBody(httpRequest) {
        case let .respond(response):
            self.deliver(response, keepAlive: request.keepAlive, context: context)
        case .accepted:
            self.deliver(.empty(status: 202), keepAlive: request.keepAlive, context: context)
        case let .request(message):
            self.startCall(message, keepAlive: request.keepAlive, context: context)
        }
    }

    private func startCall(_ message: MCPJSONRPCMessage, keepAlive: Bool, context: ChannelHandlerContext) {
        guard !self.slots.isRefusing, !self.closing else {
            self.abort(.text("Service Unavailable: server is shutting down", status: 503), context: context)
            return
        }
        let dispatcher = self.dispatcher
        let lifecycle = self.lifecycle
        let handler = self
        let loop = MCPHTTPLoopHandoff(context)
        self.callTask = Task {
            guard await lifecycle.isRunning, !Task.isCancelled else { return }
            let outcome = await dispatcher.handle(message)
            guard !Task.isCancelled else { return }
            await lifecycle.submitResponse {
                loop.performOnLoop { context in
                    handler.callTask = nil
                    guard !handler.closing, context.channel.isActive else { return }
                    handler.deliver(
                        MCPHTTPResponse.json(outcome.body, status: outcome.status),
                        keepAlive: keepAlive,
                        context: context)
                }
            }
        }
    }

    // MARK: - Deadlines

    private func armIdleDeadline(_ timeout: TimeAmount, context: ChannelHandlerContext) {
        self.cancelDeadline()
        let channel = context.channel
        self.deadline = context.eventLoop.scheduleTask(in: timeout) {
            channel.close(mode: .all, promise: nil)
        }
    }

    private func cancelDeadline() {
        self.deadline?.cancel()
        self.deadline = nil
    }

    private func armBodyDeadline(context: ChannelHandlerContext) {
        let loop = MCPHTTPLoopHandoff(context)
        self.bodyDeadline = context.eventLoop.scheduleTask(in: Self.requestBodyTimeout) {
            loop.performOnLoop { context in
                self.reject(.text("Request Timeout", status: 408), context: context)
            }
        }
    }

    private func cancelBodyDeadline() {
        self.bodyDeadline?.cancel()
        self.bodyDeadline = nil
    }

    // MARK: - Response delivery

    private func deliver(_ response: MCPHTTPResponse, keepAlive: Bool, context: ChannelHandlerContext) {
        guard !self.closing, context.channel.isActive else {
            self.transitionToClosing(context: context)
            return
        }
        let loop = MCPHTTPLoopHandoff(context)
        self.write(response, context: context, close: !keepAlive) { [weak self] wrote in
            guard let self else { return }
            loop.performOnLoop { context in
                self.processing = false
                self.releaseActiveBody()
                guard wrote, !self.closing, context.channel.isActive else {
                    self.transitionToClosing(context: context)
                    return
                }
                if keepAlive {
                    self.pump(context: context)
                } else if self.inputClosed {
                    self.transitionToClosing(context: context)
                } else {
                    self.inputGate.discarding = true
                    self.armIdleDeadline(.seconds(1), context: context)
                    context.close(mode: .output, promise: nil)
                }
            }
        }
    }

    private func abort(_ response: MCPHTTPResponse, context: ChannelHandlerContext) {
        self.releaseQueuedBodies()
        self.queue.removeAll()
        self.deliver(response, keepAlive: false, context: context)
    }

    private func reject(_ response: MCPHTTPResponse, context: ChannelHandlerContext) {
        guard !self.closing, !self.inputGate.discarding else { return }
        self.terminalRejection = response
        self.inputGate.discarding = true
        self.discardUpload()
        self.cancelDeadline()
        self.pump(context: context)
    }

    private func monitorResetWhileDraining(context: ChannelHandlerContext) {
        guard !self.closing, self.resetMonitor == nil else { return }
        let channel = context.channel
        self.resetMonitor = context.eventLoop.scheduleRepeatedTask(
            initialDelay: .milliseconds(250),
            delay: .milliseconds(250))
        { task in
            let socketError = try? channel.syncOptions?.getOption(ChannelOptions.socketOption(.so_error))
            guard channel.isActive, socketError == 0 else {
                task.cancel()
                channel.close(promise: nil)
                return
            }
        }
    }

    private func discardUpload() {
        self.pendingContinue = false
        self.cancelBodyDeadline()
        self.assembling = nil
        self.slots.releaseBodyBytes(self.assemblingBody.count)
        self.assemblingBody = Data()
    }

    private func transitionToClosing(context: ChannelHandlerContext) {
        if self.closing, !self.connectionGranted, self.callTask == nil {
            return
        }
        self.closing = true
        self.resetMonitor?.cancel()
        self.resetMonitor = nil
        self.cancelDeadline()
        self.discardUpload()
        self.callTask?.cancel()
        self.callTask = nil
        self.releaseQueuedBodies()
        self.queue.removeAll()
        self.releaseActiveBody()
        self.terminalRejection = nil
        if self.connectionGranted {
            self.connectionGranted = false
            self.slots.releaseConnection()
        }
        if context.channel.isActive {
            context.close(mode: .all, promise: nil)
        }
    }

    private func releaseQueuedBodies() {
        self.slots.releaseBodyBytes(self.queue.reduce(0) { $0 + $1.body.count })
    }

    private func releaseActiveBody() {
        self.slots.releaseBodyBytes(self.activeBodyBytes)
        self.activeBodyBytes = 0
    }

    // MARK: - Response writing

    private func write(
        _ response: MCPHTTPResponse,
        context: ChannelHandlerContext,
        close: Bool,
        completion: @escaping @Sendable (Bool) -> Void)
    {
        guard context.channel.isActive else {
            completion(false)
            return
        }
        var headers = HTTPHeaders()
        if response.body.isEmpty {
            headers.add(name: "Cache-Control", value: "no-store")
        } else {
            headers.add(name: "Content-Type", value: MCPHTTPResponse.jsonContentType)
        }
        headers.add(name: "X-Content-Type-Options", value: "nosniff")
        for (name, value) in response.headers {
            headers.replaceOrAdd(name: name, value: value)
        }
        if close {
            headers.replaceOrAdd(name: "Connection", value: "close")
        }
        headers.replaceOrAdd(name: "Content-Length", value: "\(response.body.count)")

        let head = HTTPResponseHead(
            version: .http1_1,
            status: HTTPResponseStatus(statusCode: response.status),
            headers: headers)
        var buffer = context.channel.allocator.buffer(capacity: response.body.count)
        buffer.writeBytes(response.body)
        context.write(self.wrapOutboundOut(.head(head)), promise: nil)
        context.write(self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        let promise = context.eventLoop.makePromise(of: Void.self)
        context.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: promise)
        let channel = context.channel
        let eventLoop = context.eventLoop
        let timeout = eventLoop.scheduleTask(in: self.slots.responseWriteTimeout) {
            channel.close(mode: .all, promise: nil)
        }
        promise.futureResult.whenComplete { result in
            timeout.cancel()
            let wrote = (try? result.get()) != nil
            eventLoop.execute {
                completion(wrote)
            }
        }
    }
}

final class MCPHTTPLoopHandoff: @unchecked Sendable {
    private let eventLoop: any EventLoop
    private let bound: NIOLoopBound<ChannelHandlerContext>

    init(_ context: ChannelHandlerContext) {
        precondition(context.eventLoop.inEventLoop, "MCPHTTPLoopHandoff must be created on the channel's event loop")
        self.eventLoop = context.eventLoop
        self.bound = NIOLoopBound(context, eventLoop: context.eventLoop)
    }

    func performOnLoop(_ body: @escaping @Sendable (ChannelHandlerContext) -> Void) {
        if self.eventLoop.inEventLoop {
            body(self.bound.value)
        } else {
            self.eventLoop.execute { body(self.bound.value) }
        }
    }
}
