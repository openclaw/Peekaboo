import Foundation
import MCP
import PeekabooAgentRuntimeTestSupport
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooCore

/// Independent MCP servers share one temporary coordination root and differ only in their injected session
/// generation, as two `peekaboo mcp` processes of one user would. Calls go through the real catalog, wire
/// validation, execution policy, and pre-dispatch path.
@Suite(.serialized, AuthorityTestIsolation())
@MainActor
struct DesktopLockToolTests {
    // MARK: - Catalog and defaults

    @Test
    func `the lock is listed only for a context with lock authority and a mutation barrier`() async {
        let root = LockRoot()
        defer { root.remove() }
        let coordinator = LockCoordinator(store: root.store(), session: .alpha)
        var context = await MCPToolTestHelpers.makeContext()
        #expect(!MCPToolCatalog.unfilteredTools(context: context).map(\.name).contains("desktop_lock"))
        context.desktopLock = MCPDesktopLockAuthority(store: root.store(), session: .alpha)
        #expect(!MCPToolCatalog.unfilteredTools(context: context).map(\.name).contains("desktop_lock"))

        var enforcing = await MCPToolTestHelpers.makeContext(snapshotMutationCoordinator: coordinator)
        #expect(!MCPToolCatalog.unfilteredTools(context: enforcing).map(\.name).contains("desktop_lock"))
        enforcing.desktopLock = MCPDesktopLockAuthority(store: root.store(), session: .alpha)
        #expect(MCPToolCatalog.unfilteredTools(context: enforcing).map(\.name).contains("desktop_lock"))
    }

    @Test
    func `the advertised schema is closed and bounds every field`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha) { sessions in
            let tools = try await sessions[0].client.listTools().tools
            let tool = try #require(tools.first { $0.name == "desktop_lock" })
            let schema = try #require(tool.inputSchema.objectValue)
            #expect(schema["additionalProperties"] == .bool(false))
            #expect(schema["required"] == .array([.string("action")]))
            let properties = try #require(schema["properties"]?.objectValue)
            #expect(Set(properties.keys) == ["action", "ttl_seconds", "wait_seconds", "lease_id"])
            #expect(properties["action"]?.objectValue?["enum"] ==
                .array(["acquire", "renew", "release", "status"].map(Value.string)))
            let ttl = try #require(properties["ttl_seconds"]?.objectValue)
            #expect(ttl["type"] == .string("integer"))
            #expect(ttl["minimum"] == .int(1))
            #expect(ttl["maximum"] == .int(300))
            let wait = try #require(properties["wait_seconds"]?.objectValue)
            #expect(wait["type"] == .string("integer"))
            #expect(wait["minimum"] == .int(0))
            #expect(wait["maximum"] == .int(30))
            #expect(properties["lease_id"]?.objectValue?["type"] == .string("string"))
        }
    }

    @Test
    func `a server that never uses the lock creates no lease`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha) { sessions in
            _ = try await sessions[0].client.listTools()
            let mutation = try await sessions[0].setClipboard()
            #expect(!mutation.isError)
            #expect(sessions[0].clipboard.setCallCount == 1)
            #expect(!root.recordExists)
        }
        #expect(!root.recordExists)
    }

    @Test(arguments: [MCPToolExecutionPolicy.backgroundOnly, .foregroundAllowed])
    func `every public execution policy permits lease administration`(policy: MCPToolExecutionPolicy) async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, policy: policy) { sessions in
            let result = try await sessions[0].lock(["action": "acquire", "ttl_seconds": 5])
            #expect(!result.isError)
            #expect(result.lockState == "held_by_self")
        }
    }

    @Test
    func `nested Agent tools receive neither the lock tool nor its authority`() throws {
        let root = LockRoot()
        defer { root.remove() }
        let services = AuthorityTestSupport.services()
        let agent = try AuthorityTestSupport.agent(
            services: services,
            snapshotMutationCoordinator: LockCoordinator(store: root.store(), session: .alpha))

        #expect(agent.makeToolContext().desktopLock == nil)
        #expect(!agent.createAgentTools().map(\.name).contains("desktop_lock"))
    }

    // MARK: - Argument validation

    @Test(arguments: [
        [:],
        ["action": "steal"],
        ["action": "ACQUIRE", "ttl_seconds": 5],
        ["action": "acquire"],
        ["action": "acquire", "ttl_seconds": 0],
        ["action": "acquire", "ttl_seconds": 301],
        ["action": "acquire", "ttl_seconds": "5"],
        ["action": "acquire", "ttl_seconds": 5.5],
        ["action": "acquire", "ttl_seconds": true],
        ["action": "acquire", "ttl_seconds": .null],
        ["action": "acquire", "ttl_seconds": 5, "wait_seconds": -1],
        ["action": "acquire", "ttl_seconds": 5, "wait_seconds": 31],
        ["action": "acquire", "ttl_seconds": 5, "wait_seconds": "1"],
        ["action": "acquire", "ttl_seconds": 5, "wait_seconds": 0.5],
        ["action": "acquire", "ttl_seconds": 5, "lease_id": "secret-value"],
        ["action": "renew", "ttl_seconds": 5],
        ["action": "renew", "lease_id": "secret-value"],
        ["action": "renew", "ttl_seconds": 5, "lease_id": 7],
        ["action": "renew", "ttl_seconds": 5, "lease_id": ""],
        ["action": "renew", "ttl_seconds": 5, "lease_id": "secret-value", "wait_seconds": 0],
        ["action": "release"],
        ["action": "release", "lease_id": "secret-value", "ttl_seconds": 5],
        ["action": "status", "lease_id": "secret-value"],
        ["action": "status", "ttl_seconds": 5],
        ["action": "status", "wait_seconds": 0],
    ] as [[String: Value]])
    func `a malformed request is rejected without touching lease state`(arguments: [String: Value]) async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha) { sessions in
            let result = try await sessions[0].lock(arguments)
            #expect(result.isError)
            #expect(result.lockState == nil)
            #expect(!result.encoded.contains("secret-value"))
        }
        #expect(!root.recordExists)
    }

    @Test
    func `an unknown property is refused on the wire`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha) { sessions in
            await #expect(throws: (any Error).self) {
                _ = try await sessions[0].lock(["action": "status", "force": true])
            }
        }
        #expect(!root.recordExists)
    }

    // MARK: - Two independent sessions

    @Test
    func `acquire, busy, status, renew, and release keep the token with its owner`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta) { sessions in
            let (owner, other) = (sessions[0], sessions[1])
            let idle = try await other.lock(["action": "status"])
            #expect(!idle.isError)
            #expect(idle.lockState == "free")

            let granted = try await owner.lock(["action": "acquire", "ttl_seconds": 60])
            #expect(!granted.isError)
            #expect(granted.lockState == "held_by_self")
            let lease = try #require(granted.leaseID)
            #expect(granted.text.contains(lease))
            #expect(granted.remainingSeconds == 60)

            var observed: [LockResult] = []
            let busy = try await other.lock(["action": "acquire", "ttl_seconds": 60])
            #expect(busy.isError)
            #expect(busy.errorCode == "DESKTOP_LOCK_BUSY")
            #expect(busy.lockState == "held_by_other")
            #expect((1...60).contains(busy.remainingSeconds ?? 0))
            observed.append(busy)

            let status = try await other.lock(["action": "status"])
            #expect(status.lockState == "held_by_other")
            #expect((1...60).contains(status.remainingSeconds ?? 0))
            observed.append(status)

            for action in ["renew", "release"] {
                var arguments: [String: Value] = ["action": .string(action), "lease_id": .string(lease)]
                if action == "renew" {
                    arguments["ttl_seconds"] = 300
                }
                let stolen = try await other.lock(arguments)
                #expect(stolen.isError)
                #expect(stolen.errorCode == "DESKTOP_LOCK_NOT_OWNER")
                observed.append(stolen)
            }
            for result in observed {
                #expect(result.leaseID == nil)
                #expect(!result.encoded.contains(lease))
            }

            let again = try await owner.lock(["action": "acquire", "ttl_seconds": 60])
            #expect(again.isError)
            #expect(again.errorCode == "DESKTOP_LOCK_ALREADY_HELD")

            // A lost grant reply is recovered by the same running session only.
            let recovered = try await owner.lock(["action": "status"])
            #expect(recovered.lockState == "held_by_self")
            #expect(recovered.leaseID == lease)

            let renewed = try await owner.lock(["action": "renew", "lease_id": .string(lease), "ttl_seconds": 300])
            #expect(!renewed.isError)
            #expect(renewed.remainingSeconds == 300)

            let released = try await owner.lock(["action": "release", "lease_id": .string(lease)])
            #expect(!released.isError)
            #expect(released.lockState == "free")
            #expect(try await other.lock(["action": "status"]).lockState == "free")
            let taken = try await other.lock(["action": "acquire", "ttl_seconds": 5])
            #expect(taken.lockState == "held_by_self")
        }
    }

    @Test
    func `a restarted server generation does not inherit the lease`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha) { sessions in
            let acquired = try await sessions[0].lock(["action": "acquire", "ttl_seconds": 60])
            #expect(!acquired.isError)
        }
        try await root.withSessions(.restartedAlpha) { sessions in
            let status = try await sessions[0].lock(["action": "status"])
            #expect(status.lockState == "held_by_other")
            #expect(status.leaseID == nil)
            let mutation = try await sessions[0].setClipboard()
            #expect(mutation.errorCode == "DESKTOP_LOCK_REFUSAL")
            #expect(sessions[0].clipboard.setCallCount == 0)
        }
    }

    @Test
    func `a foreign lease refuses a mutation before dispatch while observation and owner work continue`()
        async throws
    {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta) { sessions in
            let (owner, other) = (sessions[0], sessions[1])
            let granted = try await owner.lock(["action": "acquire", "ttl_seconds": 60])
            let lease = try #require(granted.leaseID)

            let refused = try await other.setClipboard()

            #expect(refused.isError)
            #expect(refused.errorCode == "DESKTOP_LOCK_REFUSAL")
            #expect(refused.lockState == "held_by_other")
            #expect((1...60).contains(refused.remainingSeconds ?? 0))
            #expect(refused.metadata["mutation_dispatched"] as? Bool == false)
            #expect(refused.metadata["retry_safe"] as? Bool == true)
            #expect(refused.metadata["retry_safety"] as? String == "safe")
            #expect(refused.metadata["refusal_reason"] as? String == "target_unavailable")
            #expect(!refused.encoded.contains(lease))
            #expect(other.clipboard.setCallCount == 0)
            #expect(other.coordinator.prepareCount == 0)
            #expect(root.pendingCount == 0)

            let observation = try await other.call("clipboard", ["action": "status"])
            #expect(!observation.isError)

            let permitted = try await owner.setClipboard()
            #expect(!permitted.isError)
            #expect(owner.clipboard.setCallCount == 1)
            #expect(owner.coordinator.prepareCount == 1)
            #expect(root.pendingCount == 0)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `zero wait reports draining behind an admitted mutation and a bounded wait is granted after it`()
        async throws
    {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta) { sessions in
            let (waiter, busy) = (sessions[0], sessions[1])
            let admitted = TestGate()
            let finish = TestGate()
            defer { finish.open() }
            busy.coordinator.afterAdmission = {
                admitted.open()
                await finish.wait()
            }
            let mutation = Task { try await busy.setClipboard() }
            await admitted.wait()

            let immediate = try await waiter.lock(["action": "acquire", "ttl_seconds": 60])
            #expect(immediate.errorCode == "DESKTOP_LOCK_BUSY")
            #expect(immediate.lockState == "draining")
            #expect(immediate.remainingSeconds == nil)
            #expect(busy.clipboard.setCallCount == 0)

            let waiting = Task { try await waiter.lock(["action": "acquire", "ttl_seconds": 60, "wait_seconds": 20]) }
            try await Task.sleep(for: .milliseconds(200))
            finish.open()

            let mutated = try await mutation.value
            #expect(!mutated.isError)
            #expect(try await waiting.value.lockState == "held_by_self")
            #expect(busy.clipboard.setCallCount == 1)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func `a queued call cannot use a lease granted after it arrived`(ownLease: Bool) async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta) { sessions in
            let caller = sessions[0]
            let holder = ownLease ? sessions[0] : sessions[1]
            let arrived = TestGate()
            let proceed = TestGate()
            defer { proceed.open() }
            caller.coordinator.beforeAdmission = {
                arrived.open()
                await proceed.wait()
            }
            let queued = Task { try await caller.setClipboard() }
            await arrived.wait()

            let taken = try await holder.lock(["action": "acquire", "ttl_seconds": 60])
            #expect(!taken.isError)
            proceed.open()
            let result = try await queued.value

            #expect(result.errorCode == "DESKTOP_LOCK_REFUSAL")
            #expect(result.lockState == (ownLease ? "lease_changed" : "held_by_other"))
            #expect(result.metadata["mutation_dispatched"] as? Bool == false)
            #expect(caller.clipboard.setCallCount == 0)
            #expect(root.pendingCount == 0)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func `release or expiry wakes waiting sessions and exactly one wins`(byExpiry: Bool) async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta, .gamma) { sessions in
            let holder = sessions[0]
            let granted = try await holder.lock(["action": "acquire", "ttl_seconds": byExpiry ? 1 : 60])
            let lease = try #require(granted.leaseID)
            let waiters = sessions.dropFirst().map { session in
                Task { try await session.lock(["action": "acquire", "ttl_seconds": 60, "wait_seconds": 4]) }
            }
            if !byExpiry {
                try await Task.sleep(for: .milliseconds(200))
                let released = try await holder.lock(["action": "release", "lease_id": .string(lease)])
                #expect(!released.isError)
            }

            var results: [LockResult] = []
            for waiter in waiters {
                try await results.append(waiter.value)
            }

            #expect(results.filter { $0.lockState == "held_by_self" }.count == 1)
            let loser = try #require(results.first { $0.lockState != "held_by_self" })
            #expect(loser.errorCode == "DESKTOP_LOCK_BUSY")
            #expect(loser.lockState == "held_by_other")
            #expect(loser.leaseID == nil)
            #expect(loser.lock["timed_out"] as? Bool == true)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `a cancelled wait takes no lease`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        try await root.withSessions(.alpha, .beta) { sessions in
            let (holder, waiter) = (sessions[0], sessions[1])
            let granted = try await holder.lock(["action": "acquire", "ttl_seconds": 60])
            let lease = try #require(granted.leaseID)
            let request: RequestContext<CallTool.Result> = try await waiter.client.callTool(
                name: "desktop_lock",
                arguments: ["action": "acquire", "ttl_seconds": 60, "wait_seconds": 30])
            try await Task.sleep(for: .milliseconds(200))

            try await waiter.client.cancelRequest(request.requestID, reason: "test cancellation")
            _ = try? await request.value
            try await Task.sleep(for: .milliseconds(200))
            let released = try await holder.lock(["action": "release", "lease_id": .string(lease)])
            #expect(!released.isError)
            try await Task.sleep(for: .milliseconds(300))

            #expect(try await holder.lock(["action": "status"]).lockState == "free")
        }
    }

    @Test
    func `a refusal returned by the execution host keeps the stable code`() throws {
        let failure = DesktopLockError.heldByAnotherSession(remaining: .seconds(9)).preDispatchRefusal(route: .bridge)

        let response = try MCPToolResponseMetadataProjector.errorResponse(for: failure, invalidatedSnapshotID: nil)
        let fields = MCPToolResponseMetadataProjector.externalFields(from: response.meta, toolName: "see")

        #expect(fields["error_code"] == .string("DESKTOP_LOCK_REFUSAL"))
        #expect(fields["desktop_lock"]?.objectValue?["state"] == .string("held_by_other"))
        #expect(fields["mutation_dispatched"] == .bool(false))
    }

    // MARK: - Implicit browser connections

    /// `console` is classified as a read, so it reaches the browser session without a mutation barrier.
    @Test
    func `a browser read that would start the provider is refused past another session's lock`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        _ = try await root.store().acquireDesktopLock(session: .beta, ttlSeconds: 60)
        let browser = LockBrowser(root: root)

        let response = try await browser.run(["action": "console", "page_id": 1])

        #expect(response.isError)
        #expect(response.meta?.objectValue?["error_code"] == .string("DESKTOP_LOCK_REFUSAL"))
        #expect(browser.provider.starts == 0)
        #expect(browser.provider.calls.isEmpty)
        #expect(root.pendingCount == 0)
    }

    @Test
    func `page discovery is already a mutation and starts no provider past a foreign lock`() async throws {
        let root = LockRoot()
        defer { root.remove() }
        _ = try await root.store().acquireDesktopLock(session: .beta, ttlSeconds: 60)
        let browser = LockBrowser(root: root)

        let response = try await browser.run(["action": "list_pages"])

        #expect(response.meta?.objectValue?["error_code"] == .string("DESKTOP_LOCK_REFUSAL"))
        #expect(browser.provider.starts == 0)
    }

    @Test
    func `an implicit connection holds back a grant only while it connects and live reads stay free`()
        async throws
    {
        let root = LockRoot()
        defer { root.remove() }
        let browser = LockBrowser(root: root)
        var pendingAtStart: Int?
        var reservationsAtStart: Int?
        browser.provider.onStart = {
            pendingAtStart = root.pendingCount
            reservationsAtStart = root.reservationCount
        }

        let first = try await browser.run(["action": "console", "page_id": 1])

        #expect(!first.isError)
        // A reservation holds back grants without the cutoff a pending change would put on everyone's snapshots.
        #expect(pendingAtStart == 0)
        #expect(reservationsAtStart == 1)
        #expect(root.pendingCount == 0)
        #expect(root.reservationCount == 0)
        #expect(browser.coordinator.reservationRequests == 1)
        #expect(browser.coordinator.prepareCount == 0)

        _ = try await root.store().acquireDesktopLock(session: .beta, ttlSeconds: 60)
        let second = try await browser.run(["action": "console", "page_id": 1])

        #expect(!second.isError)
        #expect(browser.coordinator.reservationRequests == 1)
        #expect(browser.provider.starts == 1)
    }
}

extension DesktopLockSession {
    fileprivate static let alpha = DesktopLockSession(processIdentifier: 5001, processStartIdentity: 101)
    fileprivate static let beta = DesktopLockSession(processIdentifier: 5002, processStartIdentity: 102)
    fileprivate static let gamma = DesktopLockSession(processIdentifier: 5003, processStartIdentity: 103)
    /// The process identifier of `alpha`, reused by a later process.
    fileprivate static let restartedAlpha = DesktopLockSession(processIdentifier: 5001, processStartIdentity: 104)
}

@MainActor
private struct LockRoot {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("peekaboo-lock-mcp-\(UUID().uuidString)", isDirectory: true)

    nonisolated func store() -> DesktopMutationWatermarkStore {
        DesktopMutationWatermarkStore(directoryURL: self.url)
    }

    var recordExists: Bool {
        FileManager.default.fileExists(atPath: self.url.appendingPathComponent("desktop-lock.json").path)
    }

    var pendingCount: Int {
        let pending = self.url.appendingPathComponent("desktop-mutation-pending", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: pending.path).count) ?? 0
    }

    var reservationCount: Int {
        let reservations = self.url.appendingPathComponent("desktop-lock-reservations", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: reservations.path).count) ?? 0
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.url)
    }

    func withSessions(
        _ identities: DesktopLockSession...,
        policy: MCPToolExecutionPolicy = .foregroundAllowed,
        perform body: ([LockSession]) async throws -> Void) async throws
    {
        var sessions: [LockSession] = []
        do {
            for identity in identities {
                try await sessions.append(LockSession.start(root: self, identity: identity, policy: policy))
            }
            try await body(sessions)
        } catch {
            for session in sessions {
                await session.stop()
            }
            throw error
        }
        for session in sessions {
            await session.stop()
        }
    }
}

@MainActor
private struct LockSession {
    let server: PeekabooMCPServer
    let client: Client
    let clipboard: ScriptedClipboardService
    let coordinator: LockCoordinator
    let serving: Task<Void, any Error>

    static func start(
        root: LockRoot,
        identity: DesktopLockSession,
        policy: MCPToolExecutionPolicy) async throws -> LockSession
    {
        let clipboard = ScriptedClipboardService()
        let coordinator = LockCoordinator(store: root.store(), session: identity)
        var context = await MCPToolTestHelpers.makeContext(
            clipboard: clipboard,
            snapshotMutationCoordinator: coordinator,
            executionPolicy: policy)
        context.desktopLock = MCPDesktopLockAuthority(store: root.store(), session: identity)
        let server = try await PeekabooMCPServer(
            toolContext: context,
            toolFilters: ToolFiltering.filters(config: nil, environment: [:]))
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        // InMemoryTransport drops messages sent before the receiving peer connects.
        try await serverTransport.connect()
        let serving = Task { try await server.serve(transport: serverTransport) }
        let client = Client(name: "DesktopLockToolTests", version: "1")
        _ = try await client.connect(transport: clientTransport)
        return LockSession(
            server: server,
            client: client,
            clipboard: clipboard,
            coordinator: coordinator,
            serving: serving)
    }

    func call(_ name: String, _ arguments: [String: Value]) async throws -> LockResult {
        let request: RequestContext<CallTool.Result> = try await self.client.callTool(
            name: name,
            arguments: arguments)
        return try await LockResult(request.value)
    }

    func lock(_ arguments: [String: Value]) async throws -> LockResult {
        try await self.call("desktop_lock", arguments)
    }

    /// A real catalog mutation with a countable side effect. Persistent clipboard writes need foreground authority.
    func setClipboard() async throws -> LockResult {
        try await self.call("clipboard", ["action": "set", "text": "locked-fixture"])
    }

    func stop() async {
        await self.client.disconnect()
        _ = try? await self.serving.value
        _ = await self.server.stopForTesting()
    }
}

private struct LockResult: Sendable {
    let isError: Bool
    let text: String
    /// The whole result as encoded on the wire, for asserting what it must not contain.
    let encoded: String

    init(_ result: CallTool.Result) throws {
        self.isError = result.isError == true
        self.text = result.content.compactMap { content in
            guard case let .text(text, _, _) = content else { return nil }
            return text
        }.joined(separator: "\n")
        self.encoded = try String(bytes: JSONEncoder().encode(result), encoding: .utf8) ?? ""
    }

    var metadata: [String: Any] {
        let json = try? JSONSerialization.jsonObject(with: Data(self.encoded.utf8)) as? [String: Any]
        return json?["_meta"] as? [String: Any] ?? [:]
    }

    var lock: [String: Any] {
        self.metadata["desktop_lock"] as? [String: Any] ?? [:]
    }

    var lockState: String? {
        self.lock["state"] as? String
    }

    var leaseID: String? {
        self.lock["lease_id"] as? String
    }

    var remainingSeconds: Int? {
        self.lock["remaining_seconds"] as? Int
    }

    var errorCode: String? {
        self.metadata["error_code"] as? String
    }
}

/// A standalone browser command with foreground authority and no connection yet. The provider is in memory; starting
/// it stands for the connection that can open Chrome UI.
@MainActor
private struct LockBrowser {
    let provider: LockBrowserProvider
    let coordinator: LockCoordinator
    let service: BrowserMCPService

    init(root: LockRoot) {
        let provider = LockBrowserProvider()
        self.provider = provider
        self.coordinator = LockCoordinator(store: root.store(), session: .alpha)
        self.service = BrowserMCPService(sessionManager: BrowserMCPSessionManager(
            serverName: "lock-browser",
            manager: provider,
            detectedBrowsers: { _ in [] },
            processStartIdentity: { _ in nil },
            environment: ["PEEKABOO_BROWSER_MCP_ISOLATED": "1"]))
    }

    func run(_ arguments: [String: Any]) async throws -> ToolResponse {
        let context = await MCPToolTestHelpers.makeContext(
            snapshotMutationCoordinator: self.coordinator,
            executionPolicy: .foregroundAllowed)
        return try await context.execute(
            tool: BrowserTool(context: context, client: self.service, instructionAudience: .commandLine),
            arguments: ToolArguments(raw: arguments.merging(["channel": "stable"]) { value, _ in value }))
    }
}

@MainActor
private final class LockBrowserProvider: BrowserMCPManaging {
    private(set) var starts = 0
    private(set) var calls: [String] = []
    var onStart: (() -> Void)?
    private var connected = false

    func hasServer(name _: String) -> Bool {
        self.connected
    }

    func isServerConnected(name _: String) async -> Bool {
        self.connected
    }

    func serverToolCount(name _: String) async -> Int {
        self.connected ? 1 : 0
    }

    func addServer(name _: String, config _: MCPServerConfig) async throws {
        self.starts += 1
        self.onStart?()
        self.connected = true
    }

    func removeServer(name _: String) async {
        self.connected = false
    }

    func executeTool(serverName _: String, toolName: String, arguments _: [String: Any]) async throws -> ToolResponse {
        self.calls.append(toolName)
        return .text("ok")
    }
}

/// The production CLI coordinator lives above this package. This one keeps its barrier contract: the admission
/// captured before queueing is the one presented to the real store barrier.
@MainActor
private final class LockCoordinator: MCPToolSnapshotMutationCoordinating {
    private let store: DesktopMutationWatermarkStore
    private let session: DesktopLockSession
    private var pending: [UUID: DesktopMutationWatermarkStore.PendingMutation] = [:]
    private(set) var prepareCount = 0
    private(set) var reservationRequests = 0
    var beforeAdmission: (@MainActor () async -> Void)?
    var afterAdmission: (@MainActor () async -> Void)?

    nonisolated init(store: DesktopMutationWatermarkStore, session: DesktopLockSession) {
        self.store = store
        self.session = session
    }

    func captureDesktopLockAdmission() async throws -> DesktopLockAdmission? {
        try await self.store.desktopLockAdmission(session: self.session)
    }

    func prepareMutation(_ scope: MCPToolSnapshotMutationScope) async throws {
        self.prepareCount += 1
        await self.beforeAdmission?()
        let admission = try #require(scope.desktopLockAdmission)
        self.pending[scope.id] = try await self.store.beginMutationCancellable(lockAdmission: admission)
        await self.afterAdmission?()
    }

    func reserveDesktopLock() async throws -> @MainActor @Sendable () -> Void {
        self.reservationRequests += 1
        let admission = try await self.store.desktopLockAdmission(session: self.session)
        let hold = try await self.store.holdDesktopLockAdmission(admission, blockingEveryGrant: true)
        return { [store = self.store] in store.endDesktopLockDispatchHold(hold) }
    }

    func completeMutation(_ scope: MCPToolSnapshotMutationScope, succeeded _: Bool) async -> Bool {
        guard let mutation = self.pending.removeValue(forKey: scope.id) else { return true }
        return (try? self.store.completeMutation(mutation)) != nil
    }

    func cancelMutation(_ scope: MCPToolSnapshotMutationScope) async -> Bool {
        guard let mutation = self.pending.removeValue(forKey: scope.id) else { return true }
        return (try? self.store.cancelMutation(mutation)) != nil
    }
}

/// Cancellation releases a waiter, so a call that never reaches its gate fails at the time limit instead of hanging.
@MainActor
private final class TestGate {
    private var isOpen = false

    func open() {
        self.isOpen = true
    }

    func wait() async {
        while !self.isOpen, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
