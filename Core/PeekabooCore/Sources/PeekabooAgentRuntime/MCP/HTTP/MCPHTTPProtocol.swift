import Foundation
import MCP

public enum MCPHTTPProtocol {
    public static let version = "2026-07-28"

    public static let cacheTTLMilliseconds = 300_000
    public static let cacheScope = "private"

    static let methodHeader = "mcp-method"
    static let nameHeader = "mcp-name"
    static let protocolVersionHeader = "mcp-protocol-version"

    static let protocolVersionMetaKey = "io.modelcontextprotocol/protocolVersion"
    static let clientInfoMetaKey = "io.modelcontextprotocol/clientInfo"
    static let clientCapabilitiesMetaKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverInfoMetaKey = "io.modelcontextprotocol/serverInfo"

    static let nameBearingMethods: Set<String> = ["tools/call", "prompts/get"]
    static let uriBearingMethods: Set<String> = ["resources/read"]

    static let parseErrorCode = -32700
    static let invalidRequestCode = -32600
    static let methodNotFoundCode = -32601
    static let invalidParamsCode = -32602
    static let internalErrorCode = -32603
    static let headerMismatchCode = -32020
    static let unsupportedProtocolVersionCode = -32022
}

struct MCPJSONRPCMessage: Sendable {
    enum Kind: Sendable, Equatable {
        case request(id: MCPJSONRPCID, method: String)
        case notification(method: String)
        case response(id: MCPJSONRPCID?)
        case invalid
    }

    let raw: Data
    let envelope: MCP.Value
    let kind: Kind
    let method: String?

    var params: [String: MCP.Value]? {
        self.envelope.objectValue?["params"]?.objectValue
    }

    var responseID: MCPJSONRPCID? {
        switch self.kind {
        case let .request(id, _): id
        case let .response(id): id
        case .notification: nil
        case .invalid: self.envelope.objectValue?["id"].flatMap(MCPJSONRPCID.init(_:))
        }
    }

    var meta: [String: MCP.Value]? {
        self.params?["_meta"]?.objectValue
    }

    var protocolVersion: String? {
        self.meta?[MCPHTTPProtocol.protocolVersionMetaKey]?.stringValue
    }

    var clientCapabilities: [String: MCP.Value]? {
        self.meta?[MCPHTTPProtocol.clientCapabilitiesMetaKey]?.objectValue
    }

    var clientInfo: [String: MCP.Value]? {
        self.meta?[MCPHTTPProtocol.clientInfoMetaKey]?.objectValue
    }
}

enum MCPJSONRPCID: Hashable, Sendable, CustomStringConvertible {
    case int(Int)
    case string(String)

    init?(_ value: MCP.Value) {
        switch value {
        case let .int(number): self = .int(number)
        case let .string(string): self = .string(string)
        default: return nil
        }
    }

    var value: MCP.Value {
        switch self {
        case let .int(value): .int(value)
        case let .string(value): .string(value)
        }
    }

    var description: String {
        switch self {
        case let .int(value): "\(value)"
        case let .string(value): value
        }
    }
}

extension MCPJSONRPCMessage {
    init?(data: Data) {
        guard let value = try? JSONDecoder().decode(Value.self, from: data),
              case let .object(fields) = value
        else { return nil }
        self.init(raw: data, envelope: value, fields: fields)
    }

    private init(raw: Data, envelope: MCP.Value, fields: [String: MCP.Value]) {
        self.raw = raw
        self.envelope = envelope
        self.method = fields["method"]?.stringValue

        guard fields["jsonrpc"]?.stringValue == "2.0" else {
            self.kind = .invalid
            return
        }

        let hasID = fields["id"] != nil
        let identifier = fields["id"].flatMap(MCPJSONRPCID.init(_:))

        if self.method == nil, fields["result"] != nil || fields["error"] != nil {
            self.kind = .response(id: identifier)
        } else if let method = self.method, let identifier {
            self.kind = .request(id: identifier, method: method)
        } else if let method = self.method, !hasID {
            self.kind = .notification(method: method)
        } else {
            self.kind = .invalid
        }
    }

    func response(result: [String: MCP.Value]) -> Data {
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "result": .object(result)]
        if let id = self.responseID {
            fields["id"] = id.value
        }
        return MCPHTTPResponseBody.encode(.object(fields))
    }

    func errorResponse(code: Int, message: String, data: [String: MCP.Value]? = nil) -> Data {
        var error: [String: MCP.Value] = ["code": .int(code), "message": .string(message)]
        if let data {
            error["data"] = .object(data)
        }
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "error": .object(error)]
        if let id = self.responseID {
            fields["id"] = id.value
        }
        return MCPHTTPResponseBody.encode(.object(fields))
    }
}

// MARK: - Response envelope helpers

enum MCPHTTPResponseBody {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func encode(_ value: MCP.Value) -> Data {
        (try? self.encoder.encode(value)) ?? Data("{}".utf8)
    }

    static func result(id: MCPJSONRPCID?, result: [String: MCP.Value]) -> Data {
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "result": .object(result)]
        if let id {
            fields["id"] = id.value
        }
        return self.encode(.object(fields))
    }

    static func error(
        id: MCPJSONRPCID?,
        code: Int,
        message: String,
        data: [String: MCP.Value]? = nil) -> Data
    {
        var error: [String: MCP.Value] = ["code": .int(code), "message": .string(message)]
        if let data {
            error["data"] = .object(data)
        }
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "error": .object(error)]
        if let id {
            fields["id"] = id.value
        }
        return self.encode(.object(fields))
    }
}
