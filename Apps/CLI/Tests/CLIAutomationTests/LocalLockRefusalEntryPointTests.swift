import Commander
import Foundation
import PeekabooAutomationKitTestSupport
import PeekabooBridge
import PeekabooCore
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit
@testable import PeekabooCLI

/// The shipped argv entry point while another session holds the desktop lock in a temporary coordination directory.
/// The injected runtime has stub services only: no desktop input, real permission, or per-user lease is involved.
@Suite(.serialized, .tags(.safe))
@MainActor
struct LocalLockRefusalEntryPointTests {
    @Test
    func `a local click refused at its barrier reports the lock refusal`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(["click", "--at", "100,200", "--foreground", "--json"])

        Self.expectLockRefusal(report)
        #expect(fixture.automation.clickCalls.isEmpty)
        #expect(try fixture.pendingMutationCount() == 0)
    }

    @Test
    func `a Bridge file dialog refused at its own barrier reports the lock refusal`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(
            ["dialog", "file", "--app", "Fixture", "--foreground", "--json"],
            bridge: true
        )

        Self.expectLockRefusal(report)
        #expect(fixture.dialogs.handleFileDialogCallCount == 0)
        #expect(fixture.dialogs.exactFileRequests.isEmpty)
        #expect(try fixture.pendingMutationCount() == 0)
    }

    @Test
    func `a barrier failure that is not a lock refusal keeps its existing report`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        // A file where the coordination directory belongs makes the barrier fail without any lease.
        try Data().write(to: URL(fileURLWithPath: fixture.coordinationDirectory.path, isDirectory: false))

        let report = try await fixture.run(["click", "--at", "100,200", "--foreground", "--json"])

        #expect(report.exitStatus == 1)
        #expect(report.code == "UNKNOWN_ERROR")
        #expect(report.details == nil)
        #expect(report.message?.contains("Could not establish the desktop mutation barrier") == true)
        #expect(fixture.automation.clickCalls.isEmpty)
    }

    @Test
    func `a Bridge paste refused by another session's lock never touches the clipboard`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(Self.temporaryPaste, bridge: true)

        Self.expectLockRefusal(report)
        #expect(fixture.clipboard.getCallCount == 0)
        #expect(fixture.clipboard.saveCallCount == 0)
        #expect(fixture.clipboard.setCallCount == 0)
        #expect(fixture.clipboard.restoreCallCount == 0)
        #expect(fixture.clipboard.clearCallCount == 0)
        #expect(fixture.automation.hotkeyCalls.isEmpty)
        #expect(try fixture.pendingMutationCount() == 0)
    }

    @Test(arguments: [false, true])
    func `an unleased Bridge paste holds back a grant from the clipboard write through restoration`(
        hotkeyFails: Bool
    ) async throws {
        let automation = HotkeyObservingAutomationService()
        let fixture = Fixture(automation: automation)
        defer { fixture.remove() }
        if hotkeyFails {
            automation.hotkeyError = PeekabooError.operationError(message: "Fixture hotkey failed")
        }
        var pendingAtClipboardChanges: [Int] = []
        fixture.clipboard.beforeMutation = {
            pendingAtClipboardChanges.append((try? fixture.pendingMutationCount()) ?? -1)
        }
        automation.competitor = (
            DesktopMutationWatermarkStore(directoryURL: fixture.coordinationDirectory),
            Self.otherSession
        )

        let report = try await fixture.run(Self.temporaryPaste, bridge: true)

        #expect((report.exitStatus == 0) == !hotkeyFails)
        #expect(automation.hotkeyCalls.map(\.keys) == ["cmd,v"])
        #expect(automation.competingAcquisition == .busy(.draining))
        // The temporary write and the restoration that follows it.
        #expect(pendingAtClipboardChanges == [1, 1])
        #expect(fixture.clipboard.current?.data == Fixture.priorClipboard)
        #expect(try fixture.pendingMutationCount() == 0)
        try await fixture.holdLockAsAnotherSession()
    }

    @Test(arguments: [
        ["click", "--at", "30,40", "--foreground", "--json"],
        ["drag", "--from", "10,20", "--to", "30,40", "--foreground", "--json"],
        ["move", "--at", "30,40", "--foreground", "--json"],
    ])
    func `a Bridge host's refusal of a targetless input leaves every snapshot alone`(
        arguments: [String]
    ) async throws {
        let automation = RefusingInputAutomationService(
            refusal: DesktopLockError.heldByAnotherSession(remaining: .seconds(30))
                .preDispatchRefusal(route: .bridge)
        )
        let fixture = Fixture(automation: automation)
        defer { fixture.remove() }

        let report = try await fixture.run(arguments, bridge: true)

        Self.expectLockRefusal(report)
        #expect(automation.refusedInputCount == 1)
        // Nothing was dispatched, so neither the host's snapshots nor this user's local ones are stale.
        #expect(report.hostInvalidations == 0)
        #expect(fixture.localSnapshots.invalidationCutoffs.isEmpty)
    }

    private static let temporaryPaste = [
        "paste", "fixture payload", "--foreground", "--no-auto-focus", "--restore-delay", "0", "--json",
    ]
    private static let otherSession = DesktopLockSession(processIdentifier: 1, processStartIdentity: 1)

    fileprivate static func expectLockRefusal(_ report: Report) {
        #expect(report.exitStatus == 1)
        #expect(report.code == "INTERACTION_FAILED")
        #expect(report.details == "DESKTOP_LOCK_REFUSAL:held_by_other")
        #expect(report.effect == "refused")
        #expect(report.retrySafe == true)
        #expect(report.mutationDispatched == false)
    }

    fileprivate struct Report {
        let exitStatus: Int32
        let effect: String?
        let code: String?
        let message: String?
        let details: String?
        let retrySafe: Bool?
        let mutationDispatched: Bool?
        let hostInvalidations: Int
    }

    @MainActor
    fileprivate struct Fixture {
        let root: URL
        let coordinationDirectory: URL
        let automation: StubAutomationService
        let dialogs: StubDialogService
        let clipboard: StubClipboardService
        let localSnapshots = StubSnapshotManager()

        static let priorClipboard = Data("prior".utf8)

        init(automation: StubAutomationService = StubAutomationService()) {
            self.root = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-lock-entry-\(UUID().uuidString)", isDirectory: true)
            self.coordinationDirectory = self.root.appendingPathComponent("coordination", isDirectory: true)
            try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            self.automation = automation
            self.dialogs = StubDialogService()
            self.clipboard = StubClipboardService(current: ClipboardReadResult(
                utiIdentifier: "public.utf8-plain-text",
                data: Self.priorClipboard,
                textPreview: "prior"
            ))
        }

        func holdLockAsAnotherSession() async throws {
            let store = DesktopMutationWatermarkStore(directoryURL: self.coordinationDirectory)
            let result = try await store.acquireDesktopLock(
                session: LocalLockRefusalEntryPointTests.otherSession,
                ttlSeconds: 60
            )
            guard case .granted = result else {
                throw PeekabooError.operationError(message: "Fixture lock was not granted: \(result)")
            }
        }

        /// `bridge` selects a remote runtime, whose commands take only their own client barriers.
        func run(_ arguments: [String], bridge: Bool = false) async throws -> Report {
            let services = InputExecutionHostServices(
                host: bridge ? .remote : .local,
                base: TestServicesFactory.makePeekabooServices(
                    dialogs: self.dialogs,
                    clipboard: self.clipboard,
                    automation: self.automation
                )
            )
            let socketPath = bridge ? self.root.appendingPathComponent("absent.sock").path : nil
            let coordinationDirectory = self.coordinationDirectory
            let localSnapshots = self.localSnapshots
            let hostSnapshots = try #require(services.snapshots as? StubSnapshotManager)

            let result = try await InProcessCommandRunner.captureCommandOutput {
                let status = await executePeekabooCLI(
                    arguments: ["peekaboo"] + arguments,
                    runtimeFactory: .init { options in
                        CommandRuntime(
                            configuration: options.makeConfiguration(),
                            services: services,
                            selectedRemoteSocketPath: socketPath,
                            interactionMutationTracker: InteractionMutationTracker(
                                desktopMutationWatermarkStore: DesktopMutationWatermarkStore(
                                    directoryURL: coordinationDirectory
                                ),
                                makeLocalSnapshotManager: { localSnapshots }
                            )
                        )
                    }
                )
                if status != EXIT_SUCCESS {
                    throw ExitCode(status)
                }
            }

            let object = try #require(
                JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
            )
            let error = object["error"] as? [String: Any]
            return Report(
                exitStatus: result.exitStatus,
                effect: object["effect"] as? String,
                code: error?["code"] as? String,
                message: error?["message"] as? String,
                details: error?["details"] as? String,
                retrySafe: error?["retry_safe"] as? Bool,
                mutationDispatched: error?["mutation_dispatched"] as? Bool,
                hostInvalidations: hostSnapshots.invalidationCutoffs.count
            )
        }

        func pendingMutationCount() throws -> Int {
            let pending = self.coordinationDirectory.appendingPathComponent("desktop-mutation-pending")
            guard FileManager.default.fileExists(atPath: pending.path) else { return 0 }
            return try FileManager.default.contentsOfDirectory(atPath: pending.path).count
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }
}

extension LocalLockRefusalEntryPointTests {
    /// Meaningful in a process that has registered nothing yet, such as a run filtered to this test.
    @Test
    func `the argv entry registers no ScreenCaptureKit capability before the injected runtime`() async throws {
        let identity = try #require(SystemIdentityResolver.processStartIdentity(getpid()))
        let marker = ScreenCaptureKitProcessCapabilityRegistry.markerURL(
            processIdentifier: getpid(),
            processStartIdentity: identity
        )
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let fixture = Fixture()
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(["click", "--at", "100,200", "--foreground", "--json"])

        Self.expectLockRefusal(report)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// The routes on which `peekaboo mcp serve` would offer the lock, and one on which it would not.
    enum CatalogRoute: String, CaseIterable, Sendable {
        case local, admittingBridge, bridgeWithoutAdmission

        var offersLock: Bool {
            self != .bridgeWithoutAdmission
        }
    }

    @Test(arguments: CatalogRoute.allCases)
    func `tools list and describe offer the desktop lock exactly where serve would`(
        route: CatalogRoute
    ) async throws {
        let services = Self.catalogServices(route)

        let list = try await InProcessCommandRunner.runWithOwnedRuntime(["tools", "--json"], services: services)

        let names = try Self.toolNames(list.stdout)
        #expect(list.exitStatus == 0)
        #expect(names.contains("clipboard"))
        #expect(names.contains("desktop_lock") == route.offersLock)
        guard route.offersLock else {
            await Self.expectUnknownLockTool(services)
            return
        }
        let described = try await Self.describeLock(services)
        #expect(described.exitStatus == 0, Comment(rawValue: described.stdout))
        let data = try Self.data(described.stdout)
        let schema = try #require(data["input_schema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(data["name"] as? String == "desktop_lock")
        #expect(Set(properties.keys) == ["action", "ttl_seconds", "wait_seconds", "lease_id"])
    }

    @Test
    func `a disabled desktop lock stays out of the tools catalog`() async throws {
        let previous = getenv("PEEKABOO_DISABLE_TOOLS").map { String(cString: $0) }
        setenv("PEEKABOO_DISABLE_TOOLS", "desktop_lock", 1)
        defer {
            if let previous {
                setenv("PEEKABOO_DISABLE_TOOLS", previous, 1)
            } else {
                unsetenv("PEEKABOO_DISABLE_TOOLS")
            }
        }
        let services = Self.catalogServices(.local)

        let list = try await InProcessCommandRunner.runWithOwnedRuntime(["tools", "--json"], services: services)

        #expect(try Self.toolNames(list.stdout).contains("clipboard"))
        #expect(try !Self.toolNames(list.stdout).contains("desktop_lock"))
        await Self.expectUnknownLockTool(services)
    }

    private static func describeLock(_ services: any PeekabooServiceProviding) async throws -> CommandRunResult {
        try await InProcessCommandRunner.runWithOwnedRuntime(
            ["tools", "describe", "desktop_lock", "--json"],
            services: services
        )
    }

    /// The owned-runtime runner hands a command's own error to its caller instead of printing it.
    private static func expectUnknownLockTool(_ services: any PeekabooServiceProviding) async {
        let thrown = await #expect(throws: (any Error).self) {
            _ = try await Self.describeLock(services)
        }
        #expect(thrown.map { String(describing: $0) }?.contains("Unknown tool 'desktop_lock'") == true)
    }

    private static func catalogServices(_ route: CatalogRoute) -> any PeekabooServiceProviding {
        let client = PeekabooBridgeClient(socketPath: "/tmp/peekaboo-absent-\(UUID().uuidString).sock")
        return switch route {
        case .local: TestServicesFactory.makePeekabooServices()
        case .admittingBridge: RemotePeekabooServices(client: client, supportsDesktopLockAdmission: true)
        case .bridgeWithoutAdmission: RemotePeekabooServices(client: client)
        }
    }

    private static func data(_ output: String) throws -> [String: Any] {
        let object = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        return try #require(object["data"] as? [String: Any], Comment(rawValue: output))
    }

    private static func toolNames(_ output: String) throws -> Set<String> {
        let tools = try #require(self.data(output)["tools"] as? [[String: Any]])
        return Set(tools.compactMap { $0["name"] as? String })
    }
}

@MainActor
private final class HotkeyObservingAutomationService: StubAutomationService {
    /// Another session that asks for the lock while the paste keystroke is in flight.
    var competitor: (store: DesktopMutationWatermarkStore, session: DesktopLockSession)?
    private(set) var competingAcquisition: DesktopLockAcquisition?

    override func hotkey(keys: String, holdDuration: Int) async throws {
        if let competitor {
            self.competingAcquisition = try await competitor.store.acquireDesktopLock(
                session: competitor.session,
                ttlSeconds: 60
            )
        }
        try await super.hotkey(keys: keys, holdDuration: holdDuration)
    }
}
