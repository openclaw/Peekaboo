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
            readResponse: true))
        #expect(list.status == 200)
        let result = (try JSONSerialization.jsonObject(with: list.body)) as? [String: Any]
        let listResult = result?["result"] as? [String: Any]
        #expect(listResult?["resultType"] as? String == "complete")
        #expect(listResult?["ttlMs"] as? Int == 300_000)
        #expect(listResult?["cacheScope"] as? String == "private")

        let discover = try #require(try Self.exchange(
            port: port,
            body: Self.request(method: "server/discover"),
            headerName: "Mcp-Method",
            headerValue: "server/discover",
            readResponse: true))
        #expect(discover.status == 200)

        // A legacy initialize is refused, not answered with a fabricated session.
        let legacy = try #require(try Self.exchange(
            port: port,
            body: Self.legacyInitialize,
            headerName: "Mcp-Method",
            headerValue: "initialize",
            readResponse: true))
        #expect(legacy.status == 404)

        process.interrupt()
        let exited = await Self.waitForExit(process, within: 10)
        #expect(exited, "peekaboo mcp serve --transport http did not exit on SIGINT")
    }

    @Test(.timeLimit(.minutes(2)))
    func `SIGTERM stops admission and exits promptly while sleep calls run`() async throws {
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

        // Start slow, non-GUI calls on several connections and keep them open.
        for index in 0..<6 {
            let body = """
            {"jsonrpc":"2.0","id":\(index),"method":"tools/call","params":{"name":"sleep",\
            "arguments":{"duration":20000},"_meta":{"io.modelcontextprotocol/protocolVersion":"\(Self.version)",\
            "io.modelcontextprotocol/clientCapabilities":{}}}}
            """
            try? Self.exchange(
                port: port,
                body: body,
                headerName: "Mcp-Name",
                headerValue: "sleep",
                readResponse: false)
        }
        // Positively observe the server alive and serving while the sleeps run before terminating.
        try await Task.sleep(for: .milliseconds(200))
        let alive = try Self.exchange(
            port: port,
            body: Self.request(method: "tools/list"),
            headerName: "Mcp-Method",
            headerValue: "tools/list",
            readResponse: true)
        #expect(alive?.status == 200, "server was not serving concurrent requests before SIGTERM")

        process.terminate()
        let exited = await Self.waitForExit(process, within: 10)
        #expect(exited, "peekaboo mcp serve --transport http did not exit on SIGTERM during calls")
        #expect(process.terminationStatus == 0)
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
            isolateFromRemoteHosts: true)
        #expect(result.status != .exited(0))
        let output = result.standardOutput + result.standardError
        #expect(output.contains("bearer token"))
    }

    // MARK: - Helpers

    private struct WireResponse {
        let status: Int
        let body: Data
    }

    private static let legacyInitialize = [
        #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","#,
        #""capabilities":{},"clientInfo":{"name":"legacy","version":"1"}}}"#,
    ].joined()

    private static func request(method: String) -> String {
        [
            #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"_meta":{"#,
            #""io.modelcontextprotocol/protocolVersion":"\#(version)","#,
            #""io.modelcontextprotocol/clientCapabilities":{}}}}"#,
        ].joined()
    }

    private static func launch(port: Int) throws -> Process {
        let binary = try TestChildProcess.peekabooBinaryURL()
        let process = Process()
        process.executableURL = binary
        process.arguments = ["mcp", "serve", "--transport", "http", "--host", "127.0.0.1", "--port", "\(port)"]
        var environment = ProcessInfo.processInfo.environment
        environment["PEEKABOO_MCP_HTTP_TOKEN"] = self.token
        environment["PEEKABOO_NO_REMOTE"] = "1"
        process.environment = environment
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        return process
    }

    private static func waitUntilListening(port: Int) async throws {
        for _ in 0..<100 {
            if (try? Self.exchange(
                port: port,
                body: "{}",
                headerName: "Mcp-Method",
                headerValue: "ping",
                readResponse: true)) != nil
            {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ProcessTestError.neverListened
    }

    private static func waitForExit(_ process: Process, within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !process.isRunning { return true }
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
        readResponse: Bool) throws -> WireResponse?
    {
        let fd = try Self.openSocket(port: port)
        defer { close(fd) }
        if readResponse {
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        try Self.write(fd, requestBytes(port: port, body: body, headerName: headerName, headerValue: headerValue))
        guard readResponse else { return nil }
        return try Self.readResponse(fd)
    }

    private static func requestBytes(port: Int, body: String, headerName: String, headerValue: String) -> Data {
        let payload = Data(body.utf8)
        let head = """
        POST /mcp HTTP/1.1\r
        Host: 127.0.0.1:\(port)\r
        Authorization: Bearer \(self.token)\r
        Content-Type: application/json\r
        MCP-Protocol-Version: \(self.version)\r
        \(headerName): \(headerValue)\r
        Content-Length: \(payload.count)\r
        \r

        """
        var requestData = Data(head.utf8)
        requestData.append(payload)
        return requestData
    }

    private static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if written <= 0 { throw ProcessTestError.neverListened }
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
            if read <= 0 { throw ProcessTestError.neverListened }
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
            if read <= 0 { break }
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
