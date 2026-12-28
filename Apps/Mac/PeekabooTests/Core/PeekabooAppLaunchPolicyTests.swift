import AppKit
import PeekabooBridge
import Testing
@testable import Peekaboo

@Suite(.tags(.unit, .fast))
struct PeekabooAppLaunchPolicyTests {
    @Test
    func `ordinary launch remains interactive`() {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"])

        #expect(policy.mode == .interactive)
        #expect(policy.connectsCoreHostOnApplicationLaunch)
        #expect(policy.allowsPresentation(.automatic))
        #expect(policy.allowsPresentation(.reopen))
        #expect(policy.allowsPresentation(.explicitUser))
        #expect(policy.allowsAPIKeyNudge)
        #expect(policy.allowsPermissionsOnboarding)
        #expect(!policy.suppressesAutomaticScenePresentation)
        #expect(!policy.disablesSceneRestoration)
        #expect(policy.initialActivationPolicy == nil)
        #expect(policy.allowsUpdaterStartup)
        #expect(policy.maximumBridgeOwnershipRetries == nil)
        #expect(!policy.terminatesOnPermanentBridgeFailure)
    }

    @Test
    func `background Bridge host launch is unattended and fail closed`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "/Applications/Peekaboo.app/Contents/MacOS/Peekaboo",
            PeekabooAppLaunchPolicy.backgroundBridgeHostArgument,
        ])

        #expect(policy.mode == .backgroundBridgeHost)
        #expect(!policy.allowsPresentation(.automatic))
        #expect(!policy.allowsPresentation(.reopen))
        #expect(policy.allowsPresentation(.explicitUser))
        #expect(!policy.allowsAPIKeyNudge)
        #expect(!policy.allowsPermissionsOnboarding)
        #expect(policy.suppressesAutomaticScenePresentation)
        #expect(policy.disablesSceneRestoration)
        #expect(policy.initialActivationPolicy == .accessory)
        #expect(!policy.allowsUpdaterStartup)
        #expect(policy.maximumBridgeOwnershipRetries == 6)
        #expect(policy.terminatesOnPermanentBridgeFailure)
    }

    @Test
    func `background Bridge host argument must be exact`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "Peekaboo",
            "--background-bridge-host=true",
        ])

        #expect(policy.mode == .refusedCommandLineInvocation(argument: "--background-bridge-host=true"))
    }

    @Test(arguments: [
        ["--interactive"],
        ["-psn_0_123"],
        ["-NSDocumentRevisionsDebugMode", "YES"],
        ["--interactive", "-NSDocumentRevisionsDebugMode", "YES"],
        ["-NSDocumentRevisionsDebugMode", "YES", "--interactive"],
        ["-psn_0_123", "-NSDocumentRevisionsDebugMode", "YES"],
    ])
    func `app and Cocoa launch arguments remain accepted`(arguments: [String]) {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"] + arguments)

        #expect(policy.mode == .interactive)
    }

    @Test(arguments: [
        ["--version"],
        ["--help"],
        ["-V"],
        ["-v"],
        ["-h"],
        ["-j"],
        ["-j", "see"],
        ["see", "--no-elements"],
        ["permissions", "status"],
        ["version"],
    ])
    func `CLI invocation is refused with the first offending argument`(arguments: [String]) {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"] + arguments)

        #expect(policy.mode == .refusedCommandLineInvocation(argument: arguments[0]))
    }

    @Test(
        arguments: ["--background-bridge-host", "--interactive", "-psn_0_123"],
        ["--no-elements", "-V", "-j", "version", "permissions", "see"])
    func `CLI arguments are refused even after accepted flags`(argument: String, cliArgument: String) throws {
        let receipt = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))
        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo", argument, cliArgument],
            managedReceipt: receipt,
            currentBuildReceipt: receipt)

        #expect(policy.mode == .refusedCommandLineInvocation(argument: cliArgument))
    }

    @Test
    func `Cocoa option value does not hide a subsequent CLI command`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "Peekaboo", "-NSDocumentRevisionsDebugMode", "YES", "permissions", "status",
        ])

        #expect(policy.mode == .refusedCommandLineInvocation(argument: "permissions"))
    }

    @Test
    func `short version option overrides matching managed receipt`() throws {
        let receipt = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))
        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo", "-V"],
            managedReceipt: receipt,
            currentBuildReceipt: receipt)

        #expect(policy.mode == .refusedCommandLineInvocation(argument: "-V"))
    }

    @Test
    func `matching managed build receipt restores background mode after login`() throws {
        let receipt = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))

        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo"],
            managedReceipt: receipt,
            currentBuildReceipt: receipt)

        #expect(policy.mode == .backgroundBridgeHost)
    }

    @Test
    func `rolled back build ignores another generation receipt`() throws {
        let managed = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))
        let restored = try #require(self.receipt(bundleVersion: "41", codeSignatureHash: "def456"))

        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo"],
            managedReceipt: managed,
            currentBuildReceipt: restored)

        #expect(policy.mode == .interactive)
    }

    @Test
    func `explicit interactive launch overrides a managed receipt`() throws {
        let receipt = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))

        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo", PeekabooAppLaunchPolicy.interactiveArgument],
            managedReceipt: receipt,
            currentBuildReceipt: receipt)

        #expect(policy.mode == .interactive)
    }

    @Test
    func `explicit background launch persists the exact build receipt`() throws {
        let suiteName = "PeekabooAppLaunchPolicyTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let receipt = try #require(self.receipt(bundleVersion: "42", codeSignatureHash: "abc123"))
        let policy = PeekabooAppLaunchPolicy(
            arguments: ["Peekaboo", PeekabooAppLaunchPolicy.backgroundBridgeHostArgument],
            currentBuildReceipt: receipt)

        try policy.persistManagedBackgroundHostReceipt(userDefaults: defaults)

        let data = try #require(defaults.data(forKey: PeekabooAppLaunchPolicy.managedReceiptDefaultsKey))
        let stored = try JSONDecoder().decode(ManagedBackgroundHostReceipt.self, from: data)
        #expect(stored == receipt)
    }

    @Test
    func `interactive accessory reopen with no windows starts the core host`() {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"])

        #expect(policy.connectsCoreHostOnApplicationLaunch)
        #expect(policy.reopenDisposition(
            hasVisibleWindows: false,
            activationPolicy: .accessory) == .ensureInteractiveCoreHost)
    }

    @Test
    func `background Bridge host still starts the core host on launch`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "Peekaboo",
            PeekabooAppLaunchPolicy.backgroundBridgeHostArgument,
        ])

        #expect(policy.connectsCoreHostOnApplicationLaunch)
        #expect(policy.reopenDisposition(
            hasVisibleWindows: false,
            activationPolicy: .accessory) == .ignore)
    }

    @Test
    func `interactive Dock reopen with no windows presents the main window`() {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"])

        #expect(policy.reopenDisposition(
            hasVisibleWindows: false,
            activationPolicy: .regular) == .presentMainWindow)
    }

    @Test
    func `reopen with visible windows activates them`() {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo"])

        #expect(policy.reopenDisposition(
            hasVisibleWindows: true,
            activationPolicy: .accessory) == .activateExistingWindows)
    }

    @Test
    func `background Bridge host reopen with visible windows activates them`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "Peekaboo",
            PeekabooAppLaunchPolicy.backgroundBridgeHostArgument,
        ])

        #expect(policy.reopenDisposition(
            hasVisibleWindows: true,
            activationPolicy: .accessory) == .activateExistingWindows)
    }

    @Test
    func `API key nudge waits for a window opener`() {
        #expect(PeekabooAppLaunchPolicy.shouldOfferAPIKeyNudge(
            allowsNudge: true,
            agentModeEnabled: true,
            hasValidAPIKey: false,
            alreadyShown: false,
            windowOpenerAvailable: true))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferAPIKeyNudge(
            allowsNudge: true,
            agentModeEnabled: true,
            hasValidAPIKey: false,
            alreadyShown: false,
            windowOpenerAvailable: false))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferAPIKeyNudge(
            allowsNudge: false,
            agentModeEnabled: true,
            hasValidAPIKey: false,
            alreadyShown: false,
            windowOpenerAvailable: true))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferAPIKeyNudge(
            allowsNudge: true,
            agentModeEnabled: true,
            hasValidAPIKey: false,
            alreadyShown: true,
            windowOpenerAvailable: true))
    }

    @Test
    func `permission onboarding waits for the hidden window opener`() {
        #expect(PeekabooAppLaunchPolicy.shouldOfferPermissionsOnboarding(
            allowsOnboarding: true,
            alreadyScheduled: false,
            windowOpenerAvailable: true))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferPermissionsOnboarding(
            allowsOnboarding: true,
            alreadyScheduled: false,
            windowOpenerAvailable: false))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferPermissionsOnboarding(
            allowsOnboarding: false,
            alreadyScheduled: false,
            windowOpenerAvailable: true))
        #expect(!PeekabooAppLaunchPolicy.shouldOfferPermissionsOnboarding(
            allowsOnboarding: true,
            alreadyScheduled: true,
            windowOpenerAvailable: true))
    }

    @Test
    func `Bridge start remains retryable after core host wiring`() {
        #expect(PeekabooAppLaunchPolicy.shouldRetryBridgeStart(
            didWireCoreHost: true,
            hasBridgeHost: false,
            hasStartTask: false))
        #expect(!PeekabooAppLaunchPolicy.shouldRetryBridgeStart(
            didWireCoreHost: false,
            hasBridgeHost: false,
            hasStartTask: false))
        #expect(!PeekabooAppLaunchPolicy.shouldRetryBridgeStart(
            didWireCoreHost: true,
            hasBridgeHost: true,
            hasStartTask: false))
        #expect(!PeekabooAppLaunchPolicy.shouldRetryBridgeStart(
            didWireCoreHost: true,
            hasBridgeHost: false,
            hasStartTask: true))
    }

    @Test
    func `windowless explicit windows use the AppKit host`() {
        #expect(PeekabooAppLaunchPolicy.explicitWindowPresentation(windowOpenerAvailable: false) == .appKitHost)
        #expect(PeekabooAppLaunchPolicy.explicitWindowPresentation(windowOpenerAvailable: true) == .environmentOpener)
    }

    @Test
    @MainActor
    func `AppKit host windows keep the Inspector and Sessions identifiers`() {
        let inspector = InteractiveWindowHost.makeWindow(
            identifier: InteractiveWindowHost.inspectorIdentifier,
            title: "Inspector",
            size: NSSize(width: 450, height: 700),
            contentView: NSView(frame: .zero))
        #expect(inspector.identifier?.rawValue == "inspector")
        #expect(inspector.title == "Inspector")

        let sessions = InteractiveWindowHost.makeWindow(
            identifier: AgentSessionUI.mainWindowIdentifier,
            title: AgentSessionUI.mainWindowTitle,
            size: NSSize(width: 900, height: 700),
            contentView: NSView(frame: .zero))
        #expect(sessions.identifier?.rawValue == AgentSessionUI.mainWindowIdentifier)
        #expect(AgentSessionUI.identifiesSessionWindow(
            identifier: sessions.identifier?.rawValue,
            title: sessions.title))
    }

    @Test
    func `CLI invocation does not start the GUI core host`() {
        let policy = PeekabooAppLaunchPolicy(arguments: ["Peekaboo", "--help"])

        #expect(!policy.connectsCoreHostOnApplicationLaunch)
    }

    @Test
    @MainActor
    func `hidden settings helper is suppressed synchronously when attached`() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: [.titled],
            backing: .buffered,
            defer: false)
        let contentView = HiddenWindowContentView(frame: window.contentView?.bounds ?? .zero)

        window.contentView = contentView

        #expect(window.identifier?.rawValue == "hidden-settings-helper")
        #expect(window.title.isEmpty)
        #expect(window.isExcludedFromWindowsMenu)
        #expect(window.alphaValue == 0)
        #expect(window.ignoresMouseEvents)
        #expect(window.collectionBehavior.contains(.transient))
        #expect(!window.isVisible)
    }

    @Test
    @MainActor
    func `background Bridge host does not start an unavailable updater`() {
        let policy = PeekabooAppLaunchPolicy(arguments: [
            "Peekaboo",
            PeekabooAppLaunchPolicy.backgroundBridgeHostArgument,
        ])

        let updater = makeUpdaterController(launchPolicy: policy)

        #expect(!updater.isAvailable)
        #expect(!updater.automaticallyChecksForUpdates)
    }

    private func receipt(bundleVersion: String, codeSignatureHash: String) -> ManagedBackgroundHostReceipt? {
        ManagedBackgroundHostReceipt(hostIdentity: PeekabooBridgeHostIdentity(
            processIdentifier: 123,
            processStartIdentity: 456,
            bundleIdentifier: "boo.peekaboo.mac",
            bundleShortVersion: "4.0.1",
            bundleVersion: bundleVersion,
            codeSignatureHash: codeSignatureHash))
    }
}
