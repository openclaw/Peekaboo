import AppKit
import Foundation
import PeekabooBridge

struct ManagedBackgroundHostReceipt: Codable, Equatable, Sendable {
    let bundleIdentifier: String
    let bundleVersion: String
    let codeSignatureHash: String

    init?(hostIdentity: PeekabooBridgeHostIdentity) {
        guard let bundleIdentifier = hostIdentity.bundleIdentifier,
              let bundleVersion = hostIdentity.bundleVersion,
              let codeSignatureHash = hostIdentity.codeSignatureHash
        else { return nil }
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.codeSignatureHash = codeSignatureHash
    }
}

private enum ManagedBackgroundHostReceiptError: LocalizedError {
    case missingSignedBuildIdentity

    var errorDescription: String? {
        "The current app has no complete signed build identity"
    }
}

/// Launch-time behavior that keeps deployment-owned Bridge hosts completely unattended.
///
/// Deployment passes one explicit argument for the newly installed app generation. That exact
/// signed build records a receipt so a main-app login registration can preserve unattended mode
/// without making a rolled-back or separately updated bundle inherit it.
struct PeekabooAppLaunchPolicy: Equatable, Sendable {
    static let backgroundBridgeHostArgument = "--background-bridge-host"
    static let interactiveArgument = "--interactive"
    static let managedReceiptDefaultsKey = "peekaboo.managedBackgroundBridgeHostReceipt"

    enum Mode: Equatable, Sendable {
        case interactive
        case backgroundBridgeHost
        case refusedCommandLineInvocation(argument: String)
    }

    enum PresentationIntent: Equatable, Sendable {
        case automatic
        case reopen
        case explicitUser
    }

    enum ReopenDisposition: Equatable, Sendable {
        case ignore
        case activateExistingWindows
        case presentMainWindow
        case ensureInteractiveCoreHost
    }

    let mode: Mode
    private let explicitlyRequestedBackgroundHost: Bool
    private let currentBuildReceipt: ManagedBackgroundHostReceipt?

    init(
        arguments: [String],
        managedReceipt: ManagedBackgroundHostReceipt? = nil,
        currentBuildReceipt: ManagedBackgroundHostReceipt? = nil)
    {
        let launchArguments = arguments.dropFirst()
        let explicitlyRequestedBackgroundHost = launchArguments.contains(Self.backgroundBridgeHostArgument)
        let explicitlyRequestedInteractive = launchArguments.contains(Self.interactiveArgument)
        self.explicitlyRequestedBackgroundHost = explicitlyRequestedBackgroundHost
        self.currentBuildReceipt = currentBuildReceipt
        let offendingArgument = Self.firstCommandLineArgument(in: launchArguments)
        self.mode = if let offendingArgument {
            .refusedCommandLineInvocation(argument: offendingArgument)
        } else if explicitlyRequestedBackgroundHost {
            .backgroundBridgeHost
        } else if explicitlyRequestedInteractive {
            .interactive
        } else if let managedReceipt, managedReceipt == currentBuildReceipt {
            .backgroundBridgeHost
        } else {
            .interactive
        }
    }

    private static func firstCommandLineArgument(in arguments: ArraySlice<String>) -> String? {
        var acceptsCocoaValue = false
        for argument in arguments {
            if argument == Self.backgroundBridgeHostArgument || argument == Self.interactiveArgument ||
                argument.hasPrefix("-psn_")
            {
                acceptsCocoaValue = false
            } else if argument.hasPrefix("--") || ["-V", "-v", "-h", "-j"].contains(argument) {
                return argument
            } else if argument.hasPrefix("-") {
                // Cocoa defaults may carry one value, unlike the app's valueless launch flags.
                acceptsCocoaValue = true
            } else if acceptsCocoaValue {
                acceptsCocoaValue = false
            } else {
                return argument
            }
        }
        return nil
    }

    @MainActor
    static var current: Self {
        let currentBuildReceipt = ManagedBackgroundHostReceipt(hostIdentity: .current())
        let managedReceipt = UserDefaults.standard.data(forKey: Self.managedReceiptDefaultsKey)
            .flatMap { try? JSONDecoder().decode(ManagedBackgroundHostReceipt.self, from: $0) }
        return Self(
            arguments: ProcessInfo.processInfo.arguments,
            managedReceipt: managedReceipt,
            currentBuildReceipt: currentBuildReceipt)
    }

    func persistManagedBackgroundHostReceipt(userDefaults: UserDefaults = .standard) throws {
        guard self.explicitlyRequestedBackgroundHost else { return }
        guard let currentBuildReceipt else {
            throw ManagedBackgroundHostReceiptError.missingSignedBuildIdentity
        }
        let encoded = try JSONEncoder().encode(currentBuildReceipt)
        userDefaults.set(encoded, forKey: Self.managedReceiptDefaultsKey)
    }

    var isBackgroundBridgeHost: Bool {
        self.mode == .backgroundBridgeHost
    }

    func allowsPresentation(_ intent: PresentationIntent) -> Bool {
        !self.isBackgroundBridgeHost || intent == .explicitUser
    }

    var allowsAPIKeyNudge: Bool {
        !self.isBackgroundBridgeHost
    }

    var allowsPermissionsOnboarding: Bool {
        !self.isBackgroundBridgeHost
    }

    var suppressesAutomaticScenePresentation: Bool {
        self.isBackgroundBridgeHost
    }

    var disablesSceneRestoration: Bool {
        self.isBackgroundBridgeHost
    }

    var initialActivationPolicy: NSApplication.ActivationPolicy? {
        self.isBackgroundBridgeHost ? .accessory : nil
    }

    var allowsUpdaterStartup: Bool {
        !self.isBackgroundBridgeHost
    }

    var maximumBridgeOwnershipRetries: Int? {
        self.isBackgroundBridgeHost ? 6 : nil
    }

    var terminatesOnPermanentBridgeFailure: Bool {
        self.isBackgroundBridgeHost
    }

    var connectsCoreHostOnApplicationLaunch: Bool {
        switch self.mode {
        case .interactive, .backgroundBridgeHost:
            true
        case .refusedCommandLineInvocation:
            false
        }
    }

    enum ExplicitWindowPresentation: Equatable, Sendable {
        case environmentOpener
        case appKitHost
    }

    static func shouldOfferAPIKeyNudge(
        allowsNudge: Bool,
        agentModeEnabled: Bool,
        hasValidAPIKey: Bool,
        alreadyShown: Bool,
        windowOpenerAvailable: Bool) -> Bool
    {
        allowsNudge && agentModeEnabled && !hasValidAPIKey && !alreadyShown && windowOpenerAvailable
    }

    static func explicitWindowPresentation(windowOpenerAvailable: Bool) -> ExplicitWindowPresentation {
        windowOpenerAvailable ? .environmentOpener : .appKitHost
    }

    static func shouldOfferPermissionsOnboarding(
        allowsOnboarding: Bool,
        alreadyScheduled: Bool,
        windowOpenerAvailable: Bool) -> Bool
    {
        allowsOnboarding && !alreadyScheduled && windowOpenerAvailable
    }

    static func shouldRetryBridgeStart(
        didWireCoreHost: Bool,
        hasBridgeHost: Bool,
        hasStartTask: Bool) -> Bool
    {
        didWireCoreHost && !hasBridgeHost && !hasStartTask
    }

    func reopenDisposition(
        hasVisibleWindows: Bool,
        activationPolicy: NSApplication.ActivationPolicy) -> ReopenDisposition
    {
        if self.isBackgroundBridgeHost, !hasVisibleWindows {
            return .ignore
        }
        if hasVisibleWindows {
            return .activateExistingWindows
        }
        if activationPolicy == .regular {
            return .presentMainWindow
        }
        return .ensureInteractiveCoreHost
    }
}
