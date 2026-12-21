import Commander
import Foundation
import PeekabooBridge
import PeekabooFoundation

extension DaemonCommand {
    @MainActor
    struct Stop: OutputFormattable, RuntimeOptionsConfigurable, InjectedRuntimeBackedCommand {
        nonisolated(unsafe) static var commandDescription: CommandDescription {
            MainActorCommandDescription.describe {
                CommandDescription(
                    commandName: "stop",
                    abstract: "Stop the Peekaboo daemon"
                )
            }
        }

        var bridgeSocket: String?

        @Option(name: .customLong("wait"), help: "Daemon shutdown wait (bare values are milliseconds; default 12s)")
        var wait: CLIDuration = .seconds(TimeInterval(DaemonControlClient.defaultShutdownWaitSeconds))

        var waitSeconds: TimeInterval {
            self.wait.seconds
        }

        @RuntimeStorage var runtime: CommandRuntime?
        var runtimeOptions = CommandRuntimeOptions()

        mutating func run(using runtime: CommandRuntime) async throws {
            self.runtime = runtime
            self.bridgeSocket = DaemonLaunchPolicy.explicitDaemonSocketPath(
                bridgeSocket: self.bridgeSocket,
                environment: ProcessInfo.processInfo.environment
            )
            let targets = try await DaemonControlResolver.targets(explicitSocket: self.bridgeSocket)

            try await self.stop(targets)

            let stopped = PeekabooDaemonStatus(running: false)
            self.output(stopped) {
                DaemonStatusPrinter.render(status: stopped)
            }
        }

        func stop(_ targets: [DaemonControlTarget]) async throws {
            if targets.contains(where: { $0.status.mode == nil }) {
                throw PeekabooError.operationError(message: "Connected host does not support daemon stop")
            }

            for target in targets where target.status.supportsConditionalStop == true {
                guard DaemonControlClient.supportsSafeMigration(target.status) else {
                    throw DaemonControlClient.missingStopIdentity
                }
            }

            for target in targets {
                guard try await target.client.stopAndWait(
                    waitSeconds: self.waitSeconds,
                    expectedPID: target.status.pid,
                    requireIdentityMatch: target.status.supportsConditionalStop == true
                )
                else {
                    throw PeekabooError.operationError(message: "Daemon refused stop request")
                }
            }
        }
    }
}

extension DaemonCommand.Stop: AsyncRuntimeCommand {}

@MainActor
extension DaemonCommand.Stop: CommanderBindableCommand {
    mutating func applyCommanderValues(_ values: CommanderBindableValues) throws {
        self.bridgeSocket = values.singleOption("bridge-socket")
        if let wait = try values.decodeOption("wait", as: CLIDuration.self) {
            self.wait = wait
        }
    }
}
