import Foundation

enum MCPCallDeadline {
    enum Result<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
    }

    static func race<Value: Sendable>(
        deadline: Duration,
        work: @escaping @Sendable () async throws -> Value) async throws -> Result<Value>
    {
        let race = Race<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result<Value>, any Error>) in
                guard race.register(continuation) else { return }
                let worker = Task {
                    let result: Swift.Result<Value, any Error>
                    do {
                        result = try await .success(work())
                    } catch {
                        result = .failure(error)
                    }
                    race.finish(result)
                }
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

private final class Race<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<MCPCallDeadline.Result<Value>, any Error>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var decided = false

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
        continuation.resume(returning: .timedOut)
        worker.cancel()
    }

    func cancelCaller() {
        self.lock.lock()
        if self.decided {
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
