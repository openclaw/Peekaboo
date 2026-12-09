import Foundation
import Testing
@testable import PeekabooAgentRuntime

/// Deterministic tests for the deadline primitive that the HTTP tool path uses, with fake workers rather
/// than real GUI tools.
struct MCPCallDeadlineTests {
    /// A worker that ignores cancellation, so only a gate released by the test lets it finish. Proves the
    /// response path does not wait for cancellation-resistant work.
    private actor Gate {
        private var released = false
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
    }

    @Test(.timeLimit(.minutes(1)))
    func `cooperative worker is cancelled at the deadline and the race times out`() async throws {
        let started = AsyncStream<Void>.makeStream()
        let observedCancel = AsyncStream<Void>.makeStream()

        let race = Task {
            try await MCPCallDeadline.race(deadline: .milliseconds(50)) {
                started.continuation.yield()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    observedCancel.continuation.yield()
                    throw error
                }
                return 1
            }
        }

        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()
        let result = try await race.value
        #expect({ if case .timedOut = result { return true } else { return false } }())

        // The timeout signal really reached the worker (cooperative cancellation observed).
        var cancelIterator = observedCancel.stream.makeAsyncIterator()
        let sawCancel = await cancelIterator.next()
        #expect(sawCancel != nil, "timeout did not cancel the cooperative worker")
    }

    @Test(.timeLimit(.minutes(1)))
    func `a gate-controlled worker is not awaited by the response path`() async throws {
        let gate = Gate()
        let started = AsyncStream<Void>.makeStream()
        let workerFinished = AsyncStream<Void>.makeStream()

        let race = Task {
            try await MCPCallDeadline.race(deadline: .milliseconds(50)) {
                started.continuation.yield()
                // Cancellation-resistant: ignore Task.isCancelled and wait for the test's gate.
                await gate.wait()
                workerFinished.continuation.yield()
                return 42
            }
        }

        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        // The response must come back at the deadline even though the worker is still blocked.
        let result = try await race.value
        #expect({ if case .timedOut = result { return true } else { return false } }())

        // The worker is still alive and has not reported completion; only the gate releases it.
        var finishIterator = workerFinished.stream.makeAsyncIterator()
        await gate.release()
        _ = await finishIterator.next()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a worker that finishes first returns its value and cancels the timer`() async throws {
        let result = try await MCPCallDeadline.race(deadline: .seconds(10)) { 7 }
        #expect({ if case let .finished(value) = result { return value == 7 } else { return false } }())
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling the caller returns CancellationError promptly without waiting for a stuck worker`() async throws {
        let gate = Gate()
        let started = AsyncStream<Void>.makeStream()

        let call = Task {
            try await MCPCallDeadline.race(deadline: .seconds(30)) {
                started.continuation.yield()
                await gate.wait() // ignores cancellation entirely
                return 1
            }
        }
        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        // Cancel the caller while the gate-resistant worker is mid-flight; the call must return promptly
        // with CancellationError, not at the 30 s deadline and not after the worker is released.
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }

        await gate.release()
    }
}
