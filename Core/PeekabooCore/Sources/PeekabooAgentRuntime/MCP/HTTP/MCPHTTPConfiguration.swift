import Foundation

public struct MCPHTTPConfiguration: Sendable, Equatable {
    public let host: String
    public let port: Int

    public enum ValidationError: LocalizedError, Equatable {
        case invalidPort(Int)
        case invalidHost

        public var errorDescription: String? {
            switch self {
            case let .invalidPort(port):
                "--port must be between 0 and 65535 (received \(port))."
            case .invalidHost:
                "HTTP is loopback only. --host must be 127.0.0.1 or ::1."
            }
        }
    }

    public init(host: String, port: Int) throws {
        guard host == "127.0.0.1" || host == "::1" else { throw ValidationError.invalidHost }
        guard (0...65535).contains(port) else { throw ValidationError.invalidPort(port) }
        self.host = host
        self.port = port
    }

    public func endpointURLString(boundPort: UInt16) -> String {
        let urlHost = self.host == "::1" ? "[::1]" : self.host
        return "http://\(urlHost):\(boundPort)/mcp"
    }

    static func isLoopbackAuthority(_ authority: String, port: Int? = nil) -> Bool {
        let address = authority.lowercased()
        for host in ["127.0.0.1", "[::1]", "localhost"] {
            if address == host {
                return true
            }
            guard address.hasPrefix(host + ":") else { continue }
            let suffix = address.dropFirst(host.count + 1)
            guard suffix.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = UInt16(suffix), number != 0 else { return false }
            return port == nil || port == Int(number)
        }
        return false
    }
}
