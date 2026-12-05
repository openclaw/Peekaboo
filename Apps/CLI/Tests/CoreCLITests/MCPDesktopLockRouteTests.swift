import Foundation
import MCP
import PeekabooAgentRuntimeTestSupport
import PeekabooAutomationKitTestSupport
import PeekabooBridge
import PeekabooFoundation
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooCLI
@testable import PeekabooCore

/// How `peekaboo mcp serve` selects lease authority for its execution route, and how the production mutation
/// coordinator presents the admission captured before a call queued. Every store lives in a temporary root.
@Suite(.tags(.safe), .serialized, AuthorityTestIsolation())
@MainActor
struct MCPDesktopLockRouteTests {
    private static let session = DesktopLockSession(processIdentifier: 6001, processStartIdentity: 61)
    private static let foreign = DesktopLockSession(processIdentifier: 6002, processStartIdentity: 62)

    @Test
    func `the lock is offered on the local route and only on a bridge route whose host admits leases`() {
        let root = Root()
        defer { root.remove() }
        let tracker = root.tracker()
        func authority(_ services: any PeekabooServiceProviding) -> MCPDesktopLockAuthority? {
            MCPCommand.Serve.desktopLockAuthority(services: services, mutationTracker: tracker)
        }
        let client = PeekabooBridgeClient(socketPath: root.url.appendingPathComponent("absent.sock").path)

        #expect(authority(PeekabooServices(initializeAgentService: false))?.session == Self.session)
        #expect(authority(RemotePeekabooServices(client: client)) == nil)
        #expect(authority(RemotePeekabooServices(client: client, supportsDesktopLockAdmission: true))?.session ==
            Self.session)
        #expect(MCPCommand.Serve.desktopLockAuthority(
            services: PeekabooServices(initializeAgentService: false),
            mutationTracker: root.tracker(session: nil)
        ) == nil)
    }

    @Test(arguments: [true, false])
    func `host lease admission is read from the handshake capability`(advertised: Bool) {
        let handshake = PeekabooBridgeHandshakeResponse(
            negotiatedVersion: PeekabooBridgeConstants.protocolVersion,
            hostKind: .gui,
            build: nil,
            supportedOperations: [],
            hostCapabilities: advertised ? [PeekabooBridgeHostCapability.desktopLockAdmission] : []
        )

        #expect(BridgeCapabilityPolicy.supportsDesktopLockAdmission(for: handshake) == advertised)
    }

    @Test
    func `the serve context carries lease authority and nested Agent contexts do not`() throws {
        let root = Root()
        defer { root.remove() }
        let services = AuthorityTestSupport.services()
        let agent = try AuthorityTestSupport.agent(services: services)
        services.agent = agent
        let runtime = root.runtime(services: services, tracker: root.tracker())

        let context = MCPCommand.Serve.makeToolContext(
            services: services,
            snapshotMutationCoordinator: runtime.toolSnapshotMutationCoordinator,
            desktopLock: MCPCommand.Serve.desktopLockAuthority(
                services: services,
                mutationTracker: runtime.interactionMutationTracker
            )
        )

        #expect(context.desktopLock?.session == Self.session)
        #expect(agent.makeToolContext().desktopLock == nil)
    }

    @Test(arguments: [true, false])
    func `the barrier presents the admission captured before queueing`(ownerCapturedItsLease: Bool) async throws {
        let root = Root()
        defer { root.remove() }
        let tracker = root.tracker()
        let coordinator = root.runtime(tracker: tracker).toolSnapshotMutationCoordinator
        if ownerCapturedItsLease {
            try await root.grant(Self.session)
        }
        var scope = MCPToolSnapshotMutationScope(toolName: "click", effect: .mutation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()
        #expect(scope.desktopLockAdmission?.session == Self.session)

        if ownerCapturedItsLease {
            try await coordinator.prepareMutation(scope)
            #expect(tracker.hasPendingDurableMutation)
            #expect(await coordinator.cancelMutation(scope))
        } else {
            // The same session acquiring after the call was observed does not lend the call its new lease.
            try await root.grant(Self.session)
            await #expect(throws: DesktopLockError.leaseChanged) {
                try await coordinator.prepareMutation(scope)
            }
        }
        #expect(!tracker.hasPendingDurableMutation)
    }

    @Test(arguments: [false, true])
    func `a concurrent lane barrier presents the captured admission too`(ownLease: Bool) async throws {
        let root = Root()
        defer { root.remove() }
        let tracker = root.tracker()
        let coordinator = root.runtime(tracker: tracker).toolSnapshotMutationCoordinator
        var scope = MCPToolSnapshotMutationScope(toolName: "browser", effect: .mutation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()
        try await root.grant(ownLease ? Self.session : Self.foreign)

        await #expect(throws: DesktopLockError.self) {
            try await coordinator.prepareConcurrentMutation(scope)
        }
        #expect(!tracker.hasPendingDurableMutation)
    }

    @Test
    func `a browser connection reservation holds back grants without recording a change`() async throws {
        let root = Root()
        defer { root.remove() }
        let tracker = root.tracker()
        let coordinator = root.runtime(tracker: tracker).toolSnapshotMutationCoordinator

        let release = try await coordinator.reserveDesktopLock()

        #expect(!tracker.hasPendingDurableMutation)
        #expect(tracker.mutationStartedAt == nil)
        #expect(try await root.store().acquireDesktopLock(session: Self.foreign, ttlSeconds: 60) == .busy(.draining))
        release()
        try await root.grant(Self.foreign)
        await #expect(throws: DesktopLockError.self) { _ = try await coordinator.reserveDesktopLock() }
    }

    @Test
    func `a remote fresh observation holds its admission while the host owns the barrier`() async throws {
        let root = Root()
        defer { root.remove() }
        let tracker = root.tracker()
        let coordinator = root.runtime(tracker: tracker, remoteSocketPath: "/tmp/selected.sock")
            .toolSnapshotMutationCoordinator
        var scope = MCPToolSnapshotMutationScope(toolName: "see", effect: .mutationProducingFreshObservation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()

        try await coordinator.prepareMutation(scope)

        #expect(!tracker.hasPendingDurableMutation)
        #expect(try await root.store().acquireDesktopLock(session: Self.session, ttlSeconds: 60) == .busy(.draining))
        #expect(await coordinator.cancelMutation(scope))
        try await root.grant(Self.session)
    }

    @Test
    func `a fresh observation through a host without lease admission holds back every grant`() async throws {
        let root = Root()
        defer { root.remove() }
        let coordinator = root.runtime(tracker: root.tracker(), remoteSocketPath: "/tmp/selected.sock")
            .toolSnapshotMutationCoordinator
        var scope = MCPToolSnapshotMutationScope(toolName: "see", effect: .mutationProducingFreshObservation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()

        try await coordinator.prepareMutation(scope)

        #expect(try await root.store().acquireDesktopLock(session: Self.foreign, ttlSeconds: 60) == .busy(.draining))
        // That host takes the barrier without checking leases. It must still see no other mutation, or it would
        // forbid preserving the observation it produces.
        let hostMutation = try await root.store().beginMutationCancellable()
        #expect(try root.store().completeMutation(hostMutation).allowsObservationPreservation)

        #expect(await coordinator.cancelMutation(scope))
        try await root.grant(Self.foreign)
    }

    @Test
    func `a fresh observation through a host that admits leases leaves other sessions to that host`() async throws {
        let root = Root()
        defer { root.remove() }
        let client = PeekabooBridgeClient(socketPath: root.url.appendingPathComponent("absent.sock").path)
        let coordinator = root.runtime(
            services: RemotePeekabooServices(client: client, supportsDesktopLockAdmission: true),
            tracker: root.tracker(),
            remoteSocketPath: "/tmp/selected.sock"
        ).toolSnapshotMutationCoordinator
        var scope = MCPToolSnapshotMutationScope(toolName: "see", effect: .mutationProducingFreshObservation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()

        try await coordinator.prepareMutation(scope)

        try await root.grant(Self.foreign)
        #expect(await coordinator.cancelMutation(scope))
    }

    @Test
    func `a read only observation through any remote host reserves nothing`() async throws {
        let root = Root()
        defer { root.remove() }
        let coordinator = root.runtime(tracker: root.tracker(), remoteSocketPath: "/tmp/selected.sock")
            .toolSnapshotMutationCoordinator
        let scope = MCPToolSnapshotMutationScope(toolName: "see", effect: .freshObservation)

        try await coordinator.prepareMutation(scope)

        try await root.grant(Self.foreign)
    }

    @Test
    func `a remote fresh observation is refused before dispatch past a foreign lease`() async throws {
        let root = Root()
        defer { root.remove() }
        let coordinator = root.runtime(tracker: root.tracker(), remoteSocketPath: "/tmp/selected.sock")
            .toolSnapshotMutationCoordinator
        var scope = MCPToolSnapshotMutationScope(toolName: "see", effect: .mutationProducingFreshObservation)
        scope.desktopLockAdmission = try await coordinator.captureDesktopLockAdmission()
        try await root.grant(Self.foreign)

        await #expect(throws: DesktopLockError.self) {
            try await coordinator.prepareMutation(scope)
        }
    }

    /// A launch that can only verify a running application is read-only to a host that guarantees that check.
    @Test(arguments: [false, true], [MCPToolExecutionPolicy.backgroundOnly, .foregroundAllowed])
    func `a verified running application check stays available under another session's lock`(
        bridge: Bool,
        policy: MCPToolExecutionPolicy
    ) async throws {
        let root = Root()
        defer { root.remove() }
        let applications = VerifiedLaunchApplicationService()
        let call = Self.launchCall(applications, root: root, policy: policy, bridge: bridge)
        let published = try await call.services.snapshots.createSnapshot()
        try await root.grant(Self.foreign)

        let response = try await call.run([:])

        #expect(!response.isError, Comment(rawValue: "\(response.content)"))
        #expect(response.meta?.objectValue?["mutation_dispatched"] == .bool(false))
        #expect(applications.verifications.map(\.activates) == [false])
        #expect(!call.tracker.hasPendingDurableMutation)
        #expect(call.tracker.mutationStartedAt == nil)
        #expect(await call.services.snapshots.getMostRecentSnapshot() == published)
    }

    @Test(arguments: LaunchThatCanAct.allCases)
    func `a launch that can act is still refused under another session's lock`(
        launch: LaunchThatCanAct
    ) async throws {
        let root = Root()
        defer { root.remove() }
        let applications = VerifiedLaunchApplicationService(
            guaranteesNoOp: launch != .runtimeWithoutTheGuarantee
        )
        let call = Self.launchCall(applications, root: root, policy: .foregroundAllowed, bridge: false)
        try await root.grant(Self.foreign)

        let response = try await call.run(launch == .foreground ? ["foreground": true] : [:])

        #expect(response.isError)
        #expect(response.meta?.objectValue?["error_code"] == .string("DESKTOP_LOCK_REFUSAL"))
        #expect(applications.verifications.isEmpty)
    }

    @Test
    func `a running application check that reports a dispatch still invalidates snapshots`() async throws {
        let root = Root()
        defer { root.remove() }
        let applications = VerifiedLaunchApplicationService(outcome: .dispatchedUnverified(
            delivery: .init(mechanism: .nativeFramework, mode: .background),
            evidence: .deliveryAccepted,
            unitCount: .one
        ))
        let call = Self.launchCall(applications, root: root, policy: .backgroundOnly, bridge: false)
        _ = try await call.services.snapshots.createSnapshot()

        let response = try await call.run([:])

        #expect(response.isError)
        #expect(await call.services.snapshots.getMostRecentSnapshot() == nil)
    }

    enum LaunchThatCanAct: String, CaseIterable, Sendable {
        case foreground, runtimeWithoutTheGuarantee
    }

    private struct LaunchCall {
        let services: ServicesWithApplicationStub
        let tracker: InteractionMutationTracker
        let run: @MainActor ([String: Any]) async throws -> ToolResponse
    }

    /// The `app` tool on the context `peekaboo mcp serve` builds, with the production mutation coordinator.
    private static func launchCall(
        _ applications: VerifiedLaunchApplicationService,
        root: Root,
        policy: MCPToolExecutionPolicy,
        bridge: Bool
    ) -> LaunchCall {
        let services = ServicesWithApplicationStub(applications: applications)
        let tracker = root.tracker()
        let runtime = root.runtime(
            services: services,
            tracker: tracker,
            remoteSocketPath: bridge ? root.url.appendingPathComponent("absent.sock").path : nil
        )
        let context = MCPCommand.Serve.makeToolContext(
            services: services,
            snapshotMutationCoordinator: runtime.toolSnapshotMutationCoordinator,
            executionAuthority: .init(basePolicy: policy)
        )
        return LaunchCall(services: services, tracker: tracker) { extra in
            var arguments: [String: Any] = ["action": "launch", "name": "TextEdit"]
            arguments.merge(extra) { _, new in new }
            return try await context.execute(
                tool: AppTool(context: context),
                arguments: ToolArguments(raw: arguments)
            )
        }
    }

    private struct Root {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-lock-route-\(UUID().uuidString)", isDirectory: true)

        func store() -> DesktopMutationWatermarkStore {
            DesktopMutationWatermarkStore(directoryURL: self.url)
        }

        @MainActor
        func tracker(
            session: DesktopLockSession? = MCPDesktopLockRouteTests.session
        ) -> InteractionMutationTracker {
            InteractionMutationTracker(desktopMutationWatermarkStore: self.store(), desktopLockSession: session)
        }

        @MainActor
        func runtime(
            services: (any PeekabooServiceProviding)? = nil,
            tracker: InteractionMutationTracker,
            remoteSocketPath: String? = nil
        ) -> CommandRuntime {
            CommandRuntime(
                configuration: .init(
                    verbose: false,
                    jsonOutput: false,
                    logLevel: nil,
                    captureEnginePreference: nil,
                    inputStrategy: nil
                ),
                services: services ?? PeekabooServices(
                    snapshotManager: InMemorySnapshotManager(),
                    initializeAgentService: false
                ),
                selectedRemoteSocketPath: remoteSocketPath,
                interactionMutationTracker: tracker
            )
        }

        func grant(_ session: DesktopLockSession) async throws {
            let result = try await self.store().acquireDesktopLock(session: session, ttlSeconds: 60)
            guard case .granted = result else {
                throw PeekabooError.operationError(message: "Fixture lease was not granted: \(result)")
            }
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.url)
        }
    }
}

/// One running application. Every launch request is recorded and answered with `outcome`.
@MainActor
private final class VerifiedLaunchApplicationService: ScriptedApplicationInventoryService,
ApplicationServiceActionResultProviding {
    private static let textEdit = ServiceApplicationInfo(
        processIdentifier: 89,
        processStartIdentity: 89,
        bundleIdentifier: "com.apple.TextEdit",
        name: "TextEdit"
    )

    private let guaranteesNoOp: Bool
    private let outcome: DesktopActionOutcome
    private(set) var verifications: [ApplicationLaunchRequest] = []

    init(guaranteesNoOp: Bool = true, outcome: DesktopActionOutcome = .confirmedNoChange()) {
        self.guaranteesNoOp = guaranteesNoOp
        self.outcome = outcome
        super.init(applications: [Self.textEdit], supportsApplicationLaunchOptions: true)
    }

    override var supportsSafeBackgroundApplicationLaunchNoOp: Bool {
        self.guaranteesNoOp
    }

    func launchApplicationActionResult(
        request: ApplicationLaunchRequest
    ) async throws -> DesktopActionResult<ServiceApplicationInfo> {
        self.verifications.append(request)
        return DesktopActionResult(payload: Self.textEdit, outcome: self.outcome)
    }

    func relaunchApplicationActionResult(
        request _: ApplicationRelaunchRequest
    ) async throws -> DesktopActionResult<ServiceApplicationInfo> {
        throw PeekabooError.notImplemented("Fixture relaunch")
    }

    func activateApplicationActionResult(
        request _: ApplicationActivationRequest
    ) async throws -> DesktopActionResult<Void> {
        throw PeekabooError.notImplemented("Fixture activate")
    }

    func quitApplicationActionResult(request _: ApplicationQuitRequest) async throws -> DesktopActionResult<Bool> {
        throw PeekabooError.notImplemented("Fixture quit")
    }

    func hideApplicationActionResult(identifier _: String) async throws -> DesktopActionResult<Void> {
        throw PeekabooError.notImplemented("Fixture hide")
    }

    func unhideApplicationActionResult(identifier _: String) async throws -> DesktopActionResult<Void> {
        throw PeekabooError.notImplemented("Fixture unhide")
    }
}
