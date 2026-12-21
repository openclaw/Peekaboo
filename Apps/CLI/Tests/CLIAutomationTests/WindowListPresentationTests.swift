import Commander
import CoreGraphics
import Foundation
import Testing
@testable import PeekabooCLI
@testable import PeekabooCore

@MainActor
@Suite(.serialized, .tags(.safe))
struct WindowListPresentationTests {
    @Test(arguments: [false, true])
    func `text lists distinguish off-screen windows from minimized windows`(groupBySpace: Bool) async throws {
        let arguments = ["window", "list", "--pid", "42", "--no-remote"] +
            (groupBySpace ? ["--group-by-space"] : [])
        let result = try await InProcessCommandRunner.runWithOwnedRuntime(arguments, services: Self.services())

        #expect(result.exitStatus == 0)
        let lines = result.stdout.split(separator: "\n")
        let hidden = try #require(lines.first { $0.contains("\"Hidden fixture\"") })
        let minimized = try #require(lines.first { $0.contains("\"Minimized fixture\"") })
        let visible = try #require(lines.first { $0.contains("\"Visible fixture\"") })
        #expect(hidden.contains("[3]"))
        #expect(!hidden.contains("[minimized]"))
        #expect(minimized.contains("[7]"))
        #expect(minimized.contains("[minimized]"))
        #expect(!visible.contains("[minimized]"))
        #expect(result.stdout.contains("Position: (100, 200)"))
        #expect(result.stdout.contains("Size: 800x600"))
    }

    @Test(arguments: [nil, "PID:42", "pid:42", " \tPiD:42\n", "PID:00042"] as [String?])
    func `JSON keeps the same owner and window inventory for equivalent PID aliases`(alias: String?) async throws {
        let services = Self.services()
        let applications = try #require(services.applications as? StubApplicationService)
        let result = try await InProcessCommandRunner.runWithOwnedRuntime(
            ["window", "list", "--pid", "42", "--no-remote", "--json"] +
                (alias.map { ["--app", $0] } ?? []),
            services: services
        )
        #expect(result.exitStatus == 0)
        let object = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let data = try #require(object["data"] as? [String: Any])
        let windows = try #require(data["windows"] as? [[String: Any]])
        let target = try #require(data["target_application_info"] as? [String: Any])
        #expect(target["pid"] as? Int == 42)
        #expect(windows.map { $0["window_id"] as? Int } == [903, 907, 909])
        #expect(applications.findApplicationRequests == [
            alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "PID:42",
        ])
        #expect(windows.map { $0["is_on_screen"] as? Bool } == [false, false, true])
        #expect(windows.map { $0["window_index"] as? Int } == [3, 7, 9])
        for window in windows {
            #expect(Set(window.keys) == [
                "window_title",
                "window_id",
                "window_index",
                "bounds",
                "is_on_screen",
                "layer"
            ])
        }
    }

    @Test
    func `native listing resolves once and keeps the owner indexes and warnings from that enumeration`() async throws {
        let applications = RelaunchingApplicationService(applications: [Self.editor])
        let services = TestServicesFactory.makePeekabooServices(
            applications: applications,
            windows: WindowManagementService(applicationService: applications)
        )
        let result = try await InProcessCommandRunner.runWithOwnedRuntime(Self.listArguments, services: services)
        let response = try JSONDecoder().decode(
            CodableJSONResponse<WindowListData>.self,
            from: Data(result.stdout.utf8)
        )

        #expect(result.exitStatus == 0)
        #expect(applications.findApplicationRequests == ["Editor"])
        #expect(response.data.target_application_info.pid == 42)
        #expect(response.data.windows.map(\.window_id) == [942])
        #expect(response.data.windows.map(\.window_index) == [7])
        #expect(response.data.inventory_completeness == "partial")
        #expect(response.data.inventory_warnings == ["AX enumeration incomplete"])
    }

    @Test(arguments: [(Int32(84), UInt64(7)), (42, 8)])
    func `split providers refuse changed owners even on filtered rows`(pid: Int32, start: UInt64) async throws {
        let windows = RecordingWindowService(windowsByApp: [:])
        windows.rows = [
            Self.document.withMutationIdentityForTesting(),
            ServiceWindowInfo(
                windowID: 98,
                title: "Overlay",
                bounds: CGRect(x: 0, y: 0, width: 10, height: 10)
            ).withMutationIdentityForTesting(ownerProcessIdentifier: pid, ownerProcessStartIdentity: start),
        ]
        let result = try await Self.list(using: windows)

        #expect(windows.targets == [.application("PID:42")])
        #expect(result.exitStatus == 1)
        let response = try JSONDecoder().decode(JSONResponse.self, from: Data(result.stdout.utf8))
        #expect(!response.success)
        #expect(response.error?.code == "SNAPSHOT_STALE")
    }

    @Test(arguments: [false, true])
    func `PID pinned inventories preserve empty and receiptless partial results`(empty: Bool) async throws {
        let windows = RecordingWindowService(windowsByApp: [:])
        windows.rows = empty ? [] : [Self.document]
        let result = try await Self.list(using: windows)
        let response = try JSONDecoder().decode(
            CodableJSONResponse<WindowListData>.self,
            from: Data(result.stdout.utf8)
        )

        #expect(windows.targets == [.application("PID:42")])
        #expect(result.exitStatus == 0)
        #expect(response.data.target_application_info.pid == 42)
        #expect(response.data.windows.count == (empty ? 0 : 1))
        #expect(response.data.inventory_completeness == "partial")
        #expect(response.data.inventory_warnings == ["Legacy inventory"])
    }

    private static let editor = ServiceApplicationInfo(
        processIdentifier: 42,
        processStartIdentity: 7,
        bundleIdentifier: nil,
        name: "Editor"
    )
    private static let document = ServiceWindowInfo(
        windowID: 97,
        title: "Document",
        bounds: CGRect(x: 0, y: 0, width: 800, height: 600)
    )
    private static let listArguments = ["window", "list", "--app", "Editor", "--no-remote", "--json"]

    private static func list(using windows: RecordingWindowService) async throws -> CommandRunResult {
        let services = TestServicesFactory.makePeekabooServices(
            applications: StubApplicationService(applications: [Self.editor]),
            windows: windows
        )
        return try await InProcessCommandRunner.runWithOwnedRuntime(self.listArguments, services: services)
    }

    @Test(arguments: ["PID:42", "pid:42", " \tPiD:42\n", "PID:00042"])
    func `redundant PID aliases still refuse window mutation before lookup`(alias: String) async throws {
        let services = Self.services()
        let applications = try #require(services.applications as? StubApplicationService)
        let windows = try #require(services.windows as? StubWindowService)
        let failure = try #require(await #expect(throws: ValidationError.self) {
            try await InProcessCommandRunner.runWithOwnedRuntime(
                ["window", "move", "--app", alias, "--pid", "42", "--x", "10", "--y", "20", "--json", "--no-remote"],
                services: services
            )
        })
        #expect(String(describing: failure) == "Use either --app or --pid, not both.")
        #expect(applications.findApplicationRequests.isEmpty)
        #expect(windows.moveCalls.isEmpty)
    }

    private static func services() -> PeekabooServices {
        let application = ServiceApplicationInfo(
            processIdentifier: 42,
            processStartIdentity: 7,
            bundleIdentifier: "dev.peekaboo.fixture",
            name: "Window fixture"
        )
        let states = [
            (title: "Hidden fixture", index: 3, minimized: false, onScreen: false),
            (title: "Minimized fixture", index: 7, minimized: true, onScreen: false),
            (title: "Visible fixture", index: 9, minimized: false, onScreen: true),
        ]
        let windows = states.map { state in
            ServiceWindowInfo(
                windowID: 900 + state.index,
                title: state.title,
                bounds: CGRect(x: 100, y: 200, width: 800, height: 600),
                isMinimized: state.minimized,
                index: state.index,
                isOnScreen: state.onScreen
            )
        }
        return TestServicesFactory.makePeekabooServices(
            applications: StubApplicationService(applications: [application]),
            windows: StubWindowService(windowsByApp: ["PID:42": windows])
        )
    }
}

private final class RecordingWindowService: StubWindowService {
    var rows: [ServiceWindowInfo] = []
    var targets: [WindowTarget] = []

    override func windowMutationInventory(
        target: WindowTarget
    ) async throws -> DesktopTargetPlanning.Inventory<ServiceWindowInfo> {
        self.targets.append(target)
        return .partial(self.rows, warnings: ["Legacy inventory"])
    }
}

private final class RelaunchingApplicationService: StubApplicationService, WindowListOwnerProviding {
    override func listWindows(
        for appIdentifier: String,
        timeout: Float?
    ) async throws -> UnifiedToolOutput<ServiceWindowListData> {
        if !self.findApplicationRequests.isEmpty {
            self.applications = [ServiceApplicationInfo(
                processIdentifier: 84,
                processStartIdentity: 7,
                bundleIdentifier: nil,
                name: "Editor"
            )]
        }
        let owner = try await self.findApplication(identifier: appIdentifier)
        let window = ServiceWindowInfo(
            windowID: 900 + Int(owner.processIdentifier),
            title: "Document",
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            index: 7
        ).withMutationIdentityForTesting(ownerProcessIdentifier: owner.processIdentifier)
        return UnifiedToolOutput(
            data: ServiceWindowListData(windows: [window], targetApplication: owner),
            summary: .init(brief: "One window", status: .partial, counts: ["windows": 1]),
            metadata: .init(duration: 0, warnings: ["AX enumeration incomplete"])
        )
    }
}
