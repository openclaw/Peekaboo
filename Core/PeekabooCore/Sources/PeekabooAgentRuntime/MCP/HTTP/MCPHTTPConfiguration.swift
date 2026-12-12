import Foundation

/// Validated serving parameters for the HTTP MCP transport.
public struct MCPHTTPConfiguration: Sendable, Equatable {
    /// Loopback bindings that need no extra deployment warning.
    static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// Bind addresses that accept connections on every interface. Binding one requires an explicit set of
    /// `Host` authorities, because the OS no longer restricts which names can reach the endpoint.
    static let wildcardHosts: Set<String> = ["0.0.0.0", "::", "[::]"]

    /// Hostnames a `Host` header may carry for a loopback bind. Ports are ignored in comparisons.
    static let loopbackAnyPortHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    /// Environment variable carrying a comma-separated `Host` authority allowlist for wildcard binds.
    public static let hostAllowlistEnvironmentVariable = "PEEKABOO_MCP_HTTP_ALLOWED_HOSTS"

    public let host: String
    public let port: Int
    /// Explicit `Host` authorities accepted for a wildcard bind, normalized (lowercase, port kept).
    public let allowedHostAuthorities: Set<String>

    public enum ValidationError: LocalizedError, Equatable {
        case invalidPort(Int)
        case invalidHost(String)
        case wildcardRequiresAllowlist(String)
        case invalidAllowedHost(String)

        /// True when the failure is about the wildcard Host allowlist (so the CLI can hint `--allow-host`).
        public var isHostAllowlistError: Bool {
            switch self {
            case .wildcardRequiresAllowlist, .invalidAllowedHost: true
            case .invalidPort, .invalidHost: false
            }
        }

        public var errorDescription: String? {
            switch self {
            case let .invalidPort(port):
                "--port must be between 0 and 65535 (received \(port))."
            case let .invalidHost(host):
                "Invalid --host '\(host)'. Use an IP address (127.0.0.1, ::1, 0.0.0.0) or a hostname such as localhost."
            case let .wildcardRequiresAllowlist(host):
                "Binding --host \(host) accepts every interface, so it requires an explicit Host allowlist. " +
                    "Set --allow-host <authority> (repeatable) or " +
                    "\(MCPHTTPConfiguration.hostAllowlistEnvironmentVariable)=host1,host2, or bind 127.0.0.1."
            case let .invalidAllowedHost(host):
                "Invalid --allow-host '\(host)'. Use a hostname or IP the client will send in Host, e.g. peekaboo.lan."
            }
        }
    }

    /// - Parameters:
    ///   - host: bind address.
    ///   - port: TCP port; `0` asks the OS for an ephemeral one.
    ///   - allowedHosts: `Host` authorities this endpoint answers when bound to a wildcard address.
    public init(host: String, port: Int, allowedHosts: [String] = []) throws {
        // Port 0 asks the OS for an ephemeral port; it is only useful for tests and local tools.
        guard (0...65535).contains(port) else { throw ValidationError.invalidPort(port) }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidHost(trimmedHost) else { throw ValidationError.invalidHost(host) }

        var normalized = Set<String>()
        for entry in allowedHosts {
            let value = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let authority = Self.normalizedHostAuthority(value)
            guard Self.isValidHostAuthority(authority) else { throw ValidationError.invalidAllowedHost(entry) }
            normalized.insert(authority)
        }
        let isWildcard = Self.wildcardHosts.contains(trimmedHost.lowercased())
        if isWildcard, normalized.isEmpty {
            throw ValidationError.wildcardRequiresAllowlist(trimmedHost)
        }

        self.host = trimmedHost
        self.port = port
        self.allowedHostAuthorities = normalized
    }

    /// Loads `allowedHosts` from `PEEKABOO_MCP_HTTP_ALLOWED_HOSTS` (comma-separated) when not passed explicitly.
    public static func allowedHostsFromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String]
    {
        guard let raw = environment[self.hostAllowlistEnvironmentVariable] else { return [] }
        return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// True when the bind address is only reachable locally.
    public var isLoopback: Bool {
        Self.loopbackHosts.contains(self.host.lowercased())
    }

    /// True when the bind address accepts connections on every interface.
    public var isWildcard: Bool {
        Self.wildcardHosts.contains(self.host.lowercased())
    }

    /// True when a `Host` value may reach this endpoint. Port is ignored.
    func acceptsHostHeader(_ hostHeader: String) -> Bool {
        let authority = Self.normalizedHostAuthority(hostHeader)
        guard let parsed = Self.parseAuthority(authority), !parsed.host.isEmpty else { return false }
        let hostOnly = parsed.host
        if self.isLoopback {
            return Self.loopbackAnyPortHosts.contains(hostOnly) || hostOnly == self.host.lowercased()
        }
        if self.isWildcard {
            // Exact authority (host and its port, if the client sent one) must be on the allowlist, or the
            // host on its own must be, so an operator can allow a name without predicting the port.
            return self.allowedHostAuthorities.contains(authority) || self.allowedHostAuthorities.contains(hostOnly)
        }
        return Self.comparableHost(hostOnly) == Self.comparableHost(self.host)
    }

    // MARK: - Parsing helpers

    /// Comparable form of a single host: lowercase with IPv6 brackets removed. A conforming `Host`
    /// serializes an IPv6 literal as `[::1]`, while `--host` takes it bare (`::1`), so a pinned IPv6
    /// bind must compare the two representations as equal. Brackets are dropped only when they wrap a
    /// valid IPv6 literal, so a foreign bracketed name can never match a pinned one.
    static func comparableHost(_ value: String) -> String {
        let host = value.trimmingCharacters(in: .whitespaces).lowercased()
        return Self.bareIPv6(host) ?? host
    }

    static func normalizedHostAuthority(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if value.hasSuffix(".") { value.removeLast() }
        return value
    }

    /// Splits a `Host` authority into its host (IPv6 still bracketed) and optional port. Returns `nil`
    /// when brackets do not wrap a valid IPv6 literal, when a port suffix is malformed, or when a bare
    /// IPv6 literal is ambiguous with a `:port` suffix.
    static func parseAuthority(_ authority: String) -> (host: String, port: String?)? {
        if authority.hasPrefix("[") {
            guard let closing = authority.firstIndex(of: "]") else { return nil }
            let host = String(authority[authority.startIndex...closing])
            // Brackets are meaningful only around a validated IPv6 literal.
            guard Self.bareIPv6(host) != nil else { return nil }
            let suffix = authority[authority.index(after: closing)...]
            guard suffix.isEmpty else {
                guard suffix.hasPrefix(":") else { return nil }
                let port = suffix.dropFirst()
                guard Self.isValidPort(port) else { return nil }
                return (host, String(port))
            }
            return (host, nil)
        }
        // A bare IPv6 literal has no valid `:port` form, so the whole value must be the address.
        if authority.contains(":") {
            if self.isIPv6(authority) { return (authority, nil) }
            guard let colon = authority.lastIndex(of: ":") else { return nil }
            let port = authority[authority.index(after: colon)...]
            let host = String(authority[..<colon])
            guard !host.isEmpty, !host.contains(":"), Self.isValidPort(port) else { return nil }
            return (host, String(port))
        }
        return (authority, nil)
    }

    /// A port suffix is ASCII digits only, in the same range the listener accepts for `--port`.
    static func isValidPort(_ port: some StringProtocol) -> Bool {
        guard !port.isEmpty, port.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
              let value = Int(port)
        else { return false }
        return (1...65535).contains(value)
    }

    static func isValidHostAuthority(_ authority: String) -> Bool {
        guard let parsed = parseAuthority(authority), !parsed.host.isEmpty else { return false }
        let bare = Self.bareIPv6(parsed.host) ?? parsed.host
        return self.isValidHost(bare)
    }

    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if self.isIPv4(host) || self.isIPv6(host) { return true }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard host.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        return !host.hasPrefix(".") && !host.hasSuffix(".") && !host.contains("..")
    }

    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let value = Int(part), (0...255).contains(value) else { return false }
            return Int(part)?.description == String(part)  // rejects leading zeros, which some parsers reinterpret
        }
    }

    static func isIPv6(_ host: String) -> Bool {
        if self.bareIPv6(host) != nil { return true }
        return self.isBareIPv6(host)
    }

    /// The literal inside `[`…`]`, only when the whole value is a bracketed IPv6 address.
    static func bareIPv6(_ value: String) -> String? {
        guard value.hasPrefix("["), value.hasSuffix("]"), value.utf8.count > 2 else { return nil }
        let bare = String(value.dropFirst().dropLast())
        guard !bare.contains("["), !bare.contains("]"), Self.isBareIPv6(bare) else { return nil }
        return bare
    }

    static func isBareIPv6(_ bare: String) -> Bool {
        guard bare.contains(":"), bare.unicodeScalars.allSatisfy(\.isASCII) else { return false }
        var address = in6_addr()
        return bare.withCString { inet_pton(AF_INET6, $0, &address) } == 1
    }

    /// True when a (already strictly parsed) normalized `Origin` may reach this endpoint. Only loopback
    /// origins; a public origin would make the local endpoint a drive-by proxy, so there is deliberately
    /// no allowlist for it and no CORS.
    func allowsOrigin(_ normalizedOrigin: String) -> Bool {
        MCPHTTPRequestPolicy.isLoopbackOrigin(normalizedOrigin)
    }
}
