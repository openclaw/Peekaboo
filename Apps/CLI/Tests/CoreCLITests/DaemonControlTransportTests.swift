import Darwin
import Foundation
import PeekabooBridge
import PeekabooBridgeTestSupport
import Synchronization
import Testing
@testable import PeekabooCLI

@MainActor
@Suite(.serialized, .tags(.safe))
struct DaemonControlTransportTests {
    @Test
    func `readiness deadline covers both handshake and status requests`() async throws {
        let peer = try ScriptedBridgePeer(scripts: [
            [.delay(seconds: 0.3), .respond(.handshake(Self.handshake))],
            [.delay(seconds: 0.3), .respond(.daemonStatus(.init(running: true, pid: 42, mode: .manual)))],
        ])
        do {
            _ = try await DaemonLaunchPolicy.launchDaemon(
                socketPath: peer.socketPath,
                arguments: ["30"],
                timeout: 0.5,
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                logHandle: .nullDevice
            )
            Issue.record("A response after the shared readiness deadline must not be accepted")
        } catch let error as DaemonLaunchPolicy.DaemonLaunchError {
            guard case let .timedOut(_, _, lastProbeError, _) = error else {
                await peer.stop()
                Issue.record("Expected readiness timeout, got \(error)")
                return
            }
            #expect(lastProbeError != nil)
        } catch {
            await peer.stop()
            throw error
        }
        await peer.stop()
    }

    @Test
    func `untrusted historical host cannot block foreground browser inventory`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake)])
        defer { Task { await peer.stop() } }
        let untrustedPath = peer.socketPath
        let currentPath = "/tmp/daemon-bbbbbbbbbbbbbbbb.sock"
        var probed: [String] = []
        let targets = try await DaemonControlResolver.validatedHistoricalTargets(
            socketPaths: [untrustedPath, currentPath]
        ) { client in
            probed.append(client.socketPath)
            if client.socketPath == untrustedPath {
                // The test executable has no trusted release signature, just like a stale development daemon.
                let untrusted = PeekabooBridgeClient(
                    socketPath: client.socketPath, trustedHostTeamIDs: ["FWJYW4S8P8"]
                )
                _ = try await untrusted.handshake(client: .init(
                    bundleIdentifier: nil, teamIdentifier: nil, processIdentifier: getpid()
                ))
                Issue.record("Unsigned historical host was accepted")
                return nil
            }
            return PeekabooDaemonStatus(
                running: true,
                pid: 123,
                mode: .auto,
                bridge: .init(
                    socketPath: currentPath,
                    hostKind: .onDemand,
                    allowedOperations: [.daemonStatus, .daemonStop]
                ),
                supportsConditionalStop: true
            )
        }
        #expect(probed == [untrustedPath, currentPath])
        #expect(targets.map(\.client.socketPath) == [currentPath])
    }

    @Test(arguments: [PeekabooBridgeErrorCode.timeout, .unauthorizedClient, .internalError])
    func `historical inventory retains failures from authenticated hosts`(code: PeekabooBridgeErrorCode) async {
        let failure = PeekabooBridgeErrorEnvelope(code: code, message: "Authenticated host refused")
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await DaemonControlResolver.validatedHistoricalTargets(
                socketPaths: ["/tmp/daemon-aaaaaaaaaaaaaaaa.sock"]
            ) { _ in throw failure }
        }
        #expect(error?.code == code)
    }

    @Test
    func `wire error cannot opt an authenticated historical host out of inventory`() async throws {
        let forged = Data(
            #"""
            {"code":"unauthorizedClient","message":"forged","context":"connectedHostAuthentication",
             "isLocalHostAuthenticationFailure":true}
            """#
                .utf8
        )
        let remoteError = try JSONDecoder().decode(PeekabooBridgeErrorEnvelope.self, from: forged)
        await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await DaemonControlResolver.validatedHistoricalTargets(
                socketPaths: ["/tmp/daemon-aaaaaaaaaaaaaaaa.sock"]
            ) { _ in throw remoteError }
        }
    }

    @Test
    func `daemon probe failure cannot become confirmed absence`() async throws {
        let peer = try ScriptedBridgePeer(steps: [.idle(seconds: 1)])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.05)
        await #expect(throws: (any Error).self) {
            _ = try await client.fetchStatus()
        }
        await peer.stop()
        #expect(await peer.acceptedConnectionCount == 1)
    }

    @Test(arguments: [PeekabooBridgeErrorCode.timeout, .unauthorizedClient, .internalError])
    func `control resolution preserves probe failures in JSON output`(code: PeekabooBridgeErrorCode) async throws {
        let peer = try ScriptedBridgePeer(responses: [.error(.init(code: code, message: "Fixture probe failure"))])
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await DaemonControlResolver.targets(explicitSocket: peer.socketPath)
        }
        await peer.stop()
        let failure = try #require(error)
        #expect(failure.code == code)
        let output = try await captureStandardOutputText { handleGenericError(
            failure,
            jsonOutput: true,
            logger: Logger.shared
        ) }
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        #expect(envelope["success"] as? Bool == false)
        #expect(envelope["data"] is NSNull)
        let expectedMessage = code == .unauthorizedClient
            ? PeekabooBridgeSigningDiagnostics.appendingUnsignedBuildHint(to: "Fixture probe failure")
            : "Fixture probe failure"
        #expect(failure.message == expectedMessage)
        #expect((envelope["error"] as? [String: Any])?["message"] as? String == expectedMessage)
    }

    @Test(arguments: [false, true])
    func `failed status response after handshake is not absence`(close: Bool) async throws {
        let peer = try ScriptedBridgePeer(scripts: [
            [.respond(.handshake(Self.handshake))],
            close ? [.close] : [.idle(seconds: 1)],
        ])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        await #expect(throws: (any Error).self) { _ = try await client.fetchStatus() }
        await peer.stop()
        #expect(await peer.acceptedConnectionCount == 2)
    }

    @Test
    func `missing socket remains legitimate absence`() async throws {
        let path = "/tmp/pb-absent-\(UUID().uuidString).sock"
        #expect(try await DaemonControlClient(socketPath: path).fetchStatus() == nil)
        #expect(try await DaemonControlResolver.targets(explicitSocket: path).isEmpty)
    }

    @Test(arguments: [false, true])
    func `confirmed stopped and non daemon endpoints preserve control semantics`(gui: Bool) async throws {
        let response: PeekabooBridgeResponse = gui
            ? .error(.init(code: .operationNotSupported, message: "Not a daemon"))
            : .daemonStatus(.init(running: false))
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), response])
        let targets = try await DaemonControlResolver.targets(explicitSocket: peer.socketPath)
        await peer.stop()
        #expect(targets.count == (gui ? 1 : 0))
        if let target = targets.first {
            #expect(target.status.running)
            #expect(target.status.mode == nil)
            #expect(!DaemonControlClient.isControllableDaemonStatus(target.status))
            #expect(DaemonControlPlanner.startAction(
                targets: targets,
                explicitSocket: peer.socketPath,
                defaultSocketPath: peer.socketPath,
                buildScopedSocketPath: nil
            ) == .rejectIncompatible(socketPath: peer.socketPath))
        }
        #expect(await peer.acceptedConnectionCount == 2)
    }

    @Test
    func `failed probe never authorizes an on demand launch`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.error(.init(code: .timeout, message: "Fixture timeout"))])
        defer { try? FileManager.default.removeItem(at: DaemonPaths.daemonStartupLockURL(socketPath: peer.socketPath)) }
        var launches = 0
        await #expect(throws: (any Error).self) {
            _ = try await DaemonLaunchPolicy
                .startOnDemandDaemon(socketPath: peer.socketPath, environment: [:]) { _, _, _ in
                    launches += 1
                    throw CancellationError()
                }
        }
        await peer.stop()
        #expect(launches == 0)
    }

    @Test
    func `failed daemon inventory cannot become an empty mutation barrier`() async {
        var options = CommandRuntimeOptions()
        options.requiresCallerDesktopMutationBarrier = true
        let failure = PeekabooBridgeErrorEnvelope(code: .timeout, message: "Fixture inventory unavailable")
        let dependencies = RuntimeHostResolver.Dependencies(
            makeLocalServices: { _ in fatalError("A failed inventory must not construct local services") },
            claimScreenCaptureKitOwner: { fatalError("This fixture must not claim native capture ownership") },
            inspectScreenCaptureKitOwner: { nil },
            remoteCandidatePlan: { _, _ in throw failure }
        )

        let result = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await RuntimeHostResolver.resolveServices(
                options: options, environment: [:], configurationInput: nil, dependencies: dependencies
            )
        }
        #expect(result?.code == .timeout)
    }

    @Test
    func `replacement cleanup cannot confirm exit after a failed probe`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.error(.init(code: .timeout, message: "Fixture timeout"))])
        let replacement = DaemonLaunchPolicy.LaunchResult(
            status: .init(running: true, pid: getpid(), mode: .auto), processID: getpid()
        )
        #expect(await DaemonLaunchPolicy.stopReplacement(
            client: DaemonControlClient(socketPath: peer.socketPath), replacement: replacement
        ) == false)
        await peer.stop()
        #expect(await peer.acceptedConnectionCount == 1)
    }

    @Test(arguments: [false, true])
    func `stop waits for confirmed absence and preserves unresolved probe errors`(probeFails: Bool) async throws {
        let scripts: [[ScriptedBridgePeer.Step]] = [
            [.respond(.handshake(Self.handshake))], [.respond(.bool(true))],
        ] +
            (probeFails ? [[.respond(.error(.init(code: .timeout, message: "Fixture timeout"))), .idle(seconds: 2)]] :
                [])
        let peer = try ScriptedBridgePeer(scripts: scripts)
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        if probeFails {
            await #expect(throws: (any Error).self) {
                _ = try await client.stopAndWait(waitSeconds: 1, expectedPID: nil)
            }
        } else {
            #expect(try await client.stopAndWait(waitSeconds: 1, expectedPID: nil))
        }
        await peer.stop()
    }

    @Test(arguments: [nil, 0, -1] as [pid_t?])
    func `conditional stop requires a positive PID before connecting`(pid: pid_t?) async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(true)])
        let client = DaemonControlClient(socketPath: peer.socketPath)
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(waitSeconds: 0, expectedPID: pid, requireIdentityMatch: true)
        }
        await peer.stop()
        #expect(error?.code == .invalidRequest)
        #expect(await peer.acceptedConnectionCount == 0)
        #expect(await peer.requests.isEmpty)
    }

    @Test(arguments: [false, true])
    func `manual stop uses legacy requests only for hosts without conditional support`(
        conditional: Bool
    ) async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(true)])
        let target = DaemonControlTarget(
            client: DaemonControlClient(socketPath: peer.socketPath),
            status: .init(running: true, mode: .manual, supportsConditionalStop: conditional),
            role: .explicit
        )
        let command = try DaemonCommand.Stop.parse([])
        if conditional {
            let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
                try await command.stop([target])
            }
            await peer.stop()
            #expect(error?.code == .invalidRequest)
            #expect(await peer.acceptedConnectionCount == 0)
            return
        }
        try await command.stop([target])
        await peer.stop()
        let data = try #require(await peer.requests.last)
        let stop = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeRequest.self, from: data)
        guard case .daemonStop = stop else {
            Issue.record("Expected a legacy daemon stop")
            return
        }
    }

    @Test(arguments: [false, true])
    func `shutdown deadline covers stalled handshake and late status`(lateStatus: Bool) async throws {
        let probe: [[ScriptedBridgePeer.Step]] = lateStatus ? [
            [.respond(.handshake(Self.handshake))],
            [.delay(seconds: 0.8), .respond(.daemonStatus(.init(running: false)))],
        ] : [[.idle(seconds: 10)]]
        let peer = try await self.expectShutdownProbeTimeout(probe)
        #expect(await peer.acceptedConnectionCount == (lateStatus ? 4 : 3))
        let data = try #require(await peer.requests.last)
        let request = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeRequest.self, from: data)
        switch (lateStatus, request) {
        case (false, .handshake), (true, .daemonStatus):
            break
        default:
            Issue.record("The shutdown probe timed out on the wrong request")
        }
    }

    @Test
    func `shutdown deadline is shared by handshake and status`() async throws {
        // A delayed handshake can consume the entire budget before the status connection opens.
        _ = try await self.expectShutdownProbeTimeout([
            [.delay(seconds: 0.4), .respond(.handshake(Self.handshake))],
            [.delay(seconds: 0.4), .respond(.daemonStatus(.init(running: false)))],
        ])
    }

    private func expectShutdownProbeTimeout(_ probe: [[ScriptedBridgePeer.Step]]) async throws -> ScriptedBridgePeer {
        let peer = try ScriptedBridgePeer(scripts: [
            [.respond(.handshake(Self.handshake))], [.respond(.bool(true))],
        ] + probe)
        let client = DaemonControlClient(socketPath: peer.socketPath)
        let command = try DaemonCommand.Stop.parse(["--wait", "500ms"])
        let start = ContinuousClock.now
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(waitSeconds: command.waitSeconds, expectedPID: nil)
        }
        let elapsed = start.duration(to: .now)
        await peer.stop()
        #expect(error?.code == .timeout)
        #expect(error?.message.contains("accepted stop request") == false)
        #expect(elapsed >= .milliseconds(450))
        #expect(elapsed < .seconds(5))
        return peer
    }

    @Test
    func `shutdown retry sleep respects a fractional wait`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(true)])
        let client = DaemonControlClient(socketPath: peer.socketPath)
        let command = try DaemonCommand.Stop.parse(["--wait", "10125ms"])
        let clock = ManualShutdownClock(sleepOvershoot: .milliseconds(9800))
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(
                waitSeconds: command.waitSeconds,
                expectedPID: 42,
                clock: clock,
                processHasTerminated: { _ in false }
            )
        }
        await peer.stop()
        #expect(error?.code == .timeout)
        #expect(error?.message.contains("accepted stop request") == true)
        #expect(clock.sleeps == [.milliseconds(200), .milliseconds(125)])
    }

    @Test
    func `probe cut off by the deadline keeps the last confirmed shutdown state`() async throws {
        let peer = try ScriptedBridgePeer(scripts: [
            [.respond(.handshake(Self.handshake))], [.respond(.bool(true))],
            [.respond(.handshake(Self.handshake))], [.respond(.daemonStatus(.init(running: true, mode: .manual)))],
            [.idle(seconds: 10)],
        ])
        let client = DaemonControlClient(socketPath: peer.socketPath)
        let clock = ManualShutdownClock(sleepOvershoot: .seconds(9))
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(waitSeconds: 10, expectedPID: 42, clock: clock)
        }
        await peer.stop()
        #expect(await peer.acceptedConnectionCount >= 4)
        #expect(error?.code == .timeout)
        #expect(error?.message.contains("accepted stop request") == true)
    }

    @Test(arguments: [false, true])
    func `accepted conditional stop requires confirmed process termination`(terminated: Bool) async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(true)])
        let client = DaemonControlClient(socketPath: peer.socketPath)
        let operation = {
            try await client.stopAndWait(
                waitSeconds: 10,
                expectedPID: 42,
                requireIdentityMatch: true,
                clock: ManualShutdownClock(sleepOvershoot: .milliseconds(9800)),
                processHasTerminated: { pid in
                    #expect(pid == 42)
                    return terminated
                }
            )
        }
        if terminated {
            #expect(try await operation())
        } else {
            let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) { try await operation() }
            #expect(error?.code == .timeout)
            #expect(error?.message.contains("accepted stop request") == true)
        }
        await peer.stop()
        let requests = await peer.requests
        #expect(requests.count == 2)
        let stop = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeRequest.self, from: requests[1])
        guard case let .daemonStopIf(request) = stop else {
            Issue.record("Conditional stop lost its expected PID")
            return
        }
        #expect(request.expectedPID == 42)
    }

    @Test
    func `accepted stop deadline is TIMEOUT rather than a refusal in JSON`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(true)])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(waitSeconds: 0, expectedPID: nil)
        }
        await peer.stop()
        let failure = try #require(error)
        #expect(failure.code == .timeout)
        let output = try await captureStandardOutputText { handleGenericError(
            failure, jsonOutput: true, logger: Logger.shared
        ) }
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        let detail = try #require(envelope["error"] as? [String: Any])
        #expect(envelope["success"] as? Bool == false)
        #expect(detail["code"] as? String == "TIMEOUT")
        #expect(detail["message"] as? String == failure.message)
        #expect(!failure.message.contains("refused"))
    }

    @Test
    func `explicit daemon refusal does not wait or inspect processes`() async throws {
        let peer = try ScriptedBridgePeer(responses: [.handshake(Self.handshake), .bool(false)])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        #expect(try await client.stopAndWait(waitSeconds: 0, expectedPID: 42, processHasTerminated: { _ in
            Issue.record("Refused stop must not inspect process termination")
            return true
        }) == false)
        await peer.stop()
        #expect(await peer.acceptedConnectionCount == 2)
    }

    @Test
    func `stop request errors retain precedence over deadline diagnostics`() async throws {
        let peer = try ScriptedBridgePeer(responses: [
            .handshake(Self.handshake), .error(.init(code: .unauthorizedClient, message: "Fixture request failure")),
        ])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            _ = try await client.stopAndWait(waitSeconds: 0, expectedPID: 42)
        }
        await peer.stop()
        #expect(error?.code == .unauthorizedClient)
        #expect(error?.message == PeekabooBridgeSigningDiagnostics.appendingUnsignedBuildHint(
            to: "Fixture request failure"
        ))
    }

    @Test
    func `uncertain endpoint cannot succeed even when the process is terminal`() async throws {
        let peer = try ScriptedBridgePeer(scripts: [
            [.respond(.handshake(Self.handshake))], [.respond(.bool(true))],
            [.respond(.error(.init(code: .timeout, message: "Fixture probe failure"))), .idle(seconds: 2)],
        ])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        let error = await #expect(throws: (any Error).self) {
            _ = try await client.stopAndWait(waitSeconds: 1, expectedPID: 42, processHasTerminated: { _ in
                Issue.record("Unknown endpoint must not authorize completion from a process probe")
                return true
            })
        }
        await peer.stop()
        #expect(error?.localizedDescription.contains("accepted stop request") == false)
    }

    @Test
    func `cancelled stop preserves cancellation without checking process state`() async throws {
        let peer = try ScriptedBridgePeer(steps: [.idle(seconds: 2)])
        let client = DaemonControlClient(socketPath: peer.socketPath, requestTimeoutSec: 0.1)
        let task = Task {
            try await client.stopAndWait(waitSeconds: 1, expectedPID: 42, processHasTerminated: { _ in
                Issue.record("Cancelled stop must not inspect process termination")
                return true
            })
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await peer.stop()
    }

    private static var handshake: PeekabooBridgeHandshakeResponse {
        BridgeTestFixtures.handshake(
            negotiatedVersion: .init(major: 1, minor: 28),
            hostKind: .gui,
            supportedOperations: [.daemonStatus, .daemonStop]
        )
    }
}

private final class ManualShutdownClock: Clock {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Self {
            Self(offset: self.offset + duration)
        }

        func duration(to other: Self) -> Duration {
            other.offset - self.offset
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleeps: [Duration] = []
    }

    private let state = Mutex(State())
    private let sleepOvershoot: Duration

    init(sleepOvershoot: Duration = .zero) {
        self.sleepOvershoot = sleepOvershoot
    }

    var now: Instant {
        self.state.withLock { $0.now }
    }

    var sleeps: [Duration] {
        self.state.withLock { $0.sleeps }
    }

    let minimumResolution: Duration = .zero

    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        try Task.checkCancellation()
        self.state.withLock {
            $0.sleeps.append($0.now.duration(to: deadline))
            $0.now = deadline.advanced(by: self.sleepOvershoot)
        }
    }
}
