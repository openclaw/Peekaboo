import Commander
import Darwin
import Foundation
import Logging
import os
import PeekabooAgentRuntime
import PeekabooCore
import PeekabooFoundation
import Tachikoma
import TauTUI

private var isDebugLoggingEnabled: Bool {
    if let logLevel = ProcessInfo.processInfo.environment["PEEKABOO_LOG_LEVEL"]?.lowercased() {
        return logLevel == "debug" || logLevel == "trace"
    }
    if ProcessInfo.processInfo.arguments.contains("-v") ||
        ProcessInfo.processInfo.arguments.contains("--verbose") {
        return true
    }
    return false
}

private func aiDebugPrint(_ message: String, verbose: Bool, jsonOutput: Bool) {
    guard verbose || isDebugLoggingEnabled, !jsonOutput else { return }
    fputs("\(message)\n", stderr)
}

enum OutputMode {
    case minimal // CI/pipes - no colors, simple text
    case compact // Basic colors and icons (legacy default)
    case enhanced // Rich formatting with progress indicators
    case quiet // Only final result
    case verbose // Full JSON debug information
}

@available(macOS 14.0, *)
struct AgentCommand: RuntimeBackedCommand {
    private static let loggingBootstrapState = OSAllocatedUnfairLock(initialState: false)

    static let commandDescription = CommandDescription(
        commandName: "agent",
        abstract: "Execute complex automation tasks using the Peekaboo agent",
        discussion: """
        Launches the autonomous Peekaboo operator so it can interpret a natural-language goal,
        choose tools (see, click, type, etc.), and report progress back to you. Supports resuming
        previous sessions, dry-run task previews, audio input, and JSON/quiet output modes for CI.
        """,
        usageExamples: [
            CommandUsageExample(
                command: "peekaboo agent \"Prepare the TestFlight build for review\"",
                description: "Start a brand-new session with a natural-language brief."
            ),
            CommandUsageExample(
                command: "peekaboo agent resume",
                description: "Resume the most recent session without retyping the task."
            ),
            CommandUsageExample(
                command: "peekaboo agent resume SESSION_ID --max-steps 12",
                description: "Resume a known session while capping the step budget."
            ),
        ]
    )

    var task: String?
    var debugTerminal = false
    var quiet = false
    var dryRun = false
    var maxSteps: Int?
    var queueMode: String?
    var model: String?
    var resume = false
    var resumeSession: String?
    var listSessions = false

    var noCache = false
    var noDesktopContext = false
    var allowForeground = false
    var allowTemporaryClipboard = false

    var audio = false
    var audioFile: String?
    var simple = false
    var noColor = false

    var chat = false

    var outputMode: OutputMode {
        if self.quiet {
            return .quiet
        }
        if self.verbose || self.debugTerminal {
            return .verbose
        }
        if self.simple {
            return .minimal
        }
        if self.noColor {
            return .minimal
        }

        if let forcedMode = TerminalDetector.shouldForceOutputMode() {
            return forcedMode
        }

        let capabilities = TerminalDetector.detectCapabilities()
        return capabilities.recommendedOutputMode
    }

    @RuntimeStorage var runtime: CommandRuntime?
    var runtimeOptions: CommandRuntimeOptions = {
        var options = CommandRuntimeOptions()
        // Remote GUI bridge mode is optional and can fail to expose auth state.
        // Keep agent execution local by default unless an explicit runtime option overrides it.
        options.preferRemote = false
        options.requiresAgentService = true
        return options
    }()

    var verbose: Bool {
        self.runtime?.configuration.verbose ?? self.runtimeOptions.verbose
    }

    var toolExecutionAuthority: MCPToolExecutionAuthority {
        MCPToolExecutionAuthority(
            basePolicy: self.allowForeground ? .foregroundAllowed : .backgroundOnly,
            temporaryClipboardPasteGranted: self.allowTemporaryClipboard
        )
    }

    var enhancementOptions: AgentEnhancementOptions {
        Self.resolveEnhancements(noDesktopContext: self.noDesktopContext)
    }

    static func resolveEnhancements(noDesktopContext: Bool) -> AgentEnhancementOptions {
        var options = AgentEnhancementOptions.default
        if noDesktopContext {
            options.contextAware = false
        }
        return options
    }
}

@available(macOS 14.0, *)
extension AgentCommand {
    @MainActor
    mutating func run() async throws {
        let runtime = try await CommandRuntime.makeDefaultAsync(options: self.runtimeOptions)
        try await self.run(using: runtime)
    }

    @MainActor
    mutating func run(using runtime: CommandRuntime) async throws {
        self.runtime = runtime

        do {
            try await self.runInternal(runtime: runtime)
        } catch let error as DecodingError {
            aiDebugPrint(
                "DEBUG: Caught DecodingError in run(): \(error)",
                verbose: self.verbose,
                jsonOutput: self.jsonOutput
            )
            throw error
        } catch let error as NSError {
            aiDebugPrint(
                "DEBUG: Caught NSError in run(): \(error)",
                verbose: self.verbose,
                jsonOutput: self.jsonOutput
            )
            aiDebugPrint("DEBUG: Domain: \(error.domain)", verbose: self.verbose, jsonOutput: self.jsonOutput)
            aiDebugPrint("DEBUG: Code: \(error.code)", verbose: self.verbose, jsonOutput: self.jsonOutput)
            aiDebugPrint("DEBUG: UserInfo: \(error.userInfo)", verbose: self.verbose, jsonOutput: self.jsonOutput)
            throw error
        } catch {
            aiDebugPrint(
                "DEBUG: Caught unknown error in run(): \(error)",
                verbose: self.verbose,
                jsonOutput: self.jsonOutput
            )
            throw error
        }
    }

    @MainActor
    mutating func runInternal(runtime: CommandRuntime) async throws {
        let maxSteps = try self.validateAgentRunPreflight()

        if let instruction = self.newTaskDryRunInstruction {
            self.displayDryRunPreview(instruction: instruction)
            return
        }

        let services = runtime.services

        let requestedModel: LanguageModel?
        do {
            requestedModel = try self.validatedModelSelection(configuration: services.configuration)
        } catch {
            try self.failAgentCommand(message: error.localizedDescription, code: .VALIDATION_ERROR)
        }

        let configuredAIService = PeekabooAIService(configuration: services.configuration)
        let existingAgent = services.agent as? PeekabooAgentService
        let mutationCoordinator = runtime.toolSnapshotMutationCoordinator
        existingAgent?.configureSnapshotMutationCoordinator(mutationCoordinator)
        let existingAgentModel = existingAgent.flatMap {
            configuredAIService.resolveConfiguredModel($0.defaultModelSelection) ??
                LanguageModel.parse(from: $0.defaultModelSelection)
        }
        let selectedModel = requestedModel ??
            self.implicitToolModel(
                from: configuredAIService,
                configuration: services.configuration,
                existingAgentModel: existingAgentModel
            )
        let usesPersistedSessionModel = self.shouldUsePersistedSessionModel(requestedModel: requestedModel)
        if self.listSessions {
            let listingModel = selectedModel ?? existingAgentModel ?? .anthropic(.opus5)
            let agentService: any AgentServiceProtocol = if let existing = existingAgent {
                existing
            } else {
                try PeekabooAgentService(
                    services: services,
                    defaultModel: listingModel,
                    snapshotMutationCoordinator: mutationCoordinator
                )
            }
            try await self.showSessions(agentService)
            return
        }

        if selectedModel == nil, !usesPersistedSessionModel {
            if let capabilityError = self.unavailableImplicitCustomModelToolCapabilityError(
                from: configuredAIService,
                configuration: services.configuration
            ) {
                try self.failAgentCommand(
                    message: capabilityError.localizedDescription,
                    code: .VALIDATION_ERROR
                )
            }
            try self.failAgentUnavailable()
        }

        let serviceDefaultModel = selectedModel ?? existingAgentModel ?? .anthropic(.opus5)
        if !usesPersistedSessionModel,
           !self.hasCredentials(for: serviceDefaultModel),
           !self.isLocalModel(serviceDefaultModel) {
            if requestedModel != nil {
                let providerName = self.providerDisplayName(for: serviceDefaultModel)
                let envVar = self.providerEnvironmentVariable(for: serviceDefaultModel)
                try self.failAgentCommand(
                    message: "Missing API key for \(providerName). Set \(envVar) and retry.",
                    code: .MISSING_API_KEY
                )
            } else {
                try self.failAgentUnavailable()
            }
        }

        let agentService: any AgentServiceProtocol = if let existing = existingAgent {
            existing
        } else {
            try PeekabooAgentService(
                services: services,
                defaultModel: serviceDefaultModel,
                snapshotMutationCoordinator: mutationCoordinator
            )
        }

        let terminalCapabilities = TerminalDetector.detectCapabilities()
        if self.debugTerminal {
            self.printTerminalDetectionDebug(terminalCapabilities, actualMode: self.outputMode)
        }

        let shouldSuppressMCPLogs = !self.verbose && !self.debugTerminal
        self.configureLogging(suppressingMCPLogs: shouldSuppressMCPLogs)

        guard let peekabooAgent = agentService as? PeekabooAgentService else {
            throw PeekabooError.commandFailed("Agent service not properly initialized")
        }
        peekabooAgent.configureCapturePreflightRefusal(runtime.toolCapturePreflightRefusal)

        if !usesPersistedSessionModel {
            try self.requireAgentCredentials(selectedModel: serviceDefaultModel)
        }

        let session = try await self.requireRequestedSession(peekabooAgent)

        let chatPolicy = AgentChatLaunchPolicy()
        let chatContext = AgentChatLaunchContext(
            chatFlag: self.chat,
            hasTaskInput: self.hasTaskInput,
            listSessions: self.listSessions,
            normalizedTaskInput: self.normalizedTaskInput,
            capabilities: terminalCapabilities,
            hasSessionResumption: session != nil
        )

        let queueMode: QueueMode
        do {
            queueMode = try self.resolvedQueueMode()
        } catch {
            try self.failAgentCommand(message: error.localizedDescription, code: .VALIDATION_ERROR)
        }

        switch chatPolicy.strategy(for: chatContext) {
        case .helpOnly:
            if self.jsonOutput {
                try self.failAgentCommand(
                    message: "Task argument is required",
                    code: .VALIDATION_ERROR,
                    hint: AgentMessages.Chat.nonInteractiveHelp
                )
            }
            self.printNonInteractiveChatHelp()
            return
        case let .interactive(initialPrompt):
            let launch = ChatLaunch(
                agentService: peekabooAgent,
                session: session,
                requestedModel: requestedModel,
                initialPrompt: initialPrompt,
                capabilities: terminalCapabilities,
                queueMode: queueMode
            )
            try await self.runChatLoop(launch, runTauTUI: self.runTauTUIChatLoop, runLine: self.runLineChatLoop)
            return
        case .none:
            break
        }

        if let session {
            try await self.handleSessionResumption(
                peekabooAgent,
                sessionId: session.id,
                requestedModel: requestedModel,
                maxSteps: maxSteps,
                queueMode: queueMode
            )
            return
        }

        let executionTask = try await self.buildExecutionTask()

        _ = try await self.executeAgentTask(
            peekabooAgent,
            task: executionTask,
            requestedModel: requestedModel,
            maxSteps: maxSteps,
            queueMode: queueMode
        )
    }

    private func isAgentDisabled() -> Bool {
        let value = ProcessInfo.processInfo.environment["PEEKABOO_DISABLE_AGENT"]?.lowercased()
        return value == "1" || value == "true"
    }

    func validateAgentRunPreflight() throws -> Int {
        if self.isAgentDisabled() {
            try self.failAgentCommand(
                message: "Agent service not available because PEEKABOO_DISABLE_AGENT is set.",
                code: .AGENT_ERROR
            )
        }

        do {
            try self.validateSessionOptions()
            try self.validateDryRunRequest()
            return try self.validatedMaxStepCount()
        } catch {
            try self.failAgentCommand(message: error.localizedDescription, code: .VALIDATION_ERROR)
        }
    }

    private func configureLogging(suppressingMCPLogs: Bool) {
        Self.loggingBootstrapState.withLock { isBootstrapped in
            // Embedders and in-process tests can invoke the CLI repeatedly; swift-log traps on a second bootstrap.
            guard !isBootstrapped else { return }

            if suppressingMCPLogs {
                LoggingSystem.bootstrap { label in
                    var handler = StreamLogHandler.standardOutput(label: label)
                    if label.hasPrefix("tachikoma.mcp") {
                        handler.logLevel = .critical // hide MCP init chatter unless --verbose
                    } else {
                        handler.logLevel = .info
                    }
                    return handler
                }
            } else {
                LoggingSystem.bootstrap(StreamLogHandler.standardOutput)
            }
            isBootstrapped = true
        }
    }

    func failAgentUnavailable() throws -> Never {
        let message = "Agent service not available. Please set OPENAI_API_KEY, ANTHROPIC_API_KEY, " +
            "GEMINI_API_KEY, X_AI_API_KEY, MINIMAX_API_KEY, MINIMAX_CN_API_KEY, OPENROUTER_API_KEY, " +
            "or configure ollama/<model>, lmstudio/<model>, or a custom provider."
        try self.failAgentCommand(message: message, code: .MISSING_API_KEY)
    }
}
