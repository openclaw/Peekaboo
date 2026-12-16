import Foundation
import Testing
@testable import PeekabooCLI

/// Black-box checks for `peekaboo mcp serve --transport http` against the built binary.
///
/// These prove the CLI wiring end to end (token loading from the environment, listener, wire answers,
/// SIGINT shutdown) without starting the GUI daemon's automation surface: only `tools/list` and
/// `server/discover` are called, and no tool is executed.
@Suite(.serialized)
struct MCPHTTPProcessTests {
    private static let token = "process-test-token-0123456789abcdefghij"
    private static let version = "2026-07-28"

    @Test(.timeLimit(.minutes(2)))
    func `serve answers modern requests and exits cleanly on SIGINT`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI process tests.")
            return
        }
        guard let port = Self.reservePort() else {
            Issue.record("Could not reserve a loopback port")
            return
        }
        let process = try Self.launch(port: port)
        defer { if process.isRunning { process.terminate() } }

        do {
            try await Self.waitUntilListening(port: port)
        } catch {
            process.terminate()
            let stderr = Self.drain(process)
            Issue.record("HTTP server never listened on \(port): \(stderr)")
            return
        }

        let list = try #require(try Self.exchange(
            port: port,
            body: Self.request(method: "tools/list"),
            headerName: "Mcp-Method",
            headerValue: "tools/list",
            readResponse: true
        ))
        #expect(list.status == 200)
        let result = try (JSONSerialization.jsonObject(with: list.body)) as? [String: Any]
        let listResult = result?["result"] as? [String: Any]
        #expect(listResult?["resultType"] as? String == "complete")
        #expect(listResult?["ttlMs"] as? Int == 300_000)
        #expect(listResult?["cacheScope"] as? String == "private")

        let discover = try #require(try Self.exchange(
            port: port,
            body: Self.request(method: "server/discover"),
            headerName: "Mcp-Method",
            headerValue: "server/discover",
            readResponse: true
        ))
        #expect(discover.status == 200)

        // A legacy initialize is refused, not answered with a fabricated session.
        let legacy = try #require(try Self.exchange(
            port: port,
            body: Self.legacyInitialize,
            headerName: "Mcp-Method",
            headerValue: "initialize",
            readResponse: true
        ))
        #expect(legacy.status == 404)

        process.interrupt()
        let exited = await Self.waitForExit(process, within: 10)
        #expect(exited, "peekaboo mcp serve --transport http did not exit on SIGINT")
    }

    @Test(.timeLimit(.minutes(1)))
    func `serve keeps stderr free of the lifecycle trace unless it is opted in`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI process tests.")
            return
        }
        guard let port = Self.reservePort() else {
            Issue.record("Could not reserve a loopback port")
            return
        }
        let process = try Self.launch(port: port, trace: false)
        defer { if process.isRunning { process.terminate() } }
        do {
            try await Self.waitUntilListening(port: port)
        } catch {
            process.terminate()
            Issue.record("HTTP server never listened on \(port): \(Self.drain(process))")
            return
        }
        let trace = try TraceTail(pipe: #require(process.standardError as? Pipe))

        // Run a real (test-only, non-GUI) tool call, then read the stream. Without the opt-in variable no
        // marker and no tool name may reach stderr, so a normal deployment leaks nothing.
        let call = try #require(try Self.exchange(
            port: port,
            body: Self.toolsCallBody(id: 1, duration: 10),
            headers: [("Mcp-Method", "tools/call"), ("Mcp-Name", "sleep")],
            readResponse: true
        ))
        #expect(call.status == 200)

        process.interrupt()
        _ = await Self.waitForExit(process, within: 10)
        // Let the tail drain whatever the process wrote before asserting.
        try await Task.sleep(for: .milliseconds(200))
        let log = trace.text
        #expect(!log.contains("peekaboo-mcp-http"), "the trace is opt-in; stderr must stay quiet. saw:\n\(log)")
        #expect(!log.contains("tool=sleep"), "tool names must not leak without the opt-in. saw:\n\(log)")
    }

    @Test(.timeLimit(.minutes(2)))
    func `SIGTERM cancels active tool calls and exits 0`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI process tests.")
            return
        }
        guard let port = Self.reservePort() else {
            Issue.record("Could not reserve a loopback port")
            return
        }
        let process = try Self.launch(port: port)
        defer { if process.isRunning { process.terminate() } }
        do {
            try await Self.waitUntilListening(port: port)
        } catch {
            process.terminate()
            Issue.record("HTTP server never listened on \(port): \(Self.drain(process))")
            return
        }

        let trace = try TraceTail(pipe: #require(process.standardError as? Pipe))

        // Start slow, non-GUI `sleep` calls with BOTH routing headers and keep every socket open.
        let callCount = 4
        var connections: [WireConnection] = []
        for index in 0..<callCount {
            let body = Self.toolsCallBody(id: index, duration: 20000)
            let connection = try WireConnection(port: port)
            try connection.write(Self.requestBytes(
                port: port,
                body: body,
                headers: [("Mcp-Method", "tools/call"), ("Mcp-Name", "sleep")]
            ))
            connections.append(connection)
        }

        // Positively observe execution: the trace line is emitted at tool entry, after policy admission,
        // so it proves active calls rather than mere responsiveness. No fixed sleep substitutes for it.
        let startedCalls = try await trace.waitForCount(of: "event=call-start", count: callCount, timeout: 20)
        #expect(startedCalls == callCount, "every sleep call must be observed executing; trace:\n\(trace.text)")

        process.terminate()
        let exited = await Self.waitForExit(process, within: 20)
        #expect(exited, "peekaboo mcp serve --transport http did not exit on SIGTERM during calls")
        #expect(process.terminationStatus == 0, "a clean signal shutdown exits 0")

        // Cleanup is observable, in order: shutdown announced, *every* call cancelled, drain finished,
        // teardown completed. Counting all cancellations catches a shutdown that stops after the first.
        let log = trace.text
        let cancelled = log.components(separatedBy: "event=call-cancelled").count - 1
        #expect(cancelled == callCount, "every active call must be cancelled; saw \(cancelled). trace:\n\(log)")
        let shutdownIndex = log.range(of: "event=shutdown")?.lowerBound
        let firstCancelledIndex = log.range(of: "event=call-cancelled")?.lowerBound
        let drainedIndex = log.range(of: "event=drained")?.lowerBound
        let teardownIndex = log.range(of: "event=teardown-complete")?.lowerBound
        #expect(shutdownIndex != nil, "shutdown must be announced; trace:\n\(log)")
        #expect(drainedIndex != nil, "shutdown must report the drain; trace:\n\(log)")
        #expect(teardownIndex != nil, "a released tool context must report teardown; trace:\n\(log)")
        if let shutdownIndex, let firstCancelledIndex, let drainedIndex, let teardownIndex {
            #expect(shutdownIndex < firstCancelledIndex, "cancellation follows the shutdown announcement")
            #expect(firstCancelledIndex < drainedIndex, "drain follows cancellation")
            #expect(drainedIndex < teardownIndex, "teardown follows the drain")
        }
        // No credential is ever written to the trace.
        #expect(!log.contains(Self.token), "the trace must not contain the bearer token")

        // Every held socket is closed by the server, and no in-flight call was answered as completed.
        for connection in connections {
            #expect(connection.waitForEOF(timeout: 10), "the server must close held connections on shutdown")
        }
        #expect(!log.contains("event=call-end"), "cancelled calls must not report a completed execution")
    }

    @Test(.timeLimit(.minutes(1)))
    func `serve refuses to start without a bearer token`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI process tests.")
            return
        }
        // A missing token file path keeps the real `~/.peekaboo/mcp-http-token` out of the test, even
        // on a machine that has one.
        let result = try await TestChildProcess.runPeekaboo(
            ["mcp", "serve", "--transport", "http", "--port", "0", "--json"],
            environment: [
                "PEEKABOO_MCP_HTTP_TOKEN": "",
                "PEEKABOO_MCP_HTTP_TOKEN_FILE": "/nonexistent/peekaboo-test-token-\(UUID().uuidString)",
            ],
            isolateFromRemoteHosts: true
        )
        #expect(result.status != .exited(0))
        let output = result.standardOutput + result.standardError
        #expect(output.contains("bearer token"))
    }

    // MARK: - Helpers

    private struct WireResponse {
        let status: Int
        let body: Data
    }

    private static func toolsCallBody(id: Int, duration: Int) -> String {
        [
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"sleep","#,
            #""arguments":{"duration":\#(duration)},"_meta":{"#,
            #""io.modelcontextprotocol/protocolVersion":"\#(self.version)","#,
            #""io.modelcontextprotocol/clientCapabilities":{}}}}"#,
        ].joined()
    }

    private static let legacyInitialize = [
        #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","#,
        #""capabilities":{},"clientInfo":{"name":"legacy","version":"1"}}}"#,
    ].joined()

    private static func request(method: String) -> String {
        [
            #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"_meta":{"#,
            #""io.modelcontextprotocol/protocolVersion":"\#(self.version)","#,
            #""io.modelcontextprotocol/clientCapabilities":{}}}}"#,
        ].joined()
    }

    private static func launch(port: Int, trace: Bool = true) throws -> Process {
        let binary = try TestChildProcess.peekabooBinaryURL()
        let process = Process()
        process.executableURL = binary
        process.arguments = ["mcp", "serve", "--transport", "http", "--host", "127.0.0.1", "--port", "\(port)"]
        var environment = ProcessInfo.processInfo.environment
        environment["PEEKABOO_MCP_HTTP_TOKEN"] = self.token
        environment.removeValue(forKey: "PEEKABOO_MCP_HTTP_TLS_CERT")
        environment.removeValue(forKey: "PEEKABOO_MCP_HTTP_TLS_KEY")
        environment["PEEKABOO_NO_REMOTE"] = "1"
        // Opt in to the lifecycle trace: the process tests observe a call actually starting and being
        // cancelled, instead of sleeping and inferring. Production stays silent without this variable.
        if trace {
            environment["PEEKABOO_MCP_HTTP_TRACE"] = "1"
        } else {
            environment.removeValue(forKey: "PEEKABOO_MCP_HTTP_TRACE")
        }
        process.environment = environment
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        return process
    }

    private static func waitUntilListening(port: Int) async throws {
        for _ in 0..<100 {
            if (try? self.exchange(
                port: port,
                body: "{}",
                headerName: "Mcp-Method",
                headerValue: "ping",
                readResponse: true
            )) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ProcessTestError.neverListened
    }

    private static func waitForExit(_ process: Process, within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !process.isRunning {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !process.isRunning
    }

    private static func drain(_ process: Process) -> String {
        guard let pipe = process.standardError as? Pipe else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }

    private enum ProcessTestError: Error { case neverListened }

    private static func reservePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else { return nil }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard read == 0 else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// Opens, writes one request, and closes without reading — a client that gives up.
    /// Opens a socket, writes one POST, and (optionally) reads one response. `readResponse == false`
    /// leaves the connection to be closed by `deinit`, which models a client that gives up.
    @discardableResult
    private static func exchange(
        port: Int,
        body: String,
        headerName: String,
        headerValue: String,
        readResponse: Bool
    ) throws -> WireResponse? {
        try self.exchange(
            port: port,
            body: body,
            headers: [(headerName, headerValue)],
            readResponse: readResponse
        )
    }

    /// Opens a socket, writes one POST with the given routing headers, and (optionally) reads one
    /// response. `readResponse == false` closes the socket when the helper returns.
    @discardableResult
    private static func exchange(
        port: Int,
        body: String,
        headers: [(String, String)],
        readResponse: Bool
    ) throws -> WireResponse? {
        let fd = try Self.openSocket(port: port)
        defer { close(fd) }
        if readResponse {
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        try Self.write(fd, self.requestBytes(port: port, body: body, headers: headers))
        guard readResponse else { return nil }
        return try Self.readResponse(fd)
    }

    private static func requestBytes(port: Int, body: String, headerName: String, headerValue: String) -> Data {
        self.requestBytes(port: port, body: body, headers: [(headerName, headerValue)])
    }

    private static func requestBytes(port: Int, body: String, headers: [(String, String)]) -> Data {
        let payload = Data(body.utf8)
        var lines = [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Authorization: Bearer \(self.token)",
            "Content-Type: application/json",
            "MCP-Protocol-Version: \(Self.version)",
        ]
        for (name, value) in headers {
            lines.append("\(name): \(value)")
        }
        lines.append("Content-Length: \(payload.count)")
        var requestData = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        requestData.append(payload)
        return requestData
    }

    /// A socket the test keeps open across the signal, so a call is still in flight when SIGTERM lands.
    private final class WireConnection {
        private let fd: Int32
        private let port: Int

        init(port: Int) throws {
            self.port = port
            self.fd = try MCPHTTPProcessTests.openSocket(port: port)
        }

        deinit { close(self.fd) }

        func write(_ data: Data) throws {
            try MCPHTTPProcessTests.write(self.fd, data)
        }

        /// Waits until the server closes this connection (EOF or reset) without reading any response.
        func waitForEOF(timeout: TimeInterval) -> Bool {
            var timeoutValue = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(self.fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
            var byte: UInt8 = 0
            let count = recv(self.fd, &byte, 1, 0)
            // 0 is a clean EOF; a reset (-1 with ECONNRESET) also means the server is finished with it.
            return count <= 0
        }
    }

    /// Collects the child's standard error incrementally so a test can wait for a trace line instead of
    /// sleeping, then assert on everything the process wrote before it exited.
    private final class TraceTail: @unchecked Sendable {
        private let lock = NSLock()
        private nonisolated(unsafe) var buffer = Data()
        private let handle: FileHandle
        private nonisolated(unsafe) var reader: Task<Void, Never>?

        init(pipe: Pipe) {
            self.handle = pipe.fileHandleForReading
            let handle = self.handle
            self.reader = Task.detached { [weak self] in
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        return
                    }
                    self?.append(chunk)
                }
            }
        }

        deinit { self.reader?.cancel() }

        private nonisolated func append(_ chunk: Data) {
            self.lock.lock()
            self.buffer.append(chunk)
            self.lock.unlock()
        }

        var text: String {
            self.lock.lock()
            defer { self.lock.unlock() }
            return String(decoding: self.buffer, as: UTF8.self)
        }

        /// Waits until `marker` appears at least `count` times, or the timeout elapses.
        @discardableResult
        func waitForCount(of marker: String, count: Int, timeout: TimeInterval) async throws -> Int {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let seen = self.text.components(separatedBy: marker).count - 1
                if seen >= count {
                    return seen
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            return self.text.components(separatedBy: marker).count - 1
        }
    }

    private static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if written <= 0 {
                    throw ProcessTestError.neverListened
                }
                offset += written
            }
        }
    }

    private static func readResponse(_ fd: Int32) throws -> WireResponse {
        var buffer = Data()
        let terminator = Data("\r\n\r\n".utf8)
        while buffer.range(of: terminator) == nil {
            var chunk = [UInt8](repeating: 0, count: 8192)
            let read = recv(fd, &chunk, chunk.count, 0)
            if read <= 0 {
                throw ProcessTestError.neverListened
            }
            buffer.append(contentsOf: chunk[..<read])
        }
        guard let headerEnd = buffer.range(of: terminator) else { throw ProcessTestError.neverListened }
        let headText = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        let status = Int(headText.split(separator: " ").dropFirst().first ?? "") ?? 0
        var bodyData = Data(buffer[headerEnd.upperBound...])
        let length = headText.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        while bodyData.count < length {
            var chunk = [UInt8](repeating: 0, count: 8192)
            let read = recv(fd, &chunk, chunk.count, 0)
            if read <= 0 {
                break
            }
            bodyData.append(contentsOf: chunk[..<read])
        }
        return WireResponse(status: status, body: bodyData)
    }

    private static func openSocket(port: Int) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ProcessTestError.neverListened }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            close(fd)
            throw ProcessTestError.neverListened
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            throw ProcessTestError.neverListened
        }
        return fd
    }
}
