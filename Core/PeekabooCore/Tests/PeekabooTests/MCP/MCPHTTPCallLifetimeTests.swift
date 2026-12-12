import Foundation
import MCP
import PeekabooAutomationKit
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

/// Server-level tests for the HTTP call lifetime: a timed-out response returns without waiting, while the
/// worker stays registered and teardown awaits it before releasing context. The worker is a fake, gated
/// task, not a GUI tool.
@Suite(.serialized)
struct MCPHTTPCallLifetimeTests {
    private actor Gate {
        private var released = false
        private var finished = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if self.released { return }
            await withCheckedContinuation { self.waiters.append($0) }
        }

        func release() {
            self.released = true
            let waiters = self.waiters
            self.waiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }

        func markFinished() {
            self.finished = true
        }

        var isFinished: Bool {
            self.finished
        }
    }

    private actor Flag {
        private var value = false
        func set() { self.value = true }
        func get() -> Bool { self.value }
    }

    @MainActor
    private static func makeServer() async throws -> PeekabooMCPServer {
        let snapshots = InMemorySnapshotManager()
        let context = await MCPToolTestHelpers.makeContext(snapshots: snapshots)
        return try await PeekabooMCPServer(
            toolContext: context,
            toolFilters: ToolFilters(allow: ["sleep"], deny: [], allowSource: .config, denySources: [:]))
    }

    private static let ok = CallTool.Result(content: [], isError: false)

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func `timeout returns without awaiting a cancellation-resistant worker, which stays registered`() async throws {
        let server = try await Self.makeServer()
        let gate = Gate()
        let started = AsyncStream<Void>.makeStream()

        let call = Task {
            try await server.runHTTPWorkerForTesting(deadline: .milliseconds(50)) {
                started.continuation.yield()
                await gate.wait() // ignores cancellation
                await gate.markFinished()
                return Self.ok
            }
        }
        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        // The response path returns at the deadline even though the worker ignores cancellation.
        await #expect(throws: PeekabooAgentRuntime.MCPCallDeadlineExpired.self) { try await call.value }
        let registeredAfterTimeout = await server.activeCallCountForTesting()
        #expect(registeredAfterTimeout == 1, "worker must stay registered after the response timed out")
        let finishedYet = await gate.isFinished
        #expect(finishedYet == false)

        // Teardown blocks on the still-running worker even though it was asked to cancel; the worker is
        // still registered (not drained) and teardown has not returned.
        let teardownDone = Flag()
        let teardown = Task {
            await server.stopForTesting()
            await teardownDone.set()
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.activeCallCountForTesting() == 1, "teardown must not drain a stuck worker early")
        #expect(await teardownDone.get() == false, "teardown must not finish while the worker is stuck")

        await gate.release()
        _ = await teardown.value
        #expect(await teardownDone.get())
        let registeredAfterRelease = await server.activeCallCountForTesting()
        #expect(registeredAfterRelease == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func `a cooperative worker cancelled at the deadline finishes and deregisters`() async throws {
        let server = try await Self.makeServer()
        let started = AsyncStream<Void>.makeStream()

        let call = Task {
            try await server.runHTTPWorkerForTesting(deadline: .milliseconds(50)) {
                started.continuation.yield()
                try await Task.sleep(for: .seconds(30)) // cooperative: throws CancellationError
                return Self.ok
            }
        }
        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        // A deadline is reported as a typed expiry, not a generic execution failure, and it names what
        // expired without suggesting a blind retry.
        do {
            _ = try await call.value
            Issue.record("a call past its deadline must throw")
        } catch let expired as PeekabooAgentRuntime.MCPCallDeadlineExpired {
            let message = try #require(expired.errorDescription)
            #expect(message.contains("deadline"))
            #expect(message.contains("verify"))
        } catch {
            Issue.record("expected MCPCallDeadlineExpired, got \(error)")
        }

        // Give the cancelled worker a moment to unwind; the registry must drain to zero on its own.
        var drained = false
        for _ in 0..<100 {
            if await server.activeCallCountForTesting() == 0 {
                drained = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(drained, "a cooperative worker cancelled at the deadline must deregister")
        await server.stopForTesting()
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func `a tool call cancelled while running deregisters and reports cancellation, without a completed result`() async
        throws
    {
        let server = try await Self.makeServer()
        let started = AsyncStream<Void>.makeStream()
        let sawCancel = AsyncStream<Void>.makeStream()

        let call = Task {
            try await server.runHTTPWorkerForTesting(deadline: nil) {
                started.continuation.yield()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    sawCancel.continuation.yield()
                    throw error
                }
                return Self.ok
            }
        }
        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        // Cancelling the caller (as a client disconnect does) cancels the worker cooperatively.
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }

        var cancelIterator = sawCancel.stream.makeAsyncIterator()
        let observed: Void? = await cancelIterator.next()
        #expect(observed != nil, "the disconnect cancellation must reach the running worker")

        var drained = false
        for _ in 0..<100 {
            if await server.activeCallCountForTesting() == 0 {
                drained = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(drained, "a cancelled call must deregister so teardown does not wait forever")
        await server.stopForTesting()
    }
}
