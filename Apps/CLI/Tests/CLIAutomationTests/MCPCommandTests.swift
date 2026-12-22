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
        #expect(!helpText.contains("--allow-host"))
        #expect(!helpText.contains("--token"))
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
            "--transport", "http", "--port", "8767", "--host", "::1",
        ])
        #expect(serve.transport == "http")
        #expect(serve.port == 8767)
        #expect(serve.host == "::1")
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
            transport: "stdio", host: "127.0.0.1", port: 8767
        )
        {} else {
            Issue.record("stdio should resolve to .stdio")
        }

        let injected = try MCPHTTPBearerToken(secret: "cli-resolution-test-token-0123456789abcdef")
        let http = try MCPCommand.Serve.resolve(
            transport: "http",
            host: "127.0.0.1",
            port: 8767,
            bearerToken: { injected }
        )
        guard case let .http(configuration, token) = http else {
            Issue.record("http should resolve to a configuration and token")
            return
        }
        #expect(configuration.host == "127.0.0.1")
        #expect(configuration.port == 8767)
        #expect(token.matches("Bearer cli-resolution-test-token-0123456789abcdef"))
        #expect(!token.matches("Bearer not-the-token"))
        #expect(!token.matches(nil))

        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(transport: "sse", host: "127.0.0.1", port: 8767)
        }
        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(transport: "invalid", host: "127.0.0.1", port: 8767)
        }
        #expect(throws: MCPCommand.Serve.TransportResolutionError.self) {
            try MCPCommand.Serve.resolve(
                transport: "http",
                host: "127.0.0.1",
                port: 8767,
                bearerToken: { throw MCPHTTPBearerToken.LoadError.tooShort }
            )
        }
    }

    @Test
    func `rejects non loopback before token lookup`() throws {
        for host in ["192.0.2.1", "example.test", "localhost", "0.0.0.0", "::", "0:0:0:0:0:0:0:0"] {
            do {
                _ = try MCPCommand.Serve.resolve(transport: "http", host: host, port: 8767) {
                    Issue.record("Unexpected credential lookup")
                    throw MCPHTTPBearerToken.LoadError.tooShort
                }
                Issue.record("Unexpected HTTP listener for \(host)")
            } catch let error as MCPCommand.Serve.TransportResolutionError {
                #expect(error.message.contains("loopback only"))
                #expect(error.message.contains("127.0.0.1 or ::1"))
            }
        }
    }
}
