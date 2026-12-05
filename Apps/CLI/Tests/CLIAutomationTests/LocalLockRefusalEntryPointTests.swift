import Commander
import Darwin
import Foundation
import os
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
        // Nothing was dispatched, so neither the host's snapshots nor this user's local ones are stale.
        #expect(report.hostInvalidations == 0)
        #expect(fixture.localSnapshots.invalidationCutoffs.isEmpty)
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
        let applications: any ApplicationServiceProtocol
        let permissions: PermissionsService
        let localSnapshots = StubSnapshotManager()

        static let priorClipboard = Data("prior".utf8)

        init(
            automation: StubAutomationService = StubAutomationService(),
            applications: any ApplicationServiceProtocol = StubApplicationService(applications: []),
            permissions: PermissionsService = PermissionsService()
        ) {
            self.applications = applications
            self.permissions = permissions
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
                    applications: self.applications,
                    dialogs: self.dialogs,
                    clipboard: self.clipboard,
                    automation: self.automation,
                    permissions: self.permissions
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

        func reservationCount() -> Int {
            let reservations = self.coordinationDirectory.appendingPathComponent("desktop-lock-reservations")
            return (try? FileManager.default.contentsOfDirectory(atPath: reservations.path).count) ?? 0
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

extension LocalLockRefusalEntryPointTests {
    @Test(arguments: ["screen-recording", "accessibility"])
    func `a permission prompt that opens in the caller is refused under another session's lock`(
        kind: String
    ) async throws {
        let prompts = PromptRecorder()
        // The accessibility stub reports an existing grant, so neither kind can reach a real system prompt.
        let fixture = Fixture(permissions: prompts.service)
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        // These two requests always run in a local runtime, even with a Bridge socket selected.
        let report = try await fixture.run(["permissions", "request", kind, "--json"])

        // Like `capture live`, a permission request is not an action command, so its error carries no effect fields.
        #expect(report.exitStatus == 1)
        #expect(report.code == "INTERACTION_FAILED")
        #expect(report.details == "DESKTOP_LOCK_REFUSAL:held_by_other")
        #expect(prompts.screenRecordingRequests == 0)
        #expect(try fixture.pendingMutationCount() == 0)
    }

    @Test
    func `a screen recording prompt runs when no session holds the lock`() async throws {
        let prompts = PromptRecorder()
        let fixture = Fixture(permissions: prompts.service)
        defer { fixture.remove() }

        let report = try await fixture.run(["permissions", "request", "screen-recording", "--json"])

        #expect(report.exitStatus == 0, Comment(rawValue: report.message ?? ""))
        #expect(prompts.screenRecordingRequests == 1)
        #expect(try fixture.pendingMutationCount() == 0)
    }

    @Test
    func `a Bridge event synthesizing request takes no caller barrier`() async throws {
        let prompts = PromptRecorder()
        let fixture = Fixture(permissions: prompts.service)
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        // A selected Bridge host performs this request and checks the lock itself.
        let report = try await fixture.run(["permissions", "request", "event-synthesizing", "--json"], bridge: true)

        #expect(report.exitStatus == 0, Comment(rawValue: report.message ?? ""))
        #expect(prompts.postEventRequests == 1)
    }

    @Test
    func `a local running application check stays available under another session's lock`() async throws {
        let applications = LaunchCheckApplicationService(guaranteesNoOp: true)
        let fixture = Fixture(applications: applications)
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(["app", "launch", "TextEdit", "--no-remote", "--json"])

        #expect(report.exitStatus == 0, Comment(rawValue: report.message ?? ""))
        #expect(applications.launchCalls == ["TextEdit"])
        #expect(try fixture.pendingMutationCount() == 0)
    }

    enum LaunchThatCanAct: CaseIterable, Sendable {
        case foreground, serviceWithoutTheGuarantee
    }

    @Test(arguments: LaunchThatCanAct.allCases)
    func `a local launch that can act is still refused under another session's lock`(
        launch: LaunchThatCanAct
    ) async throws {
        let applications = LaunchCheckApplicationService(guaranteesNoOp: launch == .foreground)
        let fixture = Fixture(applications: applications)
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(
            ["app", "launch", "TextEdit", "--no-remote", "--json"] + (launch == .foreground ? ["--foreground"] : [])
        )

        Self.expectLockRefusal(report)
        #expect(applications.launchCalls.isEmpty)
        #expect(try fixture.pendingMutationCount() == 0)
    }
}

extension LocalLockRefusalEntryPointTests {
    /// The two clipboard reads that may open the native alert in the calling process.
    nonisolated static let promptingReads = [["get"], ["save", "--slot", "lock-fixture"]]

    @Test(arguments: LocalLockRefusalEntryPointTests.promptingReads, [false, true])
    func `a clipboard read that can prompt is refused under another session's lock`(
        subcommand: [String],
        bridge: Bool
    ) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        fixture.clipboard.readAccess = ClipboardReadAccessStatus(policy: .ask)
        try await fixture.holdLockAsAnotherSession()

        let report = try await fixture.run(
            ["clipboard"] + subcommand + ["--allow-prompt", "--json"],
            bridge: bridge
        )

        #expect(report.exitStatus == 1)
        #expect(report.code == "INTERACTION_FAILED")
        #expect(report.details == "DESKTOP_LOCK_REFUSAL:held_by_other")
        #expect(fixture.clipboard.readPromptOptions.isEmpty)
        #expect(fixture.clipboard.savePromptOptions.isEmpty)
        #expect(fixture.clipboard.getCallCount == 0)
        #expect(fixture.clipboard.saveCallCount == 0)
        #expect(try fixture.pendingMutationCount() == 0)
        #expect(report.hostInvalidations == 0)
        #expect(fixture.localSnapshots.invalidationCutoffs.isEmpty)
    }

    @Test(arguments: [false, true])
    func `clipboard reads that cannot prompt still work under another session's lock`(bridge: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try await fixture.holdLockAsAnotherSession()

        fixture.clipboard.readAccess = ClipboardReadAccessStatus(policy: .ask)
        let silent = try await fixture.run(["clipboard", "get", "--json"], bridge: bridge)
        // Reads already admitted open no alert, with or without the flag.
        fixture.clipboard.readAccess = ClipboardReadAccessStatus(policy: .alwaysAllow)
        let admitted = try await fixture.run(["clipboard", "get", "--allow-prompt", "--json"], bridge: bridge)

        #expect(silent.exitStatus == 0, Comment(rawValue: silent.message ?? ""))
        #expect(admitted.exitStatus == 0, Comment(rawValue: admitted.message ?? ""))
        #expect(fixture.clipboard.getCallCount == 2)
        #expect(fixture.clipboard.readPromptOptions == [true])
    }

    @Test
    func `a clipboard read that may be waiting on its alert holds back a grant without a pending change`()
    async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        fixture.clipboard.readAccess = ClipboardReadAccessStatus(policy: .ask)
        var duringRead: (reservations: Int, pending: Int)?
        fixture.clipboard.beforeRead = {
            duringRead = (fixture.reservationCount(), (try? fixture.pendingMutationCount()) ?? -1)
        }

        let report = try await fixture.run(["clipboard", "get", "--allow-prompt", "--json"])

        #expect(report.exitStatus == 0, Comment(rawValue: report.message ?? ""))
        #expect(duringRead?.reservations == 1)
        #expect(duringRead?.pending == 0)
        #expect(fixture.reservationCount() == 0)
        try await fixture.holdLockAsAnotherSession()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a prompting clipboard read releases its reservation before its output is written`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        fixture.clipboard.readAccess = ClipboardReadAccessStatus(policy: .ask)
        // Larger than a pipe buffer, so the write cannot finish before the reader below drains it.
        let contents = Data(repeating: 0x61, count: 4 << 20)
        fixture.clipboard.current = ClipboardReadResult(utiIdentifier: "public.data", data: contents, textPreview: nil)
        let pipe = fixture.root.appendingPathComponent("stalled-output").path
        try #require(mkfifo(pipe, S_IRUSR | S_IWUSR) == 0)
        // Held open from before the command, so its writer never waits for a reader to appear.
        let descriptor = open(pipe, O_RDONLY | O_NONBLOCK)
        try #require(descriptor >= 0)
        let reservations = fixture.coordinationDirectory.appendingPathComponent("desktop-lock-reservations").path
        let commandReturned = OSAllocatedUnfairLock(initialState: false)
        let consumer = Task.detached { () -> (reservations: Int, output: Data)? in
            defer { close(descriptor) }
            // The first byte means the read has returned and its output is being written.
            var first: UInt8 = 0
            while read(descriptor, &first, 1) != 1 {
                if commandReturned.withLock({ $0 }) {
                    return nil
                }
                usleep(10000)
            }
            let held = (try? FileManager.default.contentsOfDirectory(atPath: reservations).count) ?? 0
            try #require(fcntl(descriptor, F_SETFL, 0) == 0)
            let rest = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data()
            return (held, Data([first]) + rest)
        }

        let report = try await fixture.run(["clipboard", "get", "--allow-prompt", "--output", pipe, "--json"])
        commandReturned.withLock { $0 = true }
        let consumed = try #require(try await consumer.value, Comment(rawValue: report.message ?? "nothing written"))

        #expect(report.exitStatus == 0, Comment(rawValue: report.message ?? ""))
        #expect(consumed.output == contents)
        #expect(consumed.reservations == 0)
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

/// Records permission prompts instead of opening them.
@MainActor
private final class PromptRecorder {
    private(set) var screenRecordingRequests = 0
    private(set) var postEventRequests = 0

    lazy var service = PermissionsService(dependencies: .init(
        screenRecordingPreflight: { false },
        screenRecordingRequest: { [unowned self] in
            self.screenRecordingRequests += 1
            return true
        },
        screenRecordingEvaluator: ScreenRecordingPermissionChecker(),
        postEventPreflight: { false },
        postEventRequest: { [unowned self] in
            self.postEventRequests += 1
            return true
        }
    ))
}

@MainActor
private final class LaunchCheckApplicationService: StubApplicationService {
    private let guaranteesNoOp: Bool

    init(guaranteesNoOp: Bool) {
        self.guaranteesNoOp = guaranteesNoOp
        super.init(applications: [ServiceApplicationInfo(
            processIdentifier: 89,
            processStartIdentity: 89,
            bundleIdentifier: "com.apple.TextEdit",
            name: "TextEdit"
        )])
    }

    override var supportsSafeBackgroundApplicationLaunchNoOp: Bool {
        self.guaranteesNoOp
    }
}
