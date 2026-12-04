import CoreGraphics
import Darwin
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit
@testable import PeekabooBridge
@testable import PeekabooCore

/// Bridge lease admission over a real authenticated UNIX socket. The test process is the Bridge peer, so a lease
/// owned by `DesktopLockSession.currentProcess()` is owned by that peer only if the host derives the same identity
/// from the kernel. Every store and lane lives in a temporary root.
@Suite(.serialized)
struct PeekabooBridgeDesktopLockTests {
    private static let foreign = DesktopLockSession(processIdentifier: 4001, processStartIdentity: 11)

    @Test
    @MainActor
    func `only a host coordinating the shared user root advertises lease admission`() {
        let root = BridgeLockRoot()
        defer { root.remove() }
        func advertises(_ store: DesktopMutationWatermarkStore?) -> Bool {
            PeekabooBridgeServer(
                services: StubServices(),
                allowlistedTeams: [],
                allowlistedBundles: [],
                hostCapabilities: [PeekabooBridgeHostCapability.desktopLockAdmission],
                desktopMutationWatermarkStore: store)
                .hostCapabilities.contains(PeekabooBridgeHostCapability.desktopLockAdmission)
        }

        // Construction touches no coordination state, including for the default store.
        #expect(advertises(DesktopMutationWatermarkStore()))
        #expect(!advertises(root.store()))
        #expect(!advertises(nil))
    }

    @Test
    func `the authenticated socket peer owns its lease and its mutation dispatches once`() async throws {
        try await BridgeLockHost.run { host in
            let session = try #require(DesktopLockSession.currentProcess())
            _ = try await host.root.grant(session)

            try await host.client.click(
                target: .coordinates(CGPoint(x: 10, y: 10)),
                clickType: .single,
                snapshotId: nil)

            #expect(await host.clicked)
            #expect(host.root.pendingCount == 0)
        }
    }

    @Test
    func `a foreign lease refuses the peer before dispatch while observation continues`() async throws {
        try await BridgeLockHost.run { host in
            _ = try await host.root.grant(Self.foreign)

            do {
                try await host.client.click(
                    target: .coordinates(CGPoint(x: 10, y: 10)),
                    clickType: .single,
                    snapshotId: nil)
                Issue.record("Expected a lease refusal")
            } catch let failure as DesktopActionFailure {
                #expect(failure.outcome.state == .refused)
                #expect(failure.outcome.dispatchState == .none)
                #expect(failure.outcome.retrySafety == .safe)
                #expect(failure.outcome.refusalReason == .targetUnavailable)
                #expect(DesktopLockError.refusalState(causeDescription: failure.causeDescription) == "held_by_other")
            }
            #expect(await !host.clicked)
            #expect(host.root.pendingCount == 0)
            _ = try await host.client.permissionsStatus()
        }
    }

    @Test
    func `a foreign lease refuses an explicit disconnect of the shared browser connection`() async throws {
        try await BridgeLockHost.run { host in
            _ = try await host.root.grant(Self.foreign)

            do {
                try await host.client.browserDisconnect()
                Issue.record("Expected a lease refusal")
            } catch let failure as DesktopActionFailure {
                #expect(failure.outcome.dispatchState == .none)
                #expect(failure.outcome.retrySafety == .safe)
                #expect(DesktopLockError.refusalState(causeDescription: failure.causeDescription) == "held_by_other")
            }
            #expect(await host.services.browserDisconnectCallCount == 0)
            #expect(host.root.pendingCount == 0)
        }
    }

    @Test(arguments: [true, false])
    func `the shared browser connection still disconnects without a foreign lease`(ownLease: Bool) async throws {
        try await BridgeLockHost.run { host in
            if ownLease {
                let session = try #require(DesktopLockSession.currentProcess())
                _ = try await host.root.grant(session)
            }

            try await host.client.browserDisconnect()

            #expect(await host.services.browserDisconnectCallCount == 1)
            #expect(host.root.pendingCount == 0)
            // Ending a browser session is not a desktop change, so it publishes no snapshot boundary.
            #expect(host.root.store().effectiveWatermark() == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func `a request queued behind a lane cannot use a lease granted after it arrived`(ownLease: Bool)
        async throws
    {
        try await BridgeLockHost.run { host in
            let own = try #require(DesktopLockSession.currentProcess())
            let laneHeld = AsyncStream<Void>.makeStream()
            let releaseLane = AsyncStream<Void>.makeStream()
            let blocker = Task {
                try await host.lanes.run(scope: .global, access: .write) {
                    laneHeld.continuation.yield()
                    for await _ in releaseLane.stream {
                        break
                    }
                }
            }
            for await _ in laneHeld.stream {
                break
            }
            let queued = Task {
                try await host.client.click(
                    target: .coordinates(CGPoint(x: 10, y: 10)),
                    clickType: .single,
                    snapshotId: nil)
            }
            for await _ in host.contention {
                break
            }

            _ = try await host.root.grant(ownLease ? own : Self.foreign)
            releaseLane.continuation.yield()
            try await blocker.value

            do {
                try await queued.value
                Issue.record("Expected a lease refusal")
            } catch let failure as DesktopActionFailure {
                #expect(failure.outcome.dispatchState == .none)
                #expect(DesktopLockError.refusalState(causeDescription: failure.causeDescription) ==
                    (ownLease ? "lease_changed" : "held_by_other"))
            }
            #expect(await !host.clicked)
            #expect(host.root.pendingCount == 0)
        }
    }

    @Test(arguments: ["missing", "claimed", "stale generation"])
    @MainActor
    func `a peer without a live kernel identity never owns a lease`(peerKind: String) async throws {
        let root = BridgeLockRoot()
        defer { root.remove() }
        let services = StubServices()
        let server = root.server(services: services, lanes: root.lanes())
        let current = try #require(DesktopLockSession.currentProcess())
        _ = try await root.grant(current)
        let peer: PeekabooBridgePeer? = switch peerKind {
        case "missing":
            nil
        case "claimed":
            // Values supplied through the public initializer carry no audit token.
            PeekabooBridgePeer(
                processIdentifier: current.processIdentifier,
                processStartIdentity: current.processStartIdentity,
                userIdentifier: geteuid(),
                bundleIdentifier: nil,
                teamIdentifier: nil)
        default:
            PeekabooBridgePeer(
                liveIdentity: .init(
                    auditToken: Data(),
                    processIdentifier: current.processIdentifier,
                    processIdentifierVersion: 0,
                    effectiveUserIdentifier: geteuid(),
                    processStartIdentity: current.processStartIdentity + 1,
                    codeSignatureHash: nil),
                bundleIdentifier: nil,
                teamIdentifier: nil)
        }

        do {
            _ = try await server.route(
                .click(.init(target: .coordinates(CGPoint(x: 1, y: 1)), clickType: .single, snapshotId: nil)),
                peer: peer)
            Issue.record("Expected a lease refusal")
        } catch let envelope as PeekabooBridgeErrorEnvelope {
            #expect(envelope.actionOutcome?.outcome.dispatchState == DesktopActionOutcome.DispatchState.none)
            #expect(DesktopLockError.refusalState(causeDescription: envelope.actionFailureCauseDescription) ==
                "held_by_other")
        } catch let failure as DesktopActionFailure {
            #expect(failure.outcome.dispatchState == .none)
            #expect(DesktopLockError.refusalState(causeDescription: failure.causeDescription) == "held_by_other")
        }
        #expect(services.automationStub.lastClick == nil)
        #expect(root.pendingCount == 0)
    }
}

private struct BridgeLockRoot: Sendable {
    let url = URL(fileURLWithPath: "/tmp/pbdl-\(UUID().uuidString.prefix(13))", isDirectory: true)

    func store() -> DesktopMutationWatermarkStore {
        DesktopMutationWatermarkStore(directoryURL: self.url.appendingPathComponent("state", isDirectory: true))
    }

    func lanes(
        contention: AsyncStream<Void>.Continuation? = nil) -> DesktopOperationLaneCoordinator
    {
        DesktopOperationLaneCoordinator(
            coordinationRootURL: self.url.appendingPathComponent("lanes", isDirectory: true),
            retrySleep: {
                contention?.yield()
                try await Task.sleep(for: .milliseconds(10))
            })
    }

    @MainActor
    func server(services: StubServices, lanes: DesktopOperationLaneCoordinator) -> PeekabooBridgeServer {
        PeekabooBridgeServer(
            services: services,
            allowlistedTeams: [],
            allowlistedBundles: [],
            desktopMutationWatermarkStore: self.store(),
            desktopOperationLaneCoordinator: lanes,
            postEventAccessEvaluator: { true },
            permissionStatusEvaluator: { _ in
                PermissionsStatus(screenRecording: true, accessibility: true, postEvent: true)
            })
    }

    func grant(_ session: DesktopLockSession) async throws -> DesktopLockGrant {
        let result = try await self.store().acquireDesktopLock(session: session, ttlSeconds: 60)
        guard case let .granted(grant) = result else {
            throw PeekabooError.operationError(message: "Fixture lease was not granted: \(result)")
        }
        return grant
    }

    var pendingCount: Int {
        let pending = self.url.appendingPathComponent("state/desktop-mutation-pending", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: pending.path).count) ?? 0
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.url)
    }
}

private struct BridgeLockHost: Sendable {
    let root: BridgeLockRoot
    let services: StubServices
    let lanes: DesktopOperationLaneCoordinator
    /// Yields whenever a caller has to wait for a lane.
    let contention: AsyncStream<Void>
    let client: PeekabooBridgeClient

    var clicked: Bool {
        get async { await self.services.automationStub.lastClick != nil }
    }

    static func run(_ body: (BridgeLockHost) async throws -> Void) async throws {
        let root = BridgeLockRoot()
        defer { root.remove() }
        let contention = AsyncStream<Void>.makeStream()
        let lanes = root.lanes(contention: contention.continuation)
        let socketPath = root.url.appendingPathComponent("bridge.sock").path
        let (services, server) = await MainActor.run {
            let services = StubServices()
            // A signed receipt accepts only the delivery this request's contract names.
            services.automationStub.actionOutcome = .dispatchedUnverified(
                delivery: .init(mechanism: .globalEvents, mode: .foreground),
                evidence: .deliveryAccepted)
            return (services, root.server(services: services, lanes: lanes))
        }
        let host = PeekabooBridgeHost(
            socketPath: socketPath,
            server: server,
            allowedTeamIDs: [],
            requestTimeoutSec: 5)
        try await host.startChecked()
        do {
            let client = TrustedBridgeClientFixture.make(socketPath: socketPath, requestTimeoutSec: 5)
            _ = try await client.handshake(client: Self.identity)
            try await body(BridgeLockHost(
                root: root,
                services: services,
                lanes: lanes,
                contention: contention.stream,
                client: client))
        } catch {
            await host.stop()
            throw error
        }
        await host.stop()
    }

    private static var identity: PeekabooBridgeClientIdentity {
        PeekabooBridgeClientIdentity(
            bundleIdentifier: "dev.peekaboo.desktop-lock-tests",
            teamIdentifier: nil,
            processIdentifier: getpid(),
            hostname: nil)
    }
}
