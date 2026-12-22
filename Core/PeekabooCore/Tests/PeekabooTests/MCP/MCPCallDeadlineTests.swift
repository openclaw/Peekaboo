import Foundation
import Testing
@testable import PeekabooAgentRuntime

struct MCPCallDeadlineTests {
    private actor Gate {
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if self.released {
                return
            }
            await withCheckedContinuation { self.waiters.append($0) }
        }

        func release() {
            self.released = true
            let waiters = self.waiters
            self.waiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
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
        #expect({
            if case .timedOut = result {
                true
            } else {
                false
            }
        }())

        var cancelIterator = observedCancel.stream.makeAsyncIterator()
        let sawCancel: Void? = await cancelIterator.next()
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
                await gate.wait()
                workerFinished.continuation.yield()
                return 42
            }
        }

        var startIterator = started.stream.makeAsyncIterator()
        _ = await startIterator.next()

        let result = try await race.value
        #expect({
            if case .timedOut = result {
                true
            } else {
                false
            }
        }())

        var finishIterator = workerFinished.stream.makeAsyncIterator()
        await gate.release()
        _ = await finishIterator.next()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a worker that finishes first returns its value and cancels the timer`() async throws {
        let result = try await MCPCallDeadline.race(deadline: .seconds(10)) { 7 }
        #expect({
            if case let .finished(value) = result {
                value == 7
            } else {
                false
            }
        }())
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling the caller returns CancellationError promptly without waiting for a stuck worker`() async {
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

        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }

        await gate.release()
    }
}
