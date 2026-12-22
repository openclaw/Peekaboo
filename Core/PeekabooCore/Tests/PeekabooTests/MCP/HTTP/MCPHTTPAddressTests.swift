import Testing
@testable import PeekabooAgentRuntime

struct MCPHTTPAddressTests {
    @Test
    func `only loopback literals can bind`() throws {
        for host in [
            "",
            "localhost",
            "127.0.0.2",
            "127.1",
            "::",
            "0.0.0.0",
            "[::1]",
            "::ffff:127.0.0.1",
            "0:0:0:0:0:0:0:1",
            "192.0.2.1",
            "2001:db8::1",
            "example.com",
            "127.0.0.1\0bad",
        ] {
            #expect(throws: MCPHTTPConfiguration.ValidationError.invalidHost) {
                try MCPHTTPConfiguration(host: host, port: 8080)
            }
        }
        for port in [-1, 65536] {
            #expect(throws: MCPHTTPConfiguration.ValidationError.invalidPort(port)) {
                try MCPHTTPConfiguration(host: "127.0.0.1", port: port)
            }
        }
        for (host, urlHost) in [("::1", "[::1]"), ("127.0.0.1", "127.0.0.1")] {
            let config = try MCPHTTPConfiguration(host: host, port: 0)
            #expect(config.endpointURLString(boundPort: 8080) == "http://\(urlHost):8080/mcp")
        }
    }

    @Test
    func `host must be A loopback authority`() {
        for host in ["LOCALHOST", "127.0.0.1", "[::1]"] {
            #expect(MCPHTTPConfiguration.isLoopbackAuthority(host, port: 8767))
            #expect(MCPHTTPConfiguration.isLoopbackAuthority(host + ":8767", port: 8767))
            for suffix in [":", ":abc", ":0", ":65536", ":8768", ":8767:1", ":٨٧٦٧", ".example", "@evil.test"] {
                #expect(!MCPHTTPConfiguration.isLoopbackAuthority(host + suffix, port: 8767))
            }
        }
        for host in ["::1", "[localhost]", "[::2]", "[::1]bad", "[::1\0bad]", "example.test", "127.0.0.2"] {
            #expect(!MCPHTTPConfiguration.isLoopbackAuthority(host))
        }
    }

    @Test
    func `origin requires an HTTP or HTTPS loopback authority`() {
        for origin in ["http://localhost:5173", "https://127.0.0.1", "http://[::1]:8080"] {
            #expect(MCPHTTPRequestPolicy.isLoopbackOrigin(origin))
        }
        for origin in [
            "null",
            "",
            "http://user@localhost",
            "http://localhost/evil",
            "http://localhost?x=1",
            "http://localhost#frag",
            "ftp://localhost",
            "https://[::2]",
            "https://localhost:65536",
            "http://localhost:8080.evil.test",
            "http://localhost, http://localhost",
        ] {
            #expect(!MCPHTTPRequestPolicy.isLoopbackOrigin(origin))
        }
    }
}
