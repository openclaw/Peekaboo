import Foundation
import NIOCore

final class MCPHTTPCallSlots: @unchecked Sendable {
    static let maximumConcurrentConnections: Int = {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return 64 }
        return MCPHTTPCallSlots.connectionLimit(softDescriptorLimit: limit.rlim_cur)
    }()

    static func connectionLimit(softDescriptorLimit: rlim_t) -> Int {
        min(512, Int(clamping: softDescriptorLimit / 4))
    }

    static let maximumAdmittedBodyBytes = 32 * 1024 * 1024

    let responseWriteTimeout: TimeAmount
    private let lock = NSLock()
    private let connectionLimit: Int
    private let bodyLimit: Int
    private var bodyBytes = 0
    private var activeConnections = 0
    private var refusing = false

    init(
        connectionLimit: Int = MCPHTTPCallSlots.maximumConcurrentConnections,
        bodyLimit: Int = MCPHTTPCallSlots.maximumAdmittedBodyBytes,
        responseWriteTimeout: TimeAmount = .seconds(30))
    {
        self.connectionLimit = connectionLimit
        self.bodyLimit = bodyLimit
        self.responseWriteTimeout = responseWriteTimeout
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
}
