import Darwin
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit
@testable import PeekabooBridge

/// Desktop lease admission for the Bridge requests that take the shared browser connection, through the attested
/// request entry with a stub provider. Every store and lane lives in a temporary root; no browser, socket, or per-user
/// lease is involved.
@Suite(.serialized)
@MainActor
struct PeekabooBridgeBrowserLockTests {
    private static let foreign = DesktopLockSession(processIdentifier: 4001, processStartIdentity: 11)

    @Test
    func `a foreign lease refuses a connection handoff before the transfer and keeps its grant`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let lease = try await host.grant(Self.foreign)
        let boundary = host.store.effectiveWatermark()

        let refused = try await host.bootstrapHandoff()

        let envelope = try #require(Self.errorEnvelope(refused))
        #expect(DesktopLockError.refusalState(causeDescription: envelope.actionFailureCauseDescription) ==
            "held_by_other")
        #expect(host.provider.bootstrapCount == 0)
        #expect(host.provider.discardCount == 0)
        #expect(host.pendingCount == 0)
        #expect(host.reservationCount == 0)

        try await host.store.releaseDesktopLock(session: Self.foreign, token: lease.token)
        let accepted = try await host.bootstrapHandoff()
        guard case .browserSessionBootstrap = accepted else {
            Issue.record("Expected the same handoff to be accepted once the lease is gone, got \(accepted)")
            return
        }
        #expect(host.provider.bootstrapCount == 1)
        #expect(host.pendingCount == 0)
        // Moving a browser connection is not a desktop change, so it publishes no snapshot boundary.
        #expect(host.store.effectiveWatermark() == boundary)
    }

    @Test
    func `an empty bootstrap and its session cleanup are not held back by a foreign lease`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        _ = try await host.grant(Self.foreign)

        let opened = try await host.send(.browserSessionBootstrap(.init(claimID: UUID())))
        guard case let .browserSessionBootstrap(session) = opened else {
            Issue.record("Expected an empty bootstrap, got \(opened)")
            return
        }
        let ended = try await host.send(.browserSessionControl(.init(sessionID: session.sessionID, action: .end)))

        guard case .ok = ended else {
            Issue.record("Expected the session to end, got \(ended)")
            return
        }
        #expect(host.provider.invalidatedSessionIDs == [session.sessionID])
        #expect(host.pendingCount == 0)
        #expect(host.reservationCount == 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func `a handoff holds back a grant until its transfer settles`(replyTimesOut: Bool) async throws {
        // The reply timer starts with the claim, so it has to leave a loaded runner time to reach the provider.
        let host = try await BrowserLockHost.make(
            blocksTransfer: true,
            lifetimeMilliseconds: replyTimesOut ? 3000 : 60000)
        defer { host.remove() }
        let boundary = host.store.effectiveWatermark()

        let request = Task { @MainActor in try await host.bootstrapHandoff() }
        #expect(await Self.waitUntil { host.provider.bootstrapCount == 1 })
        if replyTimesOut {
            // The reply gives up while the provider is still moving the connection.
            #expect(try await Self.errorEnvelope(request.value) != nil)
        } else {
            request.cancel()
        }

        // A reservation holds back grants without making anyone's observation stale, as a pending mutation would.
        #expect(host.reservationCount == 1)
        #expect(host.pendingCount == 0)
        #expect(host.store.effectiveWatermark() == boundary)
        #expect(try await host.store.acquireDesktopLock(session: Self.foreign, ttlSeconds: 60) == .busy(.draining))

        host.provider.releaseTransfer()
        _ = await request.result
        #expect(await Self.waitUntil { host.reservationCount == 0 })
        #expect(host.store.effectiveWatermark() == boundary)
        _ = try await host.grant(Self.foreign)
    }

    @Test
    func `a completed handoff is recovered under another session's lock without a new transfer`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        guard case let .browserSessionBootstrap(first) = try await host.bootstrapHandoff() else {
            Issue.record("Expected the handoff to succeed while the desktop is free")
            return
        }
        _ = try await host.grant(Self.foreign)

        // The caller lost the reply and retries with the same claim.
        let retried = try await host.bootstrapHandoff()

        guard case let .browserSessionBootstrap(recovered) = retried else {
            Issue.record("Expected the completed handoff to be returned, got \(retried)")
            return
        }
        #expect(recovered.sessionID == first.sessionID)
        #expect(host.provider.bootstrapCount == 1)
        #expect(host.reservationCount == 0)
        #expect(host.pendingCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a completed handoff is recovered while another process holds the coordination files`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        guard case let .browserSessionBootstrap(first) = try await host.bootstrapHandoff() else {
            Issue.record("Expected the handoff to succeed while the desktop is free")
            return
        }
        let descriptor = try host.holdCoordinationLock()
        defer { close(descriptor) }

        // The caller lost the reply. Its client gives up well before a wait for the files would.
        let started = ContinuousClock.now
        let retried = try await host.bootstrapHandoff()

        #expect(ContinuousClock.now - started < .seconds(5))
        guard case let .browserSessionBootstrap(recovered) = retried else {
            Issue.record("Expected the completed handoff to be returned, got \(retried)")
            return
        }
        #expect(recovered.sessionID == first.sessionID)
        #expect(host.provider.bootstrapCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func `an empty bootstrap whose caller leaves before its transfer starts frees its slot`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let occupied = host.registry.occupiedCapacityForTesting
        let connection = ConnectionSwitch()
        let connected: @Sendable () -> Bool = { connection.isConnected }
        host.registry.transferWillStartForTesting = { connection.disconnect() }
        let empty = PeekabooBridgeRequest.browserSessionBootstrap(.init(claimID: UUID()))

        let departed = Task { @MainActor in
            try await PeekabooBridgeRequestContext.$clientConnectionProbe.withValue(connected) {
                try await host.send(empty)
            }
        }
        _ = await departed.result
        host.registry.transferWillStartForTesting = nil

        #expect(!connection.isConnected)
        #expect(host.provider.bootstrapCount == 0)
        #expect(await Self.waitUntil { host.registry.occupiedCapacityForTesting == occupied })
    }

    @Test(.timeLimit(.minutes(1)))
    func `a live retry makes the claim its departed starter never started`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let descriptor = try host.holdCoordinationLock()
        let connection = ConnectionSwitch()
        let connected: @Sendable () -> Bool = { connection.isConnected }
        let first = Task { @MainActor in
            try await PeekabooBridgeRequestContext.$clientConnectionProbe.withValue(connected) {
                try await host.bootstrapHandoff()
            }
        }
        // The first request waits for the coordination files; its client gives up there and retries.
        try await Task.sleep(for: .milliseconds(200))
        connection.disconnect()
        let retry = Task { @MainActor in try await host.bootstrapHandoff() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.provider.bootstrapCount == 0)
        close(descriptor)

        _ = await first.result
        let recovered = try await retry.value

        guard case .browserSessionBootstrap = recovered else {
            Issue.record("Expected the live retry to receive the session, got \(recovered)")
            return
        }
        #expect(host.provider.bootstrapCount == 1)
        #expect(await Self.waitUntil { host.reservationCount == 0 })
    }

    @Test(.timeLimit(.minutes(1)))
    func `a retry joins a transfer in flight without a second transfer`() async throws {
        let host = try await BrowserLockHost.make(blocksTransfer: true)
        defer { host.remove() }
        let first = Task { @MainActor in try await host.bootstrapHandoff() }
        #expect(await Self.waitUntil { host.provider.bootstrapCount == 1 })

        let joined = Task { @MainActor in try await host.bootstrapHandoff() }
        try await Task.sleep(for: .milliseconds(100))
        // Joining the claim takes nothing of its own.
        #expect(host.reservationCount == 1)
        host.provider.releaseTransfer()

        guard case let .browserSessionBootstrap(one) = try await first.value,
              case let .browserSessionBootstrap(two) = try await joined.value
        else {
            Issue.record("Expected both requests to receive the session")
            return
        }
        #expect(one.sessionID == two.sessionID)
        #expect(host.provider.bootstrapCount == 1)
        #expect(await Self.waitUntil { host.reservationCount == 0 })
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func `a caller that leaves before the transfer worker starts reaches no provider and keeps its claim`(
        cancelsRequest: Bool) async throws
    {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let connection = ConnectionSwitch()
        let connected: @Sendable () -> Bool = { connection.isConnected }
        let request = RequestBox()
        // The last moment before the worker would enter the provider: the registry's own checks have passed.
        host.registry.transferWillStartForTesting = {
            if cancelsRequest {
                request.task?.cancel()
            } else {
                connection.disconnect()
            }
        }
        request.task = Task { @MainActor in
            try await PeekabooBridgeRequestContext.$clientConnectionProbe.withValue(connected) {
                try await host.bootstrapHandoff()
            }
        }

        _ = await request.task?.result
        host.registry.transferWillStartForTesting = nil

        #expect(host.provider.bootstrapCount == 0)
        #expect(host.provider.discardCount == 0)
        #expect(await Self.waitUntil { host.reservationCount == 0 })
        // Nothing moved, so the same claim can still be made.
        guard case .browserSessionBootstrap = try await host.bootstrapHandoff() else {
            Issue.record("Expected the untouched claim to succeed")
            return
        }
        #expect(host.provider.bootstrapCount == 1)
    }

    @Test
    func `an explicit disconnect holds back a grant without hiding anyone's snapshots`() async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let boundary = host.store.effectiveWatermark()
        host.services.duringBrowserDisconnect = {
            #expect(host.reservationCount == 1)
            #expect(host.pendingCount == 0)
            #expect(host.store.effectiveWatermark() == boundary)
            let competing = try await host.store.acquireDesktopLock(session: Self.foreign, ttlSeconds: 60)
            #expect(competing == .busy(.draining))
        }

        let response = try await host.send(.browserDisconnect)

        guard case .ok = response else {
            Issue.record("Expected the disconnect to succeed, got \(response)")
            return
        }
        #expect(host.services.browserDisconnectCallCount == 1)
        #expect(host.reservationCount == 0)
        #expect(host.store.effectiveWatermark() == boundary)
        _ = try await host.grant(Self.foreign)
    }

    @Test(arguments: [false, true])
    func `a caller that leaves while the barrier is taken reaches no browser provider`(handoff: Bool) async throws {
        let host = try await BrowserLockHost.make()
        defer { host.remove() }
        let store = host.store
        let records = [host.pendingDirectory, host.reservationDirectory]
        let boundary = store.effectiveWatermark()
        // Connected until the host has recorded what it takes for the request, as for a client that closes during
        // that wait.
        let connected: @Sendable () -> Bool = {
            records.allSatisfy { (try? FileManager.default.contentsOfDirectory(atPath: $0.path))?.isEmpty ?? true }
        }

        let request = handoff ? host.handoffRequest : .browserDisconnect
        _ = try? await PeekabooBridgeRequestContext.$clientConnectionProbe.withValue(connected) {
            try await host.send(request)
        }

        #expect(host.provider.bootstrapCount == 0)
        #expect(host.services.browserDisconnectCallCount == 0)
        #expect(host.pendingCount == 0)
        #expect(host.reservationCount == 0)
        #expect(store.effectiveWatermark() == boundary)
    }

    @Test
    func `a caller that has left by the time the registry dispatches starts no browser session`() async throws {
        let provider = TransferStub(blocksTransfer: false)
        let registry = PeekabooBridgeBrowserHandoffGrantRegistry(provider: provider)
        let authority = try BrowserLockHost.authority()
        let caller = try BrowserLockHost.approvedPeer().browserSessionCaller(clientInstanceID: UUID())

        let disconnected: @Sendable () -> Bool = { false }

        await #expect(throws: CancellationError.self) {
            _ = try await PeekabooBridgeRequestContext.$clientConnectionProbe.withValue(disconnected) {
                try await registry.bootstrap(request: .init(claimID: UUID()), authority: authority, caller: caller)
            }
        }

        #expect(provider.bootstrapCount == 0)
    }

    private static func errorEnvelope(_ response: PeekabooBridgeResponse) -> PeekabooBridgeErrorEnvelope? {
        switch response {
        case let .error(envelope): envelope
        case let .projectedAction(projected): self.errorEnvelope(projected.response)
        default: nil
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condition()
    }
}

/// A Bridge server over a temporary coordination root holding one signed connect result that can be handed off.
@MainActor
private final class BrowserLockHost {
    let root: URL
    let store: DesktopMutationWatermarkStore
    let services: StubServices
    let provider: TransferStub
    private let server: PeekabooBridgeServer
    private let authority: PeekabooBridgeOperationReceiptAuthority
    private let session: OperationReceiptSessionFixture
    /// Claims the signed connect result, always with the same claim, so a refused claim can be retried.
    let handoffRequest: PeekabooBridgeRequest
    private var sequence: UInt64 = 0

    var pendingDirectory: URL {
        self.root.appendingPathComponent("state/desktop-mutation-pending", isDirectory: true)
    }

    var registry: PeekabooBridgeBrowserHandoffGrantRegistry {
        self.server.browserHandoffGrantRegistry
    }

    var reservationDirectory: URL {
        self.root.appendingPathComponent("state/desktop-lock-reservations", isDirectory: true)
    }

    var pendingCount: Int {
        Self.entryCount(self.pendingDirectory)
    }

    var reservationCount: Int {
        Self.entryCount(self.reservationDirectory)
    }

    private static func entryCount(_ directory: URL) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
    }

    private init(
        root: URL,
        store: DesktopMutationWatermarkStore,
        services: StubServices,
        provider: TransferStub,
        server: PeekabooBridgeServer,
        authority: PeekabooBridgeOperationReceiptAuthority,
        session: OperationReceiptSessionFixture,
        handoffRequest: PeekabooBridgeRequest)
    {
        self.root = root
        self.store = store
        self.services = services
        self.provider = provider
        self.server = server
        self.authority = authority
        self.session = session
        self.handoffRequest = handoffRequest
    }

    static func authority() throws -> PeekabooBridgeOperationReceiptAuthority {
        try PeekabooBridgeOperationReceiptAuthority(
            socketPath: "/tmp/peekaboo-browser-lock-\(UUID().uuidString).sock")
    }

    /// This test process, presented as the signed CLI that browser handoff admits.
    static func approvedPeer() throws -> PeekabooBridgePeer {
        let current = try OperationReceiptSessionFixture.currentPeer()
        return try PeekabooBridgePeer(
            liveIdentity: #require(current.liveIdentity),
            bundleIdentifier: PeekabooBridgeConstants.cliBundleIdentifier,
            teamIdentifier: "FWJYW4S8P8")
    }

    static func make(blocksTransfer: Bool = false, lifetimeMilliseconds: Int64 = 60000) async throws
        -> BrowserLockHost
    {
        let root = URL(fileURLWithPath: "/tmp/pbbl-\(UUID().uuidString.prefix(13))", isDirectory: true)
        let store = DesktopMutationWatermarkStore(
            directoryURL: root.appendingPathComponent("state", isDirectory: true))
        let connection = PeekabooBridgeBrowserConnectionReceipt(
            channel: "stable",
            browserURL: "http://127.0.0.1:9333/",
            webSocketDebuggerURL: "ws://127.0.0.1:9333/devtools/browser/browser-lock",
            devToolsBrowserID: "browser-lock",
            browserVersion: "Chrome/151.0",
            protocolVersion: "1.3")
        let services = StubServices()
        services.browserConnectionReceipt = connection
        let provider = TransferStub(blocksTransfer: blocksTransfer)
        // Grant expiry is judged against this clock, held at the connect's completion so a short reply timeout cannot
        // also expire the grant before it is claimed.
        let clock = HeldClock()
        let server = PeekabooBridgeServer(
            services: services,
            hostKind: .onDemand,
            allowlistedTeams: [],
            allowlistedBundles: [],
            desktopMutationWatermarkStore: store,
            desktopOperationLaneCoordinator: DesktopOperationLaneCoordinator(
                coordinationRootURL: root.appendingPathComponent("lanes", isDirectory: true)),
            postEventAccessEvaluator: { true },
            permissionStatusEvaluator: { _ in
                PermissionsStatus(screenRecording: true, accessibility: true, postEvent: true)
            },
            browserSessionBootstrapProvider: provider,
            browserHandoffGrantLifetimeMilliseconds: lifetimeMilliseconds,
            browserHandoffClock: { clock.now })
        let authority = try self.authority()
        let peer = try self.approvedPeer()
        let connectSession = try await OperationReceiptSessionFixture.make(authority: authority, peer: peer)
        let connect = PeekabooBridgeRequest.projectedAction(.init(request: .browserConnect(.init(
            channel: "stable",
            browserURL: connection.browserURL,
            requestsHandoff: true))))
        let data = try await PeekabooBridgeRequestContext.$operationReceiptAuthority.withValue(authority) {
            try await server.handleAttestedOperation(
                connectSession.request(authority: authority, sequence: 0, request: connect),
                peer: peer)
        }
        let wire = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeResponse.self, from: data)
        guard case let .attestedOperation(envelope) = wire else {
            throw PeekabooError.operationError(message: "Fixture connect was not attested: \(wire)")
        }
        let bundle = try OperationReceiptSessionFixture.bundle(
            authority: authority,
            sessionAttestation: connectSession.attestation,
            receipt: envelope.receipt,
            request: connect,
            response: envelope.response)
        clock.hold(at: envelope.receipt.payload.completedAtUnixMilliseconds)
        let session = try await OperationReceiptSessionFixture.make(
            authority: authority,
            clientInstanceID: UUID(),
            peer: peer)
        return BrowserLockHost(
            root: root,
            store: store,
            services: services,
            provider: provider,
            server: server,
            authority: authority,
            session: session,
            handoffRequest: .browserSessionBootstrap(.init(receiptBundle: bundle, claimID: UUID())))
    }

    func send(_ request: PeekabooBridgeRequest) async throws -> PeekabooBridgeResponse {
        let payload = self.session.request(authority: self.authority, sequence: self.sequence, request: request)
        self.sequence += 1
        let data = try await PeekabooBridgeRequestContext.$operationReceiptAuthority.withValue(self.authority) {
            try await self.server.handleAttestedOperation(payload, peer: self.session.peer)
        }
        let wire = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeResponse.self, from: data)
        guard case let .attestedOperation(envelope) = wire else {
            throw PeekabooError.operationError(message: "Fixture request was not attested: \(wire)")
        }
        return envelope.response
    }

    func bootstrapHandoff() async throws -> PeekabooBridgeResponse {
        try await self.send(self.handoffRequest)
    }

    /// Takes the coordination file lock as another process would. Closing the descriptor releases it.
    func holdCoordinationLock() throws -> Int32 {
        let path = self.root.appendingPathComponent("state/desktop-mutation-watermark.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    func grant(_ session: DesktopLockSession) async throws -> DesktopLockGrant {
        let result = try await self.store.acquireDesktopLock(session: session, ttlSeconds: 60)
        guard case let .granted(grant) = result else {
            throw PeekabooError.operationError(message: "Fixture lease was not granted: \(result)")
        }
        return grant
    }

    func remove() {
        self.provider.releaseTransfer()
        try? FileManager.default.removeItem(at: self.root)
    }
}

@MainActor
private final class TransferStub: PeekabooBridgeBrowserSessionBootstrapProviding {
    let supportsBrowserSessionBootstrap = true
    private let blocksTransfer: Bool
    private var transfer: CheckedContinuation<Void, Never>?
    private(set) var bootstrapCount = 0
    private(set) var discardCount = 0
    private(set) var invalidatedSessionIDs: [UUID] = []

    init(blocksTransfer: Bool) {
        self.blocksTransfer = blocksTransfer
    }

    /// Ignores cancellation, as a provider that is already replacing a connection may.
    func bootstrapBrowserSession(_: PeekabooBridgeBrowserSessionBootstrapContext) async throws {
        self.bootstrapCount += 1
        guard self.blocksTransfer else { return }
        await withCheckedContinuation { self.transfer = $0 }
    }

    func releaseTransfer() {
        self.transfer?.resume()
        self.transfer = nil
    }

    func authorizeBrowserConnectionHandoff(_: PeekabooBridgeBrowserConnectionReceipt) async throws -> UUID {
        UUID()
    }

    func discardBrowserConnectionHandoffAuthorization(_: UUID) async {
        self.discardCount += 1
    }

    func invalidateBrowserSession(_ sessionID: UUID) async -> Bool {
        self.invalidatedSessionIDs.append(sessionID)
        return true
    }

    func browserSessionStatus(sessionID _: UUID, channel _: String?) async throws -> PeekabooBridgeBrowserStatus {
        throw PeekabooError.operationError(message: "Unused fixture status")
    }

    func browserSessionConnect(
        sessionID _: UUID,
        channel _: String?,
        browserURL _: String?) async throws -> DesktopActionResult<PeekabooBridgeBrowserStatus>
    {
        throw PeekabooError.operationError(message: "Unused fixture connect")
    }

    func browserSessionExecute(
        sessionID _: UUID,
        request _: PeekabooBridgeBrowserExecuteRequest,
        expectedConnectionReceipt _: PeekabooBridgeBrowserConnectionReceipt) async throws
        -> PeekabooBridgeBrowserExecutionResult
    {
        throw PeekabooError.operationError(message: "Unused fixture execution")
    }

    func disconnectBrowserSession(_: UUID) async throws {
        throw PeekabooError.operationError(message: "Unused fixture disconnect")
    }
}

private final class ConnectionSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var connected = true

    var isConnected: Bool {
        self.lock.withLock { self.connected }
    }

    func disconnect() {
        self.lock.withLock { self.connected = false }
    }
}

@MainActor
private final class RequestBox {
    var task: Task<PeekabooBridgeResponse, any Error>?
}

private final class HeldClock: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Int64?

    var now: Int64 {
        self.lock.withLock { self.held } ?? Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
    }

    func hold(at milliseconds: Int64) {
        self.lock.withLock { self.held = milliseconds }
    }
}
