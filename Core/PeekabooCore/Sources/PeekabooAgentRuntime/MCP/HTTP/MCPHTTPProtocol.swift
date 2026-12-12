import Foundation
import MCP

/// Wire-level types for the MCP **modern** Streamable HTTP transport, revision `2026-07-28`.
///
/// This revision has no `initialize` handshake and no protocol sessions: every POST carries its
/// protocol version, capabilities and identity in `params._meta`, mirrored in HTTP headers so
/// intermediaries can route without parsing the body. A server answers each request independently.
///
/// - SeeAlso: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http
public enum MCPHTTPProtocol {
    /// The one protocol revision this transport implements.
    public static let version = "2026-07-28"

    /// Server-reported cache hint for catalog results (`tools/list`, `server/discover`).
    ///
    /// `tools/list` depends on this process's tool filters and execution authority, so it is
    /// `private`: caches must not be shared across authorization contexts.
    public static let cacheTTLMilliseconds = 300_000
    public static let cacheScope = "private"

    static let methodHeader = "mcp-method"
    static let nameHeader = "mcp-name"
    static let protocolVersionHeader = "mcp-protocol-version"

    static let protocolVersionMetaKey = "io.modelcontextprotocol/protocolVersion"
    static let clientInfoMetaKey = "io.modelcontextprotocol/clientInfo"
    static let clientCapabilitiesMetaKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverInfoMetaKey = "io.modelcontextprotocol/serverInfo"

    /// Methods that name their target in `params.name` and must mirror it in `Mcp-Name`.
    static let nameBearingMethods: Set<String> = ["tools/call", "prompts/get"]
    /// Methods that name their target in `params.uri` and must mirror it in `Mcp-Name`.
    static let uriBearingMethods: Set<String> = ["resources/read"]

    // JSON-RPC / MCP error codes.
    static let parseErrorCode = -32700
    static let invalidRequestCode = -32600
    static let methodNotFoundCode = -32601
    static let invalidParamsCode = -32602
    static let internalErrorCode = -32603
    static let headerMismatchCode = -32020
    static let unsupportedProtocolVersionCode = -32022
}

/// A parsed JSON-RPC envelope, kept typed (`MCP.Value`) so booleans, integers and strings keep their
/// distinction through the boundary instead of collapsing through `JSONSerialization`'s `NSNumber`.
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

    /// `params`, when the message carries an object.
    var params: [String: MCP.Value]? {
        self.envelope.objectValue?["params"]?.objectValue
    }

    /// The JSON-RPC `id` in the response envelope, re-encoded faithfully (`1` number, `"1"` string).
    var responseID: MCPJSONRPCID? {
        switch self.kind {
        case let .request(id, _): id
        case let .response(id): id
        case .notification, .invalid: nil
        }
    }

    /// `params._meta` as exactly provided (no top-level fallback).
    var meta: [String: MCP.Value]? {
        self.params?["_meta"]?.objectValue
    }

    /// `io.modelcontextprotocol/protocolVersion` from `params._meta`, when it is a string.
    var protocolVersion: String? {
        self.meta?[MCPHTTPProtocol.protocolVersionMetaKey]?.stringValue
    }

    /// `io.modelcontextprotocol/clientCapabilities` from `params._meta`, when it is an object.
    var clientCapabilities: [String: MCP.Value]? {
        self.meta?[MCPHTTPProtocol.clientCapabilitiesMetaKey]?.objectValue
    }

    /// `io.modelcontextprotocol/clientInfo` from `params._meta`, when it is an object.
    var clientInfo: [String: MCP.Value]? {
        self.meta?[MCPHTTPProtocol.clientInfoMetaKey]?.objectValue
    }
}

/// JSON-RPC request ids are strings or numbers (never `null`), and both forms are legal in one session.
enum MCPJSONRPCID: Hashable, Sendable, CustomStringConvertible {
    case int(Int)
    case string(String)

    /// Builds an id from a decoded `Value`, keeping number/string distinction and rejecting booleans.
    ///
    /// A fractional number is not a valid JSON-RPC id; a number outside `Int` range is rejected rather
    /// than truncated (`MCP.Value` only decodes in-range integers, so `.double` reaches here otherwise).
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
    /// Parses one JSON-RPC message from a request body.
    ///
    /// Returns `nil` only when the body is not decodable as a single JSON object. A syntactically valid
    /// but non-conforming envelope (no method, boolean id, wrong field types) parses as `.invalid` so the
    /// server can answer a proper `-32600` instead of a transport-level 400.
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

        // JSON-RPC 2.0 requires `"jsonrpc": "2.0"`. Anything else (missing, wrong version, wrong type) is
        // not a JSON-RPC message, so it parses as `.invalid` and gets a `-32600`.
        guard fields["jsonrpc"]?.stringValue == "2.0" else {
            self.kind = .invalid
            return
        }

        // Distinguish "id absent" (a notification) from "id present but null": JSON-RPC forbids a null id,
        // so an explicit null is a malformed request, not a notification.
        let hasID = fields["id"] != nil
        let identifier = fields["id"].flatMap(MCPJSONRPCID.init(_:))

        if self.method == nil, fields["result"] != nil || fields["error"] != nil {
            self.kind = .response(id: identifier)
        } else if let method = self.method, let identifier {
            self.kind = .request(id: identifier, method: method)
        } else if let method = self.method, !hasID {
            self.kind = .notification(method: method)
        } else {
            // A method with a boolean / object / array / null id is malformed.
            self.kind = .invalid
        }
    }

    /// Re-encodes the envelope with a `result` object.
    func response(result: [String: MCP.Value]) -> Data {
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "result": .object(result)]
        if let id = self.responseID { fields["id"] = id.value }
        return MCPHTTPResponseBody.encode(.object(fields))
    }

    /// Re-encodes the envelope with an `error` object.
    func errorResponse(code: Int, message: String, data: [String: MCP.Value]? = nil) -> Data {
        var error: [String: MCP.Value] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = .object(data) }
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "error": .object(error)]
        if let id = self.responseID { fields["id"] = id.value }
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

    /// A JSON-RPC result envelope with the given id (or no id for errors raised before the id is known).
    static func result(id: MCPJSONRPCID?, result: [String: MCP.Value]) -> Data {
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "result": .object(result)]
        if let id { fields["id"] = id.value }
        return self.encode(.object(fields))
    }

    static func error(
        id: MCPJSONRPCID?,
        code: Int,
        message: String,
        data: [String: MCP.Value]? = nil) -> Data
    {
        var error: [String: MCP.Value] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = .object(data) }
        var fields: [String: MCP.Value] = ["jsonrpc": .string("2.0"), "error": .object(error)]
        if let id { fields["id"] = id.value }
        return self.encode(.object(fields))
    }
}
