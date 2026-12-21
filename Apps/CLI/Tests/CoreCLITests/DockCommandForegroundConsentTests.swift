import Commander
import PeekabooAgentRuntime
import PeekabooAutomation
import PeekabooAutomationKitTestSupport
import PeekabooCore
import Testing
@testable import PeekabooCLI

@MainActor
struct DockCommandForegroundConsentTests {
    @Test
    func `dock launch refuses before dispatch without foreground consent`() async {
        let dock = RecordingDockService()
        var command = DockCommand.LaunchSubcommand()
        command.app = "Finder"

        await #expect(throws: ExitCode.self) {
            try await command.run(using: self.makeRuntime(dock: dock))
        }

        #expect(dock.launchRequests.isEmpty)
    }

    @Test
    func `dock launch cannot verify Safari from a similar running app`() async {
        let dock = RecordingDockService()
        dock.item = DockItem(index: 0, title: "Safari", itemType: .application)
        let applications = FuzzyRunningApplications(applications: [
            ServiceApplicationInfo(
                processIdentifier: 42,
                bundleIdentifier: "com.apple.SafariTechnologyPreview",
                name: "Safari Technology Preview"
            ),
        ])
        var command = DockCommand.LaunchSubcommand()
        command.app = "Safari"
        command.foreground = true
        command.verify = true

        await #expect(throws: ExitCode.self) {
            try await command.run(using: self.makeRuntime(dock: dock, applications: applications))
        }
        #expect(dock.launchRequests == ["Safari"])
        #expect(applications.probes.isEmpty)
    }

    @Test
    func `dock right-click refuses before dispatch without foreground consent`() async {
        let dock = RecordingDockService()
        var command = DockCommand.RightClickSubcommand()
        command.app = "Finder"

        await #expect(throws: ExitCode.self) {
            try await command.run(using: self.makeRuntime(dock: dock))
        }

        #expect(dock.rightClickRequests.isEmpty)
    }

    @Test
    func `dock visibility refuses before dispatch without foreground consent`() async {
        let dock = RecordingDockService()
        var hide = DockCommand.HideSubcommand()
        var show = DockCommand.ShowSubcommand()

        await #expect(throws: ExitCode.self) {
            try await hide.run(using: self.makeRuntime(dock: dock))
        }
        await #expect(throws: ExitCode.self) {
            try await show.run(using: self.makeRuntime(dock: dock))
        }

        #expect(dock.hideRequestCount == 0)
        #expect(dock.showRequestCount == 0)
    }

    @Test
    func `explicit foreground consent dispatches Dock mutations`() async throws {
        let dock = RecordingDockService()
        var launch = DockCommand.LaunchSubcommand()
        launch.app = "Finder"
        launch.foreground = true
        try await launch.run(using: self.makeRuntime(dock: dock))

        var rightClick = DockCommand.RightClickSubcommand()
        rightClick.app = "Finder"
        rightClick.select = "New Window"
        rightClick.foreground = true
        try await rightClick.run(using: self.makeRuntime(dock: dock))

        var hide = DockCommand.HideSubcommand()
        hide.foreground = true
        try await hide.run(using: self.makeRuntime(dock: dock))

        var show = DockCommand.ShowSubcommand()
        show.foreground = true
        try await show.run(using: self.makeRuntime(dock: dock))

        #expect(dock.launchRequests == ["Finder"])
        #expect(dock.rightClickRequests.count == 1)
        #expect(dock.rightClickRequests.first?.appName == "Finder")
        #expect(dock.rightClickRequests.first?.menuItem == "New Window")
        #expect(dock.hideRequestCount == 1)
        #expect(dock.showRequestCount == 1)
    }

    private func makeRuntime(
        dock: RecordingDockService,
        applications: any ApplicationServiceProtocol = ScriptedApplicationInventoryService()
    ) -> CommandRuntime {
        CommandRuntime(
            configuration: .init(verbose: false, jsonOutput: false, logLevel: nil),
            services: ServicesWithDockStub(dock: dock, applications: applications)
        )
    }
}

@MainActor
private final class RecordingDockService: DockServiceProtocol {
    private(set) var launchRequests: [String] = []
    private(set) var rightClickRequests: [(appName: String, menuItem: String?)] = []
    private(set) var hideRequestCount = 0
    private(set) var showRequestCount = 0

    func listDockItems(includeAll _: Bool) async throws -> [DockItem] {
        [self.item]
    }

    func launchFromDock(appName: String) async throws {
        self.launchRequests.append(appName)
    }

    func addToDock(path _: String, persistent _: Bool) async throws {}
    func removeFromDock(appName _: String) async throws {}

    func rightClickDockItem(appName: String, menuItem: String?) async throws {
        self.rightClickRequests.append((appName, menuItem))
    }

    func hideDock() async throws {
        self.hideRequestCount += 1
    }

    func showDock() async throws {
        self.showRequestCount += 1
    }

    func isDockAutoHidden() async -> Bool {
        false
    }

    func findDockItem(name _: String) async throws -> DockItem {
        self.item
    }

    var item = DockItem(
        index: 0,
        title: "Finder",
        itemType: .application,
        isRunning: true,
        bundleIdentifier: "com.apple.finder",
        position: nil,
        size: nil
    )
}

@MainActor
private final class FuzzyRunningApplications: ScriptedApplicationInventoryService {
    private(set) var probes: [String] = []

    override func isApplicationRunning(identifier: String) async throws -> Bool {
        self.probes.append(identifier)
        return self.applications.contains { $0.name.contains(identifier) || $0.bundleIdentifier == identifier }
    }
}

@MainActor
private final class ServicesWithDockStub: ForwardingTestServices {
    let base = PeekabooServices()
    private let stubDock: any DockServiceProtocol

    let applications: any ApplicationServiceProtocol

    init(dock: any DockServiceProtocol, applications: any ApplicationServiceProtocol) {
        self.applications = applications
        self.stubDock = dock
    }

    var dock: any DockServiceProtocol {
        self.stubDock
    }
}
