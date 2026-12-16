import Foundation
import MCP
import NIOCore
import NIOHTTP1
import os.log

/// One HTTP/1.1 connection.
///
/// Request assembly and request processing are separate, as HTTP/1.1 keep-alive and pipelining require:
/// heads/body-chunks/end are assembled into requests as they arrive (a head is accepted whenever no
/// other head is being assembled), and completed requests are queued and answered strictly in arrival
/// order. A client reusing the socket for a second POST, or writing two POSTs before reading either
/// response, therefore never sees a spurious `409`.
///
/// Deadlines are NIO timers on this connection's event loop, so a peer that connects and says nothing,
/// or sends a head and then stalls mid-body, cannot hold a connection slot (and, mid-call, a call slot)
/// indefinitely.
///
/// Input EOF drains accepted requests: the peer may still be reading. A reset or full channel teardown
/// cancels the in-flight call. Cancellation cannot undo an action already performed.
///
/// A refusal decided while assembling (oversized body, incomplete previous request, full queue) is
/// **not** written immediately. HTTP/1.1 pipelining means an earlier request may still be executing, and
/// writing the later refusal first would hand the client one request's error where another's response
/// belongs — and closing the socket would cancel the earlier, accepted call. A terminal refusal therefore
/// joins the same FIFO: it is answered only after every already-accepted request, and closes the
/// connection then.
final class MCPHTTPConnectionHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    /// Longest a peer may take to send the first request head after opening the connection.
    static let requestHeadTimeout: TimeAmount = .seconds(10)
    /// Longest a peer may take to finish a request body after its head arrives.
    static let requestBodyTimeout: TimeAmount = .seconds(15)
    /// How long an idle keep-alive connection (no assembled or in-flight request) is kept.
    static let idleTimeout: TimeAmount = .seconds(30)
    /// Requests buffered before the head that is still being assembled must be drained.
    static let maximumQueuedRequests = 16

    private struct PendingRequest {
        let head: HTTPRequestHead
        let body: Data
    }

    private let policy: MCPHTTPRequestPolicy
    private let slots: MCPHTTPCallSlots
    private let dispatcher: MCPHTTPDispatcher
    private let lifecycle: MCPHTTPLifecycle
    private let logger: os.Logger

    private var closing = false
    private var connectionGranted = false

    // Assembly: the request currently being read (head seen, end not yet).
    private var assembling: HTTPRequestHead?
    private var assemblingBody = Data()

    // Processing: completed requests waiting to be answered, and the one being answered now.
    private var queue: [PendingRequest] = []
    private var processing = false
    private var callTask: Task<Void, Never>?
    private var deadline: Scheduled<Void>?
    private var bodyDeadline: Scheduled<Void>?
    private var activeBodyBytes = 0
    private var inputClosed = false

    // Terminal refusal: decided during assembly or on queue overflow, answered after `queue` drains,
    // then the connection closes. `rejecting` also stops assembling anything further, so the peer's
    // remaining upload is read and dropped instead of buffered.
    private var rejecting = false
    private var terminalRejection: MCPHTTPResponse?

    init(
        policy: MCPHTTPRequestPolicy,
        slots: MCPHTTPCallSlots,
        dispatcher: MCPHTTPDispatcher,
        lifecycle: MCPHTTPLifecycle,
        logger: os.Logger)
    {
        self.policy = policy
        self.slots = slots
        self.dispatcher = dispatcher
        self.lifecycle = lifecycle
        self.logger = logger
    }

    // MARK: - Channel lifecycle

    func channelActive(context: ChannelHandlerContext) {
        guard self.slots.acceptConnection() else {
            self.closing = true
            self.write(
                .text("Service Unavailable: connection limit reached", status: 503),
                context: context,
                close: true,
                completion: { _ in })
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
        self.cancelDeadline()
        if self.assembling != nil {
            self.reject(.text("Bad Request: incomplete request", status: 400), context: context)
        } else {
            self.pump(context: context)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if error is HTTPParserError {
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
            // A terminal refusal is pending delivery behind the accepted queue; drop the rest of the
            // peer's input rather than assembling work that will never be answered.
            guard !self.rejecting else { return }
            // A head while another head is still being assembled means the previous request never ended.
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
            if let refusal = self.policy.admitHead(request) {
                self.reject(refusal, context: context)
                return
            }
            // A length over the cap is refused before any body bytes are buffered.
            if let length = head.headers.first(name: "content-length"), let value = Int(length),
               value > MCPHTTPRequestPolicy.maximumBodyBytes
            {
                self.reject(.text("Payload Too Large", status: 413), context: context)
                return
            }
            self.assembling = head
            self.cancelDeadline()
            // A body must arrive promptly; the head deadline becomes a body deadline.
            let loop = MCPHTTPLoopHandoff(context)
            let handler = self
            self.bodyDeadline = context.eventLoop.scheduleTask(in: Self.requestBodyTimeout) {
                loop.performOnLoop { context in
                    handler.reject(.text("Request Timeout", status: 408), context: context)
                }
            }

        case let .body(buffer):
            guard !self.rejecting, self.assembling != nil else { return }
            guard self.assemblingBody.count + buffer.readableBytes <= MCPHTTPRequestPolicy.maximumBodyBytes
            else {
                // Refuse without keeping the bytes already read: the refusal is queued, the buffer dropped.
                self.reject(.text("Payload Too Large", status: 413), context: context)
                return
            }
            guard self.slots.reserveBodyBytes(buffer.readableBytes) else {
                self.reject(.text("Service Unavailable: body budget exhausted", status: 503), context: context)
                return
            }
            self.assemblingBody.append(contentsOf: buffer.readableBytesView)

        case .end:
            guard !self.rejecting, let head = self.assembling else { return }
            guard self.queue.count < Self.maximumQueuedRequests else {
                self.reject(.text("Service Unavailable: too many queued requests", status: 503), context: context)
                return
            }
            self.cancelBodyDeadline()
            self.queue.append(PendingRequest(head: head, body: self.assemblingBody))
            self.assembling = nil
            self.assemblingBody = Data()
            self.pump(context: context)
        }
    }

    // MARK: - Sequential processing

    /// Answers queued requests one at a time, in arrival order (HTTP/1.1 pipelining ordering).
    ///
    /// A pending terminal refusal is answered only once the queue is empty, so it can never overtake a
    /// request that was accepted earlier (whose call may still be executing).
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
            self.deliver(response, keepAlive: head.isKeepAlive, context: context)
        case .accepted:
            self.deliver(.empty(status: 202), keepAlive: head.isKeepAlive, context: context)
        case let .request(message):
            self.startCall(message, keepAlive: head.isKeepAlive, context: context)
        }
    }

    private func startCall(_ message: MCPJSONRPCMessage, keepAlive: Bool, context: ChannelHandlerContext) {
        guard !self.slots.isRefusing, !self.closing else {
            self.abort(.text("Service Unavailable: server is shutting down", status: 503), context: context)
            return
        }
        self.slots.beginCall()
        let dispatcher = self.dispatcher
        let slots = self.slots
        let lifecycle = self.lifecycle
        let handler = self
        let loop = MCPHTTPLoopHandoff(context)
        // The task handle is stored *synchronously*, on the event loop, before the task is scheduled to
        // do anything. Deferring this assignment left a one-loop-turn window where `channelInactive`
        // found `callTask == nil`, cancelled nothing, and the deferred block then started a task no
        // disconnect could reach — a real tool ran to completion for a client that was already gone.
        let task = Task {
            // A disconnect or teardown may already have landed before this body began.
            if await lifecycle.currentGeneration() == nil || Task.isCancelled {
                slots.endCall()
                await loop.run { context in
                    handler.callFinished(
                        outcome: MCPHTTPDispatcher.Outcome(
                            body: MCPHTTPResponseBody.error(
                                id: message.responseID,
                                code: MCPHTTPProtocol.internalErrorCode,
                                message: "Server is shutting down"),
                            status: 503),
                        cancelled: true,
                        keepAlive: false,
                        context: context)
                }
                return
            }
            let outcome = await dispatcher.handle(message)
            // Cancellation is observed on this task, not later on the event loop. `channelInactive`
            // cancels this task, which is also what stops a tool that checks cancellation.
            let cancelled = Task.isCancelled
            slots.endCall()
            await loop.run { context in
                handler.callFinished(
                    outcome: outcome,
                    cancelled: cancelled,
                    keepAlive: keepAlive,
                    context: context)
            }
        }
        self.callTask = task
        // If a disconnect handled earlier in this same event-loop turn already closed us, the new task
        // missed `channelInactive`; cancel it here so it never runs unobserved.
        if self.closing {
            task.cancel()
        }
    }

    /// Runs on the event loop after a dispatched call completes (or is cancelled by a disconnect).
    private func callFinished(
        outcome: MCPHTTPDispatcher.Outcome,
        cancelled: Bool,
        keepAlive: Bool,
        context: ChannelHandlerContext)
    {
        self.callTask = nil
        guard !cancelled, !self.closing, context.channel.isActive else {
            self.transitionToClosing(context: context)
            return
        }
        self.deliver(
            MCPHTTPResponse.json(outcome.body, status: outcome.status),
            keepAlive: keepAlive,
            context: context)
    }

    // MARK: - Deadlines

    private func armIdleDeadline(_ timeout: TimeAmount, context: ChannelHandlerContext) {
        self.cancelDeadline()
        let channel = context.channel
        // Closing the channel drives `channelInactive`, which cancels any in-flight call.
        self.deadline = context.eventLoop.scheduleTask(in: timeout) {
            channel.close(mode: .all, promise: nil)
        }
    }

    private func cancelDeadline() {
        self.deadline?.cancel()
        self.deadline = nil
    }

    private func cancelBodyDeadline() {
        self.bodyDeadline?.cancel()
        self.bodyDeadline = nil
    }

    // MARK: - Response delivery

    /// Writes one response, then continues with the next queued request or goes idle.
    private func deliver(_ response: MCPHTTPResponse, keepAlive: Bool, context: ChannelHandlerContext) {
        guard !self.closing, context.channel.isActive else {
            self.transitionToClosing(context: context)
            return
        }
        // `write` invokes its completion on the event loop; the handoff re-enters it with the context
        // so the closure itself never captures a non-`Sendable` `ChannelHandlerContext`.
        let loop = MCPHTTPLoopHandoff(context)
        self.write(response, context: context, close: !keepAlive) { [weak self] wrote in
            guard let self else { return }
            loop.performOnLoop { context in
                self.processing = false
                self.releaseActiveBody()
                guard wrote, keepAlive, !self.closing, context.channel.isActive else {
                    self.transitionToClosing(context: context)
                    return
                }
                self.pump(context: context)
            }
        }
    }

    /// Refuses the current request and closes the connection (no keep-alive after a protocol error).
    ///
    /// Used for a refusal decided while *processing* (nothing else is in flight then). Assembly-time and
    /// queue-overflow refusals go through `reject` instead, so they cannot overtake an earlier request.
    private func abort(_ response: MCPHTTPResponse, context: ChannelHandlerContext) {
        self.releaseQueuedBodies()
        self.queue.removeAll()
        self.deliver(response, keepAlive: false, context: context)
    }

    /// Records a terminal refusal to answer after the already-accepted queue drains, then closes.
    ///
    /// The connection keeps its slot and any in-flight call keeps running; only new assembly stops. The
    /// first refusal wins, and a later one cannot replace the response the client is owed for an earlier
    /// request. If nothing is in flight it is answered immediately by `pump`.
    private func reject(_ response: MCPHTTPResponse, context: ChannelHandlerContext) {
        guard !self.closing, !self.rejecting else { return }
        self.terminalRejection = response
        self.rejecting = true
        // The partially assembled head is dropped; the peer's remaining body bytes are discarded by
        // `channelRead` (which ignores everything once `rejecting`), never buffered or parsed.
        self.discardUpload()
        self.cancelDeadline()
        self.pump(context: context)
    }

    private func discardUpload() {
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
        self.cancelDeadline()
        self.discardUpload()
        self.callTask?.cancel()
        self.callTask = nil
        self.releaseQueuedBodies()
        self.queue.removeAll()
        self.releaseActiveBody()
        self.terminalRejection = nil
        self.rejecting = false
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
        let didWrite = promise.futureResult.map { _ in true }.recover { _ in false }
        let channel = context.channel
        let eventLoop = context.eventLoop
        // The promise callback may run off-loop; the completion only touches handler state, which is
        // confined to this event loop, so hop back before calling it.
        didWrite.whenComplete { result in
            let wrote = (try? result.get()) ?? false
            eventLoop.execute {
                completion(wrote)
                if close {
                    channel.close(mode: .all, promise: nil)
                }
            }
        }
    }
}

/// Hands a `ChannelHandlerContext` from the event loop to an off-loop task and back.
///
/// `ChannelHandlerContext` is not `Sendable`, so the handoff keeps it inside a `NIOLoopBound` that is
/// created **on** the context's own event loop (the initializer asserts this) and read only from that
/// loop. `NIOLoopBound.value` traps if it is ever touched from another loop, so the invariant is checked
/// at runtime instead of merely asserted by a cast.
final class MCPHTTPLoopHandoff: @unchecked Sendable {
    private let eventLoop: any EventLoop
    private let bound: NIOLoopBound<ChannelHandlerContext>

    /// Must be called from the event loop that owns `context` (all call sites are channel handlers).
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

    func run(_ body: @escaping @Sendable (ChannelHandlerContext) -> Void) async {
        await withCheckedContinuation { continuation in
            self.eventLoop.execute {
                body(self.bound.value)
                continuation.resume()
            }
        }
    }
}
