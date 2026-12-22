import Foundation
import MCP

struct MCPHTTPRequest: Sendable {
    let method: String
    let target: String
    let version: String
    let headers: [(name: String, value: String)]
    let body: Data

    func header(_ name: String) -> String? {
        let lowered = name.lowercased()
        return self.headers.first { $0.name.lowercased() == lowered }?.value
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }

    func hasDuplicate(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return self.headers.count { $0.name.lowercased() == lowered } > 1
    }
}

struct MCPHTTPResponse: Sendable {
    static let jsonContentType = "application/json"

    var status: Int
    var headers: [(name: String, value: String)] = []
    var body: Data = .init()

    static func json(_ object: Data, status: Int = 200, extraHeaders: [(String, String)] = []) -> MCPHTTPResponse {
        var response = MCPHTTPResponse(status: status)
        response.body = object
        response.headers = [("Content-Type", Self.jsonContentType), ("Cache-Control", "no-store")]
        response.headers.append(contentsOf: extraHeaders.map { (name: $0.0, value: $0.1) })
        return response
    }

    static func empty(status: Int) -> MCPHTTPResponse {
        MCPHTTPResponse(status: status)
    }

    static func text(_ message: String, status: Int, extraHeaders: [(String, String)] = []) -> MCPHTTPResponse {
        var response = MCPHTTPResponse(status: status)
        response.body = Data("\(message)\n".utf8)
        response.headers = [("Content-Type", "text/plain; charset=utf-8")]
        response.headers.append(contentsOf: extraHeaders.map { (name: $0.0, value: $0.1) })
        return response
    }

    static func jsonRPCError(
        id: MCPJSONRPCID?,
        code: Int,
        message: String,
        status: Int,
        data: [String: Value]? = nil,
        extraHeaders: [(String, String)] = []) -> MCPHTTPResponse
    {
        self.json(
            MCPHTTPResponseBody.error(id: id, code: code, message: message, data: data),
            status: status,
            extraHeaders: extraHeaders)
    }
}

struct MCPHTTPRequestPolicy: Sendable {
    static let endpointPath = "/mcp"
    static let maximumBodyBytes = 4 * 1024 * 1024

    let token: MCPHTTPBearerToken
    let port: Int?

    enum Decision: Sendable {
        case request(MCPJSONRPCMessage)
        case accepted
        case respond(MCPHTTPResponse)
    }

    func evaluate(_ request: MCPHTTPRequest) -> Decision {
        if let rejection = self.admitHead(request) {
            return .respond(rejection)
        }
        return self.evaluateBody(request)
    }

    func admitHead(_ request: MCPHTTPRequest) -> MCPHTTPResponse? {
        if request.hasDuplicate("origin") {
            return .text("Forbidden: repeated Origin header", status: 403)
        }
        if let origin = request.header("origin") {
            guard Self.isLoopbackOrigin(origin) else {
                return .text("Forbidden: browser Origin not allowed", status: 403)
            }
        }

        if request.hasDuplicate("host") {
            return .text("Bad Request: repeated Host header", status: 400)
        }
        guard let hostHeader = request.header("host"), !hostHeader.isEmpty else {
            return .text("Bad Request: missing Host header", status: 400)
        }
        guard MCPHTTPConfiguration.isLoopbackAuthority(hostHeader, port: self.port) else {
            return .text("Forbidden: Host header does not match this endpoint", status: 403)
        }

        guard Self.path(of: request.target) == Self.endpointPath else {
            return .text("Not Found", status: 404)
        }
        switch request.method {
        case "POST":
            break
        case "GET", "DELETE", "HEAD", "OPTIONS", "PUT", "PATCH":
            return .text(
                "Method Not Allowed: the MCP endpoint accepts POST only",
                status: 405,
                extraHeaders: [("Allow", "POST")])
        default:
            return .text("Method Not Allowed", status: 405, extraHeaders: [("Allow", "POST")])
        }

        let authorization = request.header("authorization")
        guard !request.hasDuplicate("authorization"), self.token.matches(authorization) else {
            return .text(
                "Unauthorized: bearer token required",
                status: 401,
                extraHeaders: [("WWW-Authenticate", "Bearer")])
        }
        return nil
    }

    func evaluateBody(_ request: MCPHTTPRequest) -> Decision {
        guard let message = MCPJSONRPCMessage(data: request.body) else {
            return .respond(.jsonRPCError(
                id: nil,
                code: MCPHTTPProtocol.parseErrorCode,
                message: "Parse error: body is not valid JSON",
                status: 400))
        }

        if case let .request(_, method) = message.kind, method == "initialize" {
            return .respond(.jsonRPCError(
                id: message.responseID,
                code: MCPHTTPProtocol.methodNotFoundCode,
                message: "Method not found: this endpoint speaks MCP \(MCPHTTPProtocol.version) only. " +
                    "Legacy initialize is not supported over HTTP; use stdio for legacy clients.",
                status: 404,
                data: ["supported": .array([.string(MCPHTTPProtocol.version)])]))
        }

        if let rejected = Self.headerValidation(message: message, request: request) {
            return .respond(rejected)
        }

        switch message.kind {
        case .response:
            return .respond(.jsonRPCError(
                id: message.responseID,
                code: MCPHTTPProtocol.invalidRequestCode,
                message: "Invalid Request: clients must not POST JSON-RPC responses",
                status: 400))
        case .notification:
            return .accepted
        case .request:
            if let rejected = Self.versionValidation(message) {
                return .respond(rejected)
            }
            return .request(message)
        case .invalid:
            return .respond(.jsonRPCError(
                id: message.responseID,
                code: MCPHTTPProtocol.invalidRequestCode,
                message: "Invalid Request: expected a JSON-RPC 2.0 request",
                status: 400))
        }
    }

    // MARK: - Path / authority

    static func path(of target: String) -> String {
        guard let questionMark = target.firstIndex(of: "?") else { return target }
        return String(target[..<questionMark])
    }

    static func isLoopbackOrigin(_ raw: String) -> Bool {
        let origin = raw.lowercased()
        guard let separator = origin.range(of: "://"),
              ["http", "https"].contains(String(origin[..<separator.lowerBound])) else { return false }
        return MCPHTTPConfiguration.isLoopbackAuthority(String(origin[separator.upperBound...]))
    }

    static func headerValidation(message: MCPJSONRPCMessage, request: MCPHTTPRequest) -> MCPHTTPResponse? {
        for name in [MCPHTTPProtocol.methodHeader, MCPHTTPProtocol.nameHeader, MCPHTTPProtocol.protocolVersionHeader] {
            if request.hasDuplicate(name) {
                return self.mismatch(message, "repeated \(name) header")
            }
        }

        guard case let .request(_, method) = message.kind else { return nil }

        guard let headerMethod = request.header(MCPHTTPProtocol.methodHeader) else {
            return Self.mismatch(message, "missing Mcp-Method header")
        }
        guard headerMethod == method else {
            return Self.mismatch(message, "Mcp-Method header '\(headerMethod)' does not match body method '\(method)'")
        }

        guard let headerVersion = request.header(MCPHTTPProtocol.protocolVersionHeader) else {
            return Self.mismatch(message, "missing MCP-Protocol-Version header")
        }
        guard let bodyVersion = message.protocolVersion else {
            return Self.mismatch(
                message,
                "missing io.modelcontextprotocol/protocolVersion in params._meta")
        }
        guard bodyVersion == headerVersion else {
            return Self.mismatch(
                message,
                "MCP-Protocol-Version header '\(headerVersion)' does not match body " +
                    "'io.modelcontextprotocol/protocolVersion'")
        }

        let nameHeader = request.header(MCPHTTPProtocol.nameHeader)
        if MCPHTTPProtocol.nameBearingMethods.contains(method) {
            guard let bodyName = message.params?["name"]?.stringValue else {
                return Self.mismatch(message, "method '\(method)' requires a string params.name")
            }
            guard let nameHeader else {
                return Self.mismatch(message, "missing Mcp-Name header for method '\(method)'")
            }
            guard Self.decodeHeaderValue(nameHeader) == bodyName else {
                return Self.mismatch(message, "Mcp-Name header does not match params.name")
            }
        } else if MCPHTTPProtocol.uriBearingMethods.contains(method) {
            guard let bodyURI = message.params?["uri"]?.stringValue else {
                return Self.mismatch(message, "method '\(method)' requires a string params.uri")
            }
            guard let nameHeader else {
                return Self.mismatch(message, "missing Mcp-Name header for method '\(method)'")
            }
            guard Self.decodeHeaderValue(nameHeader) == bodyURI else {
                return Self.mismatch(message, "Mcp-Name header does not match params.uri")
            }
        } else if let nameHeader, !Self.decodeHeaderValue(nameHeader).isEmpty {
            return Self.mismatch(message, "Mcp-Name header is not defined for method '\(method)'")
        }
        return nil
    }

    private static func mismatch(_ message: MCPJSONRPCMessage, _ detail: String) -> MCPHTTPResponse {
        .jsonRPCError(
            id: message.responseID,
            code: MCPHTTPProtocol.headerMismatchCode,
            message: "Header mismatch: \(detail)",
            status: 400)
    }

    static func decodeHeaderValue(_ raw: String) -> String {
        let prefix = "=?base64?"
        let suffix = "?="
        guard raw.hasPrefix(prefix), raw.hasSuffix(suffix), raw.count > prefix.count + suffix.count else {
            return raw
        }
        let payload = String(raw.dropFirst(prefix.count).dropLast(suffix.count))
        guard let data = Data(base64Encoded: payload), let decoded = String(data: data, encoding: .utf8) else {
            return raw
        }
        return decoded
    }

    // MARK: - Version

    static func versionValidation(_ message: MCPJSONRPCMessage) -> MCPHTTPResponse? {
        let id = message.responseID
        guard let requested = message.protocolVersion else {
            return .jsonRPCError(
                id: id,
                code: MCPHTTPProtocol.invalidParamsCode,
                message: "Invalid params: missing io.modelcontextprotocol/protocolVersion in params._meta",
                status: 400)
        }
        guard requested == MCPHTTPProtocol.version else {
            return .jsonRPCError(
                id: id,
                code: MCPHTTPProtocol.unsupportedProtocolVersionCode,
                message: "Unsupported protocol version",
                status: 400,
                data: [
                    "requested": .string(requested),
                    "supported": .array([.string(MCPHTTPProtocol.version)]),
                ])
        }
        guard message.clientCapabilities != nil else {
            return .jsonRPCError(
                id: id,
                code: MCPHTTPProtocol.invalidParamsCode,
                message: "Invalid params: missing io.modelcontextprotocol/clientCapabilities in params._meta",
                status: 400)
        }
        return nil
    }
}
