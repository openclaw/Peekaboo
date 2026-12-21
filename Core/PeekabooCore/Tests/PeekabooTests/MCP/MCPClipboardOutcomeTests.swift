import Foundation
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import TachikomaMCP
import Testing
import UniformTypeIdentifiers
@testable import PeekabooAgentRuntime

@MainActor
@Suite(.serialized)
struct MCPClipboardOutcomeTests {
    @Test
    func `background clipboard status is content free and projects only for clipboard`() async throws {
        let clipboard = ScriptedClipboardService()
        clipboard.readAccess = ClipboardReadAccessStatus(policy: .ask)
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .backgroundOnly)
        let response = try await context.execute(
            tool: ClipboardTool(context: context), arguments: ToolArguments(raw: ["action": "status"]))

        #expect(!response.isError)
        let access = try #require(response.meta?.objectValue?["clipboard_access"]?.objectValue)
        #expect(access["policy"] == .string("ask"))
        #expect(access["reader_context"] == .string("caller_local"))
        #expect(access["read_admitted"] == .bool(false))
        #expect(access["contents_read"] == .bool(false))
        #expect(MCPToolResponseMetadataProjector.externalFields(
            from: response.meta, toolName: "clipboard")["clipboard_access"] != nil)
        #expect(MCPToolResponseMetadataProjector.externalFields(from: response.meta, toolName: "see").isEmpty)
        #expect(response.meta?.objectValue?["mutation_dispatched"] == nil)
        #expect(clipboard.readAccessStatusCallCount == 1)
        #expect(clipboard.getCallCount == 0)
        #expect(clipboard.saveCallCount == 0)
        #expect(clipboard.setCallCount == 0)
        #expect(clipboard.clearCallCount == 0)
    }

    @Test
    func `clipboard policy diagnostics never fall back to reading an unsupported provider`() async throws {
        let clipboard = ResultClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard)
        let response = try await ClipboardTool(context: context).execute(
            arguments: ToolArguments(raw: ["action": "status"]))

        #expect(response.isError)
        #expect(clipboard.setCallCount == 0)
        #expect(clipboard.saveCallCount == 0)
    }

    @Test
    func `MCP cannot opt into a clipboard privacy prompt`() async throws {
        let clipboard = ScriptedClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .backgroundOnly)
        let response = try await context.execute(
            tool: ClipboardTool(context: context),
            arguments: ToolArguments(raw: ["action": "get", "allow_prompt": true]))

        #expect(response.isError)
        #expect(clipboard.getCallCount == 0)
        #expect(clipboard.readPromptOptions.isEmpty)
    }

    @Test(arguments: ["get", "save"])
    func `MCP clipboard reads retain native permission refusals`(_ action: String) async throws {
        let clipboard = ScriptedClipboardService()
        let refusal = DesktopActionFailure.preDispatchRefusal(
            reason: .permissionDenied, message: "Synthetic native read refusal")
        clipboard.getError = refusal
        clipboard.saveError = refusal
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .backgroundOnly)
        let response = try await context.execute(
            tool: ClipboardTool(context: context), arguments: ToolArguments(raw: ["action": action]))

        #expect(response.isError)
        try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .permissionDenied, in: response)
        #expect(clipboard.setCallCount == 0)
        #expect(clipboard.getCallCount == (action == "get" ? 1 : 0))
        #expect(clipboard.saveCallCount == (action == "save" ? 1 : 0))
        #expect(clipboard.readPromptOptions.isEmpty)
    }

    @Test
    func `clipboard mutations publish their canonical foreground transaction outcomes`() async throws {
        let clipboard = ResultClipboardService()
        let expected = DesktopActionOutcome.confirmedChange(
            delivery: ClipboardMutationResultSemantics.delivery)
        clipboard.outcome = expected
        clipboard.slots["fixture"] = Self.result("restored")
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard)
        let tool = ClipboardTool(context: context)

        let set = try await tool.execute(arguments: ToolArguments(raw: [
            "action": "set",
            "text": "updated",
        ]))
        try MCPToolTestHelpers.expectCanonicalOutcomeMetadata(expected, in: set)

        let clear = try await tool.execute(arguments: ToolArguments(raw: ["action": "clear"]))
        try MCPToolTestHelpers.expectCanonicalOutcomeMetadata(expected, in: clear)

        let restore = try await tool.execute(arguments: ToolArguments(raw: [
            "action": "restore",
            "slot": "fixture",
        ]))
        try MCPToolTestHelpers.expectCanonicalOutcomeMetadata(expected, in: restore)

        #expect(clipboard.setCallCount == 1)
        #expect(clipboard.clearCallCount == 1)
        #expect(clipboard.restoreCallCount == 1)
    }

    @Test(arguments: [true, false])
    func `clipboard set preserves file bytes and companion text with an explicit or inferred UTI`(
        forceType: Bool) async throws
    {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bin")
        let bytes = Data(#"{\rtf1 Hello}"#.utf8)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let clipboard = ResultClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .foregroundAllowed)
        var arguments = ["action": "set", "file_path": file.path, "alsoText": "Hello"]
        if forceType {
            arguments["uti"] = "public.rtf"
        }
        let expected = forceType ? UTType.rtf : (UTType(filenameExtension: "bin") ?? .data)
        let response = try await context.execute(
            tool: ClipboardTool(context: context),
            arguments: ToolArguments(raw: arguments))

        #expect(!response.isError)
        try MCPToolTestHelpers.expectCanonicalOutcomeMetadata(clipboard.outcome, in: response)
        #expect(response.meta?.objectValue?["uti"] == .string(expected.identifier))
        #expect(clipboard.setCallCount == 1)
        let request = try #require(clipboard.lastRequest)
        #expect(request.representations.map(\.utiIdentifier) == [expected.identifier])
        #expect(request.representations.first?.data == bytes)
        #expect(request.alsoText == "Hello")
        #expect(!request.allowLarge)
    }

    @Test
    func `clipboard set keeps custom pasteboard identifiers for raw data`() async throws {
        let clipboard = ResultClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .foregroundAllowed)
        let response = try await context.execute(
            tool: ClipboardTool(context: context),
            arguments: ToolArguments(raw: [
                "action": "set", "data_base64": "AQ==", "uti": "com.example.payload",
            ]))

        #expect(!response.isError)
        #expect(clipboard.setCallCount == 1)
        #expect(clipboard.current?.utiIdentifier == "com.example.payload")
        #expect(clipboard.current?.data == Data([0x01]))
    }

    @Test
    func `clipboard set refuses conflicting payloads and invalid file types before writing`() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try Data([0x01]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let clipboard = ResultClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard, executionPolicy: .foregroundAllowed)
        let tool = ClipboardTool(context: context)
        let cases: [[String: String]] = [
            ["text": "", "file_path": file.path],
            ["text": "hello", "data_base64": "AQ==", "uti": "public.data"],
            ["file_path": file.path, "data_base64": "AQ==", "uti": "public.data"],
            ["file_path": file.path, "uti": "not a UTI"],
            ["file_path": file.path, "uti": ""],
        ]
        for var arguments in cases {
            arguments["action"] = "set"
            let response = try await context.execute(tool: tool, arguments: ToolArguments(raw: arguments))
            #expect(response.isError, "\(arguments)")
            try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .invalidRequest, in: response)
        }
        #expect(clipboard.setCallCount == 0)
    }

    @Test
    func `clipboard set validation refusal is canonical and does not dispatch`() async throws {
        let clipboard = ResultClipboardService()
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard)

        let response = try await ClipboardTool(context: context).execute(arguments: ToolArguments(raw: [
            "action": "set",
        ]))

        #expect(response.isError)
        try MCPToolTestHelpers.expectCanonicalRefusalMetadata(reason: .invalidRequest, in: response)
        #expect(clipboard.setCallCount == 0)
        #expect(clipboard.clearCallCount == 0)
        #expect(clipboard.restoreCallCount == 0)
    }

    @Test
    func `clipboard post-write failure remains indeterminate and retry unsafe`() async throws {
        let clipboard = ResultClipboardService()
        clipboard.postWriteError = ClipboardOutcomeTestError.processing
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard)

        let response = try await ClipboardTool(context: context).execute(arguments: ToolArguments(raw: [
            "action": "set",
            "text": "updated",
        ]))

        let expected = DesktopActionOutcome.indeterminate(
            delivery: ClipboardMutationResultSemantics.delivery,
            evidence: .completionUnknown)
        #expect(response.isError)
        try MCPToolTestHelpers.expectCanonicalOutcomeMetadata(expected, in: response)
        #expect(clipboard.setCallCount == 1)
        #expect(clipboard.current?.textPreview == "updated")
    }

    @Test
    func `background-only clipboard mutations stop at schema or policy before the leaf`() async throws {
        let clipboard = ResultClipboardService()
        clipboard.slots["fixture"] = Self.result("restored")
        let context = await MCPToolTestHelpers.makeContext(
            clipboard: clipboard,
            executionPolicy: .backgroundOnly)
        let tool = ClipboardTool(context: context)
        let cases: [(arguments: [String: Any], reason: DesktopActionOutcome.RefusalReason, errorCode: String)] = [
            // The background catalog omits text, so schema validation precedes the policy gate.
            (["action": "set", "text": "updated"], .invalidRequest, "VALIDATION_ERROR"),
            (["action": "set"], .foregroundConsentRequired, MCPToolExecutionPolicy.refusalErrorCode),
            (["action": "clear"], .foregroundConsentRequired, MCPToolExecutionPolicy.refusalErrorCode),
            (
                ["action": "restore", "slot": "fixture"],
                .foregroundConsentRequired,
                MCPToolExecutionPolicy.refusalErrorCode),
        ]

        for testCase in cases {
            let response = try await context.execute(tool: tool, arguments: ToolArguments(raw: testCase.arguments))
            #expect(response.isError)
            try MCPToolTestHelpers.expectCanonicalRefusalMetadata(
                reason: testCase.reason,
                in: response)
            #expect(response.meta?.objectValue?["error_code"] == .string(testCase.errorCode))
        }
        #expect(clipboard.setCallCount == 0)
        #expect(clipboard.clearCallCount == 0)
        #expect(clipboard.restoreCallCount == 0)
    }

    @Test
    func `clipboard get and save remain read-only without action metadata`() async throws {
        let clipboard = ResultClipboardService()
        clipboard.current = Self.result("current")
        let context = await MCPToolTestHelpers.makeContext(clipboard: clipboard)
        let tool = ClipboardTool(context: context)

        let get = try await tool.execute(arguments: ToolArguments(raw: ["action": "get"]))
        let save = try await tool.execute(arguments: ToolArguments(raw: [
            "action": "save",
            "slot": "fixture",
        ]))

        for response in [get, save] {
            let meta = try #require(response.meta?.objectValue)
            #expect(meta["effect"] == nil)
            #expect(meta["state"] == nil)
            #expect(meta["dispatch_state"] == nil)
        }
        #expect(clipboard.saveCallCount == 1)
    }

    private static func result(_ text: String) -> ClipboardReadResult {
        ClipboardReadResult(
            utiIdentifier: UTType.utf8PlainText.identifier,
            data: Data(text.utf8),
            textPreview: text)
    }
}

@MainActor
private final class ResultClipboardService: ClipboardServiceActionResultProviding {
    var current: ClipboardReadResult?
    var slots: [String: ClipboardReadResult] = [:]
    var outcome: DesktopActionOutcome = .dispatchedUnverified(
        delivery: ClipboardMutationResultSemantics.delivery,
        evidence: .deliveryAccepted)
    var postWriteError: (any Error)?
    private(set) var lastRequest: ClipboardWriteRequest?
    private(set) var setCallCount = 0
    private(set) var clearCallCount = 0
    private(set) var saveCallCount = 0
    private(set) var restoreCallCount = 0

    func get(prefer _: UTType?) throws -> ClipboardReadResult? {
        self.current
    }

    func set(_ request: ClipboardWriteRequest) throws -> ClipboardReadResult {
        self.lastRequest = request
        let representation = try self.primaryRepresentation(in: request)
        let text = request.alsoText ?? String(data: representation.data, encoding: .utf8)
        let result = ClipboardReadResult(
            utiIdentifier: representation.utiIdentifier,
            data: representation.data,
            textPreview: text)
        self.setCallCount += 1
        self.current = result
        return result
    }

    func clear() {
        self.clearCallCount += 1
        self.current = nil
    }

    func save(slot: String) throws {
        guard let current else { throw ClipboardServiceError.empty }
        self.saveCallCount += 1
        self.slots[slot] = current
    }

    func restore(slot: String) throws -> ClipboardReadResult {
        self.restoreCallCount += 1
        guard let result = self.slots[slot] else {
            throw ClipboardServiceError.slotNotFound(slot)
        }
        self.current = result
        return result
    }

    func setActionResult(_ request: ClipboardWriteRequest) throws -> DesktopActionResult<ClipboardReadResult> {
        let payload = try self.set(request)
        try self.throwPostWriteErrorIfNeeded()
        return DesktopActionResult(payload: payload, outcome: self.outcome)
    }

    func clearActionResult() throws -> DesktopActionResult<Void> {
        self.clear()
        try self.throwPostWriteErrorIfNeeded()
        return DesktopActionResult(outcome: self.outcome)
    }

    func restoreActionResult(slot: String) throws -> DesktopActionResult<ClipboardReadResult> {
        let payload = try self.restore(slot: slot)
        try self.throwPostWriteErrorIfNeeded()
        return DesktopActionResult(payload: payload, outcome: self.outcome)
    }

    private func primaryRepresentation(in request: ClipboardWriteRequest) throws -> ClipboardRepresentation {
        guard let representation = request.representations.first else {
            throw ClipboardServiceError.writeFailed("No representations provided.")
        }
        return representation
    }

    private func throwPostWriteErrorIfNeeded() throws {
        if let postWriteError {
            throw ClipboardMutationResultSemantics.postWriteFailure(
                postWriteError,
                operation: "Clipboard mutation")
        }
    }
}

private enum ClipboardOutcomeTestError: Error {
    case processing
}
