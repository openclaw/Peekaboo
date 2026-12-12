import Foundation

/// Minimal HTTP/1.1 client for the wire tests: one connection, one request, raw bytes back.
///
/// Deliberately not URLSession: the tests need to see status lines and headers verbatim, send
/// duplicated headers and malformed bodies, and close a connection mid-response.
enum MCPHTTPTestClient {
    /// Writes after the server closes a connection must fail, not kill the test process.
    static let ignoreSigpipe: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    static let token = "test-token-0123456789abcdefghijklmnopqrstuvwxyz"

    struct Response: Sendable {
        let status: Int
        let headers: [(name: String, value: String)]
        let body: Data

        func header(_ name: String) -> String? {
            let lowered = name.lowercased()
            return self.headers.first { $0.name.lowercased() == lowered }?.value
        }

        var json: [String: Any]? {
            (try? JSONSerialization.jsonObject(with: self.body)) as? [String: Any]
        }

        var result: [String: Any]? {
            self.json?["result"] as? [String: Any]
        }

        var error: [String: Any]? {
            self.json?["error"] as? [String: Any]
        }
    }

    /// Sends one request over a fresh connection.
    static func send(
        to port: UInt16,
        method: String = "POST",
        path: String = "/mcp",
        headers extraHeaders: [(String, String)] = [],
        body: Data? = nil,
        timeout: TimeInterval = 5) throws -> Response
    {
        let fd = try self.connect(port: port, timeout: timeout)
        defer { close(fd) }
        try self.write(fd, requestBytes(method: method, path: path, headers: extraHeaders, body: body))
        let deadline = Date().addingTimeInterval(timeout)
        return try self.readResponse(fd, deadline: deadline)
    }

    /// One keep-alive socket, used by tests that need several requests on the same connection.
    final class Connection {
        private let fd: Int32
        private var buffer = Data()

        init(port: UInt16, timeout: TimeInterval = 15) throws {
            self.fd = try MCPHTTPTestClient.connect(port: port, timeout: timeout)
        }

        deinit {
            close(self.fd)
        }

        /// Writes one request without waiting for its response (for pipelining).
        func write(path: String = "/mcp", headers: [(String, String)], body: Data?) throws {
            try MCPHTTPTestClient.write(
                self.fd,
                MCPHTTPTestClient.requestBytes(method: "POST", path: path, headers: headers, body: body))
        }

        /// Writes raw bytes: a hand-built head, a partial body, or a head that declares a body it never sends.
        func writeRaw(_ data: Data) throws {
            try MCPHTTPTestClient.write(self.fd, data)
        }

        /// True when the server closed this connection before `timeout` (a clean EOF, not a timeout).
        func waitForEOF(timeout: TimeInterval = 5) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var byte: UInt8 = 0
                let count = recv(self.fd, &byte, 1, 0)
                if count == 0 {
                    return true
                }
                if count > 0 {
                    continue // unexpected bytes after the expected responses
                }
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                if code == .EAGAIN || code == .EWOULDBLOCK {
                    continue
                }
                return true // reset also means the server is done with the connection
            }
            return false
        }

        func readResponse(timeout: TimeInterval = 5) throws -> Response {
            try MCPHTTPTestClient.readMore(
                fd: self.fd,
                buffer: &self.buffer,
                deadline: Date().addingTimeInterval(timeout))
        }

        /// Closes the socket with an explicit TCP shutdown, so the peer sees a FIN mid-request rather
        /// than whatever an abrupt `close` leaves behind. Models a client that gives up on an in-flight
        /// call, and is idempotent (`deinit` closes again harmlessly).
        func disconnect() {
            _ = Darwin.shutdown(self.fd, SHUT_RDWR)
            close(self.fd)
        }

        /// One complete request/response on this connection.
        func send(
            path: String = "/mcp",
            headers: [(String, String)],
            body: Data?,
            timeout: TimeInterval = 5) throws -> Response
        {
            try self.write(path: path, headers: headers, body: body)
            return try self.readResponse(timeout: timeout)
        }
    }

    /// Sends one request and closes the socket before reading a response.
    static func sendAndAbandon(
        to port: UInt16,
        path: String = "/mcp",
        headers extraHeaders: [(String, String)] = [],
        body: Data? = nil) throws
    {
        let fd = try self.connect(port: port, timeout: 5)
        defer { close(fd) }
        try self.write(fd, requestBytes(method: "POST", path: path, headers: extraHeaders, body: body))
    }

    // MARK: - Request building

    static func requestBytes(
        method: String,
        path: String,
        headers: [(String, String)],
        body: Data?) -> Data
    {
        var lines = ["\(method) \(path) HTTP/1.1"]
        var present = Set<String>()
        for (name, value) in headers {
            lines.append("\(name): \(value)")
            present.insert(name.lowercased())
        }
        if !present.contains("host") { lines.append("Host: 127.0.0.1") }
        if !present.contains("content-length") {
            lines.append("Content-Length: \(body?.count ?? 0)")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body { data.append(body) }
        return data
    }

    // MARK: - Sockets

    fileprivate static func connect(port: UInt16, timeout: TimeInterval) throws -> Int32 {
        _ = self.ignoreSigpipe
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENOTSOCK) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            close(fd)
            throw POSIXError(.EINVAL)
        }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED
            close(fd)
            throw POSIXError(code)
        }
        return fd
    }

    fileprivate static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if written <= 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += written
            }
        }
    }

    private static func readResponse(_ fd: Int32, deadline: Date) throws -> Response {
        var buffer = Data()
        return try self.readMore(fd: fd, buffer: &buffer, deadline: deadline)
    }

    /// Reads one complete response, keeping any bytes of a following pipelined response in `buffer`.
    fileprivate static func readMore(fd: Int32, buffer: inout Data, deadline: Date) throws -> Response {
        let headerTerminator = Data("\r\n\r\n".utf8)
        while buffer.range(of: headerTerminator) == nil {
            guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
            buffer.append(try self.readChunk(fd, deadline: deadline))
        }
        guard let headerEnd = buffer.range(of: headerTerminator) else { throw POSIXError(.EBADMSG) }
        let headText = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        var headLines = headText.components(separatedBy: "\r\n")
        let statusLine = headLines.removeFirst()
        let status = Int(statusLine.split(separator: " ").dropFirst().first ?? "") ?? 0
        let headers = headLines.compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        var rest = Data(buffer[headerEnd.upperBound...])
        let expected = headers.first { $0.0.lowercased() == "content-length" }.flatMap { Int($0.1) } ?? 0
        while rest.count < expected {
            guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
            rest.append(try self.readChunk(fd, deadline: deadline))
        }
        let body = rest.prefix(expected)
        buffer = Data(rest.dropFirst(expected))
        return Response(status: status, headers: headers.map { (name: $0.0, value: $0.1) }, body: body)
    }

    private static func readChunk(_ fd: Int32, deadline: Date) throws -> Data {
        while true {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            let count = recv(fd, &buffer, buffer.count, 0)
            if count > 0 { return Data(buffer[..<count]) }
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            // The socket read timeout may be shorter than the response's total wait; keep waiting.
            if code == .EAGAIN || code == .EWOULDBLOCK, Date() < deadline { continue }
            throw POSIXError(code)
        }
    }
}
