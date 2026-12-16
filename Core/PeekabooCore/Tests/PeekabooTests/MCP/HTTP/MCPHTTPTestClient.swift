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
        try self.write(fd, self.requestBytes(method: method, path: path, headers: extraHeaders, body: body))
        let deadline = Date().addingTimeInterval(timeout)
        return try self.readResponse(fd, deadline: deadline)
    }

    /// One keep-alive socket, used by tests that need several requests on the same connection.
    final class Connection {
        /// `nil` once the socket has been closed, so `disconnect()` and `deinit` never double-close a
        /// descriptor that the OS may already have handed to another socket.
        private var fd: Int32?
        private var buffer = Data()
        /// Test hook: runs once, at the moment this owner releases the descriptor.
        private let onClose: (() -> Void)?

        init(port: UInt16, timeout: TimeInterval = 15) throws {
            self.fd = try MCPHTTPTestClient.connect(port: port, timeout: timeout)
            self.onClose = nil
        }

        /// Test-only owner around an existing descriptor, so a regression test can observe the close.
        init(fileDescriptor: Int32, onClose: (() -> Void)? = nil) {
            self.fd = fileDescriptor
            self.onClose = onClose
        }

        deinit {
            self.closeSocket()
        }

        /// The single owner of the descriptor; safe to call more than once.
        private func closeSocket(reset: Bool = false) {
            guard let descriptor = self.fd else { return }
            self.fd = nil
            self.onClose?()
            if !reset { _ = Darwin.shutdown(descriptor, SHUT_RDWR) }
            close(descriptor)
        }

        /// The live descriptor; throws once the connection has been disconnected.
        private func openDescriptor() throws -> Int32 {
            guard let fd = self.fd else { throw POSIXError(.EBADF) }
            return fd
        }

        /// Writes one request without waiting for its response (for pipelining).
        func write(path: String = "/mcp", headers: [(String, String)], body: Data?) throws {
            let descriptor = try self.openDescriptor()
            try MCPHTTPTestClient.write(
                descriptor,
                MCPHTTPTestClient.requestBytes(method: "POST", path: path, headers: headers, body: body))
        }

        /// Writes raw bytes: a hand-built head, a partial body, or a head that declares a body it never sends.
        func writeRaw(_ data: Data) throws {
            let descriptor = try self.openDescriptor()
            try MCPHTTPTestClient.write(descriptor, data)
        }

        /// True only when the peer closed this connection with a clean EOF before `timeout`. A socket this
        /// owner already closed, a reset, or a timeout is not a peer EOF.
        func waitForEOF(timeout: TimeInterval = 5) -> Bool {
            self.waitForPeerClose(timeout: timeout, requireCleanEOF: true)
        }

        /// True when the peer is done with this connection before `timeout`: a clean EOF or a reset. Use
        /// this when only termination matters; `waitForEOF` distinguishes a clean FIN.
        func waitForClose(timeout: TimeInterval = 5) -> Bool {
            self.waitForPeerClose(timeout: timeout, requireCleanEOF: false)
        }

        private func waitForPeerClose(timeout: TimeInterval, requireCleanEOF: Bool) -> Bool {
            guard let descriptor = self.fd else { return false }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var byte: UInt8 = 0
                let count = recv(descriptor, &byte, 1, 0)
                if count == 0 {
                    return true // clean FIN: the peer is done with the connection
                }
                if count > 0 {
                    continue // unexpected bytes after the expected responses
                }
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                if code == .EAGAIN || code == .EWOULDBLOCK {
                    continue
                }
                return !requireCleanEOF // a reset is a closed connection, but not a clean EOF
            }
            return false
        }

        func readResponse(timeout: TimeInterval = 5) throws -> Response {
            let descriptor = try self.openDescriptor()
            return try MCPHTTPTestClient.readMore(
                fd: descriptor,
                buffer: &self.buffer,
                deadline: Date().addingTimeInterval(timeout))
        }

        /// Closes the socket with an explicit TCP shutdown, so the peer sees a FIN mid-request rather
        /// than whatever an abrupt `close` leaves behind. Models a client that gives up on an in-flight
        /// call. Idempotent, and `deinit` runs through the same single-owner close.
        func disconnect() {
            self.closeSocket()
        }

        func finishWriting() throws {
            guard try Darwin.shutdown(self.openDescriptor(), SHUT_WR) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        /// Abort with TCP RST; a clean FIN is indistinguishable from a writable half-close.
        func reset() throws {
            let descriptor = try self.openDescriptor()
            var option = linger(l_onoff: 1, l_linger: 0)
            let size = socklen_t(MemoryLayout<linger>.size)
            guard setsockopt(descriptor, SOL_SOCKET, SO_LINGER, &option, size) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            self.closeSocket(reset: true)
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
        let connection = try Connection(port: port, timeout: 5)
        try connection.write(path: path, headers: extraHeaders, body: body)
        try connection.reset()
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
            try buffer.append(self.readChunk(fd, deadline: deadline))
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
            try rest.append(self.readChunk(fd, deadline: deadline))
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
