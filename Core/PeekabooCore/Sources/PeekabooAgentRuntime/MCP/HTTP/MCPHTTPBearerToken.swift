import CryptoKit
import Foundation

/// Server-side bearer credential for the HTTP MCP endpoint.
///
/// The credential is never accepted from argv: it comes from `PEEKABOO_MCP_HTTP_TOKEN` or, if that
/// is unset, from the first line of a `0600` file. HTTP serves the desktop authority of the logged-in
/// user, so authentication is mandatory even on loopback; a released credential lets anyone who can
/// reach the port capture the screen and drive the GUI.
public struct MCPHTTPBearerToken: Sendable {
    /// Environment variable holding the token (highest precedence).
    public static let environmentVariable = "PEEKABOO_MCP_HTTP_TOKEN"
    /// Optional alternative token-file path (lowest precedence, used for an explicit non-default location).
    public static let tokenFileEnvironmentVariable = "PEEKABOO_MCP_HTTP_TOKEN_FILE"

    /// Default file fallback: `~/.peekaboo/mcp-http-token` (mode `0600`, first line).
    public static var defaultTokenFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".peekaboo", isDirectory: true)
            .appendingPathComponent("mcp-http-token", isDirectory: false)
    }

    public enum LoadError: LocalizedError, Sendable {
        case missing(tokenFile: URL)
        case unusableFile(String)
        case tooShort
        case tooLong
        case invalidSyntax

        public var errorDescription: String? {
            switch self {
            case let .missing(tokenFile):
                "HTTP transport requires a bearer token. Set \(MCPHTTPBearerToken.environmentVariable) " +
                    "or create \(tokenFile.path) (mode 0600)."
            case let .unusableFile(reason):
                "HTTP bearer token file is unusable: \(reason)"
            case .tooShort:
                "HTTP bearer token is too short; use at least 32 characters of high-entropy data."
            case .invalidSyntax:
                "HTTP bearer token must be a single RFC 6750 token. Use an unwrapped Base64 or Base64URL value."
            case .tooLong:
                "HTTP bearer token is too long; use at most 4096 characters."
            }
        }
    }

    static let minimumLength = 32
    static let maximumLength = 4096

    private let digest: SHA256.Digest

    /// Validates and stores a token without keeping the raw bytes around beyond the SHA-256 digest.
    public init(secret: String) throws {
        let normalized = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.utf8.count >= Self.minimumLength else { throw LoadError.tooShort }
        guard normalized.utf8.count <= Self.maximumLength else { throw LoadError.tooLong }
        guard normalized.wholeMatch(of: #/[A-Za-z0-9._~+/-]+=*/#) != nil else {
            throw LoadError.invalidSyntax
        }
        self.digest = SHA256.hash(data: Data(normalized.utf8))
    }

    /// Loads the configured token, or explains why none is usable.
    ///
    /// - Parameters:
    ///   - environment: usually `ProcessInfo.processInfo.environment`.
    ///   - tokenFile: defaults to `~/.peekaboo/mcp-http-token`.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        tokenFile: URL = MCPHTTPBearerToken.defaultTokenFileURL) throws -> MCPHTTPBearerToken
    {
        if let raw = environment[self.environmentVariable], !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            return try MCPHTTPBearerToken(secret: raw)
        }
        if let override = environment[self.tokenFileEnvironmentVariable],
           !override.trimmingCharacters(in: .whitespaces).isEmpty
        {
            return try self.loadFromFile(URL(fileURLWithPath: override))
        }
        return try self.loadFromFile(tokenFile)
    }

    static func loadFromFile(_ url: URL) throws -> MCPHTTPBearerToken {
        let path = url.path
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT {
                throw LoadError.missing(tokenFile: url)
            }
            throw LoadError.unusableFile("\(path) cannot be opened")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw LoadError.unusableFile("\(path) cannot be inspected")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LoadError.unusableFile("\(path) is not a regular file")
        }
        guard (info.st_mode & (S_IRWXG | S_IRWXO)) == 0 else {
            throw LoadError.unusableFile("\(path) must not be accessible by group or others (chmod 600)")
        }
        guard info.st_uid == getuid() else {
            throw LoadError.unusableFile("\(path) is not owned by the current user")
        }
        try Self.requirePrivateACL(descriptor)
        guard let data = try? handle.read(upToCount: Self.maximumLength + 2) else {
            throw LoadError.unusableFile("\(path) could not be read")
        }
        guard let contents = String(data: data, encoding: .utf8) else {
            throw LoadError.unusableFile("\(path) is not UTF-8")
        }
        guard let secret = contents.components(separatedBy: .newlines).first,
              !secret.trimmingCharacters(in: .whitespaces).isEmpty
        else {
            throw LoadError.unusableFile("\(path) has no token on its first line")
        }
        return try MCPHTTPBearerToken(secret: secret)
    }

    private static func requirePrivateACL(_ descriptor: Int32) throws {
        errno = 0
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT {
                return
            }
            throw LoadError.unusableFile("cannot verify the token file access control list")
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        errno = 0
        guard acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) != 0, errno == EINVAL else {
            throw LoadError.unusableFile("use a private file without extended access control entries")
        }
    }

    /// Constant-time comparison via fixed-size digests: neither the secret nor its digest is exposed.
    public func matches(_ authorizationHeader: String?) -> Bool {
        guard let expected = Self.bearerValue(from: authorizationHeader) else { return false }
        return SHA256.hash(data: Data(expected.utf8)) == self.digest
    }

    static func bearerValue(from header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
