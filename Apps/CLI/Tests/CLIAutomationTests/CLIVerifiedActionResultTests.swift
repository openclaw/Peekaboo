import CoreGraphics
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooCLI
@testable import PeekabooCore

@MainActor
@Suite(.serialized, .tags(.safe))
struct CLIVerifiedActionResultTests {
    @Test
    func `verified menu bar click preserves an outcome without observed change evidence`() async throws {
        let preFocusApp = ServiceApplicationInfo(
            processIdentifier: 7,
            processStartIdentity: 70,
            bundleIdentifier: "com.apple.finder",
            name: "Finder"
        )
        let menuOwner = ServiceApplicationInfo(
            processIdentifier: 42,
            processStartIdentity: 420,
            bundleIdentifier: "com.apple.controlcenter",
            name: "Control Center"
        )
        let applications = StubApplicationService(applications: [preFocusApp])
        let menu = OutcomeStubMenuService(menusByApp: [:])
        menu.actionOutcome = Self.dispatchedOutcome
        menu.actionTargetIdentity = try Self.processTarget()
        menu.menuBarItems = [MenuBarItemInfo(
            title: "Wi-Fi",
            index: 0,
            bundleIdentifier: menuOwner.bundleIdentifier,
            ownerName: menuOwner.name,
            rawOwnerPID: menuOwner.processIdentifier
        )]
        menu.menuBarClickResult = PeekabooCore.ClickResult(
            elementDescription: "Wi-Fi",
            location: CGPoint(x: 100, y: 10)
        )
        menu.actionCompleted = { applications.applications = [menuOwner] }
        let services = TestServicesFactory.makePeekabooServices(
            applications: applications,
            menu: menu
        )

        let result = try await InProcessCommandRunner.run(
            ["menubar", "click", "Wi-Fi", "--foreground", "--verify", "--json", "--no-remote"],
            services: services
        )

        let object = try Self.jsonObject(result.stdout)
        let projection = try #require(object["outcome"] as? [String: Any])
        let data = try #require(object["data"] as? [String: Any])
        #expect(result.exitStatus == 0)
        #expect(object["effect"] as? String == "unverifiable")
        #expect(projection["state"] as? String == "dispatched_unverified")
        #expect(projection["route"] as? String == "bridge")
        #expect(projection["dispatched_unit_count"] as? Int == 1)
        #expect(data["verified"] as? Bool == true)
        try Self.expectProcessTarget(in: object)
    }

    enum VerificationFailure: CaseIterable {
        case unavailableFrontmost, otherInstance, unavailableWindow
    }

    @Test(arguments: VerificationFailure.allCases)
    func `menu bar verification failure preserves dispatched outcome and target`(
        failure: VerificationFailure
    ) async throws {
        let owner = ServiceApplicationInfo(
            processIdentifier: 42, processStartIdentity: 420,
            bundleIdentifier: "com.apple.controlcenter", name: "Control Center"
        )
        let applications = VerificationFailureApplicationService(applications: [owner])
        let windows = VerificationFailureWindowService(windowsByApp: [:])
        let menu = OutcomeStubMenuService(menusByApp: [:])
        menu.actionOutcome = Self.dispatchedOutcome
        menu.actionTargetIdentity = try Self.processTarget()
        menu.menuBarItems = [MenuBarItemInfo(
            title: "Wi-Fi",
            index: 0,
            bundleIdentifier: "com.apple.controlcenter",
            ownerName: "Control Center",
            rawOwnerPID: 42
        )]
        menu.menuBarClickResult = PeekabooCore.ClickResult(
            elementDescription: "Wi-Fi",
            location: CGPoint(x: 100, y: 10)
        )
        menu.actionCompleted = {
            switch failure {
            case .unavailableFrontmost:
                applications.failFrontmostLookup = true
            case .otherInstance:
                applications.applications = [ServiceApplicationInfo(
                    processIdentifier: 43, processStartIdentity: 430,
                    bundleIdentifier: owner.bundleIdentifier, name: owner.name
                )]
            case .unavailableWindow:
                windows.failFocusedLookup = true
            }
        }
        let services = TestServicesFactory.makePeekabooServices(
            applications: applications,
            windows: windows,
            menu: menu
        )

        let result = try await InProcessCommandRunner.run(
            ["menubar", "click", "Wi-Fi", "--foreground", "--verify", "--json", "--no-remote"],
            services: services
        )

        let object = try Self.jsonObject(result.stdout)
        let projection = try #require(object["outcome"] as? [String: Any])
        let error = try #require(object["error"] as? [String: Any])
        #expect(result.exitStatus == 1)
        #expect(projection["state"] as? String == "dispatched_unverified")
        #expect(error["retry_safe"] as? Bool == false)
        #expect(error["mutation_dispatched"] as? Bool == true)
        try Self.expectProcessTarget(in: object)
    }

    @Test
    func `verified Dock launch preserves an outcome without observed change evidence`() async throws {
        let app = ServiceApplicationInfo(
            processIdentifier: 42,
            processStartIdentity: 420,
            bundleIdentifier: "com.example.fixture",
            name: "Fixture"
        )
        let dock = OutcomeStubDockService(items: [
            DockItem(
                index: 0,
                title: "Fixture",
                itemType: .application,
                bundleIdentifier: app.bundleIdentifier
            ),
        ])
        dock.actionOutcome = Self.dispatchedOutcome
        dock.actionTargetIdentity = try Self.processTarget()
        try dock.selectLaunchTile(selector: "Fixture", bundleIdentifier: app.bundleIdentifier)
        let services = TestServicesFactory.makePeekabooServices(
            applications: StubApplicationService(applications: [app]),
            dock: dock
        )

        let result = try await InProcessCommandRunner.run(
            ["dock", "launch", "Fixture", "--foreground", "--verify", "--json", "--no-remote"],
            services: services
        )

        let object = try Self.jsonObject(result.stdout)
        let projection = try #require(object["outcome"] as? [String: Any])
        #expect(result.exitStatus == 0)
        #expect(object["effect"] as? String == "unverifiable")
        #expect(projection["state"] as? String == "dispatched_unverified")
        #expect(projection["route"] as? String == "bridge")
        #expect(projection["dispatched_unit_count"] as? Int == 1)
        try Self.expectProcessTarget(in: object)
    }

    @Test(arguments: [false, true])
    func `Dock launch rejects a replaced or missing tile after dispatch`(removed: Bool) async throws {
        let dock = try Self.safariDock(selector: "Safari", bundleIdentifier: "com.apple.SafariTechnologyPreview")
        dock.removeItemsAfterLaunch = removed
        let preview = ServiceApplicationInfo(
            processIdentifier: 73,
            bundleIdentifier: "com.apple.SafariTechnologyPreview",
            name: "Safari Technology Preview"
        )
        let safari = ServiceApplicationInfo(
            processIdentifier: 74,
            bundleIdentifier: "com.apple.Safari",
            name: "Safari"
        )
        let services = TestServicesFactory.makePeekabooServices(
            applications: StubApplicationService(applications: [preview, safari]),
            dock: dock
        )

        let result = try await InProcessCommandRunner.run(
            ["dock", "launch", "Safari", "--foreground", "--verify", "--json", "--no-remote"],
            services: services
        )
        let object = try Self.jsonObject(result.stdout)
        let projection = try #require(object["outcome"] as? [String: Any])
        let error = try #require(object["error"] as? [String: Any])
        #expect(result.exitStatus == 1)
        #expect(projection["state"] as? String == "dispatched_unverified")
        #expect(error["retry_safe"] as? Bool == false)
        #expect(error["mutation_dispatched"] as? Bool == true)
        #expect(dock.launchCalls == ["Safari"])
        try Self.expectProcessTarget(in: object)
    }

    @Test
    func `Dock launch waits past a fuzzy match for the selected bundle`() async throws {
        let dock = try Self.safariDock(selector: "Saf", bundleIdentifier: "com.apple.Safari")
        dock.findItemError = CancellationError()
        let applications = DelayedSafariService(applications: [])
        let services = TestServicesFactory.makePeekabooServices(applications: applications, dock: dock)
        let result = try await InProcessCommandRunner.run(
            ["dock", "launch", "Saf", "--foreground", "--verify", "--json", "--no-remote"],
            services: services
        )

        let object = try Self.jsonObject(result.stdout)
        let projection = try #require(object["outcome"] as? [String: Any])
        let data = try #require(object["data"] as? [String: Any])
        #expect(result.exitStatus == 0)
        #expect(applications.lookups == ["com.apple.Safari", "com.apple.Safari"])
        #expect(data["app"] as? String == "Safari")
        #expect(projection["state"] as? String == "dispatched_unverified")
        #expect(object["effect"] as? String == "unverifiable")
        try Self.expectProcessTarget(in: object)
    }

    private static func safariDock(selector: String, bundleIdentifier: String) throws -> OutcomeStubDockService {
        let dock = OutcomeStubDockService(items: [
            DockItem(index: 3, title: "Safari", itemType: .application, bundleIdentifier: bundleIdentifier),
        ])
        dock.actionOutcome = Self.dispatchedOutcome
        dock.actionTargetIdentity = try Self.processTarget()
        try dock.selectLaunchTile(selector: selector, bundleIdentifier: "com.apple.Safari")
        return dock
    }

    private static let dispatchedOutcome = DesktopActionOutcome.dispatchedUnverified(
        route: .bridge,
        delivery: .init(mechanism: .accessibilityAction, mode: .foreground),
        evidence: .deliveryAccepted,
        unitCount: .one
    )

    private static func processTarget() throws -> DesktopTargetIdentity {
        try DesktopTargetIdentity(processIdentity: ApplicationProcessIdentity(
            processIdentifier: 42,
            processStartIdentity: 420
        ))
    }

    private static func expectProcessTarget(in object: [String: Any]) throws {
        let target = try #require(object["target_identity"] as? [String: Any])
        #expect(target["kind"] as? String == "process")
        #expect(target["pid"] as? Int == 42)
        #expect(target["process_start_identity_decimal"] as? String == "420")
    }

    private static func jsonObject(_ output: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
    }
}

@MainActor
private final class VerificationFailureApplicationService: StubApplicationService {
    var failFrontmostLookup = false

    override func getFrontmostApplication() async throws -> ServiceApplicationInfo {
        if self.failFrontmostLookup {
            throw CancellationError()
        }
        return try await super.getFrontmostApplication()
    }
}

@MainActor
private final class VerificationFailureWindowService: StubWindowService {
    var failFocusedLookup = false

    override func getFocusedWindow() async throws -> ServiceWindowInfo? {
        if self.failFocusedLookup {
            throw TestStubError.unimplemented(#function)
        }
        return ServiceWindowInfo(windowID: 7, title: "Before", bounds: CGRect(x: 0, y: 0, width: 200, height: 100))
    }
}

@MainActor
private final class DelayedSafariService: StubApplicationService {
    private(set) var lookups: [String] = []

    override func findApplication(identifier: String) async throws -> ServiceApplicationInfo {
        self.lookups.append(identifier)
        let preview = self.lookups.count == 1
        return ServiceApplicationInfo(
            processIdentifier: preview ? 73 : 74,
            bundleIdentifier: preview ? "com.apple.SafariTechnologyPreview" : "com.apple.Safari",
            name: preview ? "Safari Technology Preview" : "Safari"
        )
    }
}
