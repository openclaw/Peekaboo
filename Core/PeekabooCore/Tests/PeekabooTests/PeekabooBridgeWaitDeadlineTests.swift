import Foundation
import PeekabooAutomationKit
import PeekabooBridgeTestSupport
import Testing
@testable import PeekabooBridge

struct PeekabooBridgeWaitDeadlineTests {
    @Test
    func `transport covers the wait and response without shortening the client default`() throws {
        #expect(try PeekabooBridgeClient.elementWaitRequestTimeout(wait: 20, defaultTimeout: 10) == 25)
        #expect(try PeekabooBridgeClient.elementWaitRequestTimeout(wait: 1, defaultTimeout: 10) == 10)
        let limit = TimeInterval(UInt64.max / 1_000_000_000)
        #expect(try PeekabooBridgeClient.elementWaitRequestTimeout(wait: limit - 5, defaultTimeout: 10) == limit)
        #expect(throws: POSIXError(.EINVAL)) {
            try PeekabooBridgeClient.elementWaitRequestTimeout(wait: limit, defaultTimeout: 10)
        }
        #expect(throws: POSIXError(.EINVAL)) {
            try PeekabooBridgeClient.elementWaitRequestTimeout(wait: 1, defaultTimeout: 0)
        }
    }

    @Test
    func `match after the client default preserves the original wait request`() async throws {
        let element = DetectedElement(id: "B1", type: .button, label: "Save", bounds: .zero)
        let (client, peer) = try await Self.fixture(steps: [
            .delay(seconds: 0.75),
            .respond(.waitResult(.init(found: true, element: element, waitTime: 0.75))),
        ])

        let result = try await client.waitForElement(target: .query("Save"), timeout: 1, snapshotId: "snapshot")

        #expect(result.found)
        #expect(result.element?.id == "B1")
        let requests = await peer.requests
        #expect(requests.count == 2)
        let bytes = try #require(requests.last)
        let request = try JSONDecoder.peekabooBridgeDecoder().decode(PeekabooBridgeRequest.self, from: bytes)
        guard case let .waitForElement(payload) = request, case .query("Save") = payload.target else {
            Issue.record("Expected the original query")
            return
        }
        #expect(payload.timeout == 1)
        #expect(payload.snapshotId == "snapshot")
    }

    @Test
    func `a miss can arrive after the host finishes waiting`() async throws {
        let (client, peer) = try await Self.fixture(steps: [
            .delay(seconds: 1.1),
            .respond(.waitResult(.init(found: false, element: nil, waitTime: 1))),
        ])

        let result = try await client.waitForElement(target: .elementId("B1"), timeout: 1, snapshotId: nil)

        #expect(!result.found)
        #expect(result.waitTime == 1)
        #expect(await peer.requests.count == 2)
    }

    @Test
    func `cancelling an in-flight wait interrupts the response read`() async throws {
        let (client, peer) = try await Self.fixture(steps: [.idle(seconds: 10)])
        let wait = Task {
            try await client.waitForElement(target: .query("Save"), timeout: 20, snapshotId: nil)
        }
        defer { wait.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await peer.requests.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await peer.requests.count == 2)

        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        await peer.stop()
    }

    @Test
    func `zero wait still bounds a stalled response`() async throws {
        let (client, peer) = try await Self.fixture(steps: [.idle(seconds: 10)])
        let start = ContinuousClock.now
        await #expect(throws: POSIXError(.ETIMEDOUT)) {
            try await client.waitForElement(target: .query("Save"), timeout: 0, snapshotId: nil)
        }
        #expect(start.duration(to: .now) >= .seconds(4.9))
        #expect(await peer.requests.count == 2)
        await peer.stop()
    }

    @Test
    func `invalid waits are rejected before session reservation`() async {
        let client = PeekabooBridgeClient(socketPath: "unused")
        for timeout in [-1, .nan, .infinity, -.infinity, TimeInterval.greatestFiniteMagnitude] {
            await #expect(throws: POSIXError(.EINVAL)) {
                try await client.waitForElement(target: .query("Save"), timeout: timeout, snapshotId: nil)
            }
        }
    }

    private static func fixture(steps: [ScriptedBridgePeer.Step]) async throws
        -> (PeekabooBridgeClient, ScriptedBridgePeer)
    {
        let version = PeekabooBridgeProtocolVersion(major: 1, minor: 28)
        let handshake = BridgeTestFixtures.handshake(negotiatedVersion: version, supportedOperations: [.waitForElement])
        let peer = try ScriptedBridgePeer(scripts: [[.respond(.handshake(handshake))], steps])
        let client = PeekabooBridgeClient(socketPath: peer.socketPath, requestTimeoutSec: 0.5)
        _ = try await client.handshake(
            client: .init(bundleIdentifier: "dev.peekaboo.tests", teamIdentifier: nil, processIdentifier: getpid()),
            protocolVersion: version)
        return (client, peer)
    }
}
