import Foundation

/// Races one worker task against a cooperative deadline and answers at the deadline, without waiting for
/// the worker to return.
///
/// The worker is **not** abandoned: the caller keeps owning it (for example in
/// `PeekabooMCPServer.activeToolCalls`) and shutdown awaits it before releasing shared context. This is
/// deliberately a single-winner continuation rather than a task group: a task group awaits every child
/// on scope exit, so `group.addTask { try await worker.value }` cannot be cancelled off the unstructured
/// worker and would silently wait for a cancellation-resistant call past the deadline.
enum MCPCallDeadline {
    enum Result<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
    }

    /// Runs `work`, returning `.finished` when it completes first or `.timedOut` at the deadline.
    ///
    /// - On `.timedOut` the worker receives `cancel()`; it is never awaited here.
    /// - Cancellation of the *caller* (including before the work starts) cancels the worker and rethrows
    ///   `CancellationError` promptly, without waiting for cancellation-resistant work.
    /// - The timer task is cancelled on every exit; no timer leaks. The race drops its worker/timer
    ///   references as soon as a winner is decided.
    static func race<Value: Sendable>(
        deadline: Duration,
        work: @escaping @Sendable () async throws -> Value) async throws -> Result<Value>
    {
        // The race exists before the continuation handler runs, so a cancellation that lands between
        // handler entry and task attachment is still observed (`Race` remembers it).
        let race = Race<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result<Value>, any Error>) in
                // If cancellation already landed, `register` resumed with `CancellationError`; don't
                // start work that is already doomed.
                guard race.register(continuation) else { return }
                // Worker: its result wins only if it finishes first.
                let worker = Task {
                    let result: Swift.Result<Value, any Error>
                    do {
                        result = .success(try await work())
                    } catch {
                        result = .failure(error)
                    }
                    race.finish(result)
                }
                // Timer: at the deadline, cancel the worker and answer; never await it.
                let timer = Task {
                    do {
                        try await Task.sleep(for: deadline)
                    } catch {
                        return
                    }
                    race.timeOut(worker: worker)
                }
                race.attach(worker: worker, timer: timer)
            }
        } onCancel: {
            race.cancelCaller()
        }
    }
}

/// Single-winner outcome for one deadline race. Exactly one of worker-finish, deadline, or caller-cancel
/// decides the outcome; the others are no-ops. A lock keeps it safe across the worker, timer and
/// cancellation-handler tasks. The race holds no worker/timer references after it is decided.
private final class Race<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<MCPCallDeadline.Result<Value>, any Error>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var decided = false

    /// Registers the continuation. Returns `false` (after resuming with `CancellationError`) when the
    /// caller was already cancelled, so the caller skips starting any work.
    @discardableResult
    func register(_ continuation: CheckedContinuation<MCPCallDeadline.Result<Value>, any Error>) -> Bool {
        self.lock.lock()
        if self.decided {
            self.lock.unlock()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        self.lock.unlock()
        return true
    }

    func attach(worker: Task<Void, Never>, timer: Task<Void, Never>) {
        self.lock.lock()
        if self.decided {
            self.lock.unlock()
            worker.cancel()
            timer.cancel()
            return
        }
        self.worker = worker
        self.timer = timer
        self.lock.unlock()
    }

    func finish(_ result: Swift.Result<Value, any Error>) {
        self.lock.lock()
        guard !self.decided, let continuation = self.continuation else {
            self.lock.unlock()
            return
        }
        self.decided = true
        self.continuation = nil
        let timer = self.timer
        self.worker = nil
        self.timer = nil
        self.lock.unlock()
        continuation.resume(with: result.map { .finished($0) })
        // The worker won; the timer is no longer needed.
        timer?.cancel()
    }

    func timeOut(worker: Task<Void, Never>) {
        self.lock.lock()
        guard !self.decided, let continuation = self.continuation else {
            self.lock.unlock()
            return
        }
        self.decided = true
        self.continuation = nil
        self.worker = nil
        self.timer = nil
        self.lock.unlock()
        // Answer first, then ask the worker to stop. Do NOT await it: the caller owns it for shutdown.
        continuation.resume(returning: .timedOut)
        worker.cancel()
    }

    /// Caller cancellation: cancel the worker and timer and resume promptly with `CancellationError`.
    /// Works even before the continuation or task attachments exist.
    func cancelCaller() {
        self.lock.lock()
        if self.decided {
            // The race already concluded while cancellation arrived; the worker is not ours to cancel here.
            self.lock.unlock()
            return
        }
        self.decided = true
        let continuation = self.continuation
        let worker = self.worker
        let timer = self.timer
        self.continuation = nil
        self.worker = nil
        self.timer = nil
        self.lock.unlock()
        continuation?.resume(throwing: CancellationError())
        worker?.cancel()
        timer?.cancel()
    }
}

/// Cooperative deadline expiry for one HTTP tool call.
///
/// Distinct from a generic execution failure so the HTTP dispatcher can answer with the real cause:
/// what expired, that the call was cancelled, and that the server still owns the unfinished worker
/// until it returns. The message deliberately does not suggest retrying blindly, because the tool may
/// already have performed part of its work before the deadline.
struct MCPCallDeadlineExpired: LocalizedError, Sendable {
    let toolName: String?
    let deadline: Duration

    var errorDescription: String? {
        let subject = self.toolName.map { "Tool call '\($0)'" } ?? "Tool call"
        let seconds = Double(self.deadline.components.seconds)
            + Double(self.deadline.components.attoseconds) / 1e18
        return "\(subject) did not finish within the \(Self.format(seconds)) HTTP deadline and was " +
            "cancelled. The server still tracks the unfinished call until it returns. Do not retry " +
            "blindly: the action may already have taken effect, so verify its result first."
    }

    private static func format(_ seconds: Double) -> String {
        seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
    }
}
