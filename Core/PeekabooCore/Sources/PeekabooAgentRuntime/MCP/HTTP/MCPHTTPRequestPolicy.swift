import Foundation
import MCP

/// A transport-neutral HTTP request, as the connection handler hands it to the policy.
struct MCPHTTPRequest: Sendable {
    let method: String
    let target: String
    let version: String
    /// Header names exactly as received; lookups are case-insensitive.
    let headers: [(name: String, value: String)]
    /// Bytes of the request body already received (bounded by the caller).
    let body: Data

    func header(_ name: String) -> String? {
        let lowered = name.lowercased()
        return self.headers.first { $0.name.lowercased() == lowered }?.value
    }

    /// Rejects repeated headers whose duplication would let two layers disagree (e.g. two `Mcp-Method`s).
    func hasDuplicate(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return self.headers.count { $0.name.lowercased() == lowered } > 1
    }
}

/// A transport-neutral HTTP response.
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

    /// Status only, no body (202 Accepted for notifications).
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

/// Admission control for the modern Streamable HTTP endpoint.
///
/// Order is deliberate and follows the transport's security notes: the `Origin` check runs **first**,
/// before routing, method, `Host` or credentials, so a browser-originated request from a foreign origin
/// is refused whatever else it carries. `Host` rebinding checks then run, and authentication is still
/// mandatory for every request that gets past them.
struct MCPHTTPRequestPolicy: Sendable {
    static let endpointPath = "/mcp"
    /// Room for large `see`/`image` responses is not needed on the way in; tool arguments are small.
    static let maximumBodyBytes = 4 * 1024 * 1024

    let token: MCPHTTPBearerToken
    let configuration: MCPHTTPConfiguration

    /// Result of admitting one request.
    enum Decision: Sendable {
        /// Dispatch as a JSON-RPC request; the caller answers on this connection.
        case request(MCPJSONRPCMessage)
        /// Acknowledged notification.
        case accepted
        /// Answer immediately with this response.
        case respond(MCPHTTPResponse)
    }

    func evaluate(_ request: MCPHTTPRequest) -> Decision {
        if let rejection = self.admitHead(request) { return .respond(rejection) }
        return self.evaluateBody(request)
    }

    /// Validate everything decidable from the head before retaining any upload bytes.
    func admitHead(_ request: MCPHTTPRequest) -> MCPHTTPResponse? {
        // 1. Origin, before anything else. Any present, empty, duplicated or `null` value that is not a
        //    loopback origin is refused; a browser cannot reach this endpoint with a foreign Origin.
        if request.hasDuplicate("origin") {
            return .text("Forbidden: repeated Origin header", status: 403)
        }
        if let origin = request.header("origin") {
            // An `Origin` must be exactly `scheme://host[:port]`. A present header that is empty or carries
            // userinfo, a path, query or fragment is malformed and refused, never "normalized" into a
            // seemingly valid loopback origin.
            guard let normalized = Self.parseOrigin(origin), self.configuration.allowsOrigin(normalized) else {
                return .text("Forbidden: browser Origin not allowed", status: 403)
            }
        }

        // 2. Host rebinding, before routing so a foreign Host never reaches the path check. HTTP/1.0
        //    clients without a Host get the configured authority as their only escape, and that is
        //    checked like any other Host below (loopback names or the explicit allowlist).
        if request.hasDuplicate("host") {
            return .text("Bad Request: repeated Host header", status: 400)
        }
        guard let hostHeader = request.header("host"), !hostHeader.isEmpty else {
            return .text("Bad Request: missing Host header", status: 400)
        }
        guard self.configuration.acceptsHostHeader(hostHeader) else {
            return .text("Forbidden: Host header does not match this endpoint", status: 403)
        }

        // 3. Routing and method.
        guard Self.path(of: request.target) == Self.endpointPath else {
            return .text("Not Found", status: 404)
        }
        switch request.method {
        case "POST":
            break
        case "GET", "DELETE", "HEAD", "OPTIONS", "PUT", "PATCH":
            // `2026-07-28` has no GET stream and no DELETE session teardown. Answering 405 (not 404)
            // tells modern clients this is not the endpoint; no CORS preflight is ever granted.
            return .text(
                "Method Not Allowed: the MCP endpoint accepts POST only",
                status: 405,
                extraHeaders: [("Allow", "POST")])
        default:
            return .text("Method Not Allowed", status: 405, extraHeaders: [("Allow", "POST")])
        }

        // 4. Authentication: mandatory for every request that reaches the endpoint.
        let authorization = request.header("authorization")
        guard !request.hasDuplicate("authorization"), self.token.matches(authorization) else {
            let challenge = authorization == nil ? [("WWW-Authenticate", "Bearer")] : []
            return .text(
                "Unauthorized: bearer token required",
                status: 401,
                extraHeaders: challenge)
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

        // A legacy `initialize` selects the 2025 handshake, which this endpoint does not offer. Answer
        // with a recognisable modern method-not-found before header checks, so a legacy client (which
        // sends no `_meta`) gets the pointer to stdio instead of a generic header mismatch.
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
            // `2026-07-28` forbids client JSON-RPC responses on the POST endpoint.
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

    /// Lowercases and strips a trailing dot (DNS treats `localhost.` as `localhost`).
    static func normalizedAuthority(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if value.hasSuffix(".") { value.removeLast() }
        return value
    }

    // MARK: - Origin

    /// True when the normalized origin names a loopback host (any port). Everything else is refused.
    /// Parses a serialized `Origin` strictly: `http(s)://host[:port]` with no userinfo, path, query or
    /// fragment, and a host that is an IPv4, bracketed IPv6 or a valid hostname. Returns the normalized
    /// `scheme://host` (port dropped, as this endpoint matches loopback by host) or `nil` when malformed.
    static func parseOrigin(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty, trimmed != "null",
              let url = URL(string: trimmed),
              let scheme = url.scheme, scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              // `URL` accepts paths/query/fragment; an Origin must not have any.
              url.path.isEmpty || url.path == "/",
              url.query == nil, url.fragment == nil
        else { return nil }
        // `URL` reports an IPv6 host unbracketed; an Origin serializes it in brackets.
        let normalizedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(normalizedHost)"
    }

    /// True when the parsed origin names a loopback host (any port).
    static func isLoopbackOrigin(_ normalizedOrigin: String) -> Bool {
        guard let schemeEnd = normalizedOrigin.range(of: "://") else { return false }
        let host = String(normalizedOrigin[schemeEnd.upperBound...])
        return MCPHTTPConfiguration.isLoopbackHost(host)
    }

    // MARK: - Headers

    /// Header/body agreement, per the transport's request-metadata rules.
    ///
    /// Requests must carry `MCP-Protocol-Version` and `Mcp-Method`; `tools/call` and `prompts/get` must
    /// carry `Mcp-Name` matching `params.name`, and `resources/read` must carry it matching `params.uri`.
    /// Notifications are left to the caller, since this revision defines no notification headers.
    static func headerValidation(message: MCPJSONRPCMessage, request: MCPHTTPRequest) -> MCPHTTPResponse? {
        for name in [MCPHTTPProtocol.methodHeader, MCPHTTPProtocol.nameHeader, MCPHTTPProtocol.protocolVersionHeader] {
            if request.hasDuplicate(name) { return self.mismatch(message, "repeated \(name) header") }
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
            // A name header on a method that carries none is a routing disagreement.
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

    /// `=?base64?…?=` values are decoded before comparison, per the transport's value encoding.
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

    /// Strict `2026-07-28` metadata: version and capabilities are only read from `params._meta`.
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
