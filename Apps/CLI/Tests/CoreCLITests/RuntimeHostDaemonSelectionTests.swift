import Darwin
import Foundation
import PeekabooBridge
import PeekabooBridgeTestSupport
import PeekabooCore
import Testing
@testable import PeekabooCLI

@MainActor
@Suite(.tags(.safe))
struct RuntimeHostDaemonSelectionTests {
    @Test
    func `reusable daemon selection sends one handshake and one status request`() async throws {
        let handshake = BridgeTestFixtures.handshake(
            negotiatedVersion: .init(major: 1, minor: 28),
            supportedOperations: [.daemonStatus]
        )
        let peer = try ScriptedBridgePeer(responses: [
            .handshake(handshake),
            .daemonStatus(.init(running: true, pid: 4242, mode: .auto)),
        ])
        defer { Task { await peer.stop() } }

        let resolved = try await self.resolve(self.candidate(peer.socketPath), cache: .init())
        #expect(resolved?.selectedRemoteHostProcessIdentifier == 4242)
        let requests = try await peer.requests.map {
            try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeRequest.self, from: $0)
        }
        #expect(await peer.acceptedConnectionCount == 2)
        guard requests.count == 2, case .handshake = requests[0], case .daemonStatus = requests[1] else {
            Issue.record("Expected only a handshake followed by daemon status")
            return
        }
    }

    @Test(arguments: [false, true])
    func `daemon status must agree with the attested host PID`(contradictory: Bool) async throws {
        try await CLIBridgeHostFixture.withHosts { hosts in
            let candidate = self.candidate(hosts.desktop.root.appendingPathComponent("daemon.sock").path)
            let control = Control(pid: contradictory ? getpid() + 1 : getpid())
            _ = try await self.startHost(hosts, candidate: candidate, control: control)
            let cache = self.authenticatedCache()
            let resolved = try await self.resolve(candidate, cache: cache)
            #expect(control.statusReads == 1)
            if contradictory {
                #expect(resolved == nil)
            } else {
                #expect(resolved?.selectedRemoteHostProcessIdentifier == getpid())
                #expect(resolved?.selectedRemoteHostIdentity?.processIdentifier == getpid())
            }
            let entry = try #require(cache.entry(for: candidate, identity: cache.identity))
            #expect(await entry.client.lastOperationReceipt() != nil)
        }
    }

    @Test
    func `replacement listener cannot supply status for a cached handshake even with the same PID`() async throws {
        try await CLIBridgeHostFixture.withHosts { hosts in
            let candidate = self.candidate(hosts.desktop.root.appendingPathComponent("daemon.sock").path)
            let original = try await self.startHost(hosts, candidate: candidate, control: Control(pid: getpid()))
            let cache = self.authenticatedCache()
            let entry = try await cache.handshake(candidate, identity: cache.identity)
            #expect(entry.response.operationAttestation != nil)
            await original.stop()
            await original.waitUntilFullyStopped()

            let replacement = Control(pid: getpid())
            _ = try await self.startHost(hosts, candidate: candidate, control: replacement)
            #expect(try await self.resolve(candidate, cache: cache) == nil)
            #expect(replacement.statusReads == 0)
            let fresh = try await self.resolve(candidate, cache: self.authenticatedCache())
            #expect(fresh?.selectedRemoteHostProcessIdentifier == getpid())
            #expect(replacement.statusReads == 1)
        }
    }

    @Test
    func `auto start rediscovers the listener after a prior successful handshake`() async throws {
        func handshake(_ build: String) -> PeekabooBridgeResponse {
            .handshake(BridgeTestFixtures.handshake(
                negotiatedVersion: .init(major: 1, minor: 28), build: build, supportedOperations: [.daemonStatus]
            ))
        }
        let peer = try ScriptedBridgePeer(responses: [
            handshake("previous"), .daemonStatus(.init(running: true, pid: 42, mode: .mcp)),
            handshake("launched"), .daemonStatus(.init(running: true, pid: 43, mode: .auto)),
        ])
        defer { Task { await peer.stop() } }
        var probes: [String] = []
        var launches: [String] = []
        let dependencies = RuntimeHostResolver.Dependencies(
            makeLocalServices: { _ in OwnerPolicyFixtureServices(ownerAware: true) },
            claimScreenCaptureKitOwner: { fatalError("No capture ownership claims") },
            inspectScreenCaptureKitOwner: { nil },
            remoteCandidatePlan: { _, _ in
                .init(
                    explicitSocket: nil, daemonSocketPath: peer.socketPath, runtimeBuildIdentity: "fixture",
                    buildScopedDaemonSocketPath: nil, historicalBuildScopedDaemonSocketPaths: [],
                    candidates: [self.candidate(peer.socketPath)]
                )
            },
            makeRemoteServices: ScreenCaptureKitOwnerRuntimeTests.makeInertRemoteServices,
            startOnDemandDaemon: { path, _ in
                launches.append(path)
                return path
            },
            fetchDaemonStatus: { path in
                probes.append(path)
                return nil
            },
            currentProcessIsReleaseSigned: { true }
        )
        let resolution = try await RuntimeHostResolver.resolveServices(
            options: .init(), environment: [:], configurationInput: nil, dependencies: dependencies
        )
        #expect(probes == [peer.socketPath])
        #expect(launches == [peer.socketPath])
        #expect(resolution.selectedRemoteHostProcessIdentifier == 43)
        #expect(resolution.hostDescription.contains("launched"))
    }

    private func candidate(_ path: String) -> RuntimeHostResolver.ImplicitRemoteCandidate {
        .init(
            socketPath: path,
            requireReusableDaemon: true,
            requiredHostKind: .onDemand,
            requiresValidatedHistoricalDaemon: false
        )
    }

    private func authenticatedCache() -> RuntimeHostResolver.RemoteHandshakeCache {
        .init(
            identity: .init(bundleIdentifier: nil, teamIdentifier: nil, processIdentifier: getpid()),
            clientFactory: { BridgeTestFixtures.authenticatedClient(socketPath: $0) }
        )
    }

    private func resolve(
        _ candidate: RuntimeHostResolver.ImplicitRemoteCandidate,
        cache: RuntimeHostResolver.RemoteHandshakeCache
    ) async throws -> RuntimeHostResolver.Resolution? {
        var rejections: [String] = []
        return try await RuntimeHostResolver.resolveRemoteServices(
            candidates: [candidate],
            identity: cache.identity,
            options: CommandRuntimeOptions(),
            snapshotInvalidationRemoteSocketPaths: [],
            permissionRejections: &rejections,
            makeRemoteServices: ScreenCaptureKitOwnerRuntimeTests.makeInertRemoteServices,
            handshakeCache: cache
        )
    }

    private func startHost(
        _ hosts: CLIBridgeHostFixture,
        candidate: RuntimeHostResolver.ImplicitRemoteCandidate,
        control: Control
    ) async throws -> PeekabooBridgeHost {
        let server = PeekabooBridgeServer(
            services: OwnerPolicyFixtureServices(ownerAware: true),
            hostKind: .onDemand,
            allowlistedTeams: [],
            allowlistedBundles: [],
            allowedOperations: [.daemonStatus],
            daemonControl: control,
            desktopOperationLaneCoordinator: hosts.desktop.laneCoordinator,
            screenCaptureKitProcessCapabilityRegistrar: {},
            screenCaptureKitOwnershipPreparer: {},
            screenCaptureKitOwnerClaimProvider: CLISnapshotBridgeServices.unexpectedScreenCaptureKitClaim,
            permissionStatusEvaluator: { _ in CLISnapshotBridgeServices.grantedPermissions() }
        )
        let host = PeekabooBridgeHost(socketPath: candidate.socketPath, server: server, allowedTeamIDs: [])
        try await hosts.start(host)
        return host
    }

    private final class Control: PeekabooDaemonControlProviding {
        let pid: pid_t
        var statusReads = 0

        init(pid: pid_t) {
            self.pid = pid
        }

        func daemonStatus() async -> PeekabooDaemonStatus {
            self.statusReads += 1
            return .init(running: true, pid: self.pid, mode: .manual)
        }

        func requestStop() async -> Bool {
            fatalError("No daemon stops")
        }
    }
}
