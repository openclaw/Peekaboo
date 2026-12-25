import Darwin
import Foundation
import MCP
import PeekabooAgentRuntimeTestSupport
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import PeekabooFoundationTestSupport
import Tachikoma
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

@MainActor
private func makeTestTool<T>(_ factory: (MCPToolContext) -> T) -> T {
    let services = PeekabooServices()
    return factory(MCPToolContext(services: services))
}

private func makeTestTool<T>(_ builder: () -> T) -> T {
    builder()
}

@MainActor
private func makeTestTool<T>(
    executionPolicy: MCPToolExecutionPolicy,
    _ factory: (MCPToolContext) -> T) -> T
{
    let services = PeekabooServices()
    return factory(MCPToolContext(services: services, executionPolicy: executionPolicy))
}

@MainActor
struct MCPSpecificToolTests {
    @Test
    func `Clipboard schemas expose only policy-usable actions and warn about user state`() {
        let tool = makeTestTool(ClipboardTool.init)
        guard case let .object(schema) = tool.inputSchema,
              case let .object(properties)? = schema["properties"],
              case let .object(action)? = properties["action"],
              case let .array(actions)? = action["enum"],
              case let .object(outputPath)? = properties["outputPath"],
              case let .string(outputPathDescription)? = outputPath["description"]
        else {
            Issue.record("Expected clipboard schema properties and action enum")
            return
        }

        #expect(properties["file_path"] == nil)
        #expect(properties["data_base64"] == nil)
        #expect(properties["filePath"] == nil)
        #expect(properties["imagePath"] == nil)
        #expect(properties["dataBase64"] == nil)
        #expect(!actions.contains(.string("load")))
        #expect(actions == ["status", "get", "save"].map(Value.string))
        #expect(outputPathDescription.contains("'-' stdout sentinel is not supported"))
        #expect(outputPathDescription.contains("JSON-RPC"))
        #expect(tool.description.contains("persistently"))
        #expect(tool.description.contains("shared clipboard state"))

        let foregroundTool = makeTestTool(executionPolicy: .foregroundAllowed, ClipboardTool.init)
        guard case let .object(foregroundSchema) = foregroundTool.inputSchema,
              case let .object(foregroundProperties)? = foregroundSchema["properties"],
              case let .object(foregroundAction)? = foregroundProperties["action"],
              case let .array(foregroundActions)? = foregroundAction["enum"]
        else {
            Issue.record("Expected foreground-capable clipboard schema")
            return
        }
        #expect(foregroundActions == ["status", "get", "set", "clear", "save", "restore"].map(Value.string))
        #expect(foregroundProperties["file_path"] != nil)
        #expect(foregroundProperties["data_base64"] != nil)
        #expect(foregroundProperties["filePath"] == nil)
        #expect(foregroundProperties["dataBase64"] == nil)
        #expect(foregroundTool.description.contains("persistently change the user's shared clipboard state"))
    }

    @Test
    func `Clipboard rejects stdout output path before reading`() async throws {
        let tool = makeTestTool(ClipboardTool.init)
        let response = try await tool.execute(arguments: ToolArguments(raw: [
            "action": "get",
            "outputPath": "-",
        ]))

        #expect(response.isError)
        guard case let .text(text, _, _) = response.content.first else {
            Issue.record("Expected actionable clipboard stdout refusal")
            return
        }
        #expect(text.contains("stdout carries JSON-RPC"))
        #expect(text.contains("Omit outputPath"))
        #expect(text.contains("filesystem path"))

        guard case let .object(meta)? = response.meta else {
            Issue.record("Expected structured clipboard stdout refusal metadata")
            return
        }
        #expect(meta["effect"] == .string("refused"))
        #expect(meta["error_code"] == .string("MCP_CLIPBOARD_STDOUT_UNAVAILABLE"))
        #expect(meta["mutation_dispatched"] == .bool(false))
        #expect(meta["retry_safe"] == .bool(true))
    }

    // MARK: - See Tool Tests

    @Test
    func `See tool schema includes annotation options`() {
        let tool = makeTestTool(SeeTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["annotate"] != nil)
        #expect(props["snapshot"] != nil)
        #expect(props["app_target"] != nil)
        #expect(props["window_id"] != nil)
        #expect(props["path"] != nil)
        #expect(props["web_focus"] != nil)
        #expect(props["roi"] != nil)

        if let annotateSchema = props["annotate"],
           case let .object(annotateDict) = annotateSchema,
           let defaultValue = annotateDict["default"],
           case let .bool(annotateDefault) = defaultValue
        {
            #expect(annotateDefault == false)
        }
        #expect(Self.booleanDefault(for: "web_focus", in: props) == false)

        let imageTool = makeTestTool(ImageTool.init)
        guard case let .object(imageSchema) = imageTool.inputSchema,
              case let .object(imageProperties)? = imageSchema["properties"]
        else {
            Issue.record("Expected image tool object schema")
            return
        }
        #expect(imageProperties["roi"] == nil)
    }

    @Test
    func `See ROI requires exact window and fresh snapshot`() throws {
        #expect(throws: (any Error).self) {
            _ = try SeeRequest(arguments: ToolArguments(raw: ["roi": "0,0,100,100"]))
        }
        #expect(throws: (any Error).self) {
            _ = try SeeRequest(arguments: ToolArguments(raw: [
                "roi": "0,0,100,100",
                "window_id": 42,
                "snapshot": "existing",
            ]))
        }
        let request = try SeeRequest(arguments: ToolArguments(raw: [
            "roi": "10,20,100,50",
            "window_id": 42,
        ]))
        #expect(request.roi?.bounds == CGRect(x: 10, y: 20, width: 100, height: 50))
        #expect(try ObservationTargetArgument.parse(nil, windowIDValue: .int(42)) == .windowID(42))
        #expect(try ObservationTargetArgument.parse("", windowIDValue: .int(42)) == .windowID(42))
    }

    @Test
    func `Inspect UI tool schema has correct properties`() {
        let tool = makeTestTool(InspectUITool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["app_target"] != nil)
        #expect(props["window_id"] != nil)
        #expect(props["snapshot"] != nil)
        #expect(props["web_focus"] != nil)
        #expect(props["annotate"] == nil)
        #expect(props["path"] == nil)
        #expect(Self.booleanDefault(for: "web_focus", in: props) == false)
    }

    @Test
    func `Image and capture schemas default focus to background`() {
        let tools: [any MCPTool] = [makeTestTool(ImageTool.init), makeTestTool(CaptureTool.init)]
        for tool in tools {
            guard case let .object(schema) = tool.inputSchema,
                  case let .object(properties)? = schema["properties"],
                  case let .object(focus)? = properties["capture_focus"],
                  case let .string(defaultValue)? = focus["default"]
            else {
                Issue.record("Expected capture_focus default for \(tool.name)")
                continue
            }
            #expect(defaultValue == "background")
        }
    }

    private static func booleanDefault(for key: String, in properties: [String: Value]) -> Bool? {
        guard case let .object(schema)? = properties[key],
              case let .bool(value)? = schema["default"]
        else { return nil }
        return value
    }

    // MARK: - Dialog Tool Tests

    @Test
    func `Dialog tool requires foreground for global input paths`() async throws {
        let tool = makeTestTool(DialogTool.init)
        let requests: [([String: Any], String)] = [
            (["action": "input", "text": "hello"], "Targetless dialog input"),
            (["action": "file", "path": "/tmp"], "Dialog file"),
            (["action": "dismiss", "force": true], "Forced dialog dismiss"),
        ]

        for (request, expectedPrefix) in requests {
            let response = try await tool.execute(arguments: ToolArguments(raw: request))
            #expect(response.isError)
            guard case let .text(text, _, _) = response.content.first else {
                Issue.record("Expected foreground validation error")
                continue
            }
            #expect(text.contains(expectedPrefix))
            #expect(text.contains("requires foreground=true"))
        }
    }

    @Test
    func `Dialog list rejects foreground mode`() async throws {
        let tool = makeTestTool(DialogTool.init)
        let response = try await tool.execute(arguments: ToolArguments(raw: [
            "action": "list",
            "foreground": true,
        ]))

        #expect(response.isError)
        guard case let .text(text, _, _) = response.content.first else {
            Issue.record("Expected background-only validation error")
            return
        }
        #expect(text.contains("always read-only/background"))
    }

    // MARK: - Drag Tool Tests

    @Test
    func `Drag tool schema includes coordinate support`() {
        let tool = makeTestTool(DragTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["from"] != nil)
        #expect(props["to"] != nil)
        #expect(props["duration"] != nil)
        #expect(props["modifiers"] != nil)
        #expect(props["foreground"] != nil)
        #expect(props["auto_focus"] == nil)
        #expect(props["bring_to_current_space"] == nil)
        #expect(props["space_switch"] == nil)

        if let required = schema["required"],
           case let .array(requiredArray) = required
        {
            #expect(requiredArray.contains(.string("foreground")))
        }
    }

    // MARK: - Window Tool Tests

    @Test
    func `Window tool schema omits background-refused focus and foreground fallback`() {
        let tool = makeTestTool(WindowTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["action"] != nil)
        #expect(props["app"] != nil)
        #expect(props["title"] != nil)
        #expect(props["index"] != nil)
        #expect(props["width"] != nil)
        #expect(props["height"] != nil)
        #expect(props["foreground"] == nil)

        if let actionSchema = props["action"],
           case let .object(actionDict) = actionSchema,
           let enumValue = actionDict["enum"],
           case let .array(actions) = enumValue
        {
            #expect(actions.contains(.string("close")))
            #expect(actions.contains(.string("minimize")))
            #expect(actions.contains(.string("maximize")))
            #expect(!actions.contains(.string("focus")))
        }
        #expect(tool.description.contains("focus: Unavailable under background-only authority"))
        #expect(tool.description.contains("combined-observation eligibility"))

        let foregroundTool = makeTestTool(executionPolicy: .foregroundAllowed, WindowTool.init)
        guard case let .object(foregroundSchema) = foregroundTool.inputSchema,
              case let .object(foregroundProperties)? = foregroundSchema["properties"],
              case let .object(foregroundAction)? = foregroundProperties["action"],
              case let .array(foregroundActions)? = foregroundAction["enum"]
        else {
            Issue.record("Expected foreground-capable window schema")
            return
        }
        #expect(foregroundActions.contains(.string("focus")))
        #expect(foregroundProperties["foreground"] != nil)
        #expect(foregroundTool.description.contains("session's explicit foreground authority"))
        #expect(foregroundTool.description.contains("combined-observation eligibility"))
    }

    @Test
    func `App tool schema omits guaranteed-refused background lifecycle and focus actions`() {
        let tool = makeTestTool(AppTool.init)
        guard case let .object(schema) = tool.inputSchema,
              case let .object(properties)? = schema["properties"],
              case let .object(action)? = properties["action"],
              case let .array(actions)? = action["enum"]
        else {
            Issue.record("Expected background app schema")
            return
        }

        #expect(actions == ["launch", "quit", "hide", "list"].map(Value.string))
        #expect(properties["foreground"] == nil)
        #expect(properties["openTargets"] == nil)
        #expect(properties["to"] == nil)
        #expect(properties["cycle"] == nil)
        #expect(tool.description.contains("Focus, switch, open, relaunch, unhide"))
        #expect(tool.description.contains("foreground-capable Agent session"))

        let foregroundTool = makeTestTool(executionPolicy: .foregroundAllowed, AppTool.init)
        guard case let .object(foregroundSchema) = foregroundTool.inputSchema,
              case let .object(foregroundProperties)? = foregroundSchema["properties"],
              case let .object(foregroundAction)? = foregroundProperties["action"],
              case let .array(foregroundActions)? = foregroundAction["enum"]
        else {
            Issue.record("Expected foreground-capable app schema")
            return
        }
        #expect(foregroundActions.contains(.string("focus")))
        #expect(foregroundActions.contains(.string("switch")))
        #expect(foregroundActions.contains(.string("open")))
        #expect(foregroundProperties["foreground"] != nil)
        #expect(foregroundProperties["openTargets"] != nil)
        #expect(foregroundProperties["to"] != nil)
        #expect(foregroundProperties["cycle"] != nil)
    }

    // MARK: - Move Tool Tests

    @Test
    func `Move tool supports both coordinates and elements`() {
        let tool = makeTestTool(MoveTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["to"] != nil)
        #expect(props["coordinates"] != nil)
        #expect(props["foreground"] != nil)

        if let required = schema["required"], case let .array(requiredArray) = required {
            #expect(requiredArray.contains(.string("foreground")))
        }

        if let toSchema = props["to"],
           case let .object(toDict) = toSchema,
           let description = toDict["description"],
           case let .string(desc) = description
        {
            #expect(desc.contains("Coordinates") || desc.contains("x,y") || desc.contains("center"))
        }
    }

    @Test
    func `Scroll tool exposes background-safe and foreground modes`() {
        let tool = makeTestTool(ScrollTool.init)

        guard case let .object(schema) = tool.inputSchema,
              case let .object(properties)? = schema["properties"]
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(properties["on"] != nil)
        #expect(properties["foreground"] != nil)
        #expect(properties["smooth"] != nil)
        #expect(properties["delay"] != nil)
    }

    @Test
    func `Physical pointer tools require explicit foreground consent`() async throws {
        let move = try await makeTestTool(MoveTool.init).execute(arguments: ToolArguments(raw: ["center": true]))
        let drag = try await makeTestTool(DragTool.init).execute(arguments: ToolArguments(raw: [
            "from_coords": "10,10",
            "to_coords": "20,20",
        ]))
        let scroll = try await makeTestTool(ScrollTool.init).execute(arguments: ToolArguments(raw: [
            "direction": "down",
        ]))

        #expect(drag.isError)
        guard case let .text(text: dragMessage, annotations: _, _meta: _) = drag.content.first else {
            Issue.record("Expected background drag snapshot refusal")
            return
        }
        #expect(dragMessage.contains("explicit fresh snapshot"))
        for response in [move, scroll] {
            #expect(response.isError)
            guard case let .text(text: message, annotations: _, _meta: _) = response.content.first else {
                Issue.record("Expected text validation error")
                continue
            }
            #expect(message.lowercased().contains("foreground"))
        }
    }

    // MARK: - Analyze Tool Tests

    @Test
    func `Analyze tool requires an image path and question`() throws {
        let tool = makeTestTool(AnalyzeTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        let pathHelp = try #require(props["image_path"]?.objectValue?["description"]?.stringValue)
        for suffix in [".png", ".jpg", ".jpeg", ".webp"] {
            #expect(pathHelp.contains(suffix))
        }
        #expect(props["question"] != nil)
        #expect(props["provider_config"] != nil)

        let required = try #require(schema["required"]?.arrayValue)
        #expect(Set(required) == [.string("image_path"), .string("question")])
    }

    @Test
    func `Analyze provider config preserves OpenAI custom model`() throws {
        let arguments = ToolArguments(raw: [
            "provider_config": [
                "type": "openai",
                "model": "doubao-seed-1-8-251228",
            ],
        ])

        let model = try AnalyzeTool.modelOverride(from: arguments)

        #expect(model == LanguageModel.openai(.custom("doubao-seed-1-8-251228")))
    }

    @Test
    func `Analyze provider config parses provider models without hardcoded defaults`() throws {
        #expect(try AnalyzeTool.languageModel(providerType: "openai", modelName: "gpt-5.5") == .openai(.gpt55))
        #expect(try AnalyzeTool
            .languageModel(providerType: "anthropic", modelName: "claude-sonnet-4.5") == .anthropic(.sonnet45))
        #expect(try AnalyzeTool
            .languageModel(providerType: "ollama", modelName: "llava:13b") == .ollama(.custom("llava:13b")))
    }

    @Test
    func `Analyze provider config preserves server-redirected Grok models`() throws {
        for (provider, model) in [
            ("grok", "grok-4-fast"),
            ("xai", "grok-code-fast-1"),
        ] {
            #expect(try AnalyzeTool.languageModel(providerType: provider, modelName: model) == .grok(.custom(model)))
        }
    }

    @Test
    func `Analyze provider config rejects unsupported Grok multi-agent models`() throws {
        for model in ["grok-4.20-multi-agent-0309", "grok420multiagent"] {
            let error = #expect(throws: PeekabooError.self) {
                try AnalyzeTool.languageModel(providerType: "xai", modelName: model)
            }

            if case let .invalidInput(message) = error {
                #expect(message.contains("Unsupported Grok model"))
            } else {
                Issue.record("Expected invalidInput error")
            }
        }
    }

    @Test
    func `Analyze provider config can defer to configured default`() throws {
        let arguments = ToolArguments(raw: [:])

        let model = try AnalyzeTool.modelOverride(from: arguments)

        #expect(model == nil)
    }

    @Test
    func `Agent model override preserves configured default and explicit provider resolution`() throws {
        #expect(try MCPAgentTool.modelOverride(from: nil) { _ in
            Issue.record("Resolver should not run without an explicit model")
            return nil
        } == nil)

        let redirected = LanguageModel.grok(.custom("grok-code-fast-1"))
        var resolvedModelString: String?
        let model = try MCPAgentTool.modelOverride(from: "xai/grok-code-fast-1") { modelString in
            resolvedModelString = modelString
            return redirected
        }
        #expect(resolvedModelString == "xai/grok-code-fast-1")
        #expect(model == redirected)
    }

    @Test
    func `Agent max steps are bounded`() throws {
        #expect(try MCPAgentTool.validatedMaxSteps(nil) == 20)
        #expect(try MCPAgentTool.validatedMaxSteps(1) == 1)
        #expect(try MCPAgentTool.validatedMaxSteps(100) == 100)
        #expect(throws: (any Error).self) {
            try MCPAgentTool.validatedMaxSteps(0)
        }
        #expect(throws: (any Error).self) {
            try MCPAgentTool.validatedMaxSteps(101)
        }
    }

    @Test(AuthorityTestIsolation())
    func `Agent no cache rejects session lookup options`() throws {
        let tool = MCPAgentTool(context: MCPToolContext(services: AuthorityTestSupport.services()))
        let conflictingOptions: [ToolArguments] = [
            .init(raw: ["task": "continue", "noCache": true, "resume": true]),
            .init(raw: ["task": "continue", "noCache": true, "resumeSession": "saved"]),
            .init(raw: ["noCache": true, "listSessions": true]),
        ]
        for arguments in conflictingOptions {
            #expect(throws: (any Error).self) {
                try tool.validateArgumentSemantics(arguments)
            }
        }
        try tool.validateArgumentSemantics(.init(raw: ["task": "run", "noCache": true]))
    }

    @Test(AuthorityTestIsolation())
    func `Agent dry run and resume selectors are mutually exclusive`() async throws {
        let context = MCPToolContext(services: AuthorityTestSupport.services())
        let tool = MCPAgentTool(context: context)
        let valid: [ToolArguments] = [
            .init(raw: ["task": "preview", "dry_run": true, "resume": false]),
            .init(raw: ["task": "preview", "dry_run": true, "noCache": true]),
            .init(raw: ["task": "continue", "resume": true]),
            .init(raw: ["task": "continue", "resume": false, "resumeSession": "saved"]),
            .init(raw: ["listSessions": true]),
        ]
        for arguments in valid {
            try tool.validateArgumentSemantics(arguments)
        }

        let conflicts: [(ToolArguments, String)] = [
            (.init(raw: ["task": "preview", "dry_run": true, "resume": true]), "dry_run"),
            (.init(raw: ["task": "preview", "dry_run": true, "resumeSession": "saved"]), "dry_run"),
            (.init(raw: ["task": "continue", "resume": true, "resumeSession": "saved"]), "resumeSession"),
        ]
        for (arguments, option) in conflicts {
            #expect(throws: (any Error).self) {
                try tool.validateArgumentSemantics(arguments)
            }
            let response = try await tool.execute(arguments: arguments)
            #expect(response.isError)
            guard case let .text(message, _, _) = response.content.first else {
                Issue.record("Expected a session option error")
                continue
            }
            #expect(message.contains(option))
        }
    }

    @Test(AuthorityTestIsolation(), arguments: [false, true], [false, true])
    func `Agent resume filters custom provider history and refuses dry runs`(
        explicitID: Bool,
        dryRun: Bool) async throws
    {
        let provider = EventRenderingProvider(streaming: false, usesTool: false)
        let configuration = try #require(TachikomaConfiguration.default)
        configuration.setProviderFactoryOverride { _, _ in provider }
        let directory = try AgentTestStorage.sessionDirectory()
        let manager = try AgentSessionManager(sessionDirectory: directory)
        let session = AgentSession(
            id: "saved",
            modelName: "synthetic-model",
            toolExecutionPolicy: .backgroundOnly,
            messages: [
                .system("system"), .user("original task"),
                .init(role: .assistant, content: [.text("thinking")], channel: .thinking),
                .init(
                    role: .assistant, content: [.text("")],
                    metadata: .init(customData: ["tachikoma.internal.boundary": "reasoning_only"])),
                .init(role: .assistant, content: [
                    .reasoning(.init(id: "private-opaque", encryptedContent: "fixture")),
                    .text("visible reply"),
                ]),
            ],
            metadata: SessionMetadata(),
            createdAt: Date(),
            updatedAt: Date())
        try manager.saveSession(session)
        let file = directory.appendingPathComponent("saved.json")
        let original = try Data(contentsOf: file)

        let base = AuthorityTestSupport.services()
        let applications = ScriptedApplicationInventoryService()
        let services = PeekabooServices(
            screenCapture: base.screenCapture,
            applications: applications,
            automation: InspectUITestAutomationService(accessibilityGranted: false),
            windows: ScriptedWindowInventoryService(),
            menu: base.menu,
            dock: base.dock,
            dialogs: base.dialogs,
            snapshots: base.snapshots,
            files: base.files,
            clipboard: ScriptedClipboardService(),
            browser: base.browser)
        try services.configuration.addCustomProvider(
            .init(
                name: "Fixture", type: .openai,
                options: .init(baseURL: "https://example.test/v1", apiKey: "fixture"),
                models: ["claude-opus-4-7": .init(name: "Fixture", supportsTools: true)]),
            id: "proxy")
        services.agent = try AuthorityTestSupport.agent(services: services, sessionManager: manager)
        let context = MCPToolContext(services: services)
        var fields: [String: Value] = [
            "task": "continue", "dry_run": .bool(dryRun), "model": "proxy/claude-opus-4-7",
        ]
        if explicitID {
            fields["resumeSession"] = .string(session.id)
        } else {
            fields["resume"] = .bool(true)
        }
        let response = try await context.execute(
            tool: MCPAgentTool(context: context),
            arguments: .init(value: .object(fields)))

        if !dryRun {
            #expect(!response.isError)
            let call = try #require(provider.requests.value.first)
            #expect(call.method == "generate")
            let assistant = call.request.messages.filter { $0.role == .assistant }
            #expect(assistant.map(\.content) == [[.text("visible reply")]])
            return
        }

        #expect(response.isError)
        guard case let .text(message, _, _) = response.content.first else {
            Issue.record("Expected a dry_run validation error")
            return
        }
        #expect(message.contains("dry_run"))
        #expect(provider.requests.value.isEmpty)
        #expect(applications.listApplicationsCallCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["saved.json"])
        #expect(try Data(contentsOf: file) == original)
    }

    @Test
    func `MCP Agent advertises background-only authority without shell`() throws {
        let tool = makeTestTool(MCPAgentTool.init)
        let properties = try #require(tool.inputSchema.objectValue?["properties"]?.objectValue)
        let modelHelp = try #require(properties["model"]?.objectValue?["description"]?.stringValue)
        #expect(modelHelp.contains("configured default"))
        #expect(!modelHelp.contains("list_models"))
        let description = tool.description
        #expect(description.contains("always background-only"))
        #expect(description.contains("raw `press` only with a fresh exact non-dialog snapshot receipt"))
        #expect(description.contains("typing requires an explicit fresh exact non-dialog snapshot receipt"))
        #expect(description.contains("input resolves the exact target and uses AXValue"))
        #expect(description.contains("Space listing and unfollowed"))
        #expect(description.contains("Shell-tool access"))
        #expect(description.contains("not a process sandbox"))
        #expect(description.contains("Direct text paste is available only"))
        #expect(description.contains("current-clipboard, and binary paste remain"))
        #expect(!description.contains("shell commands"))
        #expect(!description.contains("Process-targeted keyboard chords"))
        #expect(!description.contains("Open Safari and navigate"))
        #expect(!description.contains("launch, quit, focus"))
    }

    @Test
    func `MCP Agent session listings expose immutable policy`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-agent-policy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let services = PeekabooServices()
        let manager = try AgentSessionManager(sessionDirectory: directory)
        let agent = try PeekabooAgentService(services: services, sessionManager: manager)
        services.agent = agent
        let now = Date()
        try manager.saveSession(AgentSession(
            id: "foreground-session",
            modelName: "test-model",
            toolExecutionPolicy: .foregroundAllowed,
            messages: [.system("system"), .user("task")],
            metadata: SessionMetadata(),
            createdAt: now,
            updatedAt: now))

        let tool = MCPAgentTool(context: MCPToolContext(services: services))
        let response = try await tool.execute(arguments: ToolArguments(raw: ["listSessions": true]))

        #expect(!response.isError)
        guard case let .text(text, _, _) = response.content.first,
              case let .object(meta)? = response.meta,
              case let .array(sessions)? = meta["sessions"],
              case let .object(session)? = sessions.first
        else {
            Issue.record("Expected structured Agent session listing")
            return
        }
        #expect(text.contains("Tool Policy: foreground_allowed"))
        #expect(text.contains("Task: task"))
        #expect(text.contains("Status: active"))
        #expect(session["task"] == .string("task"))
        #expect(session["status"] == .string("active"))
        #expect(session["toolExecutionPolicy"] == .string("foreground_allowed"))
    }

    @Test
    func `MCP agent metadata exposes the bounded redacted execution trace`() throws {
        let call = AgentToolCall(
            id: "call-1",
            name: "type",
            arguments: ["text": AnyAgentToolValue(string: "private typed content")])
        let result = AgentExecutionResult(
            content: "done",
            messages: [
                ModelMessage(role: .assistant, content: [.toolCall(call)]),
                ModelMessage(role: .tool, content: [.toolResult(AgentToolResult.success(
                    toolCallId: call.id,
                    result: AnyAgentToolValue(string: "typed")))]),
            ],
            metadata: AgentMetadata(
                executionTime: 0,
                toolCallCount: 1,
                modelName: "test",
                startTime: Date(),
                endTime: Date()))

        let metadata = try #require(MCPAgentTool.executionTraceMetadata(for: result).objectValue)
        let trace = try #require(metadata["executionTrace"]?.objectValue)
        let entries = try #require(trace["entries"]?.arrayValue)
        let firstEntry = try #require(entries.first?.objectValue)
        let arguments = try #require(firstEntry["arguments"]?.objectValue)

        #expect(trace["totalCallCount"]?.intValue == 1)
        #expect(arguments["text"]?.objectValue?["redacted"]?.boolValue == true)
        #expect(String(describing: metadata).contains("private typed content") == false)
    }

    // MARK: - Shell Tool Tests

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool does not deadlock on large output`() async throws {
        let tool = makeTestTool(ShellTool.init)

        // Generate output larger than the macOS pipe buffer (~64 KB)
        // to trigger a deadlock if waitUntilExit() precedes pipe reads.
        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "head -c 131072 /dev/zero | base64",
        ]))

        #expect(result.isError == false)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.count > 100_000)
        } else {
            Issue.record("Expected text content from shell output")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool does not deadlock when both pipes exceed their buffers`() async throws {
        let tool = makeTestTool(ShellTool.init)

        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "head -c 131072 /dev/zero >&2; head -c 131072 /dev/zero",
        ]))

        #expect(result.isError == false)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.count == 131_072)
        } else {
            Issue.record("Expected text content from shell output")
        }
    }

    @Test
    func `Shell tool resolveTimeout omits deadline when timeout is absent`() {
        #expect(ShellTool.resolveTimeout(nil) == nil)
        #expect(ShellTool.resolveTimeout(0) == nil)
        #expect(ShellTool.resolveTimeout(-1) == nil)
        #expect(ShellTool.resolveTimeout(.nan) == nil)
        #expect(ShellTool.resolveTimeout(1) == 1)
        #expect(ShellTool.resolveTimeout(9000) == ShellTool.maxTimeoutSeconds)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool times out hung commands instead of blocking forever`() async throws {
        let tool = makeTestTool(ShellTool.init)
        let started = Date()

        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "sleep 30",
            "timeout": 1,
        ]))

        let elapsed = Date().timeIntervalSince(started)
        #expect(result.isError == true)
        #expect(elapsed < 4.0)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.lowercased().contains("timed out"))
        } else {
            Issue.record("Expected timeout error text from shell tool")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool still succeeds for fast commands with an explicit timeout`() async throws {
        let tool = makeTestTool(ShellTool.init)

        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "echo shell-timeout-ok",
            "timeout": 5,
        ]))

        #expect(result.isError == false)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.contains("shell-timeout-ok"))
        } else {
            Issue.record("Expected text content from shell output")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool omitted timeout allows commands longer than former default`() async throws {
        let tool = makeTestTool(ShellTool.init)
        let started = Date()

        // Legacy contract: no timeout argument means unlimited. A 2s command must succeed
        // and must not be cut off by a silent 30s (or any) default deadline.
        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "sleep 2; echo omitted-timeout-ok",
        ]))

        let elapsed = Date().timeIntervalSince(started)
        #expect(result.isError == false)
        #expect(elapsed >= 1.5)
        #expect(elapsed < 10.0)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.contains("omitted-timeout-ok"))
        } else {
            Issue.record("Expected text content from shell output")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool timeout bounds drain when a descendant holds stdout`() async throws {
        let tool = makeTestTool(ShellTool.init)
        let started = Date()

        // Both the shell and its child ignore SIGTERM, exercising the process group's
        // SIGKILL pass while the child keeps stdout open.
        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command": "trap '' TERM; sleep 120 & while true; do sleep 1; done",
            "timeout": 1,
        ]))

        let elapsed = Date().timeIntervalSince(started)
        #expect(result.isError == true)
        // Timeout (1s) + TERM grace (0.5s) + drain bound (0.5s) should finish well under 5s.
        #expect(elapsed < 5.0)
        if case let .text(text, _, _) = result.content.first {
            #expect(text.lowercased().contains("timed out"))
        } else {
            Issue.record("Expected timeout error text from shell tool")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool timeout terminates recorded descendant pid`() async throws {
        let tool = makeTestTool(ShellTool.init)
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("shell-tool-child-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let result = try await tool.execute(arguments: ToolArguments(raw: [
            "command":
                "trap '' TERM; sleep 120 & echo $! > '\(pidFile.path)'; while true; do sleep 1; done",
            "timeout": 1,
        ]))

        #expect(result.isError == true)

        // Allow reaping after SIGKILL.
        try await Task.sleep(for: .milliseconds(300))

        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let childPid = pid_t(pidText), childPid > 0 else {
            Issue.record("Expected child pid file contents, got \(pidText)")
            return
        }

        let stillAlive = kill(childPid, 0) == 0
        #expect(stillAlive == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool post-timeout drain stops promptly when the caller is cancelled`() async {
        let stopped = LockedFlag()
        let task = Task {
            await ShellTool.waitForPostTimeoutDrain(
                isFinished: { false },
                stop: { stopped.set() },
                drainSeconds: 5)
        }
        try? await Task.sleep(for: .milliseconds(20))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        await task.value
        #expect(cancelledAt.duration(to: .now) < .seconds(1))
        #expect(stopped.value)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Shell tool background reaper exits when cancelled`() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer {
            child.terminate()
            child.waitUntilExit()
        }

        let task = Task {
            await ShellTool.reapDetachedProcess(
                processIdentifier: child.processIdentifier,
                maxDuration: 30)
        }
        try await Task.sleep(for: .milliseconds(20))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        await task.value
        #expect(cancelledAt.duration(to: .now) < .seconds(1))
    }
}

@MainActor
struct MCPKeyboardCapabilitySchemaTests {
    @Test
    func `Action tool explains foreground exposing accessibility actions`() {
        let description = makeTestTool(ActionTool.init).description
        #expect(description.contains("including AXPress and"))
        #expect(description.contains("AXShowMenu"))
        #expect(description.contains("background semantic tool"))
        #expect(description.contains("foreground-capable session"))
    }

    @Test
    func `Press tool schema requires snapshot only for background policy`() {
        let tool = makeTestTool(PressTool.init)

        guard case let .object(schema) = tool.inputSchema,
              let properties = schema["properties"],
              case let .object(props) = properties,
              case let .array(required)? = schema["required"]
        else {
            Issue.record("Expected object schema with properties")
            return
        }

        #expect(props["keys"] != nil)
        #expect(props["key"] != nil)
        #expect(props["modifiers"] != nil)
        #expect(props["hold"] != nil)
        #expect(props["snapshot"] != nil)
        #expect(props["foreground"] == nil)
        #expect(props["app"] == nil)
        #expect(props["window_id"] == nil)
        #expect(required == [.string("snapshot")])
        #expect(tool.description.contains("Raw chords cannot prove semantic intent or effect"))
        #expect(tool.description.contains("explicit fresh exact non-dialog snapshot receipt"))

        let foregroundTool = makeTestTool(executionPolicy: .foregroundAllowed, PressTool.init)
        guard case let .object(foregroundSchema) = foregroundTool.inputSchema,
              case let .object(foregroundProps)? = foregroundSchema["properties"]
        else {
            Issue.record("Expected foreground-capable press schema")
            return
        }
        #expect(foregroundProps["foreground"] != nil)
        #expect(foregroundProps["app"] != nil)
        #expect(foregroundProps["window_id"] != nil)
        if case let .array(foregroundRequired)? = foregroundSchema["required"] {
            #expect(foregroundRequired.isEmpty)
        }
    }

    @Test
    func `Type tool schema requires an explicit background snapshot without competing selectors`() {
        let tool = makeTestTool(TypeTool.init)
        guard case let .object(schema) = tool.inputSchema,
              case let .object(props)? = schema["properties"],
              case let .array(required)? = schema["required"]
        else {
            Issue.record("Expected background type schema")
            return
        }
        #expect(props["snapshot"] != nil)
        #expect(props["on"] != nil)
        #expect(props["foreground"] == nil)
        #expect(props["app"] == nil)
        #expect(props["pid"] == nil)
        #expect(props["window_id"] == nil)
        #expect(required == [.string("snapshot")])
        #expect(tool.description.contains("explicit fresh exact non-dialog snapshot receipt"))
        #expect(tool.description.contains("implicit-latest"))

        let foregroundTool = makeTestTool(executionPolicy: .foregroundAllowed, TypeTool.init)
        guard case let .object(foregroundSchema) = foregroundTool.inputSchema,
              case let .object(foregroundProps)? = foregroundSchema["properties"]
        else {
            Issue.record("Expected foreground-capable type schema")
            return
        }
        #expect(foregroundProps["foreground"] != nil)
        #expect(foregroundProps["app"] != nil)
        #expect(foregroundProps["window_id"] != nil)
        if case let .array(foregroundRequired)? = foregroundSchema["required"] {
            #expect(foregroundRequired.isEmpty)
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.stored
    }

    func set() {
        self.lock.lock()
        self.stored = true
        self.lock.unlock()
    }
}

@MainActor
struct MCPToolDescriptionTests {
    @Test
    func `Tool descriptions include version and capabilities`() {
        let tools: [any MCPTool] = [
            makeTestTool(ImageTool.init),
            makeTestTool(SeeTool.init),
            makeTestTool(InspectUITool.init),
            makeTestTool(ClickTool.init),
            makeTestTool(TypeTool.init),
            makeTestTool(SetValueTool.init),
            makeTestTool(ActionTool.init),
            makeTestTool(MCPAgentTool.init),
        ]

        for tool in tools {
            let description = tool.description

            #expect(!description.isEmpty)

            #expect(description.count > 50)

            #expect(
                description.contains("Peekaboo") ||
                    description.lowercased().contains("capture") ||
                    description.lowercased().contains("click") ||
                    description.lowercased().contains("type") ||
                    description.lowercased().contains("automat"))
        }
    }

    @Test
    func `Tool names follow conventions`() {
        let tools: [any MCPTool] = [
            makeTestTool(ImageTool.init),
            makeTestTool(AnalyzeTool.init),
            makeTestTool(PermissionsTool.init),
            makeTestTool(SleepTool.init),
            makeTestTool(SeeTool.init),
            makeTestTool(InspectUITool.init),
            makeTestTool(ClickTool.init),
            makeTestTool(TypeTool.init),
            makeTestTool(SetValueTool.init),
            makeTestTool(ActionTool.init),
            makeTestTool(ScrollTool.init),
            makeTestTool(PressTool.init),
            makeTestTool(DragTool.init),
            makeTestTool(MoveTool.init),
            makeTestTool(AppTool.init),
            makeTestTool(WindowTool.init),
            makeTestTool(MenuTool.init),
            makeTestTool(MCPAgentTool.init),
            makeTestTool(DockTool.init),
            makeTestTool(DialogTool.init),
            makeTestTool(SpaceTool.init),
        ]

        for tool in tools {
            #expect(tool.name == tool.name.lowercased())

            #expect(!tool.name.contains(" "))
            #expect(!tool.name.contains("-"))

            #expect(tool.name.count > 2)
            #expect(tool.name.count < 20)
        }
    }
}
