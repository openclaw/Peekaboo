import AppKit
import Foundation
import Security

#if canImport(Sparkle) && ENABLE_SPARKLE
import Sparkle
#endif

@MainActor
protocol UpdaterProviding: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var isAvailable: Bool { get }
    func checkForUpdates(_ sender: Any?)
}

final class DisabledUpdaterController: UpdaterProviding {
    var automaticallyChecksForUpdates: Bool = false
    let isAvailable: Bool = false
    func checkForUpdates(_: Any?) {}
}

@MainActor
final class RunningBundleUpdateGate {
    enum Refusal: Error {
        case staleBundle
    }

    private let bundleStatus: () -> RunningBundleMonitor.Status
    private let promptForRelaunch: (RunningBundleMonitor.Status) -> Bool
    private let startRelaunchHelper: () throws -> Void
    private let terminate: () -> Void
    private let showRelaunchError: (any Error) -> Void
    private let schedulePrompt: (@escaping @MainActor () -> Void) -> Void
    private var isHandlingStaleBundle = false

    init(
        bundleStatus: @escaping () -> RunningBundleMonitor.Status,
        promptForRelaunch: @escaping (RunningBundleMonitor.Status) -> Bool,
        startRelaunchHelper: @escaping () throws -> Void,
        terminate: @escaping () -> Void,
        showRelaunchError: @escaping (any Error) -> Void,
        schedulePrompt: @escaping (@escaping @MainActor () -> Void) -> Void = RunningBundleUpdateGate
            .performOnMainRunLoop)
    {
        self.bundleStatus = bundleStatus
        self.promptForRelaunch = promptForRelaunch
        self.startRelaunchHelper = startRelaunchHelper
        self.terminate = terminate
        self.showRelaunchError = showRelaunchError
        self.schedulePrompt = schedulePrompt
    }

    nonisolated static func performOnMainRunLoop(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }

    func checkForUpdates(perform: () -> Void) {
        if self.canCheckForUpdates() {
            perform()
        }
    }

    func mayPerformUpdateCheck() throws {
        guard self.canCheckForUpdates() else { throw Refusal.staleBundle }
    }

    private func canCheckForUpdates() -> Bool {
        guard !self.isHandlingStaleBundle else { return false }
        let status = self.bundleStatus()
        guard status != .current else { return true }

        self.isHandlingStaleBundle = true
        self.schedulePrompt { self.presentPrompt(for: status) }
        return false
    }

    private func presentPrompt(for status: RunningBundleMonitor.Status) {
        let shouldRelaunch = self.promptForRelaunch(status)
        guard status == .replaced, shouldRelaunch else {
            self.isHandlingStaleBundle = false
            return
        }
        let latestStatus = self.bundleStatus()
        guard latestStatus == .replaced else {
            self.schedulePrompt { self.presentPrompt(for: latestStatus) }
            return
        }
        do {
            try self.startRelaunchHelper()
        } catch {
            self.showRelaunchError(error)
            self.isHandlingStaleBundle = false
            return
        }
        self.terminate()
    }
}

enum RunningBundleRelaunchHelper {
    static func makeProcess(
        pid: pid_t,
        bundleURL: URL,
        openerPath: String = "/usr/bin/open",
        timeoutSeconds: Int = 60) -> Process
    {
        let script = """
        trap '' HUP
        remaining=$4
        while kill -0 "$1" 2>/dev/null; do
            [ "$remaining" -gt 0 ] || exit 1
            /bin/sleep 1
            remaining=$((remaining - 1))
        done
        exec "$3" "$2"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            script,
            "peekaboo-relaunch",
            String(pid),
            bundleURL.path,
            openerPath,
            String(timeoutSeconds),
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}

#if canImport(Sparkle) && ENABLE_SPARKLE
@MainActor
private final class SparkleUpdaterController: NSObject, UpdaterProviding, SPUUpdaterDelegate {
    private let updateGate: RunningBundleUpdateGate
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: self,
        userDriverDelegate: nil)
    let isAvailable = true

    var automaticallyChecksForUpdates: Bool {
        get { self.controller.updater.automaticallyChecksForUpdates }
        set { self.controller.updater.automaticallyChecksForUpdates = newValue }
    }

    init(monitor: RunningBundleMonitor, automaticallyChecksForUpdates: Bool) {
        let bundleURL = monitor.bundleURL
        self.updateGate = RunningBundleUpdateGate(
            bundleStatus: monitor.status,
            promptForRelaunch: { Self.showBundlePrompt(for: $0, bundleURL: bundleURL) },
            startRelaunchHelper: {
                try RunningBundleRelaunchHelper.makeProcess(
                    pid: ProcessInfo.processInfo.processIdentifier,
                    bundleURL: bundleURL).run()
            },
            terminate: { NSApp.terminate(nil) },
            showRelaunchError: Self.showRelaunchError)
        super.init()
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.controller.startUpdater()
    }

    func checkForUpdates(_ sender: Any?) {
        self.updateGate.checkForUpdates {
            self.controller.checkForUpdates(sender)
        }
    }

    func updater(_: SPUUpdater, mayPerform _: SPUUpdateCheck) throws {
        do {
            try self.updateGate.mayPerformUpdateCheck()
        } catch {
            throw NSError(
                domain: SUSparkleErrorDomain,
                code: Int(SUError.installationCanceledError.rawValue),
                userInfo: [NSLocalizedDescriptionKey: "Peekaboo must be reopened before checking for updates."])
        }
    }

    private static func showBundlePrompt(for status: RunningBundleMonitor.Status, bundleURL: URL) -> Bool {
        let alert = NSAlert()
        switch status {
        case .current:
            return false
        case .replaced:
            alert.messageText = "Relaunch Peekaboo to continue"
            alert.informativeText = "Peekaboo was replaced while it was running. " +
                "Relaunch it before checking for updates."
            alert.addButton(withTitle: "Relaunch")
            alert.addButton(withTitle: "Later")
        case .missing:
            alert.messageText = "Peekaboo has moved"
            alert.informativeText = "Peekaboo can't update because its app is no longer at \(bundleURL.path). " +
                "Quit Peekaboo and open it from its new location."
            alert.addButton(withTitle: "OK")
        case .untrusted:
            alert.messageText = "Peekaboo couldn’t be verified"
            alert.informativeText = "Peekaboo was replaced while it was running, but the app at \(bundleURL.path) " +
                "couldn’t be verified. Quit Peekaboo and reinstall it before opening it again."
            alert.addButton(withTitle: "OK")
        }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn && status == .replaced
    }

    private static func showRelaunchError(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Couldn’t relaunch Peekaboo"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}

private func isDeveloperIDSigned(bundleURL: URL) -> Bool {
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
          let code = staticCode
    else { return false }

    var infoCF: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
          let info = infoCF as? [String: Any],
          let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
          let leaf = certs.first
    else {
        return false
    }

    if let summary = SecCertificateCopySubjectSummary(leaf) as String? {
        return summary.hasPrefix("Developer ID Application:")
    }
    return false
}

@MainActor
func makeUpdaterController(
    launchPolicy: PeekabooAppLaunchPolicy = .current) -> any UpdaterProviding
{
    guard launchPolicy.allowsUpdaterStartup else { return DisabledUpdaterController() }
    let bundle = Bundle.main
    let bundleURL = bundle.bundleURL
    let isBundledApp = bundleURL.pathExtension == "app"
    guard isBundledApp, isDeveloperIDSigned(bundleURL: bundleURL) else { return DisabledUpdaterController() }

    let monitor = RunningBundleMonitor(bundleURL: bundleURL, executableURL: bundle.executableURL)
    let defaults = UserDefaults.standard
    let autoUpdateKey = "autoUpdateEnabled"
    let savedAutoUpdate = (defaults.object(forKey: autoUpdateKey) as? Bool) ?? true
    return SparkleUpdaterController(monitor: monitor, automaticallyChecksForUpdates: savedAutoUpdate)
}
#else
@MainActor
func makeUpdaterController(
    launchPolicy _: PeekabooAppLaunchPolicy = .current) -> any UpdaterProviding
{
    DisabledUpdaterController()
}
#endif
