import Commander
import Foundation
import PeekabooCore
import PeekabooFoundation

@MainActor
struct CaptureLiveCommand: ApplicationResolvable, ErrorHandlingCommand, OutputFormattable, RuntimeOptionsConfigurable,
InjectedRuntimeBackedCommand {
    var app: String?
    var pid: Int32?
    var mode: String?
    var windowTitle: String?
    var windowIndex: Int?
    var screenIndex: Int?
    var region: String?
    var captureFocus: LiveCaptureFocus = .background
    var captureEngine: String?

    var duration: CLIDuration?
    var idleFps: Double?
    var activeFps: Double?
    var threshold: Double?
    var heartbeat: CLIDuration?
    var quiet: CLIDuration?
    var highlightChanges = false
    var maxFrames: Int?
    var maxMb: Int?
    var resolutionCap: Double?
    var diffStrategy: String?
    var diffBudget: CLIDuration?

    var path: String?
    var autoclean: CLIDuration?
    var videoOut: String?

    @RuntimeStorage var runtime: CommandRuntime?
    var runtimeOptions = CommandRuntimeOptions()
    var captureMutationDispatched = false

    func withCaptureFocusMutation(_ operation: () async throws -> Void) async rethrows {
        try await self.resolvedRuntime.withCaptureFocusMutation(operation)
    }

    mutating func run(using runtime: CommandRuntime) async throws {
        self.runtime = runtime
        self.logger.setJsonOutputMode(self.jsonOutput)
        self.logger.operationStart("capture_live", metadata: ["mode": self.mode ?? "auto"])

        do {
            try runtime.requireCompatibleHost()
            // The capture service performs the authoritative permission check inside
            // the serialized capture transaction; an extra CLI-side SCK probe can race
            // with concurrent screenshot commands and report transient TCC denial.
            let scope = try await resolveScope()
            let options = try buildOptions()
            let enginePreference = try CaptureCommandOptionParser.enginePreference(
                cliValue: self.captureEngine,
                configuredValue: self.resolvedRuntime.configuration.captureEnginePreference,
                kind: scope.kind,
                gateOwner: self.services.screenCapture.captureTransactionGateOwner,
                supportsEngineScope: self.services.screenCapture is any EngineAwareScreenCaptureServiceProtocol
            )
            if scope.kind == .window, let identifier = scope.applicationIdentifier {
                _ = try await focusIfNeeded(
                    appIdentifier: identifier,
                    windowID: scope.windowId,
                    windowMutationIdentity: scope.windowMutationIdentity
                )
            }
            let outputDir = try resolveOutputDirectory()
            let deps = WatchCaptureDependencies(
                screenCapture: services.screenCapture,
                screenService: self.services.screens,
                frameSource: nil
            )
            let config = WatchCaptureConfiguration(
                scope: scope,
                options: options,
                outputRoot: outputDir,
                autoclean: WatchAutocleanConfig(
                    minutes: self.autoclean.map { Int(($0.seconds / 60).rounded()) } ?? 120,
                    managed: self.path == nil
                ),
                sourceKind: .live,
                videoIn: nil,
                videoOut: CaptureCommandPathResolver.filePath(from: self.videoOut),
                keepAllFrames: false
            )
            let session = WatchCaptureSession(dependencies: deps, configuration: config)
            let runSession: @MainActor @Sendable () async throws -> CaptureSessionResult = {
                try await session.run()
            }
            let result: CaptureSessionResult = if let enginePreference,
                                                  let engineAware = services.screenCapture
                                                  as? any EngineAwareScreenCaptureServiceProtocol {
                try await engineAware.withCaptureEngine(enginePreference, operation: runSession)
            } else {
                try await runSession()
            }
            output(result)
            self.logger.operationComplete(
                "capture_live",
                success: true,
                metadata: ["frames_kept": result.stats.framesKept]
            )
        } catch {
            handleError(error)
            self.logger.operationComplete(
                "capture_live",
                success: false,
                metadata: ["error": error.localizedDescription]
            )
            throw ExitCode(1)
        }
    }
}
