import Darwin
import Foundation
import PeekabooBridgeTestSupport
import Testing
@testable import PeekabooBridge

@Suite(.serialized)
struct PeekabooBridgeClientSocketFailureTests {
    @Test(arguments: [false, true])
    func `late response after timeout or cancellation cannot replace the next response`(cancel: Bool) async throws {
        let peer = try ConcurrentGatedBridgePeer()
        let client = PeekabooBridgeClient(socketPath: peer.socketPath, requestTimeoutSec: 2)
        do {
            async let negotiation = client.handshake(
                client: .init(
                    bundleIdentifier: "dev.peekaboo.closed-peer-tests",
                    teamIdentifier: nil,
                    processIdentifier: getpid()),
                protocolVersion: .init(major: 1, minor: 28))
            let handshakeRequest = try await peer.nextRequest()
            let isHandshake = if case .handshake = try handshakeRequest.decode() {
                true
            } else {
                false
            }
            try #require(isHandshake)
            try await peer.respond(.handshake(BridgeTestFixtures.handshake(
                negotiatedVersion: .init(major: 1, minor: 28),
                supportedOperations: [.getFocusedWindow, .listApplications])), to: handshakeRequest)
            _ = try await negotiation

            let pending = Task { try await client.getFocusedWindow() }
            do {
                let expiredRequest = try await peer.nextRequest()
                #expect(try expiredRequest.decode().operation == .getFocusedWindow)
                if cancel {
                    pending.cancel()
                }
                do {
                    _ = try await pending.value
                    Issue.record("Expected the gated request to time out or be cancelled")
                } catch let error as POSIXError {
                    #expect(!cancel)
                    #expect(error.code == .ETIMEDOUT)
                } catch is CancellationError {
                    #expect(cancel)
                }

                async let applications = client.listApplications()
                let currentRequest = try await peer.nextRequest()
                #expect(try currentRequest.decode().operation == .listApplications)
                // Release the stale connection only after its successor is also waiting for a response.
                try await peer.respond(.window(nil), to: expiredRequest)
                try await peer.respond(.applications([]), to: currentRequest)
                let result = try await applications
                #expect(result.isEmpty)
                #expect(await peer.acceptedConnectionCount == 3)
            } catch {
                pending.cancel()
                _ = await pending.result
                throw error
            }
        } catch {
            await peer.stop()
            throw error
        }
        await peer.stop()
    }

    @Test
    func `client write after peer close returns EPIPE with socket scoped SIGPIPE protection`() async throws {
        try await self.expectBrokenPipe(response: Data(), trusted: false)
    }

    @Test
    func `trusted refusal queued before the handshake write retains signing guidance`() async throws {
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            try await self.handshakeAfterPeerClose(response: Self.refusal)
        }
        let refusal = try #require(error)
        #expect(refusal.code == .unauthorizedClient)
        #expect(refusal.message == "Bridge client is not authorized " + PeekabooBridgeSigningDiagnostics
            .unsignedBuildHint)
        #expect(refusal.details == "Client signing team is not trusted")
        #expect(!refusal.isLocalHostAuthenticationFailure)
        #expect(!refusal.operationMayHaveCompleted)
    }

    @Test
    func `pre-decode capacity refusal survives a failed handshake write`() async throws {
        let response = PeekabooBridgeResponse.encodeError(.init(code: .serverBusy, message: "Busy"))
        let error = await #expect(throws: PeekabooBridgeErrorEnvelope.self) {
            try await self.handshakeAfterPeerClose(response: response)
        }
        #expect(error?.code == .serverBusy)
        #expect(error?.message == "Busy")
    }

    @Test
    func `untrusted refusal cannot replace a handshake write failure`() async throws {
        try await self.expectBrokenPipe(response: Self.refusal, trusted: false)
    }

    @Test
    func `only complete pre-decode refusals can replace a handshake write failure`() async throws {
        try await self.expectBrokenPipe(response: Data())
        try await self.expectBrokenPipe(response: Self.refusal.dropLast())
        try await self.expectBrokenPipe(response: Self.refusal, maxResponseBytes: Self.refusal.count - 1)
        try await self.expectBrokenPipe(response: JSONEncoder.peekabooBridgeEncoder().encode(PeekabooBridgeResponse.ok))
        try await self.expectBrokenPipe(response: PeekabooBridgeResponse.encodeError(.init(
            code: .versionMismatch, message: "Do not negotiate again")))
        try await self.expectBrokenPipe(response: PeekabooBridgeResponse.encodeError(.init(
            code: .unauthorizedClient, message: "Inconsistent", operationMayHaveCompleted: true)))
    }

    private static let refusal = PeekabooBridgeResponse.encodeError(.init(
        code: .unauthorizedClient,
        message: "Bridge client is not authorized",
        details: "Client signing team is not trusted"))

    private func expectBrokenPipe(
        response: Data,
        trusted: Bool = true,
        maxResponseBytes: Int = 4096) async throws
    {
        do {
            try await self.handshakeAfterPeerClose(
                response: response, trusted: trusted, maxResponseBytes: maxResponseBytes)
            Issue.record("Expected the request write to fail after its peer closed")
        } catch let error as POSIXError {
            #expect(error.code == .EPIPE)
        }
    }

    private func handshakeAfterPeerClose(
        response: Data,
        trusted: Bool = true,
        maxResponseBytes: Int = 4096) async throws
    {
        let socketPath = "/tmp/pb-closed-peer-\(UUID().uuidString).sock"
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer {
            Darwin.close(listener)
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout.size(ofValue: address))
        let copied = socketPath.withCString {
            strlcpy(&address.sun_path.0, $0, MemoryLayout.size(ofValue: address.sun_path))
        }
        try #require(copied < MemoryLayout.size(ofValue: address.sun_path))
        let length = socklen_t(MemoryLayout.size(ofValue: address))
        let bound = withUnsafePointer(to: &address) {
            Darwin.bind(listener, UnsafePointer<sockaddr>(OpaquePointer($0)), length)
        }
        try #require(bound == 0)
        try #require(listen(listener, 1) == 0)
        let flags = fcntl(listener, F_GETFL)
        try #require(flags >= 0)
        try #require(fcntl(listener, F_SETFL, flags | O_NONBLOCK) == 0)

        let client = PeekabooBridgeClient(
            socketPath: socketPath,
            maxResponseBytes: maxResponseBytes,
            requestTimeoutSec: 2,
            trustedHostTeamIDs: [TrustedBridgeClientFixture.teamIdentifier],
            hostAuthentication: .init(
                liveIdentity: { fd in
                    let identity = try PeekabooBridgeSocketIO.livePeerIdentity(fd: fd)
                    var noSigPipe: Int32 = 0
                    var optionLength = socklen_t(MemoryLayout.size(ofValue: noSigPipe))
                    try #require(getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, &optionLength) == 0)
                    #expect(noSigPipe == 1)

                    // This hook runs after connect and before writeAll: no sleep or close/write race.
                    let peer = accept(listener, nil, nil)
                    try #require(peer >= 0)
                    defer { Darwin.close(peer) }
                    try PeekabooBridgeSocketIO.writeAll(
                        fd: peer, data: response, deadline: Date().addingTimeInterval(1))
                    return identity
                },
                signingIdentity: { identity in
                    guard trusted, let hash = PeekabooBridgeCodeSignatureIdentity.codeSignatureHash(
                        auditIdentity: identity)
                    else { return nil }
                    return .init(
                        bundleIdentifier: "dev.peekaboo.test-host",
                        teamIdentifier: TrustedBridgeClientFixture.teamIdentifier,
                        codeSignatureHash: hash)
                },
                currentProcessIsReleaseSigned: { false }))

        try await client.handshake(client: .init(
            bundleIdentifier: "dev.peekaboo.closed-peer-tests",
            teamIdentifier: nil,
            processIdentifier: getpid()))
    }
}
