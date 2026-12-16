import Foundation

/// Lock-guarded admission counters, callable straight from an event-loop handler without hopping.
///
/// There is deliberately **no** cap on concurrent calls. stdio already serves one task per request with
/// no admission limit, and GUI work is serialized by the tool layer's snapshot/execution gates; an
/// artificial cap here only turned ordinary concurrent clients (a pool of keep-alive connections) into
/// `503`s, and made a pipelined keep-alive connection close on its second request. A connection cap is
/// kept, because descriptors are a real, finite resource.
final class MCPHTTPCallSlots: @unchecked Sendable {
    /// Concurrent accepted connections. Generous enough for a client pool per location; bounded so a
    /// runaway process cannot exhaust the descriptor table.
    static let maximumConcurrentConnections = 512
    static let maximumAdmittedBodyBytes = 32 * 1024 * 1024

    private let lock = NSLock()
    private let connectionLimit: Int
    private let bodyLimit: Int
    private var bodyBytes = 0
    private var activeCalls = 0
    private var activeConnections = 0
    private var refusing = false

    init(
        connectionLimit: Int = MCPHTTPCallSlots.maximumConcurrentConnections,
        bodyLimit: Int = MCPHTTPCallSlots.maximumAdmittedBodyBytes)
    {
        self.connectionLimit = connectionLimit
        self.bodyLimit = bodyLimit
    }

    func reserveBodyBytes(_ count: Int) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.refusing, count >= 0, count <= self.bodyLimit - self.bodyBytes else { return false }
        self.bodyBytes += count
        return true
    }

    func releaseBodyBytes(_ count: Int) {
        guard count != 0 else { return }
        self.lock.lock()
        defer { self.lock.unlock() }
        precondition(count >= 0 && count <= self.bodyBytes)
        self.bodyBytes -= count
    }

    var reservedBodyBytes: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.bodyBytes
    }

    func acceptConnection() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.refusing, self.activeConnections < self.connectionLimit else { return false }
        self.activeConnections += 1
        return true
    }

    func releaseConnection() {
        self.lock.lock()
        self.activeConnections = max(0, self.activeConnections - 1)
        self.lock.unlock()
    }

    /// Records a call starting. Never refuses: excess concurrency is the client's choice, and the tool
    /// layer enforces its own ordering.
    func beginCall() {
        self.lock.lock()
        self.activeCalls += 1
        self.lock.unlock()
    }

    func endCall() {
        self.lock.lock()
        self.activeCalls = max(0, self.activeCalls - 1)
        self.lock.unlock()
    }

    /// Stops admitting new connections; in-flight calls keep running until they finish or the channel drops.
    func refuse() {
        self.lock.lock()
        self.refusing = true
        self.lock.unlock()
    }

    var isRefusing: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.refusing
    }

    var activeCallCount: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.activeCalls
    }
}
