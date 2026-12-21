import Foundation
import MCP
import PeekabooAutomation
import PeekabooFoundation
import TachikomaMCP
import UniformTypeIdentifiers

/// MCP tool for reading and writing the macOS clipboard.
public struct ClipboardTool: MCPTool {
    public let name = "clipboard"
    private let context: MCPToolContext

    public init(context: MCPToolContext = .shared) {
        self.context = context
    }

    public var description: String {
        if self.context.executionPolicy == .backgroundOnly {
            return """
            Read or snapshot the macOS clipboard under immutable background-only authority. Available actions are
            `status`, `get` and `save`. Reads require silent native permission and never request a privacy alert.
            The `set`, `clear`, and `restore` actions are unavailable because they persistently
            change the user's shared clipboard state; use exact targeted transactional `paste`, or ask the human to
            start a foreground-capable Agent session or use the standalone CLI when that user-state change is intended.

            - status: report this process's native read policy without reading clipboard contents.
            - get: read the clipboard; optionally prefer a UTI and/or write binary data to a filesystem path.
              MCP stdout is reserved for JSON-RPC, so outputPath '-' is rejected.
            - save: snapshot clipboard contents to a named slot without changing the shared clipboard.
            """
        }

        return """
        Work with the macOS clipboard (pasteboard). Actions: status, get, set, clear, save, restore.
        Reads require silent native permission; MCP never opts into clipboard privacy alerts.
        The `set`, `clear`, and `restore` actions persistently change the user's shared clipboard state. Use them only
        when the human-authorized workflow intends that state change; prefer save/restore around temporary mutation.
        - status: report this process's native read policy without reading clipboard contents.
        - get: read the clipboard; optionally prefer a UTI and/or write binary data to a filesystem path.
          MCP stdout is reserved for JSON-RPC, so outputPath '-' is rejected.
        - set: write text, file, image, or base64+UTI data to the clipboard (optionally also set plain text).
        - clear: empty the clipboard.
        - save/restore: snapshot and restore clipboard contents to/from a named slot (default slot \"0\").
        """
    }

    public var inputSchema: Value {
        let foregroundCapable = self.context.executionPolicy != .backgroundOnly
        let actions = foregroundCapable
            ? ["status", "get", "set", "clear", "save", "restore"]
            : ["status", "get", "save"]
        var properties: [String: Value] = [
            "action": SchemaBuilder.string(
                description: foregroundCapable
                    ? "Action to perform; set, clear, and restore persistently change the user's clipboard"
                    : "Background-safe action; persistent clipboard mutation is unavailable",
                enum: actions),
            "prefer": SchemaBuilder.string(description: "Preferred UTI when reading clipboard"),
            "outputPath": SchemaBuilder
                .string(description: "When reading, filesystem path to write binary data. " +
                    "The '-' stdout sentinel is not supported because MCP stdout carries JSON-RPC; " +
                    "omit outputPath to receive UTF-8 text in the tool response."),
            "slot": SchemaBuilder.string(description: "Save/restore slot name (default: \"0\")"),
        ]
        if foregroundCapable {
            properties["text"] = SchemaBuilder.string(description: "Plain text to set on the clipboard")
            properties["file_path"] = SchemaBuilder.string(description: "Path to a file to copy (binary or text)")
            properties["data_base64"] = SchemaBuilder.string(description: "Base64-encoded data to copy")
            properties["uti"] = SchemaBuilder.string(
                description: "Uniform Type Identifier for data_base64 or to force type")
            properties["alsoText"] = SchemaBuilder.string(
                description: "Optional plain text companion when setting binary data")
            properties["allowLarge"] = SchemaBuilder.boolean(description: "Allow writes larger than the 10 MB guard")
        }

        return SchemaBuilder.object(
            properties: properties,
            required: ["action"])
    }

    @MainActor
    public func execute(arguments: ToolArguments) async throws -> ToolResponse {
        guard let action = arguments.getString("action") else {
            return ToolResponse.error("Missing required parameter: action")
        }

        do {
            switch action {
            case "status":
                return try self.handleStatus()
            case "get":
                return try self.handleGet(arguments: arguments)
            case "set":
                return try self.handleSet(arguments: arguments)
            case "clear":
                return try self.handleClear()
            case "save":
                return try self.handleSave(arguments: arguments)
            case "restore":
                return try self.handleRestore(arguments: arguments)
            default:
                return ToolResponse.error("Invalid action: \(action)")
            }
        } catch let failure as DesktopActionFailure {
            return try await MCPDesktopActionFailureHandler.response(
                for: failure,
                uiSnapshots: self.context.uiSnapshots,
                snapshotID: nil)
        } catch {
            return ToolResponse.error(error.localizedDescription)
        }
    }

    // MARK: - Actions

    @MainActor
    private func handleStatus() throws -> ToolResponse {
        guard let provider = self.context.clipboard as? any ClipboardReadAccessProviding else {
            throw PeekabooError.serviceUnavailable("This clipboard provider does not report native read access policy.")
        }
        let access = provider.readAccessStatus()
        let metadata = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(access))
        return ToolResponse.text(
            "Caller-local clipboard policy: \(access.policy.rawValue). " +
                "Programmatic reads admitted: \(access.readAdmitted ? "yes" : "no"). No contents were read.",
            meta: .object(["clipboard_access": metadata]))
    }

    @MainActor
    private func handleGet(arguments: ToolArguments) throws -> ToolResponse {
        if arguments.getString("outputPath") == "-" {
            return ToolResponse.error(
                "outputPath '-' is not supported by the MCP clipboard tool because stdout carries JSON-RPC " +
                    "messages. Omit outputPath to receive UTF-8 clipboard text in the tool response, or provide " +
                    "a filesystem path for binary data.",
                meta: .object([
                    "effect": .string("refused"),
                    "error_code": .string("MCP_CLIPBOARD_STDOUT_UNAVAILABLE"),
                    "mutation_dispatched": .bool(false),
                    "retry_safe": .bool(true),
                ]))
        }

        let preferUTI = arguments.getString("prefer").flatMap { UTType($0) }
        guard let result = try self.context.clipboard.get(prefer: preferUTI) else {
            return ToolResponse.error("Clipboard is empty.")
        }

        let outputPath = arguments.getString("outputPath")
        if let outputPath {
            let resolvedPath = ClipboardPathResolver.filePath(from: outputPath) ?? outputPath
            let url = ClipboardPathResolver.fileURL(from: resolvedPath)
            try result.data.write(to: url)
            return ToolResponse.text(
                "Saved clipboard (\(result.utiIdentifier)) to \(resolvedPath)",
                meta: self.meta(result: result, filePath: resolvedPath))
        }

        if let text = String(data: result.data, encoding: .utf8) {
            return ToolResponse.text(
                text,
                meta: self.meta(result: result, filePath: nil))
        }

        return ToolResponse.text(
            "Clipboard contains \(result.data.count) bytes of \(result.utiIdentifier). Provide outputPath to save.",
            meta: self.meta(result: result, filePath: nil))
    }

    @MainActor
    private func handleSet(arguments: ToolArguments) throws -> ToolResponse {
        let request: ClipboardWriteRequest
        do {
            request = try self.makeWriteRequest(arguments: arguments)
        } catch {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .invalidRequest,
                message: "Clipboard set was refused before dispatch.",
                hint: "Provide exactly one of text, file_path, or data_base64+uti. Use alsoText for companion text.",
                causeDescription: error.localizedDescription)
        }
        let actionResult = try self.context.clipboard.setResult(request)
        let outcome = try ClipboardMutationResultSemantics.requireSuccessfulOutcome(
            actionResult.outcome,
            operation: "Clipboard set")
        do {
            return try ToolResponse.text(
                "Set clipboard (\(actionResult.payload.utiIdentifier), \(actionResult.payload.data.count) bytes)",
                meta: MCPToolResponseMetadataProjector.metadata(
                    merging: self.metaFields(result: actionResult.payload, filePath: nil),
                    outcome: outcome))
        } catch {
            throw ClipboardMutationResultSemantics.postWriteFailure(error, operation: "Clipboard set")
        }
    }

    @MainActor
    private func handleClear() throws -> ToolResponse {
        let actionResult = try self.context.clipboard.clearResult()
        let outcome = try ClipboardMutationResultSemantics.requireSuccessfulOutcome(
            actionResult.outcome,
            operation: "Clipboard clear")
        do {
            return try ToolResponse.text(
                "Cleared clipboard.",
                meta: MCPToolResponseMetadataProjector.metadata(outcome: outcome))
        } catch {
            throw ClipboardMutationResultSemantics.postWriteFailure(error, operation: "Clipboard clear")
        }
    }

    @MainActor
    private func handleSave(arguments: ToolArguments) throws -> ToolResponse {
        let slot = arguments.getString("slot") ?? "0"
        try self.context.clipboard.save(slot: slot)
        return ToolResponse.text("Saved clipboard to slot \"\(slot)\".", meta: .object(["slot": .string(slot)]))
    }

    @MainActor
    private func handleRestore(arguments: ToolArguments) throws -> ToolResponse {
        let slot = arguments.getString("slot") ?? "0"
        let actionResult = try self.context.clipboard.restoreResult(slot: slot)
        let outcome = try ClipboardMutationResultSemantics.requireSuccessfulOutcome(
            actionResult.outcome,
            operation: "Clipboard restore")
        do {
            return try ToolResponse.text(
                "Restored clipboard from slot \"\(slot)\" " +
                    "(\(actionResult.payload.utiIdentifier), \(actionResult.payload.data.count) bytes).",
                meta: MCPToolResponseMetadataProjector.metadata(
                    merging: self.metaFields(
                        result: actionResult.payload,
                        filePath: nil,
                        extra: ["slot": .string(slot)]),
                    outcome: outcome))
        } catch {
            throw ClipboardMutationResultSemantics.postWriteFailure(error, operation: "Clipboard restore")
        }
    }

    // MARK: - Helpers

    private func makeWriteRequest(arguments: ToolArguments) throws -> ClipboardWriteRequest {
        let text = arguments.getValue(for: "text")
        let filePath = arguments.getValue(for: "file_path")
        let base64 = arguments.getValue(for: "data_base64")
        let alsoText = arguments.getString("alsoText")
        let allowLarge = arguments.getBool("allowLarge") ?? false

        switch (text, filePath, base64) {
        case let (.string(text)?, nil, nil):
            return try ClipboardPayloadBuilder.textRequest(text: text, alsoText: alsoText, allowLarge: allowLarge)
        case let (nil, .string(filePath)?, nil):
            let uti = try arguments.getValue(for: "uti").map { value in
                guard case let .string(identifier) = value, let type = UTType(identifier) else {
                    throw ClipboardServiceError.writeFailed("Provide a valid file UTI or omit uti to infer the type.")
                }
                return type
            }
            return try ClipboardPayloadBuilder.dataRequest(
                fileURL: ClipboardPathResolver.fileURL(from: filePath),
                uti: uti,
                alsoText: alsoText,
                allowLarge: allowLarge)
        case let (nil, nil, .string(base64)?):
            guard case let .string(identifier)? = arguments.getValue(for: "uti") else {
                throw ClipboardServiceError.writeFailed("data_base64 requires uti.")
            }
            return try ClipboardPayloadBuilder.base64Request(
                base64: base64,
                utiIdentifier: identifier,
                alsoText: alsoText,
                allowLarge: allowLarge)
        default:
            throw ClipboardServiceError.writeFailed("Provide exactly one of text, file_path, or data_base64+uti.")
        }
    }

    private func meta(result: ClipboardReadResult, filePath: String?, extra: [String: Value] = [:]) -> Value {
        .object(self.metaFields(result: result, filePath: filePath, extra: extra))
    }

    private func metaFields(
        result: ClipboardReadResult,
        filePath: String?,
        extra: [String: Value] = [:]) -> [String: Value]
    {
        var object: [String: Value] = [
            "uti": .string(result.utiIdentifier),
            "size": .int(result.data.count),
        ]
        if let preview = result.textPreview {
            object["textPreview"] = .string(preview)
        }
        if let filePath {
            object["filePath"] = .string(filePath)
        }
        for (key, value) in extra {
            object[key] = value
        }
        return object
    }
}
