import AppKit
import Darwin
import KeyboardShortcuts
import Observation
import os.log
import PeekabooAutomationKit
import PeekabooBridge
import PeekabooCore
import SwiftUI
import Tachikoma

@main
struct PeekabooApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    private let launchPolicy = PeekabooAppLaunchPolicy.current

    private var settings: PeekabooSettings {
        self.appDelegate.settings
    }

    private var sessionStore: SessionStore {
        self.appDelegate.sessionStore
    }

    private var permissions: Permissions {
        self.appDelegate.permissions
    }

    private var agent: PeekabooAgent {
        self.appDelegate.agent
    }

    @AppStorage("inspectorWindowRequested") private var inspectorRequested = false

    private let logger = Logger(subsystem: "boo.peekaboo.app", category: "PeekabooApp")

    var body: some Scene {
        @Bindable var settings = self.appDelegate.settings

        // Hidden window to make Settings work in MenuBarExtra apps
        // This is a workaround for FB10184971
        WindowGroup("HiddenWindow") {
            HiddenWindowView()
                .task {
                    self.appDelegate.windowOpener = { windowId in
                        Task { @MainActor in
                            guard windowId != AgentSessionUI.mainWindowIdentifier ||
                                AgentSessionUI.isAvailable(agentModeEnabled: settings.agentModeEnabled)
                            else { return }
                            self.openWindow(id: windowId)
                        }
                    }
                    await self.appDelegate.startCoreHost()
                    self.appDelegate.maybeShowAPIKeyNudge()
                }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 64, height: 64)
        .windowStyle(.hiddenTitleBar)
        .commandsRemoved() // Remove from File menu

        WindowGroup("Peekaboo Sessions", id: "main") {
            if AgentSessionUI.isAvailable(agentModeEnabled: settings.agentModeEnabled) {
                SessionMainWindow()
                    .environment(settings)
                    .environment(self.sessionStore)
                    .environment(self.permissions)
                    .environment(self.agent)
                    .onReceive(NotificationCenter.default.publisher(for: .startNewSession)) { _ in
                        _ = self.sessionStore.createSession(title: "New Session")
                    }
                    .onAppear {
                        if let window = NSApp.keyWindow {
                            window.identifier = NSUserInterfaceItemIdentifier(AgentSessionUI.mainWindowIdentifier)
                        }
                    }
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear {
                        self.appDelegate.dismissAgentSessionUI()
                    }
            }
        }
        .windowResizability(.automatic)
        .defaultSize(width: 900, height: 700)
        // Sessions are explicit-user-only in every launch mode. Restoring the scene on an ordinary
        // app/login launch used to reopen it without consent and could steal focus.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        WindowGroup("Inspector", id: "inspector") {
            if self.inspectorRequested {
                InspectorWindow()
                    .environment(self.settings)
                    .environment(self.permissions)
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear {
                        self.logger.info("Inspector window created but not yet requested")
                    }
            }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 450, height: 700)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultLaunchBehavior(self.launchPolicy.suppressesAutomaticScenePresentation ? .suppressed : .automatic)
        .restorationBehavior(self.launchPolicy.disablesSceneRestoration ? .disabled : .automatic)

        Settings {
            SettingsWindow(updater: self.appDelegate.updaterController)
                .environment(self.settings)
                .environment(self.permissions)
                .environment(self.appDelegate.visualizerCoordinator ?? VisualizerCoordinator())
                .onAppear {
                    if self.appDelegate.visualizerCoordinator == nil {
                        self.logger.error("VisualizerCoordinator not initialized in AppDelegate")
                    }
                }
        }
    }
}

// MARK: - App Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "boo.peekaboo.app", category: "App")
    private let launchPolicy: PeekabooAppLaunchPolicy
    private var statusBarController: StatusBarController?
    private let automationTargetTracker = AutomationTargetTracker()
    let updaterController: any UpdaterProviding
    var windowOpener: ((String) -> Void)?
    private var hostedWindows: [String: NSWindow] = [:]
    private var bridgeHost: PeekabooBridgeHost?
    private var bridgeStartTask: Task<Void, Never>?
    private let terminationGate = ProcessTerminationGate()
    private var terminationSignalSource: ProcessTerminationSignalSource?
    private var didReceiveTerminationSignal = false
    private var didSchedulePermissionsOnboarding = false
    private var didStartCoreHost = false

    let services: PeekabooServices
    let settings: PeekabooSettings
    let sessionStore: SessionStore
    let permissions: Permissions
    let agent: PeekabooAgent

    var visualizerCoordinator: VisualizerCoordinator?
    private var visualizerEventReceiver: VisualizerEventReceiver?
    private var didConnectDockIconManager = false
    private var didConnectVisualizerSettings = false
    private var didSetupKeyboardShortcuts = false
    private var didSetupNotificationObservers = false
    private var didObserveAgentMode = false

    override init() {
        if case let .refusedCommandLineInvocation(argument) = PeekabooAppLaunchPolicy(
            arguments: CommandLine.arguments).mode
        {
            let message =
                "Peekaboo.app is the GUI/Bridge host and cannot handle CLI argument \(argument.debugDescription). " +
                "Use the separate peekaboo CLI binary from Homebrew or the release tarball " +
                "peekaboo-macos-universal.tar.gz; the app bundle executable must not be used as the CLI.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(EX_USAGE)
        }
        try? ScreenCaptureKitOwnerLease.registerCurrentProcessCapability()
        ScreenCaptureKitOwnerLease.beginCurrentProcessCapabilityPreparation()
        let launchPolicy = PeekabooAppLaunchPolicy.current
        self.launchPolicy = launchPolicy
        self.updaterController = makeUpdaterController(launchPolicy: launchPolicy)
        let services = PeekabooServices(
            snapshotManager: InMemorySnapshotManager(
                options: .init(copyArtifactsOnStore: true),
                desktopMutationWatermarkStore: DesktopMutationWatermarkStore()))
        let settings = PeekabooSettings()
        let sessionStore = SessionStore()
        let permissions = Permissions()
        self.services = services
        self.settings = settings
        self.sessionStore = sessionStore
        self.permissions = permissions
        self.agent = PeekabooAgent(
            settings: settings,
            sessionStore: sessionStore,
            services: services)
        super.init()
    }

    func applicationWillFinishLaunching(_: Notification) {
        do {
            try self.launchPolicy.persistManagedBackgroundHostReceipt()
        } catch {
            self.handlePermanentBridgeStartFailure(
                "Could not persist managed background-host identity: \(error.localizedDescription)")
            return
        }
        if let activationPolicy = self.launchPolicy.initialActivationPolicy {
            NSApp.setActivationPolicy(activationPolicy)
        }
    }

    func applicationDidFinishLaunching(_: Notification) {
        self.installTerminationSignalSource()
        self.logger.info("Peekaboo launching...")
        NSLog("PeekabooApp: applicationDidFinishLaunching")

        if self.launchPolicy.isBackgroundBridgeHost {
            DockIconManager.shared.setBackgroundBridgeHostMode(true)
        }

        self.visualizerCoordinator = VisualizerCoordinator()
        if let coordinator = self.visualizerCoordinator {
            self.visualizerEventReceiver = VisualizerEventReceiver(visualizerCoordinator: coordinator)
        }

        if self.launchPolicy.connectsCoreHostOnApplicationLaunch {
            self.connectCoreHostIfNeeded()
            Task { await self.startCoreHost() }
        }
    }

    func startCoreHost() async {
        self.connectCoreHostIfNeeded()
        await self.permissions.check()
        self.maybeShowPermissionsOnboardingIfNeeded()
    }

    private func connectCoreHostIfNeeded() {
        if !self.didStartCoreHost {
            self.didStartCoreHost = true
            self.services.installAgentRuntimeDefaults()
            self.settings.connectServices(self.services)
            self.configureTachikomaWithSettings()
            self.connectToState()
            return
        }

        if PeekabooAppLaunchPolicy.shouldRetryBridgeStart(
            didWireCoreHost: true,
            hasBridgeHost: self.bridgeHost != nil,
            hasStartTask: self.bridgeStartTask != nil)
        {
            self.startBridgeHost(services: self.services)
        }
    }

    private func configureTachikomaWithSettings() {
        self.settings.credentialCoordinator.reload()
        if self.settings.ollamaBaseURL != "http://localhost:11434" {
            TachikomaConfiguration.current.setBaseURL(
                self.settings.ollamaBaseURL,
                for: .ollama)
        }
    }

    private func connectToState() {
        if self.statusBarController == nil {
            self.statusBarController = StatusBarController(
                agent: self.agent,
                sessionStore: self.sessionStore,
                permissions: self.permissions,
                settings: self.settings,
                automationTargetTracker: self.automationTargetTracker,
                updater: self.updaterController)
        }

        if !self.didConnectDockIconManager {
            DockIconManager.shared.setBackgroundBridgeHostMode(self.launchPolicy.isBackgroundBridgeHost)
            DockIconManager.shared.connectToSettings(self.settings)
            self.didConnectDockIconManager = true
        }

        if !self.didConnectVisualizerSettings, let coordinator = self.visualizerCoordinator {
            coordinator.connectSettings(self.settings)
            self.didConnectVisualizerSettings = true
        }

        if !self.didSetupKeyboardShortcuts {
            self.setupKeyboardShortcuts()
            self.didSetupKeyboardShortcuts = true
        }

        if !self.didSetupNotificationObservers {
            self.setupNotificationObservers()
            self.didSetupNotificationObservers = true
        }

        if !self.didObserveAgentMode {
            self.didObserveAgentMode = true
            self.observeAgentMode()
        }

        self.updateAgentSessionUIVisibility()

        if self.bridgeHost == nil, self.bridgeStartTask == nil {
            self.startBridgeHost(services: self.services)
        }
    }

    func maybeShowAPIKeyNudge() {
        let apiKeyNudgeKey = "peekaboo.agentAPIKeyNudgeShown"
        guard PeekabooAppLaunchPolicy.shouldOfferAPIKeyNudge(
            allowsNudge: self.launchPolicy.allowsAPIKeyNudge,
            agentModeEnabled: self.settings.agentModeEnabled,
            hasValidAPIKey: self.settings.hasValidAPIKey,
            alreadyShown: UserDefaults.standard.bool(forKey: apiKeyNudgeKey),
            windowOpenerAvailable: self.windowOpener != nil)
        else { return }
        UserDefaults.standard.set(true, forKey: apiKeyNudgeKey)
        self.showMainWindow(intent: .automatic)
    }

    func maybeShowPermissionsOnboardingIfNeeded() {
        guard PeekabooAppLaunchPolicy.shouldOfferPermissionsOnboarding(
            allowsOnboarding: self.launchPolicy.allowsPermissionsOnboarding,
            alreadyScheduled: self.didSchedulePermissionsOnboarding,
            windowOpenerAvailable: self.windowOpener != nil)
        else { return }
        self.didSchedulePermissionsOnboarding = true

        let seenVersion = UserDefaults.standard.integer(forKey: permissionsOnboardingVersionKey)
        let hasSeen = UserDefaults.standard.bool(forKey: permissionsOnboardingSeenKey)
        switch PeekabooPermissionOnboardingPolicy.decision(
            seenVersion: seenVersion,
            hasSeen: hasSeen,
            hasRequiredPermissions: self.permissions.hasAllPermissions)
        {
        case .skip:
            return
        case .markComplete:
            UserDefaults.standard.set(true, forKey: permissionsOnboardingSeenKey)
            UserDefaults.standard.set(
                PeekabooPermissionOnboardingPolicy.currentVersion,
                forKey: permissionsOnboardingVersionKey)
            return
        case .show:
            break
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            PermissionsOnboardingController.shared.show(permissions: self.permissions)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false // Menu bar app stays running
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        self.logger.info("Deferring application termination until Bridge ownership is released")
        switch self.terminationGate.begin(
            shutdown: { [weak self] in
                await self?.stopBridgeHostForTermination()
            },
            reply: { shouldTerminate in
                sender.reply(toApplicationShouldTerminate: shouldTerminate)
            })
        {
        case .terminateNow:
            return .terminateNow
        case .terminateLater:
            return .terminateLater
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        switch self.launchPolicy.reopenDisposition(
            hasVisibleWindows: flag,
            activationPolicy: NSApp.activationPolicy())
        {
        case .ignore:
            break
        case .activateExistingWindows:
            NSApp.activate(ignoringOtherApps: true)
        case .presentMainWindow:
            self.showMainWindow(intent: .reopen)
        case .ensureInteractiveCoreHost:
            Task { await self.startCoreHost() }
        }
        return false
    }

    func applicationWillTerminate(_: Notification) {
        self.terminationSignalSource?.cancel()
        self.terminationSignalSource = nil
        self.statusBarController?.removeStatusItem()
        self.statusBarController = nil
    }

    private func installTerminationSignalSource() {
        guard self.terminationSignalSource == nil else { return }
        self.terminationSignalSource = ProcessTerminationSignalSource(signals: [SIGTERM]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.didReceiveTerminationSignal else { return }
                self.didReceiveTerminationSignal = true
                self.logger.info("Received SIGTERM; releasing Bridge ownership before process exit")
                await self.stopBridgeHostForTermination()
                Darwin.exit(EXIT_SUCCESS)
            }
        }
    }

    private func stopBridgeHostForTermination() async {
        let bridgeStartTask = self.bridgeStartTask
        bridgeStartTask?.cancel()
        await bridgeStartTask?.value
        self.bridgeStartTask = nil

        guard let bridgeHost = self.bridgeHost else { return }
        _ = await bridgeHost.stop()
        await bridgeHost.waitUntilFullyStopped()
        self.bridgeHost = nil
        self.logger.info("Bridge ownership released; application termination may continue")
    }

    // MARK: - Window Management

    func showMainWindow(intent: PeekabooAppLaunchPolicy.PresentationIntent = .explicitUser) {
        guard self.launchPolicy.allowsPresentation(intent) else {
            self.logger.info("Ignoring main window request in background Bridge host mode")
            return
        }
        guard AgentSessionUI.isAvailable(agentModeEnabled: self.settings.agentModeEnabled) else {
            self.logger.info("Ignoring main window request because agent mode is disabled")
            self.dismissAgentSessionUI()
            return
        }

        self.logger.info("showMainWindow called")

        DockIconManager.shared.prepareForPresentation()

        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async {
            guard AgentSessionUI.isAvailable(agentModeEnabled: self.settings.agentModeEnabled) else {
                self.dismissAgentSessionUI()
                return
            }

            self.logger.info("Looking for existing main window...")

            if let existingWindow = NSApp.windows.first(where: {
                $0.identifier?.rawValue == AgentSessionUI.mainWindowIdentifier
            }) {
                self.logger.info("Found existing main window by identifier, bringing to front")
                existingWindow.makeKeyAndOrderFront(nil)
                return
            }

            if let existingWindow = NSApp.windows.first(where: { $0.title == AgentSessionUI.mainWindowTitle }) {
                self.logger.info("Found existing main window by title, bringing to front")
                existingWindow.makeKeyAndOrderFront(nil)
                return
            }

            self.logger.info("No existing main window found, creating new one")
            self.openWindow(id: AgentSessionUI.mainWindowIdentifier)
        }
    }

    func showSettings() {
        guard self.launchPolicy.allowsPresentation(.explicitUser) else { return }
        SettingsOpener.openSettings()
    }

    func showInspector() {
        guard self.launchPolicy.allowsPresentation(.explicitUser) else {
            self.logger.info("Ignoring Inspector request in background Bridge host mode")
            return
        }
        self.logger.info("showInspector called")

        UserDefaults.standard.set(true, forKey: "inspectorWindowRequested")

        self.openWindow(id: "inspector")
    }

    private func openWindow(id: String) {
        guard id != AgentSessionUI.mainWindowIdentifier ||
            AgentSessionUI.isAvailable(agentModeEnabled: self.settings.agentModeEnabled)
        else {
            self.dismissAgentSessionUI()
            return
        }

        self.logger.info("openWindow called with id: \(id)")

        DockIconManager.shared.prepareForPresentation()

        if let existing = InteractiveWindowHost.existingWindow(identifier: id) {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        switch PeekabooAppLaunchPolicy.explicitWindowPresentation(windowOpenerAvailable: self.windowOpener != nil) {
        case .environmentOpener:
            self.logger.info("Using windowOpener to open window: \(id)")
            self.windowOpener?(id)
        case .appKitHost:
            self.logger.info("WindowOpener not available, presenting AppKit host for: \(id)")
            self.presentAppKitHostedWindow(id: id)
        }

        NSApp.activate(ignoringOtherApps: true)
    }

    private func presentAppKitHostedWindow(id: String) {
        switch id {
        case InteractiveWindowHost.inspectorIdentifier:
            let rootView = InspectorWindow()
                .environment(self.settings)
                .environment(self.permissions)
            let window = InteractiveWindowHost.makeWindow(
                identifier: id,
                title: "Inspector",
                size: NSSize(width: 450, height: 700),
                contentView: NSHostingView(rootView: rootView))
            self.hostedWindows[id] = window
            window.makeKeyAndOrderFront(nil)
        case AgentSessionUI.mainWindowIdentifier:
            let rootView = SessionMainWindow()
                .environment(self.settings)
                .environment(self.sessionStore)
                .environment(self.permissions)
                .environment(self.agent)
            let window = InteractiveWindowHost.makeWindow(
                identifier: id,
                title: AgentSessionUI.mainWindowTitle,
                size: NSSize(width: 900, height: 700),
                contentView: NSHostingView(rootView: rootView))
            self.hostedWindows[id] = window
            window.makeKeyAndOrderFront(nil)
        default:
            NotificationCenter.default.post(name: .openWindow(id: id), object: nil)
        }
    }

    // MARK: - Notifications

    private func setupNotificationObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.handleShowInspector),
            name: .showInspector,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.handleOpenMainWindow),
            name: .openMainWindow,
            object: nil)
    }

    @objc private func handleOpenMainWindow() {
        self.showMainWindow(intent: .explicitUser)
    }

    private func observeAgentMode() {
        withObservationTracking {
            _ = self.settings.agentModeEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateAgentSessionUIVisibility()
                self.observeAgentMode()
            }
        }
    }

    private func updateAgentSessionUIVisibility() {
        guard !AgentSessionUI.isAvailable(agentModeEnabled: self.settings.agentModeEnabled) else { return }
        self.dismissAgentSessionUI()
    }

    func dismissAgentSessionUI() {
        self.statusBarController?.dismissAgentUI()

        for window in NSApp.windows where AgentSessionUI.identifiesSessionWindow(
            identifier: window.identifier?.rawValue,
            title: window.title)
        {
            window.close()
        }
    }

    @objc private func handleShowInspector() {
        self.logger.info("Received ShowInspector notification")
        UserDefaults.standard.set(true, forKey: "inspectorWindowRequested")
        self.showInspector()
    }

    // MARK: - Keyboard Shortcuts

    private func setupKeyboardShortcuts() {
        KeyboardShortcuts.onKeyDown(for: .togglePopover) { [weak self] in
            self?.logger.info("Global shortcut triggered: togglePopover")
            self?.statusBarController?.togglePopover()
        }

        KeyboardShortcuts.onKeyDown(for: .showMainWindow) { [weak self] in
            self?.logger.info("Global shortcut triggered: showMainWindow")
            self?.showMainWindow()
        }

        KeyboardShortcuts.onKeyDown(for: .showInspector) { [weak self] in
            self?.logger.info("Global shortcut triggered: showInspector")
            self?.showInspector()
        }
    }

    private func startBridgeHost(services: PeekabooServices) {
        let allowlistedTeams = PeekabooBridgeConstants.trustedReleaseTeamIDs
        let automationActivityObserver = self.makeAutomationActivityObserver()

        self.logger.info("Starting Peekaboo Bridge at \(PeekabooBridgeConstants.peekabooSocketPath, privacy: .public)")
        self.bridgeStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.bridgeStartTask = nil }
            var retryDelay = Duration.milliseconds(250)
            var ownershipRetryCount = 0
            while !Task.isCancelled {
                do {
                    self.bridgeHost = try await PeekabooBridgeBootstrap.startHostChecked(
                        services: services,
                        hostKind: .gui,
                        socketPath: PeekabooBridgeConstants.peekabooSocketPath,
                        allowlistedTeams: allowlistedTeams,
                        allowlistedBundles: PeekabooBridgeConstants.guiClientBundleIdentifiers,
                        automationActivityObserver: automationActivityObserver,
                        allowedOperations: PeekabooBridgeOperation.remoteDefaultAllowlist,
                        hostCapabilities: self.launchPolicy.isBackgroundBridgeHost
                            ? [PeekabooBridgeHostCapability.backgroundBridgeHost]
                            : [])
                    return
                } catch PeekabooBridgeHostError.socketAlreadyOwned {
                    ownershipRetryCount += 1
                    if let retryLimit = self.launchPolicy.maximumBridgeOwnershipRetries,
                       ownershipRetryCount >= retryLimit
                    {
                        self.handlePermanentBridgeStartFailure(
                            "Bridge socket remained owned after \(ownershipRetryCount) attempts")
                        return
                    }
                    self.logger.info(
                        "Peekaboo Bridge socket is busy; retrying after legacy host migration")
                    do {
                        try await Task.sleep(for: retryDelay)
                    } catch {
                        return
                    }
                    retryDelay = min(retryDelay * 2, .seconds(5))
                } catch {
                    self.logger
                        .error("Failed to start Peekaboo Bridge: \(error.localizedDescription, privacy: .public)")
                    self.handlePermanentBridgeStartFailure(error.localizedDescription)
                    return
                }
            }
        }
    }

    private func handlePermanentBridgeStartFailure(_ description: String) {
        guard self.launchPolicy.terminatesOnPermanentBridgeFailure else { return }
        self.logger.fault(
            "Background Bridge host cannot become ready; terminating: \(description, privacy: .public)")
        Darwin.exit(EXIT_FAILURE)
    }

    private func makeAutomationActivityObserver() -> @Sendable (pid_t) -> Void {
        let tracker = self.automationTargetTracker
        return { [weak tracker] processIdentifier in
            Task { @MainActor in
                tracker?.recordActivity(pid: processIdentifier)
            }
        }
    }

    // MARK: - Public Access
}
