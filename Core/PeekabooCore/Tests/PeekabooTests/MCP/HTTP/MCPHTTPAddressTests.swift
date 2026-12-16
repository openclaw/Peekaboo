import Testing
@testable import PeekabooAgentRuntime

struct MCPHTTPAddressTests {
    @Test
    func `pinned IPv6 matches by address`() throws {
        let config = try MCPHTTPConfiguration(host: "2001:db8::1", port: 8080)
        #expect(config.acceptsHostHeader("[2001:0DB8:0:0:0:0:0:1]:8080"))
        #expect(config.acceptsHostHeader("[2001:db8::1]"))
        #expect(!config.acceptsHostHeader("[2001:db8::2]:8080"))
        #expect(!config.acceptsHostHeader("[2001:db8::1]:bad"))
        #expect(!config.acceptsHostHeader("[example.com]:8080"))
        #expect(!config.acceptsHostHeader("[2001:db8::1]garbage"))
        #expect(!config.acceptsHostHeader("[2001:db8::1\0bad]"))
    }

    @Test
    func `loopback and wildcard recognize expanded IPv6`() throws {
        let local = try MCPHTTPConfiguration(host: "0:0:0:0:0:0:0:1", port: 1)
        #expect(local.isLoopback)
        #expect(!local.isWildcard)
        #expect(local.acceptsHostHeader("[::1]:1234"))
        #expect(local.acceptsHostHeader("[0:0:0:0:0:0:0:1]:1234"))
        #expect(!local.acceptsHostHeader("[::2]:1234"))
        #expect(throws: MCPHTTPConfiguration.ValidationError.self) {
            try MCPHTTPConfiguration(host: "0:0:0:0:0:0:0:0", port: 1)
        }
        let wildcard = try MCPHTTPConfiguration(host: "[0:0:0:0:0:0:0:0]", port: 1, allowedHosts: ["example.com"])
        #expect(wildcard.isWildcard)
        #expect(!wildcard.isLoopback)
    }

    @Test
    func `wildcard allowlist retains exact port semantics`() throws {
        let config = try MCPHTTPConfiguration(host: "::", port: 8080, allowedHosts: ["[2001:db8::1]:8080"])
        #expect(config.acceptsHostHeader("[2001:0db8:0:0:0:0:0:1]:8080"))
        #expect(!config.acceptsHostHeader("[2001:db8::1]:8081"))
        #expect(!config.acceptsHostHeader("[2001:db8::1]"))
        let anyPort = try MCPHTTPConfiguration(host: "::", port: 8080, allowedHosts: ["2001:db8::1"])
        #expect(anyPort.acceptsHostHeader("[2001:0db8:0:0:0:0:0:1]:8081"))
        #expect(!anyPort.acceptsHostHeader("[2001:db8::2]:8081"))
    }

    @Test
    func `origins accept equivalent loopback addresses`() throws {
        let config = try MCPHTTPConfiguration(host: "127.0.0.1", port: 1)
        for origin in ["http://[::1]:8080", "https://[0:0:0:0:0:0:0:1]:443"] {
            let parsed = try #require(MCPHTTPRequestPolicy.parseOrigin(origin))
            #expect(config.allowsOrigin(parsed))
        }
        let external = try #require(MCPHTTPRequestPolicy.parseOrigin("http://[::2]:8080"))
        #expect(!config.allowsOrigin(external))
    }

    @Test
    func `endpoint URL formats configured host and port`() throws {
        let cases = [
            ("::1", "http://[::1]:8080/mcp"),
            ("[2001:db8::1]", "https://[2001:db8::1]:8080/mcp"),
            ("127.0.0.1", "http://127.0.0.1:8080/mcp"),
            ("example.com", "https://example.com:8080/mcp"),
        ]
        for (host, expected) in cases {
            let config = try MCPHTTPConfiguration(host: host, port: 0)
            #expect(config.endpointURLString(boundPort: 8080, secure: !config.isLoopback) == expected)
        }
        #expect(try MCPHTTPConfiguration(host: "[::1]", port: 0).bindHost == "::1")
        #expect(try MCPHTTPConfiguration(host: "LOCALHOST", port: 0).bindHost == "127.0.0.1")
    }
}
