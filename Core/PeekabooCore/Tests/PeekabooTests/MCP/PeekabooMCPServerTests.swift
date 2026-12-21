import Foundation
import MCP
import PeekabooAutomationKit
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

extension PeekabooMCPServerTests {
    @Test
    @MainActor
    func `window inventory wire`() async throws {
        let capabilities: [WindowObservationCapability?] = [
            .combinedEligible, .pixelsOnly(reason: .noMatchingAccessibilityWindow),
            .unknown(reason: .accessibilityEnumerationIncomplete), nil,
        ]
        let windows = capabilities.enumerated().map { index, capability in
            ServiceWindowInfo(
                windowID: index + 1, title: "Fixture \(index)", bounds: .zero, observationCapability: capability)
        }
        let applications = MockApplicationService(windowsByIdentifier: ["Fixture": windows])
        let context = await MCPToolTestHelpers.makeContext(applications: applications)
        let session = try await MCPWireSession.connect(context: context)
        let result: CallTool.Result
        do {
            result = try await session.callRaw(params: .object([
                "name": .string("window"),
                "arguments": .object(["action": .string("list"), "app": .string("Fixture")]),
            ]))
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()

        #expect(result.isError == false)
        #expect(applications.listWindowsRequests.count == 1)
        guard case let .text(text, _, _) = result.content.first else {
            Issue.record("Expected window list text")
            return
        }
        #expect(text.components(separatedBy: "Observation:").count - 1 == windows.count)
        let fields = try #require(result._meta?.fields)
        #expect(fields["inventory_status"] == .string("success"))
        #expect(fields["warnings"] == .array([]))
        #expect(fields["app"] == nil)
        #expect(fields["window_count"] == nil)
        let rows = try #require(fields["windows"]?.arrayValue)
        #expect(rows.count == windows.count)
        for (row, window) in zip(rows, windows) {
            #expect(row == .object([
                "window_id": .int(window.windowID),
                "observation_capability": window.observationCapability.map { .string($0.mode.rawValue) } ?? .null,
                "observation_capability_reason": window.observationCapability?.reason.map {
                    .string($0.rawValue)
                } ?? .null,
            ]))
        }
    }

    @Test
    func `window inventory projection rejects unrelated and malformed metadata`() {
        let row: [String: Value] = [
            "window_id": .int(42),
            "observation_capability": .string("combined_eligible"),
            "observation_capability_reason": .null,
        ]
        func projected(_ name: String, row: [String: Value], warnings: Value = .array([])) -> Metadata? {
            let response = ToolResponse.text("Fixture", meta: .object([
                "windows": .array([.object(row)]),
                "inventory_status": .string("success"),
                "warnings": warnings,
                "private": .bool(true),
            ]))
            return PeekabooMCPServer.callToolResult(from: response, toolName: name)._meta
        }
        #expect(projected("click", row: row) == nil)
        #expect(projected("window", row: row)?["private"] == nil)
        var malformed = row
        malformed["window_id"] = .string("42")
        #expect(projected("window", row: malformed)?["windows"] == nil)
        malformed = row
        malformed["observation_capability_reason"] = .string("unexpected")
        #expect(projected("window", row: malformed)?["windows"] == nil)
        malformed = row
        malformed["private"] = .bool(true)
        #expect(projected("window", row: malformed)?["windows"]?.arrayValue?.first?.objectValue?["private"] == nil)
        #expect(projected("window", row: row, warnings: .array([.object(row)]))?["warnings"] == nil)
    }

    @Test(arguments: ["see", "inspect_ui"], ["AXorcist", "AXorcist (cached)", "unknown"])
    @MainActor
    func `observation cache evidence survives the real MCP wire`(toolName: String, method: String) async throws {
        try await Self.checkObservationWire(toolName: toolName, method: method, fresh: false, acknowledged: true)
    }

    @Test(arguments: ["see", "inspect_ui"], ["AXorcist", "AXorcist (cached)", "ignored", "unknown"])
    @MainActor
    func `fresh MCP wire requires uncached acknowledged evidence before publication`(
        toolName: String, method: String) async throws
    {
        try await Self.checkObservationWire(
            toolName: toolName,
            method: method == "ignored" ? "AXorcist" : method,
            fresh: true,
            acknowledged: method != "ignored")
    }

    @Test(arguments: ["see", "inspect_ui", "click"])
    func `public cache projection admits only observation booleans`(toolName: String) throws {
        for value in [Value.bool(true), .bool(false), .string("false"), .int(0), .null] {
            let result = PeekabooMCPServer.callToolResult(
                from: .text("fixture", meta: .object(["used_cache": value, "internal_diagnostics": .bool(true)])),
                toolName: toolName)
            let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
            let metadata = json["_meta"] as? [String: Any]
            if toolName != "click", case let .bool(expected) = value {
                #expect(metadata?["used_cache"] as? Bool == expected)
            } else {
                #expect(metadata?["used_cache"] == nil)
            }
            #expect(metadata?["internal_diagnostics"] == nil)
        }
    }

    @Test(arguments: ["see", "inspect_ui"])
    @MainActor
    func `invalid fresh values refuse on the wire before service dispatch`(toolName: String) async throws {
        let snapshots = InMemorySnapshotManager()
        let automation = InspectUITestAutomationService(accessibilityGranted: true)
        let observation = CalendarOCRObservationService(snapshots: snapshots)
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation, snapshots: snapshots, desktopObservation: observation)
        let session = try await MCPWireSession.connect(context: context)
        do {
            for value in [Value.string("true"), .int(1), .null] {
                let result = try await session.callRaw(params: .object([
                    "name": .string(toolName), "arguments": .object(["fresh": value]),
                ]))
                #expect(result.isError == true)
                #expect(result.content.contains { content in
                    guard case let .text(text, _, _) = content else { return false }
                    return text.contains("fresh must be a boolean")
                })
            }
            #expect(automation.lastInspectWindowContext == nil)
            #expect(observation.lastRequest == nil)
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }

    @MainActor
    private static func checkObservationWire(
        toolName: String, method: String, fresh: Bool, acknowledged: Bool) async throws
    {
        let snapshots = InMemorySnapshotManager()
        let automation = InspectUITestAutomationService(
            accessibilityGranted: true,
            detectionResult: ElementDetectionResult(
                snapshotId: "wire-source",
                screenshotPath: "",
                elements: DetectedElements(buttons: [.init(id: "B1", type: .button, label: "Fixture", bounds: .zero)]),
                metadata: DetectionMetadata(
                    detectionTime: 0,
                    elementCount: 1,
                    method: method,
                    windowContext: WindowContext(requiresFreshAccessibilityTree: fresh && acknowledged),
                    truncationInfo: DetectionTruncationInfo(deadlineReached: true))))
        let observation = CalendarOCRObservationService(
            snapshots: snapshots, method: method, acknowledgesFreshRequest: acknowledged)
        let context = await MCPToolTestHelpers.makeContext(
            automation: automation, snapshots: snapshots, desktopObservation: observation)
        let session = try await MCPWireSession.connect(context: context)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-fresh-wire-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        do {
            var arguments: [String: Value] = ["fresh": .bool(fresh), "include_elements": .bool(true)]
            if toolName == "see" {
                arguments["path"] = .string(outputURL.path)
            }
            let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: toolName, arguments: arguments)
            let result = try await request.value
            let refused = fresh && (method != "AXorcist" || !acknowledged)
            #expect((result.isError == true) == refused)
            let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
            let metadata = try #require(json["_meta"] as? [String: Any])
            let publicSnapshots = await MCPToolUISnapshotStore(owner: session.server.snapshotOwnerForTesting())
            if refused {
                #expect(metadata["error_code"] as? String == "ACCESSIBILITY_INCOMPLETE")
                #expect(metadata["snapshot_id"] == nil)
                #expect(await publicSnapshots.getSnapshot(id: nil) == nil)
                #expect(try await snapshots.listSnapshots().isEmpty)
            } else {
                let expectedCache: Bool? = method == "unknown" ? nil : method.contains("cached")
                #expect(metadata["used_cache"] as? Bool == expectedCache)
                #expect(metadata["truncated"] == nil)
                #expect(result.content.contains { content in
                    guard case let .text(text, _, _) = content else { return false }
                    return text.contains(toolName == "see" ? "AX tree incomplete" : "time deadline")
                })
                #expect(metadata["snapshot_id"] != nil)
                #expect(await publicSnapshots.getSnapshot(id: nil) != nil)
            }
            if toolName == "see" {
                #expect(observation.lastRequest?.detection.requiresFreshAccessibilityTree == fresh)
            } else {
                let context = try #require(automation.lastInspectWindowContext)
                let contextJSON = try #require(JSONSerialization.jsonObject(
                    with: JSONEncoder().encode(context)) as? [String: Any])
                #expect(contextJSON["requiresFreshAccessibilityTree"] as? Bool == fresh)
            }
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }
}

@Suite(.serialized)
struct PeekabooMCPServerTests {
    private static let missingFactoryMessage =
        "MCPToolContext default factory not configured. Call configureDefaultContext(using:)."

    @Test(arguments: [MCPToolExecutionPolicy.backgroundOnly, .foregroundAllowed, .unrestricted])
    @MainActor
    func `wire catalog advertises reachable agent and required analysis inputs`(
        policy: MCPToolExecutionPolicy) async throws
    {
        let context = await MCPToolTestHelpers.makeContext(executionPolicy: policy)
        let session = try await MCPWireSession.connect(context: context)
        do {
            let (tools, _) = try await session.client.listTools()
            #expect(tools.contains { $0.name == "agent" } == (policy == .backgroundOnly))
            let analyze = try #require(tools.first { $0.name == "analyze" })
            let required = try #require(analyze.inputSchema.objectValue?["required"]?.arrayValue)
            #expect(Set(required) == [.string("image_path"), .string("question")])
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }

    @Test
    func `server initializes with native MCP tool catalog`() async throws {
        let server = try await makeServer()
        let names = await server.registeredToolNamesForTesting()

        #expect(names.count == 26)
        #expect(names == names.sorted())
        #expect(names.contains("capture"))
        #expect(names.contains("image"))
        #expect(names.contains("inspect_ui"))
        #expect(names.contains("verify_state"))
        #expect(names.contains("click"))
        #expect(names.contains("clipboard"))
        #expect(names.contains("paste"))
        #expect(names.contains("set_value"))
        #expect(names.contains("select_text"))
        #expect(names.contains("action"))
        #expect(names.contains("press"))
        #expect(names.contains("drag"))
        #expect(!names.contains("move"))
        #expect(!names.contains("hotkey"))
        #expect(!names.contains("swipe"))
    }

    @Test
    @MainActor
    func `serve runs on a host-supplied transport until it completes`() async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        // InMemoryTransport drops messages sent before the receiving peer connects.
        try await serverTransport.connect()
        let server = try await PeekabooMCPServer(toolContext: context)
        let snapshots = await MCPToolUISnapshotStore(owner: server.snapshotOwnerForTesting())
        let snapshot = await snapshots.createSnapshot()
        let client = Client(name: "PeekabooHostTransportTests", version: "1.0")

        let serving = Task { try await server.serve(transport: serverTransport) }
        do {
            _ = try await client.connect(transport: clientTransport)
            let (tools, _) = try await client.listTools()
            #expect(tools.contains { $0.name == "see" })
            #expect(await snapshots.hasOwnerState())
        } catch {
            await client.disconnect()
            await server.stopForTesting()
            _ = try? await serving.value
            throw error
        }

        await client.disconnect()
        try await serving.value
        #expect(await snapshots.getSnapshot(id: snapshot.id) == nil)
        #expect(await !snapshots.hasOwnerState())
    }

    @Test
    func `each direct MCP server owns one isolated snapshot namespace`() async throws {
        let first = try await makeServer()
        let second = try await makeServer()
        let firstOwner = await first.snapshotOwnerForTesting()
        let secondOwner = await second.snapshotOwnerForTesting()

        #expect(firstOwner != .legacyProcess)
        #expect(secondOwner != .legacyProcess)
        #expect(firstOwner != secondOwner)
    }

    @Test
    @MainActor
    func `see wire fails closed when its observation has no detection result`() async throws {
        let observation = MissingDetectionObservationService()
        let context = await MCPToolTestHelpers.makeContext(desktopObservation: observation)
        let session = try await MCPWireSession.connect(context: context)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-mcp-see-missing-detection-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        do {
            let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "see",
                arguments: ["path": .string(outputURL.path)])
            let result = try await request.value

            #expect(result.isError == true)
            #expect(result.content.contains { content in
                guard case let .text(text, _, _) = content else { return false }
                return text.contains("without element detection")
            })
            #expect(!result.content.contains { content in
                if case .image = content {
                    return true
                }
                return false
            })
            #expect(!FileManager.default.fileExists(atPath: outputURL.path))
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    func `server preserves tool response metadata on the MCP wire result`() throws {
        let response = ToolResponse.text(
            "Captured image",
            meta: .object([
                "coordinate_context": .object([
                    "version": .int(1),
                    "logical_space": .string("global_display_points"),
                ]),
                "internal_diagnostics": .string("not part of the public MCP contract"),
            ]))

        let result = PeekabooMCPServer.callToolResult(from: response)
        let encoded = try JSONEncoder().encode(result)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let metadata = try #require(json["_meta"] as? [String: Any])
        let coordinateContext = try #require(metadata["coordinate_context"] as? [String: Any])

        #expect(coordinateContext["version"] as? Int == 1)
        #expect(coordinateContext["logical_space"] as? String == "global_display_points")
        #expect(metadata["internal_diagnostics"] == nil)
    }

    @Test(arguments: TextSelectionType.allCases)
    @MainActor
    func `select text wire preserves typed UTF16 selection metadata`(selectionType: TextSelectionType) async throws {
        let fixture = try await MCPSnapshotMutationTestFixture.make()
        let session = try await MCPWireSession.connect(context: fixture.context)

        do {
            let source = try #require(await fixture.context.uiSnapshots.getSnapshot(id: fixture.snapshotID))
            let detection = try #require(try await fixture.storage.getDetectionResult(snapshotId: fixture.snapshotID))
            let snapshots = await MCPToolUISnapshotStore(owner: session.server.snapshotOwnerForTesting())
            let snapshot = await snapshots.createSnapshot(id: fixture.snapshotID)
            try await snapshot.setScreenshot(
                path: #require(await source.screenshotPath),
                metadata: #require(await source.screenshotMetadata),
                context: detection.metadata.windowContext)
            await snapshot.setUIElements(source.uiElements)

            let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "select_text",
                arguments: [
                    "on": .string("T1"),
                    "text": .string("🦞needle\n"),
                    "selection_type": .string(selectionType.rawValue),
                    "snapshot": .string(fixture.snapshotID),
                ])
            let result = try await request.value
            #expect(result.isError != true)
            let encoded = try JSONEncoder().encode(result)
            let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let metadata = try #require(json["_meta"] as? [String: Any])
            #expect(metadata["target"] as? String == "T1")
            #expect(metadata["selection_type"] as? String == selectionType.rawValue)
            #expect(metadata["matched_text_range"] as? [String: Int] == ["location": 0, "length": 9])
            let selectedLocation = selectionType == .cursorAfter ? 9 : 0
            let selectedLength = selectionType == .text ? 9 : 0
            #expect(metadata["selected_text_range"] as? [String: Int] == [
                "location": selectedLocation,
                "length": selectedLength,
            ])
            #expect(metadata["effect"] as? String == "confirmed")
            #expect(metadata["target_identity"] != nil)
            #expect(fixture.automation.selectTextCalls == 1)
            #expect(fixture.automation.focusCalls == 0 && fixture.automation.setValueCalls == 0)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    func `server preserves the complete permission snapshot on MCP failures`() throws {
        let response = ToolResponse.error(
            "Accessibility is required.",
            meta: .object([
                "permission_snapshot_available": .bool(true),
                "screen_recording": .bool(true),
                "accessibility": .bool(false),
                "event_synthesizing": .bool(false),
                "required_permissions_granted": .bool(false),
                "event_synthesizing_limits": .array([
                    .string("background keyboard input"),
                    .string("foreground synthetic pointer input"),
                ]),
                "internal_diagnostics": .string("private"),
            ]))

        let result = PeekabooMCPServer.callToolResult(from: response, toolName: "permissions")
        let encoded = try JSONEncoder().encode(result)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let metadata = try #require(json["_meta"] as? [String: Any])

        #expect(result.isError == true)
        #expect(metadata["permission_snapshot_available"] as? Bool == true)
        #expect(metadata["screen_recording"] as? Bool == true)
        #expect(metadata["accessibility"] as? Bool == false)
        #expect(metadata["event_synthesizing"] as? Bool == false)
        #expect(metadata["required_permissions_granted"] as? Bool == false)
        #expect(metadata["event_synthesizing_limits"] as? [String] == [
            "background keyboard input",
            "foreground synthetic pointer input",
        ])
        #expect(metadata["internal_diagnostics"] == nil)
    }

    @Test
    @MainActor
    func `click wire schema is flat and documents runtime target constraints`() async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let session = try await MCPWireSession.connect(context: context)

        do {
            let (tools, _) = try await session.client.listTools()
            let click = try #require(tools.first { $0.name == "click" })
            guard case let .object(schema) = click.inputSchema,
                  case let .object(properties)? = schema["properties"]
            else {
                Issue.record("click wire schema is missing its properties")
                await session.stop()
                return
            }

            for keyword in ["oneOf", "allOf", "anyOf"] {
                #expect(schema[keyword] == nil)
            }

            guard case let .object(snapshotSchema)? = properties["snapshot"],
                  case let .object(referenceSchema)? = properties["coordinate_reference"],
                  case let .object(pidSchema)? = properties["pid"]
            else {
                Issue.record("click receipt properties are missing")
                await session.stop()
                return
            }
            #expect(snapshotSchema["minLength"] == .int(1))
            #expect(referenceSchema["minLength"] == .int(1))
            #expect(pidSchema["type"] == .string("integer"))
            #expect(pidSchema["minimum"] == .int(1))
            for variant in ["middle", "triple"] {
                guard case let .object(variantSchema)? = properties[variant] else {
                    Issue.record("click variant property \(variant) is missing")
                    continue
                }
                #expect(variantSchema["type"] == .string("boolean"))
                #expect(variantSchema["default"] == .bool(false))
            }
            for field in ["on", "query", "coords"] {
                guard case let .object(targetSchema)? = properties[field] else {
                    Issue.record("click target property \(field) is missing")
                    continue
                }
                #expect(targetSchema["minLength"] == .int(1))
            }
            guard case let .object(acceptanceSchema)? = properties["accept_dispatched"] else {
                Issue.record("click dispatch acceptance property is missing")
                await session.stop()
                return
            }
            #expect(acceptanceSchema["type"] == .string("boolean"))
            #expect(acceptanceSchema["default"] == .bool(false))
            #expect(schema["required"]?.arrayValue?.contains(.string("accept_dispatched")) != true)
            #expect(click.description?.contains("pid alone is never a safe coordinate target") == true)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `click wire refuses mixed target routes before dispatch`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)
        let invalidArguments: [[String: Value]] = [
            ["on": .string("B1"), "query": .string("Save")],
            ["on": .string("B1"), "coords": .string("10,20"), "foreground": .bool(true)],
            ["query": .string("Save"), "coords": .string("10,20"), "foreground": .bool(true)],
            [
                "on": .string("B1"),
                "query": .string("Save"),
                "coords": .string("10,20"),
                "foreground": .bool(true),
            ],
        ]

        do {
            for arguments in invalidArguments {
                let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                    name: "click",
                    arguments: arguments)
                let result = try await request.value
                #expect(result.isError == true)
            }
            #expect(automation.clickCalls.isEmpty)
            #expect(automation.targetedClickCalls.isEmpty)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `click wire refuses conflicting true variants while accepting explicit false defaults`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)

        do {
            let conflicting: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "click",
                arguments: [
                    "coords": .string("10,20"),
                    "foreground": .bool(true),
                    "middle": .bool(true),
                    "triple": .bool(true),
                ])
            let refusal = try await conflicting.value
            #expect(refusal.isError == true)
            #expect(automation.clickCalls.isEmpty)

            let explicitDefaults: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "click",
                arguments: [
                    "coords": .string("10,20"),
                    "foreground": .bool(true),
                    "middle": .bool(true),
                    "triple": .bool(false),
                    "double": .bool(false),
                    "right": .bool(false),
                ])
            let accepted = try await explicitDefaults.value
            #expect(accepted.isError == true)
            #expect(accepted.content.contains { content in
                guard case let .text(text, _, _) = content else { return false }
                return text.contains("Execution policy refused")
            })
            #expect(automation.clickCalls.isEmpty)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `press wire reports an empty chord sequence without dispatch`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)

        do {
            let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "press",
                arguments: ["keys": .array([])])
            let result = try await request.value
            #expect(result.isError == true)
            #expect(result.content.contains { content in
                guard case let .text(text, _, _) = content else { return false }
                return text.contains("keys must contain at least one chord")
            })
            let encoded = try JSONEncoder().encode(result)
            let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let metadata = try #require(json["_meta"] as? [String: Any])
            #expect(metadata["refusal_reason"] as? String == "invalid_request")
            #expect(metadata["mutation_dispatched"] as? Bool == false)
            #expect(metadata["retry_safe"] as? Bool == true)
            #expect(automation.lastHotkeyKeys == nil)
            #expect(automation.targetedHotkeyCalls.isEmpty)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `press wire rejects obsolete foreground input as invalid params before dispatch`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)

        let detail = await Self.invalidParamsDetail(
            session: session,
            params: .object([
                "name": .string("press"),
                "arguments": .object([
                    "key": .string("c"),
                    "modifiers": .string("cmd"),
                    "foreground": .bool(true),
                ]),
            ]))
        #expect(detail?.contains("press") == true)
        #expect(detail?.contains(#"Unknown property "foreground""#) == true)
        #expect(automation.lastHotkeyKeys == nil)
        #expect(automation.targetedHotkeyCalls.isEmpty)

        await session.stop()
    }

    @Test
    @MainActor
    func `press wire rejects malformed modifier shapes without dispatch`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)
        let cases: [([String: Value], String)] = [
            (
                ["key": .string("c"), "modifiers": .string("cmd")],
                "modifiers must be an array of modifier strings"),
            (
                ["key": .string("c"), "modifiers": .object(["cmd": .bool(true)])],
                "modifiers must be an array of modifier strings"),
            (
                ["key": .string("c"), "modifiers": .array([.string("cmd"), .int(7)])],
                "modifiers[1] must be a non-empty modifier string"),
            (
                ["key": .string("c"), "modifiers": .array([.string("cmd"), .string("  ")])],
                "modifiers[1] must be a non-empty modifier string"),
            (
                [
                    "keys": .array([.string("cmd+c")]),
                    "modifiers": .object(["unexpected": .bool(true)]),
                ],
                "Use either keys or key+modifiers, not both"),
            (
                ["keys": .array([.string("cmd+c")]), "modifiers": .array([])],
                "Use either keys or key+modifiers, not both"),
        ]

        do {
            for (arguments, expectedMessage) in cases {
                var backgroundArguments = arguments
                backgroundArguments["snapshot"] = .string("semantic-validation-fixture")
                let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                    name: "press",
                    arguments: backgroundArguments)
                let result = try await request.value
                #expect(result.isError == true)
                #expect(result.content.contains { content in
                    guard case let .text(text, _, _) = content else { return false }
                    return text.contains(expectedMessage)
                })

                let encoded = try JSONEncoder().encode(result)
                let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
                let metadata = try #require(json["_meta"] as? [String: Any])
                #expect(metadata["refusal_reason"] as? String == "invalid_request")
                #expect(metadata["mutation_dispatched"] as? Bool == false)
                #expect(metadata["retry_safe"] as? Bool == true)
                #expect(automation.lastHotkeyKeys == nil)
                #expect(automation.targetedHotkeyCalls.isEmpty)
            }
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `press wire rejects non-string primary keys without dispatch`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)
        let cases: [Value] = [
            .int(7),
            .double(7),
            .bool(true),
            .array([.string("c")]),
            .object(["value": .string("c")]),
            .null,
        ]

        do {
            for key in cases {
                let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                    name: "press",
                    arguments: [
                        "key": key,
                        "snapshot": .string("semantic-validation-fixture"),
                    ])
                let result = try await request.value
                #expect(result.isError == true)
                #expect(result.content.contains { content in
                    guard case let .text(text, _, _) = content else { return false }
                    return text.contains("key must be a primary key string")
                })

                let encoded = try JSONEncoder().encode(result)
                let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
                let metadata = try #require(json["_meta"] as? [String: Any])
                #expect(metadata["refusal_reason"] as? String == "invalid_request")
                #expect(metadata["mutation_dispatched"] as? Bool == false)
                #expect(metadata["retry_safe"] as? Bool == true)
                #expect(automation.lastHotkeyKeys == nil)
                #expect(automation.targetedHotkeyCalls.isEmpty)
            }
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `press wire advertises only receipt-pinned background input and enforces runtime policy`() async throws {
        let automation = MockAutomationService(accessibilityGranted: true)
        let context = await MCPToolTestHelpers.makeContext(automation: automation)
        let session = try await MCPWireSession.connect(context: context)

        do {
            let (tools, _) = try await session.client.listTools()
            let press = try #require(tools.first { $0.name == "press" })
            guard case let .object(schema) = press.inputSchema,
                  case let .object(properties)? = schema["properties"],
                  case let .array(required)? = schema["required"]
            else {
                Issue.record("Expected a policy-aware press schema")
                await session.stop()
                return
            }
            #expect(properties["snapshot"] != nil)
            #expect(properties["foreground"] == nil)
            #expect(properties["app"] == nil)
            #expect(properties["pid"] == nil)
            #expect(properties["window_id"] == nil)
            #expect(required == [.string("snapshot")])

            let request: RequestContext<CallTool.Result> = try await session.client.callTool(
                name: "press",
                arguments: [
                    "key": .string("c"),
                    "modifiers": .array([.string("cmd")]),
                ])
            let result = try await request.value
            #expect(result.isError == true)
            let encoded = try JSONEncoder().encode(result)
            let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let metadata = try #require(json["_meta"] as? [String: Any])
            #expect(metadata["error_code"] as? String == MCPToolExecutionPolicy.refusalErrorCode)
            #expect(metadata["refusal_reason"] as? String == "foreground_consent_required")
            #expect(metadata["mutation_dispatched"] as? Bool == false)
            #expect(metadata["retry_safe"] as? Bool == true)
            #expect(automation.lastHotkeyKeys == nil)
            #expect(automation.targetedHotkeyCalls.isEmpty)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `every advertised closed schema rejects unknown properties as invalid params`() async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let session = try await MCPWireSession.connect(context: context)
        let probeValues: [Value] = [
            .bool(true),
            .string("unexpected"),
            .int(17),
            .array([.string("nested")]),
            .object(["nested": .bool(false)]),
        ]

        do {
            let (tools, _) = try await session.client.listTools()
            #expect(tools.count == 26)

            for (index, tool) in tools.sorted(by: { $0.name < $1.name }).enumerated() {
                guard case let .object(schema) = tool.inputSchema else {
                    Issue.record("Expected \(tool.name) to advertise an object schema")
                    continue
                }
                #expect(schema["additionalProperties"] == .bool(false))

                let unknownKey = "__unexpected_\(index)"
                let detail = await Self.invalidParamsDetail(
                    session: session,
                    params: .object([
                        "name": .string(tool.name),
                        "arguments": .object([
                            unknownKey: probeValues[index % probeValues.count],
                        ]),
                    ]))
                #expect(detail?.contains(tool.name) == true)
                #expect(detail?.contains(unknownKey) == true)
            }
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `wire decoder rejects non-object tool calls and preserves omitted arguments`() async throws {
        let context = await MCPToolTestHelpers.makeContext(
            permissionsStatusProvider: WireDecoderPermissionsStatusProvider())
        let session = try await MCPWireSession.connect(context: context)

        do {
            for params: Value in [.null, .array([]), .string("permissions"), .bool(true)] {
                let detail = await Self.invalidParamsDetail(session: session, params: params)
                #expect(detail?.contains("params must be an object") == true)
            }

            for arguments: Value in [.null, .array([]), .string("bogus"), .bool(true), .int(1)] {
                let detail = await Self.invalidParamsDetail(
                    session: session,
                    params: .object([
                        "name": .string("permissions"),
                        "arguments": arguments,
                    ]))
                #expect(detail?.contains("arguments must be an object") == true)
            }

            let result = try await session.callRaw(params: .object([
                "name": .string("permissions"),
            ]))
            #expect(result.isError != true)
        } catch {
            await session.stop()
            throw error
        }

        await session.stop()
    }

    @Test
    @MainActor
    func `wire decoder enforces nested closed schemas before dispatch`() async throws {
        let context = await MCPToolTestHelpers.makeContext()
        let session = try await MCPWireSession.connect(context: context)
        let cases: [(name: String, arguments: [String: Value], path: String)] = [
            (
                "analyze",
                [
                    "image_path": .string("/tmp/chart.png"),
                    "question": .string("What is shown?"),
                    "provider_config": .object(["bogus": .bool(true)]),
                ],
                "$.provider_config"),
            (
                "verify_state",
                [
                    "predicates": .array([.object([
                        "kind": .string("window_exists"),
                        "expected": .bool(true),
                        "bogus": .string("nested"),
                    ])]),
                ],
                "$.predicates[0]"),
            (
                "verify_state",
                [
                    "predicates": .array([.object([
                        "kind": .string("element_exists"),
                        "selector": .object([
                            "identifier": .string("save-button"),
                            "bogus": .int(9),
                        ]),
                        "expected": .bool(true),
                    ])]),
                ],
                "$.predicates[0].selector"),
        ]

        for testCase in cases {
            let detail = await Self.invalidParamsDetail(
                session: session,
                params: .object([
                    "name": .string(testCase.name),
                    "arguments": .object(testCase.arguments),
                ]))
            #expect(detail?.contains(testCase.path) == true)
            #expect(detail?.contains("bogus") == true)
        }

        await session.stop()
    }

    @Test
    func `server projects bounded capture failure metadata onto the MCP wire`() throws {
        let response = ToolResponse.error(
            "Video capture produced no decodable frames.",
            meta: .object([
                "decode_failures": .int(3),
                "effect": .string("partial"),
                "error_code": .string("CAPTURE_NO_VALID_FRAMES"),
                "first_decode_error": .string("first"),
                "internal_diagnostics": .string("private"),
                "mutation_dispatched": .bool(true),
                "retry_safe": .bool(false),
                "source": .string("video"),
            ]))

        let result = PeekabooMCPServer.callToolResult(from: response, toolName: "capture")
        let data = try JSONEncoder().encode(result)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata = try #require(json["_meta"] as? [String: Any])

        #expect(metadata["error_code"] as? String == "CAPTURE_NO_VALID_FRAMES")
        #expect(metadata["effect"] as? String == "partial")
        #expect(metadata["mutation_dispatched"] as? Bool == true)
        #expect(metadata["retry_safe"] as? Bool == false)
        #expect(metadata["decode_failures"] as? Int == 3)
        #expect(metadata["source"] as? String == "video")
        #expect(metadata["internal_diagnostics"] == nil)
    }

    @Test
    func `server projects incomplete Accessibility metadata without an effect`() throws {
        let response = ToolResponse.error(
            "AX tree incomplete.",
            meta: .object([
                "error_code": .string("ACCESSIBILITY_INCOMPLETE"),
                "mutation_dispatched": .bool(false),
                "retry_safe": .bool(true),
            ]))

        let result = PeekabooMCPServer.callToolResult(from: response, toolName: "inspect_ui")
        let data = try JSONEncoder().encode(result)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata = try #require(json["_meta"] as? [String: Any])

        #expect(metadata["error_code"] as? String == "ACCESSIBILITY_INCOMPLETE")
        #expect(metadata["mutation_dispatched"] as? Bool == false)
        #expect(metadata["retry_safe"] as? Bool == true)
        #expect(metadata["effect"] == nil)
    }

    @Test
    @MainActor
    func `server filters action-only tools with runtime input policy`() async throws {
        let services = PeekabooServices(inputPolicy: UIInputPolicy(
            defaultStrategy: .synthOnly,
            setValue: .synthOnly,
            performAction: .synthOnly))

        let server = try await PeekabooMCPServer(toolContext: MCPToolContext(services: services))
        let names = await server.registeredToolNamesForTesting()

        #expect(!names.contains("set_value"))
        #expect(!names.contains("action"))
    }

    private static func invalidParamsDetail(session: MCPWireSession, params: Value) async -> String? {
        do {
            _ = try await session.callRaw(params: params)
            Issue.record("Expected tools/call to fail with invalid params")
            return nil
        } catch let error as MCP.MCPError {
            #expect(error.code == -32602)
            guard case let .invalidParams(detail) = error else {
                Issue.record("Expected invalidParams, got \(error)")
                return nil
            }
            return detail
        } catch {
            Issue.record("Expected MCPError.invalidParams, got \(error)")
            return nil
        }
    }

    @Test
    @MainActor
    func `default server context inherits the installed agent execution gate`() async throws {
        let services = PeekabooServices()
        services.agent = nil
        services.installAgentRuntimeDefaults()
        let firstFallbackContext = MCPToolContext.makeDefault()
        let secondFallbackContext = MCPToolContext.makeDefault()
        let gate = MCPToolSnapshotExecutionGate()
        let agent = try PeekabooAgentService(
            services: services,
            snapshotExecutionGate: gate)
        services.agent = agent

        let defaultContext = MCPToolContext.makeDefault()
        let server = try await PeekabooMCPServer()

        #expect(firstFallbackContext.snapshotExecutionGate === secondFallbackContext.snapshotExecutionGate)
        #expect(firstFallbackContext.snapshotExecutionGate !== gate)
        #expect(defaultContext.snapshotExecutionGate === gate)
        #expect(await server.snapshotExecutionGateForTesting() === gate)
    }

    @Test
    @MainActor
    func `makeDefaultIfConfigured throws when factory is missing`() async {
        await MCPToolContext.withDefaultContextFactoryForTesting(nil) {
            let error = #expect(throws: PeekabooError.self) {
                _ = try MCPToolContext.makeDefaultIfConfigured()
            }
            guard case let .operationError(message) = error else {
                Issue.record("expected operationError, got \(String(describing: error))")
                return
            }
            #expect(message == Self.missingFactoryMessage)
        }
    }

    @Test
    @MainActor
    func `server init throws when default factory is unconfigured`() async {
        await MCPToolContext.withDefaultContextFactoryForTesting(nil) {
            let error = await #expect(throws: PeekabooError.self) {
                _ = try await PeekabooMCPServer()
            }
            guard case let .operationError(message) = error else {
                Issue.record("expected operationError, got \(String(describing: error))")
                return
            }
            #expect(message == Self.missingFactoryMessage)
        }
    }
}

extension PeekabooMCPServerTests {
    @Test(arguments: [nil, false, true] as [Bool?])
    @MainActor
    func `click wire returns unverified dispatch as success only on explicit opt in`(acceptance: Bool?) async throws {
        try await Self.withUnverifiedClickWire { fixture, session in
            var extra: [String: Value] = [:]
            extra["accept_dispatched"] = acceptance.map(Value.bool)

            let result = try await Self.callClick(session, snapshotID: fixture.snapshotID, extra: extra)

            #expect((result.isError == true) == (acceptance != true))
            var metadata = try Self.wireMetadata(result)
            let identity = try #require(metadata.removeValue(forKey: "target_identity")?.objectValue)
            #expect(identity["window_id"] == .int(42))
            #expect(metadata == [
                "state": "dispatched_unverified",
                "effect": "unverifiable",
                "route": "local",
                "delivery_mechanism": "window_targeted_events",
                "delivery_mode": "background",
                "evidence": "delivery_accepted",
                "dispatch_state": "dispatched",
                "dispatched_unit_count": 1,
                "retry_safety": "unsafe",
                "escalation": "observe_before_retry",
                "mutation_dispatched": true,
                "retry_safe": false,
                "requires_fresh_observation": true,
                "target_receipt": [
                    "pid": 333,
                    "process_start_identity": 33,
                    "process_start_identity_decimal": "33",
                    "window_id": 42,
                ],
            ])
            if acceptance == true {
                #expect(Self.wireText(result).contains(
                    "Click dispatched but not verified; observe the target before retrying"))
            }

            let replay = try await Self.callClick(
                session,
                snapshotID: fixture.snapshotID,
                extra: ["accept_dispatched": true])
            #expect(replay.isError == true)
            let refusal = try Self.wireMetadata(replay)
            #expect(refusal["state"] == "refused")
            #expect(refusal["refusal_reason"] == "target_unavailable")
            #expect(refusal["mutation_dispatched"] == false)
            #expect(fixture.automation.mutationCalls == 1)
            #expect(fixture.automation.uiAutomationOutcomeScript.totalCallCount == 1)
            #expect(fixture.snapshots.finishCalls.count == 1)
            #expect(fixture.snapshots.finishCalls.first?.requiresFreshObservation == true)
        }
    }

    @Test(arguments: [Value.string("true"), .string("false"), .int(1), .int(0), .null])
    @MainActor
    func `click wire refuses a non boolean accept dispatched before dispatch`(value: Value) async throws {
        try await Self.withUnverifiedClickWire { fixture, session in
            let result = try await Self.callClick(
                session,
                snapshotID: fixture.snapshotID,
                extra: ["accept_dispatched": value])

            #expect(result.isError == true)
            #expect(Self.wireText(result).contains("accept_dispatched must be a boolean"))
            let metadata = try Self.wireMetadata(result)
            #expect(metadata["state"] == "refused")
            #expect(metadata["refusal_reason"] == "invalid_request")
            #expect(metadata["mutation_dispatched"] == false)
            #expect(fixture.automation.mutationCalls == 0)
            #expect(fixture.snapshots.beginCalls.isEmpty)
            #expect(fixture.coordinator.prepareCount == 0)
            #expect(fixture.coordinator.cancelCount == 0)
            #expect(fixture.coordinator.completeCount == 0)
        }
    }

    @Test(arguments: ClickSnapshotState.allCases)
    @MainActor
    func `click wire refuses a malformed accept dispatched before target authorization`(
        state: ClickSnapshotState) async throws
    {
        let fixture = try await MCPSnapshotMutationTestFixture.make()
        let session = try await MCPWireSession.connect(context: fixture.context)
        do {
            if state != .absentFromSession {
                let owner = await session.server.snapshotOwnerForTesting()
                await fixture.publishUISnapshot(into: MCPToolUISnapshotStore(owner: owner))
            }
            let snapshotID = state == .unknown ? SnapshotReference.generate().rawValue : fixture.snapshotID
            let reads = fixture.targetInventoryReads

            let result = try await Self.callClick(
                session,
                snapshotID: snapshotID,
                extra: ["accept_dispatched": "true"])

            #expect(result.isError == true)
            let metadata = try Self.wireMetadata(result)
            #expect(metadata["state"] == "refused")
            #expect(metadata["refusal_reason"] == "invalid_request")
            #expect(metadata["mutation_dispatched"] == false)
            #expect(fixture.targetInventoryReads == reads)
            #expect(fixture.coordinator.prepareCount == 0)
            #expect(fixture.coordinator.cancelCount == 0)
            #expect(fixture.coordinator.completeCount == 0)
            #expect(fixture.snapshots.beginCalls.isEmpty)
            #expect(fixture.automation.mutationCalls == 0)
            #expect(fixture.automation.uiAutomationOutcomeScript.totalCallCount == 0)

            if state == .current {
                let wellFormed = try await Self.callClick(
                    session,
                    snapshotID: snapshotID,
                    extra: ["accept_dispatched": true])
                #expect(wellFormed.isError != true)
                #expect(fixture.targetInventoryReads > reads)
                #expect(fixture.coordinator.prepareCount == 1)
                #expect(fixture.automation.mutationCalls == 1)
            }
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }

    enum ClickSnapshotState: String, CaseIterable, Sendable {
        case current, absentFromSession, unknown
    }

    @Test
    @MainActor
    func `click wire opt in grants no foreground or stale snapshot authority`() async throws {
        try await Self.withUnverifiedClickWire { fixture, session in
            let foreground = try await Self.callClick(
                session,
                snapshotID: fixture.snapshotID,
                extra: ["accept_dispatched": true, "foreground": true])
            #expect(foreground.isError == true)
            #expect(Self.wireText(foreground).contains("Execution policy refused"))

            let unknownSnapshot = try await Self.callClick(
                session,
                snapshotID: SnapshotReference.generate().rawValue,
                extra: ["accept_dispatched": true])
            #expect(unknownSnapshot.isError == true)
            #expect(try Self.wireMetadata(unknownSnapshot)["mutation_dispatched"] == false)

            #expect(fixture.automation.mutationCalls == 0)
            #expect(fixture.automation.uiAutomationOutcomeScript.totalCallCount == 0)
            #expect(fixture.snapshots.beginCalls.isEmpty)
        }
    }

    @Test
    @MainActor
    func `click wire opt in cannot launder foreground delivery under background policy`() async throws {
        try await Self.withUnverifiedClickWire { fixture, session in
            fixture.automation.uiAutomationOutcomeScript.setDefaultOutcome(.dispatchedUnverified(
                delivery: .init(mechanism: .globalEvents, mode: .foreground),
                evidence: .deliveryAccepted,
                unitCount: .one))

            let result = try await Self.callClick(
                session,
                snapshotID: fixture.snapshotID,
                extra: ["accept_dispatched": true])

            #expect(result.isError == true)
            #expect(Self.wireText(result).contains("violated background-only authority"))
            let metadata = try Self.wireMetadata(result)
            #expect(metadata["state"] == "dispatched_unverified")
            #expect(metadata["delivery_mode"] == "foreground")
            #expect(metadata["retry_safe"] == false)
            #expect(fixture.automation.mutationCalls == 1)
        }
    }

    @MainActor
    private static func withUnverifiedClickWire(
        _ body: (MCPSnapshotMutationTestFixture, MCPWireSession) async throws -> Void) async throws
    {
        let fixture = try await MCPSnapshotMutationTestFixture.make()
        fixture.automation.uiAutomationOutcomeScript.setDefaultOutcome(.dispatchedUnverified(
            delivery: .init(mechanism: .windowTargetedEvents, mode: .background),
            evidence: .deliveryAccepted,
            unitCount: .one))
        let session = try await MCPWireSession.connect(context: fixture.context)
        do {
            let owner = await session.server.snapshotOwnerForTesting()
            await fixture.publishUISnapshot(into: MCPToolUISnapshotStore(owner: owner))
            try await body(fixture, session)
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }

    private static func callClick(
        _ session: MCPWireSession,
        snapshotID: String,
        extra: [String: Value]) async throws -> CallTool.Result
    {
        let arguments: [String: Value] = ["on": "T1", "snapshot": .string(snapshotID), "wait_for": 0]
        return try await session.callRaw(params: .object([
            "name": "click",
            "arguments": .object(arguments.merging(extra) { _, new in new }),
        ]))
    }

    private static func wireMetadata(_ result: CallTool.Result) throws -> [String: Value] {
        let encoded = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(result))
        return try #require(encoded.objectValue?["_meta"]?.objectValue)
    }

    private static func wireText(_ result: CallTool.Result) -> String {
        result.content.compactMap { content in
            guard case let .text(text, _, _) = content else { return nil }
            return text
        }.joined(separator: "\n")
    }
}

@MainActor
private struct WireDecoderPermissionsStatusProvider: PermissionsStatusProviding {
    func permissionsStatus() async throws -> PermissionsStatus {
        PermissionsStatus(screenRecording: true, accessibility: true, postEvent: true)
    }
}

private struct MCPWireSession {
    let client: Client
    let server: PeekabooMCPServer

    static func connect(context: MCPToolContext) async throws -> Self {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        // InMemoryTransport drops messages sent before the receiving peer connects.
        try await serverTransport.connect()
        let server = try await PeekabooMCPServer(toolContext: context)
        let client = Client(name: "PeekabooClickWireTests", version: "1.0")
        try await server.startForTesting(transport: serverTransport)
        do {
            _ = try await client.connect(transport: clientTransport)
        } catch {
            await client.disconnect()
            await server.stopForTesting()
            throw error
        }
        return Self(client: client, server: server)
    }

    func stop() async {
        await self.client.disconnect()
        await self.server.stopForTesting()
    }

    func callRaw(params: Value) async throws -> CallTool.Result {
        let request = RawCallTool.request(params)
        let context: RequestContext<CallTool.Result> = try await self.client.send(request)
        return try await context.value
    }
}

private enum RawCallTool: MCP.Method {
    typealias Parameters = Value
    typealias Result = CallTool.Result

    static let name = CallTool.name
}

@MainActor
private func makeServer() async throws -> PeekabooMCPServer {
    let services = PeekabooServices()
    return try await PeekabooMCPServer(toolContext: MCPToolContext(services: services))
}
