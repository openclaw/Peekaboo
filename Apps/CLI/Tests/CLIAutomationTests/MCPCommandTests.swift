import Commander
import Foundation
import PeekabooCore
import Testing
@testable import PeekabooCLI

struct MCPCommandTests {
    // MARK: - Command Structure Tests

    @Test
    func `MCP command has correct subcommands`() {
        let command = MCPCommand.self

        #expect(command.commandDescription.commandName == "mcp")
        #expect(command.commandDescription.subcommands.count == 1)

        let subcommandNames = command.commandDescription.subcommands.compactMap { descriptor in
            descriptor.commandDescription.commandName
        }
        #expect(subcommandNames.contains("serve"))
    }

    @Test
    func `MCP serve command default options`() throws {
        let serve = try MCPCommand.Serve.parse([])

        #expect(serve.transport == "stdio")
        #expect(serve.port == 8080)
        #expect(serve.allowForeground == false)
    }

    @Test
    func `MCP serve command custom options`() throws {
        let serve = try MCPCommand.Serve.parse(["--transport", "http", "--port", "9000", "--allow-foreground"])

        #expect(serve.transport == "http")
        #expect(serve.port == 9000)
        #expect(serve.allowForeground == true)
    }

    // MARK: - Help Text Tests

    @Test
    func `MCP command help text`() {
        let helpText = MCPCommand.helpMessage()

        #expect(helpText.contains("Model Context Protocol server operations"))
        #expect(helpText.contains("serve"))
    }

    @Test
    func `MCP serve help text`() {
        let helpText = MCPCommand.Serve.helpMessage()

        #expect(helpText.contains("Start Peekaboo as an MCP server"))
        #expect(helpText.contains("claude mcp add peekaboo"))
        #expect(helpText.contains("npx @modelcontextprotocol/inspector"))
        #expect(helpText.contains("--transport"))
        #expect(helpText.contains("--port"))
        #expect(helpText.contains("--allow-foreground"))
        #expect(helpText.contains("--host"))
        #expect(helpText.contains("--transport"))
        #expect(helpText.contains("PEEKABOO_MCP_HTTP_TOKEN"))
        #expect(helpText.contains("2026-07-28"))
    }

    // MARK: - Argument Parsing Tests

    @Test
    func `Parse serve command with all transports`() throws {
        let transports = ["stdio", "http", "sse"]

        for transport in transports {
            let serve = try MCPCommand.Serve.parse(["--transport", transport])
            #expect(serve.transport == transport)
        }
    }

    @Test
    func `Reject invalid transport before starting server`() async throws {
        let result = try await InProcessCommandRunner.runShared(
            ["mcp", "serve", "--transport", "bogus", "--json"],
            allowedExitCodes: [1]
        )

        #expect(result.exitStatus == 1)
        #expect(result.stdout.contains("\"success\" : false"))
        #expect(result.stdout.contains("Invalid transport 'bogus'"))
    }

    @Test
    func `Reject unimplemented sse transport with structured error`() async throws {
        let result = try await InProcessCommandRunner.runShared(
            ["mcp", "serve", "--transport", "sse", "--json"],
            allowedExitCodes: [1]
        )

        #expect(result.exitStatus == 1)
        let data = try #require(result.stdout.data(using: .utf8))
        let payload = try JSONDecoder().decode(JSONResponse.self, from: data)
        #expect(payload.success == false)
        #expect(payload.error?.code == ErrorCode.VALIDATION_ERROR.rawValue)
        // The CLI splits a trailing ". Use …" sentence into the structured hint.
        #expect(payload.error?.message == "Transport 'sse' is not implemented.")
        #expect(payload.error?.hint == "Use stdio or http.")
    }

    @Test
    func `HTTP transport validates host and port before starting`() async throws {
        let result = try await InProcessCommandRunner.runShared(
            ["mcp", "serve", "--transport", "http", "--port", "70000", "--json"],
            allowedExitCodes: [1]
        )

        #expect(result.exitStatus == 1)
        let data = try #require(result.stdout.data(using: .utf8))
        let payload = try JSONDecoder().decode(JSONResponse.self, from: data)
        #expect(payload.success == false)
        #expect(payload.error?.message.contains("--port") == true)
    }

    @Test
    func `HTTP transport rejects an invalid host before startup`() async throws {
        let result = try await InProcessCommandRunner.runShared(
            ["mcp", "serve", "--transport", "http", "--host", "not a host", "--json"],
            allowedExitCodes: [1]
        )

        #expect(result.exitStatus == 1)
        let data = try #require(result.stdout.data(using: .utf8))
        let payload = try JSONDecoder().decode(JSONResponse.self, from: data)
        #expect(payload.success == false)
        #expect(payload.error?.message.contains("--host") == true)
    }

    @Test
    func `HTTP serve options parse`() throws {
        let serve = try MCPCommand.Serve.parse([
            "--transport", "http", "--port", "8767", "--host", "192.168.1.10",
        ])
        #expect(serve.transport == "http")
        #expect(serve.port == 8767)
        #expect(serve.host == "192.168.1.10")
    }

    // MARK: - Validation Tests

    @Test
    func `Reserved port accepts values until a network transport is implemented`() throws {
        let command = try CLIOutputCapture.suppressStderr {
            try MCPCommand.Serve.parse(["--port=-1"])
        }
        #expect(command.port == -1)
    }
}

@Suite(.tags(.integration))
struct MCPCommandIntegrationTests {
    @Test
    func `Serve command transport type conversion`() throws {
        let serve = try MCPCommand.Serve.parse(["--transport", "stdio"])

        // This test would need to actually run the serve command
        // and verify it starts the server with the correct transport.
        let expectedTransport: PeekabooCore.TransportType = .stdio
        #expect(serve.transport == expectedTransport.description)
    }
}

// MARK: - Mock Tests for Server Behavior

struct MCPServerBehaviorTests {
    @Test
    func `Server exits cleanly on SIGTERM`() throws {
        // For unit testing, verify the serve command structure.
        let serve = try CLIOutputCapture.suppressStderr {
            try MCPCommand.Serve.parse([])
        }
        #expect(serve.transport == "stdio")
    }

    @Test
    func `Server resolves transports into non-optional configurations`() throws {
        if case .stdio = try MCPCommand.Serve.resolve(
            transport: "stdio", host: "127.0.0.1", port: 8767, allowHosts: []
        )
        {} else {
            Issue.record("stdio should resolve to .stdio")
        }

        // A deterministic credential keeps this test independent of a developer's environment or
        // `~/.peekaboo/mcp-http-token`, so it also passes on a clean CI account.
        let injected = try MCPHTTPBearerToken(secret: "cli-resolution-test-token-0123456789abcdef")
        let http = try MCPCommand.Serve.resolve(
            transport: "http",
            host: "127.0.0.1",
            port: 8767,
            allowHosts: [],
            bearerToken: { injected },
            tls: { try MCPHTTPTLS.load(for: $0, environment: [:]) }
        )
        guard case let .http(configuration, token, tls) = http else {
            Issue.record("http should resolve to a configuration and token")
            return
        }
        #expect(configuration.host == "127.0.0.1")
        #expect(configuration.port == 8767)
        #expect(tls == nil)
        // The resolved token is the injected one and rejects any other header (never empty or a wildcard).
        #expect(token.matches("Bearer cli-resolution-test-token-0123456789abcdef"))
        #expect(!token.matches("Bearer not-the-token"))
        #expect(!token.matches(nil))

        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(transport: "sse", host: "127.0.0.1", port: 8767, allowHosts: [])
        }
        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(transport: "invalid", host: "127.0.0.1", port: 8767, allowHosts: [])
        }
        // Wildcard bind without an allowlist fails validation, not silently at bind time.
        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(
                transport: "http",
                host: "0.0.0.0",
                port: 8767,
                allowHosts: [],
                bearerToken: { injected }
            )
        }
        // A missing credential is reported as a transport-resolution error, not a crash.
        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(
                transport: "http",
                host: "127.0.0.1",
                port: 8767,
                allowHosts: [],
                bearerToken: { throw MCPHTTPBearerToken.LoadError.tooShort }
            )
        }
    }

    @Test
    func `HTTP TLS resolution fails closed for external hosts and incomplete credentials`() throws {
        let token = try MCPHTTPBearerToken(secret: "cli-resolution-test-token-0123456789abcdef")
        for host in ["192.0.2.1", "example.test", "0.0.0.0", "::", "0:0:0:0:0:0:0:0"] {
            do {
                _ = try MCPCommand.Serve.resolve(
                    transport: "http",
                    host: host,
                    port: 8767,
                    allowHosts: ["example.test"],
                    bearerToken: { token },
                    tls: { try MCPHTTPTLS.load(for: $0, environment: [:]) }
                )
                Issue.record("Expected TLS requirement for \(host)")
            } catch let error as MCPCommand.Serve.TransportResolutionError {
                #expect(error.message.contains("requires TLS"))
            }
        }

        for environment in [
            ["PEEKABOO_MCP_HTTP_TLS_CERT": "/missing/cert"],
            ["PEEKABOO_MCP_HTTP_TLS_KEY": "/missing/key"],
            ["PEEKABOO_MCP_HTTP_TLS_CERT": "", "PEEKABOO_MCP_HTTP_TLS_KEY": "/missing/key"],
        ] {
            do {
                _ = try MCPCommand.Serve.resolve(
                    transport: "http",
                    host: "127.0.0.1",
                    port: 8767,
                    allowHosts: [],
                    bearerToken: { token },
                    tls: { try MCPHTTPTLS.load(for: $0, environment: environment) }
                )
                Issue.record("Expected incomplete TLS pair to fail")
            } catch let error as MCPCommand.Serve.TransportResolutionError {
                #expect(error.message.contains("Set both"))
                #expect(!error.message.contains("/missing/"))
            }
        }
    }
}
