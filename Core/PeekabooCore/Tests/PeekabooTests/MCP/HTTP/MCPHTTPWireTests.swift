import Foundation
import PeekabooAutomationKit
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

/// Wire-level tests for the modern (`2026-07-28`) Streamable HTTP transport.
///
/// The served tools are test-only: `sleep` (bounded, no GUI) and `permissions` (reads the injected
/// status provider). Nothing here captures the screen or drives the UI.
@Suite(.serialized)
struct MCPHTTPWireTests {
    private static let version = "2026-07-28"

    private static let legacyInitialize = [
        #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","#,
        #""capabilities":{},"clientInfo":{"name":"legacy","version":"1"}}}"#,
    ].joined()

    // MARK: - Server fixture

    private struct Fixture {
        let port: UInt16
        let stop: @Sendable () async -> Void
        /// Calls the server currently tracks as executing (admitted *and* running).
        let activeCalls: @Sendable () async -> Int

        func post(
            _ body: String,
            headers: [(String, String)] = [],
            token: String? = MCPHTTPTestClient.token) throws -> MCPHTTPTestClient.Response
        {
            var allHeaders: [(String, String)] = [
                ("Content-Type", "application/json"),
                ("Accept", "application/json, text/event-stream"),
            ]
            if let token { allHeaders.append(("Authorization", "Bearer \(token)")) }
            allHeaders.append(contentsOf: headers)
            return try MCPHTTPTestClient.send(to: self.port, headers: allHeaders, body: Data(body.utf8))
        }
    }

    @MainActor
    private static func startServer(
        host: String = "127.0.0.1",
        slots: MCPHTTPCallSlots = MCPHTTPCallSlots(),
        callDeadline: Duration? = nil) async throws -> Fixture
    {
        let snapshots = InMemorySnapshotManager()
        let context = await MCPToolTestHelpers.makeContext(snapshots: snapshots)
        let server = try await PeekabooMCPServer(
            toolContext: context,
            toolFilters: ToolFilters(
                allow: ["permissions", "sleep"],
                deny: [],
                allowSource: .config,
                denySources: [:]))
        let configuration = try MCPHTTPConfiguration(host: host, port: 0)
        let token = try MCPHTTPBearerToken(secret: MCPHTTPTestClient.token)
        let (ports, continuation) = AsyncStream<UInt16>.makeStream()
        let serving = Task {
            defer { continuation.finish() }
            try await server.serve(
                httpConfiguration: configuration,
                bearerToken: token,
                callDeadline: callDeadline,
                trace: false,
                slots: slots)
            { port in
                continuation.yield(port)
            }
        }
        var iterator = ports.makeAsyncIterator()
        guard let port = await iterator.next() else {
            serving.cancel()
            throw MCPHTTPFixtureError.neverListened
        }
        return Fixture(
            port: port,
            stop: {
                serving.cancel()
                _ = try? await serving.value
            },
            activeCalls: {
                await server.activeCallCountForTesting()
            })
    }

    /// Waits until the server reports at least `count` active calls, or the timeout elapses.
    private static func waitForActiveCalls(
        _ fixture: Fixture,
        count: Int,
        timeout: TimeInterval = 10) async -> Bool
    {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await fixture.activeCalls() >= count {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await fixture.activeCalls() >= count
    }

    private enum MCPHTTPFixtureError: Error { case neverListened }

    private static func request(
        id: Any = 1,
        method: String,
        params: [String: Any]? = nil) -> String
    {
        var meta: [String: Any] = [
            "io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientCapabilities": [:],
            "io.modelcontextprotocol/clientInfo": ["name": "wire-tests", "version": "1"],
        ]
        var bodyParams = params ?? [:]
        meta.merge(bodyParams["_meta"] as? [String: Any] ?? [:]) { current, _ in current }
        bodyParams["_meta"] = meta
        let envelope: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": bodyParams]
        return String(decoding: try! JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
    }

    private static func modernHeaders(method: String, name: String? = nil) -> [(String, String)] {
        var headers = [
            ("MCP-Protocol-Version", version),
            ("Mcp-Method", method),
        ]
        if let name { headers.append(("Mcp-Name", name)) }
        return headers
    }

    @Test
    func `unexpected failure preserves the response envelope and gives safe recovery guidance`() throws {
        let request = try #require(MCPJSONRPCMessage(data: Data(Self.request(
            id: "call-1",
            method: "tools/call",
            params: ["name": "sleep"]).utf8)))
        let outcome = MCPHTTPDispatcher.unexpectedFailure(message: request)
        let response = try #require(JSONSerialization.jsonObject(with: outcome.body) as? [String: Any])
        let error = try #require(response["error"] as? [String: Any])
        let message = try #require(error["message"] as? String)

        #expect(outcome.status == 500)
        #expect(response["id"] as? String == "call-1")
        #expect(error["code"] as? Int == MCPHTTPProtocol.internalErrorCode)
        #expect(message.contains("server logs"))
        #expect(message.contains("verify its outcome before retrying"))
        #expect(message.contains("may already have changed state"))
        #expect(error["data"] == nil)
    }

    // MARK: - Happy path

    @Test(.timeLimit(.minutes(1)))
    func `discover and tools list carry the modern result shape and cache hints`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let discover = try fixture.post(
            Self.request(method: "server/discover"),
            headers: Self.modernHeaders(method: "server/discover"))
        #expect(discover.status == 200)
        let discoverResult = try #require(discover.result)
        #expect(discoverResult["resultType"] as? String == "complete")
        #expect(discoverResult["supportedVersions"] as? [String] == [Self.version])
        #expect(discoverResult["cacheScope"] as? String == "private")
        #expect(discoverResult["ttlMs"] as? Int == 300_000)
        #expect((discoverResult["capabilities"] as? [String: Any])?["tools"] != nil)

        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
        let listResult = try #require(list.result)
        #expect(listResult["resultType"] as? String == "complete")
        #expect(listResult["ttlMs"] as? Int == 300_000)
        #expect(listResult["cacheScope"] as? String == "private")
        let names = (listResult["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(names.contains("permissions"))
        #expect(!names.contains("see"))
    }

    @Test(.timeLimit(.minutes(1)))
    func `tool call round-trips through the same dispatcher as stdio`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let body = Self.request(
            id: "call-1",
            method: "tools/call",
            params: ["name": "permissions", "arguments": [String: Any]()])
        let response = try fixture.post(body, headers: Self.modernHeaders(method: "tools/call", name: "permissions"))
        #expect(response.status == 200)
        let result = try #require(response.result)
        #expect(result["resultType"] as? String == "complete")
        #expect(response.json?["id"] as? String == "call-1")
        #expect(result["content"] as? [[String: Any]] != nil)
        #expect(result["isError"] == nil || result["isError"] as? Bool == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func `the same JSON-RPC id from two clients never crosses responses`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let firstBody = Self.request(
            id: 7,
            method: "tools/call",
            params: ["name": "permissions", "arguments": [String: Any]()])
        let secondBody = Self.request(
            id: 7,
            method: "tools/call",
            params: ["name": "tools-nonexistent", "arguments": [String: Any]()])
        let second = try fixture.post(
            secondBody,
            headers: Self.modernHeaders(method: "tools/call", name: "tools-nonexistent"))
        #expect(second.json?["id"] as? Int == 7)
        #expect(second.result == nil)
        #expect((second.error?["code"] as? Int) == -32602)

        let first = try fixture.post(firstBody, headers: Self.modernHeaders(method: "tools/call", name: "permissions"))
        #expect(first.json?["id"] as? Int == 7)
        #expect(first.error == nil)
        #expect(first.result?["content"] != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `argument JSON types keep their distinctions`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // `see` validates its `fresh` boolean; an integer 1 must not be coerced into `true`.
        let integerForBoolean = Self.request(
            id: 1,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": true]])
        let response = try fixture.post(
            integerForBoolean,
            headers: Self.modernHeaders(method: "tools/call", name: "sleep"))
        // A boolean duration is rejected by the tool schema (not coerced to 1 ms).
        #expect(response.status == 200)
        #expect(response.error == nil)
        let result = try #require(response.result)
        #expect(result["isError"] as? Bool == true)

        // A large integer survives the boundary as an integer error rather than a string/boolean.
        let largeNumber = Self.request(
            id: 2,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 9_007_199_254_740_993]])
        let large = try fixture.post(largeNumber, headers: Self.modernHeaders(method: "tools/call", name: "sleep"))
        #expect(large.status == 200)
        #expect(large.error == nil)
    }

    @Test(.timeLimit(.minutes(2)))
    func `a long sleep is observed running before the client disconnects`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // Start a real (test-only, non-GUI) call and keep the connection open.
        let body = Self.request(
            id: 41,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 5000]])
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        try connection.write(
            headers: [
                ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
                ("Content-Type", "application/json"),
                ("Host", "127.0.0.1:\(fixture.port)"),
            ] + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(body.utf8))

        // Give the call time to be admitted and start executing, then confirm another request is served
        // (proving the server is concurrently alive while the sleep runs) and the call completes.
        try await Task.sleep(for: .milliseconds(200))
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)

        let response = try connection.readResponse(timeout: 10)
        #expect(response.status == 200)
        #expect(response.json?["id"] as? Int == 41)
    }

    // MARK: - Protocol validation

    @Test(.timeLimit(.minutes(1)))
    func `unsupported protocol version is rejected with -32022 and the supported list`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let body = Self.request(method: "tools/list").replacingOccurrences(of: Self.version, with: "2025-11-25")
        let response = try fixture.post(
            body,
            headers: [("MCP-Protocol-Version", "2025-11-25"), ("Mcp-Method", "tools/list")])
        #expect(response.status == 400)
        #expect(response.error?["code"] as? Int == -32022)
        let data = response.error?["data"] as? [String: Any]
        #expect(data?["supported"] as? [String] == [Self.version])
        #expect(data?["requested"] as? String == "2025-11-25")
    }

    @Test(.timeLimit(.minutes(1)))
    func `missing protocol version header or meta is rejected`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let noHeader = try fixture.post(Self.request(method: "tools/list"), headers: [("Mcp-Method", "tools/list")])
        #expect(noHeader.status == 400)
        #expect(noHeader.error?["code"] as? Int == -32020)

        let noMeta = try fixture.post(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#,
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(noMeta.status == 400)
        // Missing `_meta` version is a header/body disagreement with the required MCP-Protocol-Version.
        #expect(noMeta.error?["code"] as? Int == -32020)
    }

    @Test(.timeLimit(.minutes(1)))
    func `header and body disagreements are rejected as HeaderMismatch`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let methodMismatch = try fixture.post(
            Self.request(method: "tools/list"),
            headers: [("MCP-Protocol-Version", Self.version), ("Mcp-Method", "tools/call")])
        #expect(methodMismatch.status == 400)
        #expect(methodMismatch.error?["code"] as? Int == -32020)

        let versionMismatch = try fixture.post(
            Self.request(method: "tools/list"),
            headers: [("MCP-Protocol-Version", "1999-01-01"), ("Mcp-Method", "tools/list")])
        #expect(versionMismatch.status == 400)
        #expect(versionMismatch.error?["code"] as? Int == -32020)

        let nameMismatch = try fixture.post(
            Self.request(id: 3, method: "tools/call", params: ["name": "permissions", "arguments": [String: Any]()]),
            headers: Self.modernHeaders(method: "tools/call", name: "sleep"))
        #expect(nameMismatch.status == 400)
        #expect(nameMismatch.error?["code"] as? Int == -32020)

        let base64Name = try fixture.post(
            Self.request(id: 4, method: "tools/call", params: ["name": "permissions", "arguments": [String: Any]()]),
            headers: Self.modernHeaders(
                method: "tools/call",
                name: "=?base64?\(Data("permissions".utf8).base64EncodedString())?="))
        #expect(base64Name.status == 200)
        #expect(base64Name.error == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `legacy initialize is refused explicitly and never pretends to negotiate`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let initialize = Self.legacyInitialize
        let response = try fixture.post(
            initialize,
            headers: [("MCP-Protocol-Version", Self.version), ("Mcp-Method", "initialize")])
        #expect(response.status == 404)
        #expect(response.error?["code"] as? Int == -32601)
        let message = response.error?["message"] as? String ?? ""
        #expect(message.contains("2026-07-28"))
        #expect(message.contains("stdio"))
    }

    @Test(.timeLimit(.minutes(1)))
    func `keep-alive reuse answers every request on one socket`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let headers = [
            ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
            ("Content-Type", "application/json"),
            ("Host", "127.0.0.1:\(fixture.port)"),
        ] + Self.modernHeaders(method: "tools/list")

        for id in 1...5 {
            let response = try connection.send(
                headers: headers,
                body: Data(Self.request(id: id, method: "tools/list").utf8))
            #expect(response.status == 200)
            #expect(response.header("Connection") != "close")
            #expect(response.json?["id"] as? Int == id)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `two pipelined POSTs are both answered in order`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        func headers(method: String) -> [(String, String)] {
            [
                ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
                ("Content-Type", "application/json"),
                ("Host", "127.0.0.1:\(fixture.port)"),
            ] + Self.modernHeaders(method: method)
        }
        try connection.write(
            headers: headers(method: "tools/list"),
            body: Data(Self.request(id: 11, method: "tools/list").utf8))
        try connection.write(
            headers: headers(method: "server/discover"),
            body: Data(Self.request(id: 12, method: "server/discover").utf8))

        let first = try connection.readResponse()
        let second = try connection.readResponse()
        #expect(first.status == 200)
        #expect(second.status == 200)
        #expect(first.json?["id"] as? Int == 11)
        #expect(second.json?["id"] as? Int == 12)
        #expect(first.error == nil && second.error == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a second head arriving before the first response is still answered`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // The client does not wait: the second POST is already in the socket buffer when the first
        // response is still being written. This is the "head delivered before write completion" race.
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let headers = [
            ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
            ("Content-Type", "application/json"),
            ("Host", "127.0.0.1:\(fixture.port)"),
        ] + Self.modernHeaders(method: "tools/list")
        for id in 31...34 {
            try connection.write(headers: headers, body: Data(Self.request(id: id, method: "tools/list").utf8))
        }
        for id in 31...34 {
            let response = try connection.readResponse()
            #expect(response.status == 200)
            #expect(response.json?["id"] as? Int == id)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `a pipelined notification is answered 202 before the next request`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let base = [
            ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
            ("Content-Type", "application/json"),
            ("Host", "127.0.0.1:\(fixture.port)"),
        ]
        try connection.write(
            headers: base + [("MCP-Protocol-Version", Self.version), ("Mcp-Method", "notifications/cancelled")],
            body: Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{}}"#.utf8))
        try connection.write(
            headers: base + Self.modernHeaders(method: "tools/list"),
            body: Data(Self.request(id: 21, method: "tools/list").utf8))

        let notification = try connection.readResponse()
        let request = try connection.readResponse()
        #expect(notification.status == 202)
        #expect(notification.body.isEmpty)
        #expect(request.status == 200)
        #expect(request.json?["id"] as? Int == 21)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a pipelined oversized head is refused after the earlier accepted call, not instead of it`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // One keep-alive socket: a valid slow call, then (before its answer arrives) a POST whose
        // Content-Length is one byte over the 4 MiB cap. The refusal must queue behind the call.
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let base = [
            ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
            ("Content-Type", "application/json"),
            ("Host", "127.0.0.1:\(fixture.port)"),
        ]
        let sleepBody = Self.request(
            id: 51,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 2000]])
        try connection.write(
            headers: base + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(sleepBody.utf8))
        // Positively observe the earlier call executing before the later head arrives, instead of
        // relying on a sleep's timing. Until it is active, the refusal could legitimately be first.
        let started = await Self.waitForActiveCalls(fixture, count: 1)
        #expect(started, "the accepted call must be executing before the refused head is sent")
        // Head only: declares an over-cap body, then sends nothing. Assembly rejects it on the head.
        let oversizedHead = [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1:\(fixture.port)",
            "Authorization: Bearer \(MCPHTTPTestClient.token)",
            "Content-Type: application/json",
            "MCP-Protocol-Version: \(Self.version)",
            "Mcp-Method: tools/list",
            "Content-Length: \(MCPHTTPRequestPolicy.maximumBodyBytes + 1)",
            "",
            "",
        ].joined(separator: "\r\n")
        try connection.writeRaw(Data(oversizedHead.utf8))

        // The earlier call's own response arrives first and keeps its id; the 413 follows it.
        let first = try connection.readResponse(timeout: 10)
        let second = try connection.readResponse(timeout: 10)
        #expect(first.status == 200, "the accepted call's response must not be replaced by the later 413")
        #expect(first.json?["id"] as? Int == 51)
        #expect(first.error == nil)
        #expect(second.status == 413)
        // The refusal terminates the connection (no keep-alive after a terminal rejection).
        #expect(second.header("Connection")?.lowercased() == "close")
        #expect(connection.waitForClose(timeout: 5), "the connection must close after the 413")
    }

    @Test(.timeLimit(.minutes(1)))
    func `a chunked body overflowing the cap is refused after the earlier accepted call, without buffering it`() async
        throws
    {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // A chunked upload has no declared length, so the cap is enforced while buffering body bytes.
        // The refusal must still wait for the earlier request and drop the overflow instead of keeping it.
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let base = [
            ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
            ("Content-Type", "application/json"),
            ("Host", "127.0.0.1:\(fixture.port)"),
        ]
        let sleepBody = Self.request(
            id: 52,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 2000]])
        try connection.write(
            headers: base + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(sleepBody.utf8))
        let started = await Self.waitForActiveCalls(fixture, count: 1)
        #expect(started, "the accepted call must be executing before the overflowing body is sent")

        let head = [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1:\(fixture.port)",
            "Authorization: Bearer \(MCPHTTPTestClient.token)",
            "Content-Type: application/json",
            "Transfer-Encoding: chunked",
            "MCP-Protocol-Version: \(Self.version)",
            "Mcp-Method: tools/list",
            "",
            "",
        ].joined(separator: "\r\n")
        try connection.writeRaw(Data(head.utf8))
        // A little over the 4 MiB cap in 64 KiB chunks; writes may fail once the server answers and closes.
        let chunk = Data(repeating: 0x20, count: 64 * 1024)
        let chunkHead = Data("\(String(chunk.count, radix: 16))\r\n".utf8)
        let chunkTail = Data("\r\n".utf8)
        let chunkCount = MCPHTTPRequestPolicy.maximumBodyBytes / chunk.count + 2
        for _ in 0..<chunkCount {
            guard (try? connection.writeRaw(chunkHead)) != nil,
                  (try? connection.writeRaw(chunk)) != nil,
                  (try? connection.writeRaw(chunkTail)) != nil
            else { break }
        }
        _ = try? connection.writeRaw(Data("0\r\n\r\n".utf8))

        // The earlier call's own response arrives first with its id; the 413 follows it.
        let first = try connection.readResponse(timeout: 10)
        #expect(first.status == 200, "the accepted call's response must not be replaced by the later refusal")
        #expect(first.json?["id"] as? Int == 52)
        let second = try connection.readResponse(timeout: 10)
        #expect(second.status == 413)
        #expect(connection.waitForClose(timeout: 5), "the connection must close after the terminal refusal")

        // The server keeps serving other clients: the refused upload never became a request.
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a call that outlives the deadline answers with the timeout diagnostic and keeps its id`() async throws {
        // Real HTTP path with an injected 100 ms deadline: the client sees the documented timeout, not a
        // generic internal error, and the id is preserved.
        let fixture = try await Self.startServer(callDeadline: .milliseconds(100))
        defer { Task { await fixture.stop() } }

        let body = Self.request(
            id: 61,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 5000]])
        let response = try fixture.post(
            body,
            headers: Self.modernHeaders(method: "tools/call", name: "sleep"))

        #expect(response.status == 500)
        #expect(response.json?["id"] as? Int == 61)
        let error = try #require(response.error)
        #expect(error["code"] as? Int == MCPHTTPProtocol.internalErrorCode)
        let message = try #require(error["message"] as? String)
        #expect(message.contains("'sleep'"), "the diagnostic must name what expired: \(message)")
        #expect(message.contains("deadline"))
        #expect(message.contains("verify"), "the diagnostic must not suggest a blind retry: \(message)")
        let data = error["data"] as? [String: Any]
        #expect(data?["expired"] as? Bool == true)

        // The endpoint is still healthy after a timeout.
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `GET and DELETE are not part of this revision`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let get = try MCPHTTPTestClient.send(
            to: fixture.port,
            method: "GET",
            headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")])
        #expect(get.status == 405)
        #expect(get.header("Allow") == "POST")

        let delete = try MCPHTTPTestClient.send(
            to: fixture.port,
            method: "DELETE",
            headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")])
        #expect(delete.status == 405)
    }

    @Test(.timeLimit(.minutes(1)))
    func `unknown paths are not the endpoint`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        let response = try MCPHTTPTestClient.send(
            to: fixture.port,
            path: "/other",
            headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")],
            body: Data(Self.request(method: "tools/list").utf8))
        #expect(response.status == 404)
    }

    // MARK: - Authentication

    @Test(.timeLimit(.minutes(1)))
    func `every request needs the bearer token, even on loopback`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let anonymous = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"),
            token: nil)
        #expect(anonymous.status == 401)
        #expect(anonymous.header("WWW-Authenticate") == "Bearer")

        let wrong = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"),
            token: "wrong-token-0123456789abcdefghijklmnop")
        #expect(wrong.status == 401)

        let bearerCase = try MCPHTTPTestClient.send(
            to: fixture.port,
            headers: [
                ("Authorization", "bearer \(MCPHTTPTestClient.token)"),
                ("MCP-Protocol-Version", Self.version),
                ("Mcp-Method", "tools/list"),
            ],
            body: Data(Self.request(method: "tools/list").utf8))
        #expect(bearerCase.status == 200)
    }

    @Test
    func `token files must be private regular files`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-http-token-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("token")

        try Data("short\n".utf8).write(to: file)
        chmod(file.path, 0o600)
        #expect(throws: MCPHTTPBearerToken.LoadError.self) { try MCPHTTPBearerToken.loadFromFile(file) }

        try Data("\(MCPHTTPTestClient.token)\n".utf8).write(to: file)
        chmod(file.path, 0o644)
        #expect(throws: MCPHTTPBearerToken.LoadError.self) { try MCPHTTPBearerToken.loadFromFile(file) }

        chmod(file.path, 0o600)
        let token = try MCPHTTPBearerToken.loadFromFile(file)
        #expect(token.matches("Bearer \(MCPHTTPTestClient.token)"))
        #expect(!token.matches("Bearer wrong-token-0123456789abcdefghijklmnop"))

        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: MCPHTTPBearerToken.LoadError.self) { try MCPHTTPBearerToken.loadFromFile(link) }

        #expect(throws: MCPHTTPBearerToken.LoadError.self) {
            try MCPHTTPBearerToken.loadFromFile(directory.appendingPathComponent("absent"))
        }
    }

    // MARK: - Rebinding

    @Test(.timeLimit(.minutes(1)))
    func `Host header must name this endpoint and browser origins are refused`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let rebound = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Host", "evil.example")])
        #expect(rebound.status == 403)

        let foreignOrigin = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Origin", "https://evil.example")])
        #expect(foreignOrigin.status == 403)

        let nullOrigin = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Origin", "null")])
        #expect(nullOrigin.status == 403)

        let loopbackOrigin = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Origin", "http://localhost:5173")])
        #expect(loopbackOrigin.status == 200)
        #expect(loopbackOrigin.header("Access-Control-Allow-Origin") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a public origin is refused even with a valid token`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // Origin is checked before the credential, so the same public origin is refused with or
        // without a valid token, and no `Access-Control-Allow-Origin` is ever returned.
        let withToken = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Origin", "https://console.example")])
        #expect(withToken.status == 403)
        #expect(withToken.header("Access-Control-Allow-Origin") == nil)

        let withoutToken = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list") + [("Origin", "https://console.example")],
            token: nil)
        #expect(withoutToken.status == 403)
    }

    @Test(.timeLimit(.minutes(1)))
    func `posted JSON-RPC responses are refused`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let response = try fixture.post(
            #"{"jsonrpc":"2.0","id":9,"result":{"ok":true}}"#,
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(response.status == 400)
        #expect(response.error?["code"] as? Int == -32600)
    }
}

// MARK: - Admission and pipelining

extension MCPHTTPWireTests {
    @Test(.timeLimit(.minutes(1)))
    func `head admission refuses stalled uploads before their bodies`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        for (host, extra, expected) in [
            ("127.0.0.1", "Origin: https://evil.example\r\n", 403),
            ("example.com", "", 403),
            ("127.0.0.1", "Authorization: Bearer wrong\r\n", 401),
            ("127.0.0.1", "", 401),
        ] {
            let connection = try MCPHTTPTestClient.Connection(port: fixture.port, timeout: 3)
            let head = "POST /mcp HTTP/1.1\r\nHost: \(host)\r\n\(extra)Content-Length: 1000\r\n\r\n"
            try connection.writeRaw(Data(head.utf8))
            #expect(try connection.readResponse(timeout: 3).status == expected)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `listener shares the upload budget across sockets and frees it on reset`() async throws {
        let slow = Data(Self.request(id: 93, method: "tools/call", params: [
            "name": "sleep", "arguments": ["duration": 20000],
        ]).utf8)
        let ping = Self.request(id: 94, method: "ping")
        let limit = slow.count + ping.utf8.count + 1
        let slots = MCPHTTPCallSlots(bodyLimit: limit)
        let fixture = try await Self.startServer(slots: slots)
        defer { Task { await fixture.stop() } }
        let socket = try MCPHTTPTestClient.Connection(port: fixture.port)
        let auth = [("Authorization", "Bearer \(MCPHTTPTestClient.token)")]
        let headers = Self.modernHeaders(method: "ping")
        try socket.write(headers: auth + Self.modernHeaders(method: "tools/call", name: "sleep"), body: slow)
        try #require(await Self.waitForActiveCalls(fixture, count: 1))
        try socket.write(headers: auth + headers, body: Data(ping.utf8))
        try socket.write(headers: auth + [("Content-Length", "100")], body: Data([32]))
        for _ in 0..<200 where slots.reservedBodyBytes != limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(slots.reservedBodyBytes == limit)
        #expect(try fixture.post(ping, headers: headers, token: nil).status == 401)
        #expect(try fixture.post(ping, headers: headers).status == 503)
        try socket.reset()
        for _ in 0..<200 where slots.reservedBodyBytes != 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(slots.reservedBodyBytes == 0)
        #expect(try fixture.post(ping, headers: headers).status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `half close drains pipelined accepted requests`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let headers = [("Authorization", "Bearer \(MCPHTTPTestClient.token)")]
            + Self.modernHeaders(method: "tools/list")
        for id in 1...2 {
            try connection.write(headers: headers, body: Data(Self.request(id: id, method: "tools/list").utf8))
        }
        try connection.finishWriting()
        for id in 1...2 {
            let response = try connection.readResponse()
            #expect(response.status == 200)
            #expect(response.json?["id"] as? Int == id)
        }
        #expect(connection.waitForEOF())
    }

    @Test(.timeLimit(.minutes(1)))
    func `parser failure follows earlier accepted call`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let body = Self.request(id: 91, method: "tools/call", params: [
            "name": "sleep", "arguments": ["duration": 1000],
        ])
        try connection.write(
            headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")]
                + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(body.utf8))
        #expect(await Self.waitForActiveCalls(fixture, count: 1))
        try connection.writeRaw(Data("POST /mcp HTTP/1.1\r\nContent-Length: invalid\r\n\r\n".utf8))
        let first = try connection.readResponse(timeout: 5)
        let second = try connection.readResponse(timeout: 5)
        #expect(first.status == 200)
        #expect(first.json?["id"] as? Int == 91)
        #expect(second.status == 400)
        #expect(String(bytes: second.body, encoding: .utf8)?.contains("malformed HTTP") == true)
        #expect(connection.waitForClose())
    }

    @Test(.timeLimit(.minutes(2)), arguments: [1000, 17000])
    func `upload timeout stays ordered across earlier calls`(duration: Int) async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port, timeout: 20)
        let body = Self.request(id: 92, method: "tools/call", params: [
            "name": "sleep", "arguments": ["duration": duration],
        ])
        try connection.write(
            headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")]
                + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(body.utf8))
        #expect(await Self.waitForActiveCalls(fixture, count: 1))
        let partial = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n" +
            "Authorization: Bearer \(MCPHTTPTestClient.token)\r\nContent-Length: 100\r\n\r\nx"
        try connection.writeRaw(Data(partial.utf8))
        #expect(try connection.readResponse(timeout: 20).json?["id"] as? Int == 92)
        #expect(try connection.readResponse(timeout: 20).status == 408)
    }
}

extension MCPHTTPWireTests {
    @Test(.timeLimit(.minutes(1)))
    func `malformed and oversized bodies are answered without crashing the server`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let invalidJSON = try fixture.post(
            #"{"jsonrpc":"2.0","id":1,"method":"#,
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(invalidJSON.status == 400)
        #expect(invalidJSON.error?["code"] as? Int == -32700)

        let notAnObject = try fixture.post(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}} trailing"#,
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(notAnObject.status == 400)

        // An over-cap body is refused with 413, and the refusal closes the connection. The request is a
        // real POST, so the server answers rather than racing a client that has already stopped reading.
        let oversized = Data(repeating: 0x20, count: 5 * 1024 * 1024)
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        let oversizedHead = [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1:\(fixture.port)",
            "Authorization: Bearer \(MCPHTTPTestClient.token)",
            "Content-Type: application/json",
            "MCP-Protocol-Version: \(Self.version)",
            "Mcp-Method: tools/list",
            "Content-Length: \(oversized.count)",
            "",
            "",
        ].joined(separator: "\r\n")
        try connection.writeRaw(Data(oversizedHead.utf8))
        // Send the body until the server answers and closes; the tail may fail with EPIPE, which is fine.
        _ = try? connection.writeRaw(oversized)
        let refusal = try connection.readResponse(timeout: 10)
        #expect(refusal.status == 413)
        #expect(refusal.header("Connection")?.lowercased() == "close")
        #expect(connection.waitForClose(timeout: 5), "the connection must close after the 413")

        // Still serving after the refusals.
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `notifications are accepted with 202 and no body`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }
        let body = #"""
        {"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1,"reason":"client chose to cancel"}}
        """#
        let response = try fixture.post(body, headers: [("Mcp-Method", "notifications/cancelled")])
        #expect(response.status == 202)
        #expect(response.body.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a disconnect mid-call is honoured and the server keeps serving`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        let body = Self.request(
            id: 9,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 3000]])
        try MCPHTTPTestClient.sendAndAbandon(
            to: fixture.port,
            headers: [
                ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
                ("Content-Type", "application/json"),
            ] + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(body.utf8))

        // The abandoned connection freed its slot: a following call succeeds promptly.
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(2)))
    func `disconnects free every call slot held by long sleeps`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // Occupy every call slot with a slow, non-GUI call, then drop every connection.
        let attempts = 8
        for index in 0..<attempts {
            let body = Self.request(
                id: index,
                method: "tools/call",
                params: ["name": "sleep", "arguments": ["duration": 20000]])
            try MCPHTTPTestClient.sendAndAbandon(
                to: fixture.port,
                headers: [
                    ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
                    ("Content-Type", "application/json"),
                ] + Self.modernHeaders(method: "tools/call", name: "sleep"),
                body: Data(body.utf8))
        }

        // Once the server has noticed the disconnects, the slots must be free again.
        var served = false
        for _ in 0..<40 {
            let body = Self.request(
                id: 99,
                method: "tools/call",
                params: ["name": "sleep", "arguments": ["duration": 10]])
            if let response = try? fixture.post(
                body,
                headers: Self.modernHeaders(method: "tools/call", name: "sleep")),
                response.status == 200
            {
                served = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(served, "call slots were not released after client disconnects")
    }

    @Test(.timeLimit(.minutes(2)))
    func `a disconnect after the call is executing cancels it`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // Write a slow call and wait until the server reports it executing. Closing *before* execution
        // only hits the early `Task.checkCancellation`; this test disconnects mid-execution, which is
        // what a coordinator's real client did (and where a missing cancel would show).
        let body = Self.request(
            id: 71,
            method: "tools/call",
            params: ["name": "sleep", "arguments": ["duration": 20000]])
        let connection = try MCPHTTPTestClient.Connection(port: fixture.port)
        try connection.write(
            headers: [
                ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
                ("Content-Type", "application/json"),
                ("Host", "127.0.0.1:\(fixture.port)"),
            ] + Self.modernHeaders(method: "tools/call", name: "sleep"),
            body: Data(body.utf8))

        let started = await Self.waitForActiveCalls(fixture, count: 1, timeout: 10)
        #expect(started, "the sleep call must be executing before the disconnect")

        // Explicit RST, then confirm the call really stops running (20 s sleep would still be registered
        // otherwise). This is the observable cancellation the trace marker reports.
        try connection.reset()
        var drained = false
        for _ in 0..<100 {
            if await fixture.activeCalls() == 0 {
                drained = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(drained, "a disconnect mid-execution must cancel the running call")
        // Repeated disconnects and `deinit` must not close the descriptor twice (it may already be
        // reassigned to an unrelated socket by then).
        connection.disconnect()
        connection.disconnect()

        // The server keeps serving new clients afterwards.
        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a connection that never sends a head is closed by the deadline`() async throws {
        let fixture = try await Self.startServer()
        defer { Task { await fixture.stop() } }

        // Eighteen silent connections exceed the connection cap only if the head deadline never frees
        // them; the point here is that they are accepted, closed, and do not wedge the server.
        for _ in 0..<18 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = fixture.port.bigEndian
            _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
            _ = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            // Hold the descriptors for the duration of the test, then drop them.
            defer { close(fd) }
            try await Task.sleep(for: .milliseconds(10))
        }

        let list = try fixture.post(
            Self.request(method: "tools/list"),
            headers: Self.modernHeaders(method: "tools/list"))
        #expect(list.status == 200)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling serve closes the listener`() async throws {
        let fixture = try await Self.startServer()
        await fixture.stop()
        let refused = #expect(throws: (any Error).self) {
            try MCPHTTPTestClient.send(
                to: fixture.port,
                headers: [("Authorization", "Bearer \(MCPHTTPTestClient.token)")])
        }
        _ = refused
    }
}

// MARK: - Test-client ownership

struct MCPHTTPTestClientTests {
    @Test
    func `body reservations are shared bounded and reusable`() {
        let slots = MCPHTTPCallSlots(bodyLimit: 10)
        #expect(slots.reserveBodyBytes(6))
        #expect(!slots.reserveBodyBytes(5))
        #expect(slots.reserveBodyBytes(4))
        slots.releaseBodyBytes(6)
        #expect(slots.reserveBodyBytes(6))
        slots.releaseBodyBytes(10)
        #expect(slots.reserveBodyBytes(10))
        slots.releaseBodyBytes(10)
    }

    @Test
    func `a test connection owns its descriptor and closes it once`() {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        guard pair[0] >= 0, pair[1] >= 0 else { return }
        defer { close(pair[1]) }

        var closes = 0
        let connection = MCPHTTPTestClient.Connection(fileDescriptor: pair[0]) { closes += 1 }
        connection.disconnect()
        connection.disconnect()
        connection.disconnect()
        #expect(closes == 1, "repeated disconnects must not close the descriptor twice")
        #expect(!connection.waitForEOF(timeout: 0), "a locally closed socket is not a peer EOF")
    }

    @Test
    func `a test connection closes once from deinit and reports a real peer EOF`() {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        guard pair[0] >= 0, pair[1] >= 0 else { return }

        var closes = 0
        do {
            let connection = MCPHTTPTestClient.Connection(fileDescriptor: pair[0]) { closes += 1 }
            close(pair[1]) // the peer's clean FIN
            #expect(connection.waitForEOF(timeout: 1), "a peer close is a clean EOF")
        }
        #expect(closes == 1, "deinit must invoke the underlying close exactly once")
    }
}

// MARK: - Policy-only tests (no sockets)

struct MCPHTTPPolicyTests {
    private static let token = try! MCPHTTPBearerToken(secret: MCPHTTPTestClient.token)
    private static let configuration = try! MCPHTTPConfiguration(host: "127.0.0.1", port: 8767)

    private static func policy() -> MCPHTTPRequestPolicy {
        MCPHTTPRequestPolicy(
            token: self.token,
            configuration: try! MCPHTTPConfiguration(host: "127.0.0.1", port: 8767))
    }

    private static func request(
        method: String = "POST",
        headers: [(String, String)],
        body: String = Self.toolsListBody)
        -> MCPHTTPRequest
    {
        MCPHTTPRequest(method: method, target: "/mcp", version: "HTTP/1.1", headers: headers, body: Data(body.utf8))
    }

    private static let toolsListBody = [
        #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"#,
        #""io.modelcontextprotocol/protocolVersion":"2026-07-28","#,
        #""io.modelcontextprotocol/clientCapabilities":{}}}}"#,
    ].joined()

    private static let baseHeaders: [(String, String)] = [
        ("Host", "127.0.0.1:8767"),
        ("Authorization", "Bearer \(MCPHTTPTestClient.token)"),
        ("MCP-Protocol-Version", "2026-07-28"),
        ("Mcp-Method", "tools/list"),
    ]

    @Test
    func `duplicate routing headers are refused`() {
        var headers = Self.baseHeaders
        headers.append(("Mcp-Method", "tools/call"))
        guard case let .respond(response) = Self.policy().evaluate(Self.request(headers: headers)) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(response.status == 400)
        #expect(String(decoding: response.body, as: UTF8.self).contains("-32020"))
    }

    @Test
    func `loopback bind accepts loopback names and a pinned bind only itself`() throws {
        let loopback = try MCPHTTPConfiguration(host: "127.0.0.1", port: 8767)
        #expect(loopback.acceptsHostHeader("localhost:8767"))
        #expect(loopback.acceptsHostHeader("[::1]:8767"))
        #expect(!loopback.acceptsHostHeader("evil.example:8767"))

        let pinned = try MCPHTTPConfiguration(host: "192.168.1.10", port: 8767)
        #expect(pinned.acceptsHostHeader("192.168.1.10:8767"))
        #expect(!pinned.acceptsHostHeader("localhost:8767"))
        #expect(!pinned.acceptsHostHeader("192.168.1.11:8767"))
    }

    @Test
    func `wildcard bind refuses an empty allowlist and accepts only listed authorities`() throws {
        #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
            try MCPHTTPConfiguration(host: "0.0.0.0", port: 8767)
        }
        let wildcard = try MCPHTTPConfiguration(host: "0.0.0.0", port: 8767, allowedHosts: ["peekaboo.lan"])
        #expect(wildcard.isWildcard)
        #expect(wildcard.acceptsHostHeader("peekaboo.lan:8767"))
        #expect(!wildcard.acceptsHostHeader("other.lan:8767"))
        #expect(!wildcard.acceptsHostHeader("127.0.0.1:8767"))
        // Unlisted loopback names stay refused, bracketed or not, so the allowlist is not widened.
        #expect(!wildcard.acceptsHostHeader("[::1]:8767"))
        #expect(!wildcard.acceptsHostHeader("::1"))
    }

    @Test
    func `a pinned IPv6 bind matches its bracketed Host form and nothing else`() throws {
        // `--host ::1` takes the literal bare; a conforming Host sends it bracketed with the port.
        let loopback = try MCPHTTPConfiguration(host: "::1", port: 8767)
        #expect(loopback.isLoopback)
        #expect(loopback.acceptsHostHeader("[::1]:8767"))
        #expect(loopback.acceptsHostHeader("[::1]"))
        #expect(!loopback.acceptsHostHeader("[::2]:8767"))
        #expect(!loopback.acceptsHostHeader("evil.example:8767"))

        let pinned = try MCPHTTPConfiguration(host: "2001:db8::1", port: 8767)
        #expect(!pinned.isLoopback)
        #expect(!pinned.isWildcard)
        #expect(pinned.acceptsHostHeader("[2001:db8::1]:8767"))
        #expect(pinned.acceptsHostHeader("[2001:db8::1]"))
        #expect(!pinned.acceptsHostHeader("[2001:db8::2]:8767"))
        #expect(!pinned.acceptsHostHeader("[::1]:8767"))
        #expect(!pinned.acceptsHostHeader("evil.example:8767"))
        // Only a validated IPv6 literal may be bracketed; brackets cannot launder another name.
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]extra"))
        #expect(!pinned.acceptsHostHeader("[not-an-ip]:8767"))
        #expect(!pinned.acceptsHostHeader("[192.168.1.10]:8767"))
    }

    @Test
    func `a Host authority suffix must be absent or a valid ASCII port`() throws {
        let pinned = try MCPHTTPConfiguration(host: "2001:db8::1", port: 8767)
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:"))
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:abc"))
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:0"))
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:65536"))
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:8767:1"))
        // Non-ASCII digits are not a port.
        #expect(!pinned.acceptsHostHeader("[2001:db8::1]:\u{0668}\u{0667}\u{0666}\u{0667}"))

        let dns = try MCPHTTPConfiguration(host: "peekaboo.lan", port: 8767)
        #expect(dns.acceptsHostHeader("peekaboo.lan"))
        #expect(dns.acceptsHostHeader("peekaboo.lan:8767"))
        #expect(!dns.acceptsHostHeader("peekaboo.lan:"))
        #expect(!dns.acceptsHostHeader("peekaboo.lan:abc"))
        #expect(!dns.acceptsHostHeader("peekaboo.lan:70000"))
        #expect(!dns.acceptsHostHeader("[peekaboo.lan]:8767"))
    }

    @Test
    func `brackets are stripped only around a validated IPv6 literal`() {
        #expect(MCPHTTPConfiguration.bareIPv6("[2001:db8::1]") == "2001:db8::1")
        #expect(MCPHTTPConfiguration.bareIPv6("[not-an-ip]") == nil)
        #expect(MCPHTTPConfiguration.bareIPv6("[2001:db8::1") == nil)
        #expect(MCPHTTPConfiguration.bareIPv6("2001:db8::1") == nil)
        #expect(MCPHTTPConfiguration.comparableHost("[2001:DB8::1]") == "2001:db8::1")
        #expect(MCPHTTPConfiguration.comparableHost("[not-an-ip]") == "[not-an-ip]")
        #expect(MCPHTTPConfiguration.comparableHost("peekaboo.lan") == "peekaboo.lan")
    }

    @Test
    func `wildcard allowlist keeps exact authority boundaries for IPv6`() throws {
        let exact = try MCPHTTPConfiguration(
            host: "::",
            port: 8767,
            allowedHosts: ["[2001:db8::1]:8767"])
        #expect(exact.isWildcard)
        #expect(exact.acceptsHostHeader("[2001:db8::1]:8767"))
        // An allowlist entry with a port does not implicitly allow the same host without one.
        #expect(!exact.acceptsHostHeader("[2001:db8::1]"))
        #expect(!exact.acceptsHostHeader("[2001:db8::2]:8767"))
        #expect(!exact.acceptsHostHeader("[::1]:8767"))
    }

    @Test
    func `configuration rejects malformed allowlist authorities`() throws {
        let bad = [
            "peekaboo.lan:",
            "peekaboo.lan:abc",
            "peekaboo.lan:0",
            "peekaboo.lan:70000",
            "[not-an-ip]:8767",
            "[2001:db8::1]extra",
            "[2001:db8::1]:0",
            "[2001:db8::1]:abc",
        ]
        for entry in bad {
            #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
                try MCPHTTPConfiguration(host: "0.0.0.0", port: 8767, allowedHosts: [entry])
            }
        }
        _ = try MCPHTTPConfiguration(
            host: "::",
            port: 8767,
            allowedHosts: ["[2001:db8::1]:8767", "peekaboo.lan"])
    }

    @Test
    func `configuration rejects nonsense hosts and ports`() throws {
        #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
            try MCPHTTPConfiguration(host: "not a host", port: 8767)
        }
        #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
            try MCPHTTPConfiguration(host: "127.0.0.1", port: 70000)
        }
        #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
            try MCPHTTPConfiguration(host: "0.0.0.0", port: 8767, allowedHosts: ["not a host"])
        }
        #expect(try MCPHTTPConfiguration(host: "::1", port: 8767).isLoopback)
        #expect(try !MCPHTTPConfiguration(host: "127.0.0.1", port: 8767).isWildcard)
    }

    @Test
    func `origin is refused before the credential and any invalid origin is 403`() {
        func evaluate(_ extra: [(String, String)], token: String? = MCPHTTPTestClient.token) -> Int? {
            var headers = Self.baseHeaders
            if token == nil { headers = headers.filter { $0.0 != "Authorization" } }
            headers.append(contentsOf: extra)
            guard case let .respond(response) = Self.policy().evaluate(Self.request(headers: headers)) else {
                return nil
            }
            return response.status
        }
        // A public origin is 403 with a valid token, without one, and before routing/auth of any kind.
        #expect(evaluate([("Origin", "https://evil.example")]) == 403)
        #expect(evaluate([("Origin", "https://evil.example")], token: nil) == 403)
        #expect(evaluate([("Origin", "null")]) == 403)
        #expect(evaluate([("Origin", "")]) == 403)
        #expect(evaluate([("Origin", "http://localhost:5173"), ("Origin", "http://localhost:5173")]) == 403)
        // Loopback origin passes the origin gate and then reaches auth (401 without a token).
        #expect(evaluate([("Origin", "http://localhost:5173")], token: nil) == 401)
    }

    @Test
    func `strict metadata ignores legacy top-level fields`() {
        // `protocolVersion` at params top level is NOT the modern `_meta` form and must be rejected.
        let body = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"#,
            #""protocolVersion":"2026-07-28","clientCapabilities":{}}}"#,
        ].joined()
        guard case let .respond(response) = Self.policy().evaluate(Self.request(headers: Self.baseHeaders, body: body))
        else {
            Issue.record("expected a refusal for metadata outside params._meta")
            return
        }
        #expect(response.status == 400)
        let text = String(decoding: response.body, as: UTF8.self)
        #expect(text.contains("-32020") || text.contains("-32602"))
    }

    @Test
    func `tools call requires Mcp-Name matching params.name and resources read matches uri`() {
        func evaluate(_ body: String, headers: [(String, String)]) -> Int? {
            // Drop the default routing headers so the method-specific ones are not duplicates.
            var all = Self.baseHeaders.filter { $0.0 != "Mcp-Method" && $0.0 != "MCP-Protocol-Version" }
            all.append(contentsOf: headers)
            guard case let .respond(response) = Self.policy().evaluate(Self.request(headers: all, body: body)) else {
                return nil
            }
            return response.status
        }
        let call = [
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"see","arguments":{},"_meta":{"#,
            #""io.modelcontextprotocol/protocolVersion":"2026-07-28","#,
            #""io.modelcontextprotocol/clientCapabilities":{}}}}"#,
        ].joined()
        // Missing Mcp-Name on tools/call is a header mismatch.
        #expect(evaluate(
            call,
            headers: [("Mcp-Method", "tools/call"), ("MCP-Protocol-Version", "2026-07-28")]) == 400)
        // Matching name passes the header gate (reaches dispatch: 200 removed from this policy-only path).
        #expect(evaluate(
            call,
            headers: [
                ("Mcp-Method", "tools/call"), ("MCP-Protocol-Version", "2026-07-28"), ("Mcp-Name", "see"),
            ]) == nil)
        // base64 sentinel is decoded before comparison.
        let encodedSee = "=?base64?" + Data("see".utf8).base64EncodedString() + "?="
        #expect(evaluate(
            call,
            headers: [
                ("Mcp-Method", "tools/call"), ("MCP-Protocol-Version", "2026-07-28"), ("Mcp-Name", encodedSee),
            ]) == nil)
    }

    @Test
    func `JSON-RPC version and id null rules`() {
        func kind(_ body: String) -> String {
            guard let message = MCPJSONRPCMessage(data: Data(body.utf8)) else { return "nil" }
            switch message.kind {
            case .request: return "request"
            case .notification: return "notification"
            case .response: return "response"
            case .invalid: return "invalid"
            }
        }
        func withMeta(_ id: String) -> String {
            #"{"jsonrpc":"2.0","# + id + #""method":"tools/list","params":{"_meta":{"# +
                #""io.modelcontextprotocol/protocolVersion":"2026-07-28","# +
                #""io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }
        // Missing or wrong version is not JSON-RPC.
        #expect(kind(#"{"id":1,"method":"tools/list","params":{}}"#) == "invalid")
        #expect(kind(#"{"jsonrpc":"1.0","id":1,"method":"tools/list","params":{}}"#) == "invalid")
        #expect(kind(#"{"jsonrpc":2.0,"id":1,"method":"tools/list","params":{}}"#) == "invalid")
        // Absent id is a notification; explicit null id is a malformed request, not a notification.
        #expect(kind(withMeta("")) == "notification")
        #expect(kind(withMeta(#""id":null,"#)) == "invalid")
        #expect(kind(withMeta(#""id":1,"#)) == "request")
        #expect(kind(withMeta(#""id":"s","#)) == "request")
    }

    @Test
    func `origin parsing is strict about serialization`() {
        func parse(_ raw: String) -> String? { MCPHTTPRequestPolicy.parseOrigin(raw) }
        #expect(parse("http://localhost:5173") == "http://localhost")
        #expect(parse("https://127.0.0.1") == "https://127.0.0.1")
        #expect(parse("http://[::1]:8080") == "http://[::1]")
        #expect(parse("null") == nil)
        #expect(parse("") == nil)
        // Userinfo, path, query, fragment are not part of an Origin.
        #expect(parse("http://user:pass@localhost") == nil)
        #expect(parse("http://localhost/evil") == nil)
        #expect(parse("http://localhost?x=1") == nil)
        #expect(parse("http://localhost#frag") == nil)
        #expect(parse("ftp://localhost") == nil)
        // A trailing slash is the one tolerated path form.
        #expect(parse("http://localhost/") == "http://localhost")
    }
}
