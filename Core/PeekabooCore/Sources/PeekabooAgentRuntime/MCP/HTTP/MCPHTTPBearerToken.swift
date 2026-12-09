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

    /// Default file fallback: `~/.peekaboo/mcp-http-token` (mode `0600`, first non-empty line).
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

        public var errorDescription: String? {
            switch self {
            case let .missing(tokenFile):
                "HTTP transport requires a bearer token. Set \(MCPHTTPBearerToken.environmentVariable) " +
                    "or create \(tokenFile.path) (mode 0600)."
            case let .unusableFile(reason):
                "HTTP bearer token file is unusable: \(reason)"
            case .tooShort:
                "HTTP bearer token is too short; use at least 32 characters of high-entropy data."
            case .tooLong:
                "HTTP bearer token is too long; use at most 4096 characters."
            }
        }
    }

    /// 32 bytes of CSPRNG entropy, base64url without padding, is 43 characters.
    static let minimumLength = 32
    static let maximumLength = 4096

    private let digest: SHA256.Digest

    /// Validates and stores a token without keeping the raw bytes around beyond the SHA-256 digest.
    public init(secret: String) throws {
        let normalized = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.utf8.count >= Self.minimumLength else { throw LoadError.tooShort }
        guard normalized.utf8.count <= Self.maximumLength else { throw LoadError.tooLong }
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

    /// Reads the token file strictly: regular file, owned by the current user, not group/world accessible,
    /// not a symlink, bounded size.
    static func loadFromFile(_ url: URL) throws -> MCPHTTPBearerToken {
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw LoadError.missing(tokenFile: url)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LoadError.unusableFile("\(path) is not a regular file")
        }
        guard (info.st_mode & (S_IWGRP | S_IWOTH | S_IRGRP | S_IROTH)) == 0 else {
            throw LoadError.unusableFile("\(path) must not be accessible by group or others (chmod 600)")
        }
        guard info.st_uid == getuid() else {
            throw LoadError.unusableFile("\(path) is not owned by the current user")
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw LoadError.unusableFile("\(path) cannot be opened")
        }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: Self.maximumLength + 2)
        guard let contents = String(data: data, encoding: .utf8) else {
            throw LoadError.unusableFile("\(path) is not UTF-8")
        }
        // Allow trailing newlines but not blank placeholder lines above the secret.
        guard let secret = contents.split(whereSeparator: \.isNewline).first.map(String.init),
              !secret.trimmingCharacters(in: .whitespaces).isEmpty
        else {
            throw LoadError.unusableFile("\(path) has no token on its first line")
        }
        return try MCPHTTPBearerToken(secret: secret)
    }

    /// Constant-time comparison via fixed-size digests: neither the secret nor its digest is exposed.
    public func matches(_ authorizationHeader: String?) -> Bool {
        guard let expected = Self.bearerValue(from: authorizationHeader) else { return false }
        return SHA256.hash(data: Data(expected.utf8)) == self.digest
    }

    /// Extracts the credential from `Authorization: Bearer <token>`, case-insensitively.
    static func bearerValue(from header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
