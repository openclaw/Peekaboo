import Foundation
import PeekabooAgentRuntimeTestSupport
import PeekabooFoundation
import Tachikoma
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

// Shared provider fakes keep these serialized agent-environment tests in one compilation unit.
// swiftlint:disable file_length

@Suite(.serialized)
struct PeekabooAgentServiceTests {
    @MainActor
    private func makeServices() -> PeekabooServices {
        PeekabooServices()
    }
}

extension PeekabooAgentServiceTests {
    @Test
    @MainActor
    func `Default model initialization`() throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        #expect(agentService.defaultModel == LanguageModel.anthropic(.opus5).description)
    }

    @Test
    @MainActor
    func `Anthropic generation settings avoid stale thinking option`() throws {
        try self.withIsolatedAgentEnvironment([:]) {
            let mockServices = self.makeServices()
            let agentService = try PeekabooAgentService(services: mockServices)

            let settings = agentService.generationSettings(for: .anthropic(.opus47))

            #expect(settings.maxTokens == 16384)
            #expect(settings.providerOptions.anthropic?.thinking == nil)
        }
    }

    @Test
    @MainActor
    func `Fable generation settings use synced max token configuration`() throws {
        try self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {
              "agent": {
                "maxTokens": 128000,
                "temperature": 0.2
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try PeekabooAgentService(services: services)

                let fableSettings = agentService.generationSettings(for: .anthropic(.fable5))
                let opusSettings = agentService.generationSettings(for: .anthropic(.opus5))

                #expect(fableSettings.maxTokens == 128_000)
                #expect(fableSettings.temperature == 0.2)
                #expect(opusSettings.maxTokens == 128_000)
                #expect(opusSettings.temperature == 0.2)
            }
    }

    @Test
    @MainActor
    func `Sonnet 5 and GPT reasoning models preserve current generation capabilities`() throws {
        try self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {
              "agent": {
                "maxTokens": 128000,
                "temperature": 0.2
              }
            }
            """) {
                let agentService = try PeekabooAgentService(services: self.makeServices())
                let sonnetSettings = agentService.generationSettings(for: .anthropic(.sonnet5))

                #expect(sonnetSettings.maxTokens == 128_000)
                #expect(sonnetSettings.temperature == 0.2)

                for model in [
                    LanguageModel.openai(.gpt56Sol),
                    .openai(.gpt63Astra),
                    .openai(.gpt62Astra),
                    .openai(.gpt6Astra),
                    .openai(.gpt6Sol),
                    .openai(.gpt61Sol),
                    .openai(.gpt6Luna),
                    .openai(.gpt56Terra),
                    .openai(.gpt56Luna),
                ] {
                    let settings = agentService.generationSettings(for: model)
                    #expect(settings.maxTokens == 128_000)
                    #expect(settings.providerOptions.openai?.verbosity == .medium)
                }
            }
    }

    @Test
    @MainActor
    func `GPT-6 compatible routes preserve output limits and omit temperature`() throws {
        try self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {"agent": {"maxTokens": 128000, "temperature": 0.2}}
            """) {
                let agentService = try PeekabooAgentService(services: self.makeServices())
                let ids = ["gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-6.1-sol", "gpt-6.2-astra", "gpt-6.3-astra"]
                for id in ids {
                    for routedID in [id, "openai/\(id)", "openai/\(id):nitro"] {
                        for model in [
                            LanguageModel.openRouter(modelId: routedID),
                            .together(modelId: routedID),
                            .openaiCompatible(modelId: routedID, baseURL: "https://example.test/v1"),
                        ] {
                            let settings = agentService.generationSettings(for: model)
                            #expect(settings.maxTokens == 128_000)
                            #expect(settings.temperature == nil)
                        }
                    }
                }
                for id in ["gpt-60", "gpt-6-astra-distill", "openai/gpt-6-luna:"] {
                    let settings = agentService.generationSettings(for: .openRouter(modelId: id))
                    #expect(settings.maxTokens == 4096)
                    #expect(settings.temperature == 0.2)
                }
            }
    }

    @Test
    @MainActor
    func `Generation settings clamp max tokens to provider capabilities`() throws {
        try self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {
              "agent": {
                "maxTokens": 128000
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try PeekabooAgentService(services: services)
                let customProvider = ConfigurableReasoningReplayProvider(
                    modelId: "custom-small-model",
                    maxOutputTokens: 2048)

                #expect(agentService.generationSettings(for: .anthropic(.fable5)).maxTokens == 128_000)
                #expect(agentService.generationSettings(for: .minimax(.m27)).maxTokens == 8192)
                #expect(agentService.generationSettings(for: .groq(.llama3370b)).maxTokens == 4096)
                #expect(agentService.generationSettings(for: .custom(provider: customProvider)).maxTokens == 2048)
            }
    }

    @Test
    @MainActor
    func `Generation settings clamp invalid configured request values`() throws {
        try self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {
              "agent": {
                "maxTokens": -200,
                "temperature": 9.5
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try PeekabooAgentService(services: services)

                let settings = agentService.generationSettings(for: .anthropic(.fable5))

                #expect(settings.maxTokens == 1)
                #expect(settings.temperature == 1.0)
            }
    }

    @Test
    @MainActor
    func `Fable generation settings default to larger synced setting`() throws {
        try self.withIsolatedAgentEnvironment([:]) {
            let services = self.makeServices()
            let agentService = try PeekabooAgentService(services: services)

            let settings = agentService.generationSettings(for: .anthropic(.fable5))

            #expect(settings.maxTokens == 16384)
            #expect(settings.temperature == 0.7)
        }
    }

    @Test
    @MainActor
    func `Nonstreaming Anthropic loop replays signed reasoning before tool continuation`() async throws {
        let provider = ConfigurableReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer { TachikomaConfiguration.default = previousConfiguration }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5))

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: .anthropic(.fable5),
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessage = try #require(secondRequestMessages.first { message in
            message.channel == .thinking
        })

        #expect(reasoningMessage.content == [.text("signed fable thinking")])
        #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-fable")
        #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.type"] == "thinking")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "anthropic")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "claude-fable-5")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
    }

    @Test
    @MainActor
    func `Nonstreaming Fable emits tool start before unavailable completion`() async throws {
        let provider = ConfigurableReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer { TachikomaConfiguration.default = previousConfiguration }

        let delegate = CapturingAgentEventDelegate()
        let sessionStore = try IsolatedAgentSessionStore()
        defer { sessionStore.cleanup() }
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5),
            sessionManager: sessionStore.manager)

        await #expect(throws: PeekabooAgentService.AgentStepLimitExceededError.self) {
            _ = try await agentService.executeTask(
                "Use a tool once.",
                maxSteps: 1,
                model: .anthropic(.fable5),
                eventDelegate: delegate,
                enhancementOptions: nil)
        }

        let startIndex = try #require(delegate.events.firstIndexOfToolStart("missing_test_tool"))
        let completionIndex = try #require(delegate.events.firstIndexOfToolCompletion("missing_test_tool"))
        #expect(startIndex < completionIndex)
    }

    @Test
    @MainActor
    func `Nonstreaming Fable drains delegate assistant and completion events`() async throws {
        let provider = CapturingRequestProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer { TachikomaConfiguration.default = previousConfiguration }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5))

        let result = try await agentService.executeTask(
            "Return done.",
            maxSteps: 1,
            model: .anthropic(.fable5),
            eventDelegate: delegate,
            enhancementOptions: nil)

        #expect(result.content == "done")
        #expect(delegate.events.containsAssistantMessage("done"))
        #expect(delegate.events.containsCompleted(summary: "done"))
    }

    @Test
    @MainActor
    func `Nonstreaming custom Anthropic loop replays signed reasoning before tool continuation`() async throws {
        try await self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "custom-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "peekaboo-anthropic": {
                  "name": "Custom Anthropic",
                  "type": "anthropic",
                  "enabled": true,
                  "options": {
                    "baseURL": "https://custom.anthropic.example/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "claude-fable-5": {
                      "name": "Claude Fable 5",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let provider = ConfigurableReasoningReplayProvider(
                    modelId: "peekaboo-anthropic/claude-fable-5",
                    baseURL: "https://custom.anthropic.example/v1")
                let model = LanguageModel.custom(provider: AnthropicIdentityProvider(wrapped: provider))
                let services = self.makeServices()
                let agentService = try PeekabooAgentService(
                    services: services,
                    defaultModel: model)

                let signed = try Self.savedThinking(modelId: provider.modelId, baseURL: provider.baseURL)
                let unknown = CapturingRequestProvider(modelId: provider.modelId, baseURL: provider.baseURL)
                let filtered = agentService.providerRequestMessages(
                    [signed, Self.reasoningBoundary],
                    model: model,
                    provider: unknown,
                    configuration: TachikomaConfiguration(loadFromEnvironment: false))
                #expect(filtered.isEmpty)

                _ = try await agentService.executeTask(
                    "Use a tool, then continue.",
                    maxSteps: 2,
                    model: model,
                    enhancementOptions: nil)

                let secondRequestMessages = try #require(provider.secondRequestMessages)
                let reasoningMessage = try #require(secondRequestMessages.first { message in
                    message.channel == .thinking
                })

                #expect(reasoningMessage.content == [.text("signed fable thinking")])
                #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-fable")
                #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "custom-anthropic")
                #expect(
                    reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] ==
                        "peekaboo-anthropic/claude-fable-5")
                #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
            }
    }

    @Test
    @MainActor
    func `Nonstreaming registry custom Anthropic replays signed reasoning with resolved identity`() async throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-registry-tests-\(UUID().uuidString)", isDirectory: true)
        let profileDir = tempHome.appendingPathComponent(".tachikoma", isDirectory: true)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        try """
        {
          "customProviders": {
            "claude-proxy": {
              "type": "anthropic",
              "options": {
                "baseURL": "https://proxy.anthropic.example/v1",
                "apiKey": "test-key"
              }
            }
          }
        }
        """.write(to: profileDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        let previousProfileDirectoryName = TachikomaConfiguration.profileDirectoryName
        TachikomaConfiguration.profileDirectoryName = profileDir.path
        CustomProviderRegistry.shared.loadFromProfile()
        defer {
            try? #"{"customProviders":{}}"#.write(
                to: profileDir.appendingPathComponent("config.json"),
                atomically: true,
                encoding: .utf8)
            CustomProviderRegistry.shared.loadFromProfile()
            TachikomaConfiguration.profileDirectoryName = previousProfileDirectoryName
            try? FileManager.default.removeItem(at: tempHome)
        }

        let registered = CapturingRequestProvider(modelId: "claude-proxy/claude-opus-4-7")
        let model = LanguageModel.custom(provider: registered)
        let registryConfiguration = TachikomaConfiguration(loadFromEnvironment: false)
        let adapter = try registryConfiguration.makeProvider(for: model)
        let signed = try Self.savedThinking(modelId: "claude-opus-4-7", baseURL: adapter.baseURL)
        let messages = [signed, Self.reasoningBoundary]
        let replay = messages.sanitizedForProviderContext(
            model: model, configuration: registryConfiguration, provider: adapter)
        #expect(replay == messages)
        let sdk = AnthropicIdentityProvider(wrapped: CapturingRequestProvider(
            modelId: registered.modelId, baseURL: adapter.baseURL))
        let qualified = try Self.savedThinking(modelId: sdk.modelId, baseURL: sdk.baseURL)
        let sdkReplay = [signed, qualified].sanitizedForProviderContext(
            model: model, configuration: registryConfiguration, provider: sdk)
        #expect(sdkReplay == [qualified])

        for url in [nil, adapter.baseURL] {
            let unknown = CapturingRequestProvider(modelId: registered.modelId, baseURL: url)
            let filtered = messages.sanitizedForProviderContext(
                model: model, configuration: registryConfiguration, provider: unknown)
            #expect(filtered.isEmpty)
        }

        let selection = CapturingRequestProvider(modelId: "claude-proxy/claude-fable-5")
        let provider = ConfigurableReasoningReplayProvider(
            modelId: "claude-fable-5",
            baseURL: adapter.baseURL)
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in AnthropicIdentityProvider(wrapped: provider) }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let sessionStore = try IsolatedAgentSessionStore()
        defer { sessionStore.cleanup() }
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .custom(provider: selection),
            sessionManager: sessionStore.manager)

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: .custom(provider: selection),
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessage = try #require(secondRequestMessages.first { message in
            message.channel == .thinking
        })

        #expect(reasoningMessage.content == [.text("signed fable thinking")])
        #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-fable")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "custom-anthropic")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "claude-fable-5")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
    }

    @Test
    @MainActor
    func `Nonstreaming MiniMax loop replays signed reasoning before tool continuation`() async throws {
        let provider = ConfigurableReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .minimax(.m27))

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: .minimax(.m27),
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessage = try #require(secondRequestMessages.first { message in
            message.channel == .thinking
        })

        #expect(reasoningMessage.content == [.text("signed fable thinking")])
        #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-fable")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "minimax")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "MiniMax-M2.7")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
    }

    @Test
    @MainActor
    func `Streaming Anthropic loop replays signed reasoning with endpoint identity`() async throws {
        let provider = StreamingReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.opus47))

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: .anthropic(.opus47),
            eventDelegate: delegate,
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessages = secondRequestMessages.filter { message in
            message.channel == .thinking
        }
        #expect(reasoningMessages.count == 2)
        let firstReasoningMessage = try #require(reasoningMessages.first)
        let secondReasoningMessage = try #require(reasoningMessages.dropFirst().first)

        #expect(firstReasoningMessage.content == [.text("streamed signed thinking one")])
        #expect(firstReasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-stream-one")
        #expect(firstReasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "anthropic")
        #expect(firstReasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "claude-opus-4-7")
        #expect(firstReasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
        #expect(secondReasoningMessage.content == [.text("streamed signed thinking two")])
        #expect(secondReasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-stream-two")
    }

    @Test
    @MainActor
    func `Streaming custom Anthropic loop replays signed reasoning with provider identity`() async throws {
        try await self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "custom-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "peekaboo-anthropic": {
                  "name": "Custom Anthropic",
                  "type": "anthropic",
                  "enabled": true,
                  "options": {
                    "baseURL": "https://custom.anthropic.example/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "claude-fable-5": {
                      "name": "Claude Fable 5",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let provider = StreamingReasoningReplayProvider(
                    modelId: "peekaboo-anthropic/claude-fable-5",
                    baseURL: "https://custom.anthropic.example/v1")
                let model = LanguageModel.custom(provider: AnthropicIdentityProvider(wrapped: provider))
                let services = self.makeServices()
                let delegate = CapturingAgentEventDelegate()
                let agentService = try PeekabooAgentService(
                    services: services,
                    defaultModel: model)

                _ = try await agentService.executeTask(
                    "Use a tool, then continue.",
                    maxSteps: 2,
                    model: model,
                    eventDelegate: delegate,
                    enhancementOptions: nil)

                let secondRequestMessages = try #require(provider.secondRequestMessages)
                let reasoningMessage = try #require(secondRequestMessages.first { message in
                    message.channel == .thinking
                })

                #expect(reasoningMessage.content == [.text("streamed signed thinking one")])
                #expect(reasoningMessage.metadata?.customData?["anthropic.thinking.signature"] == "sig-stream-one")
                #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "custom-anthropic")
                #expect(
                    reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] ==
                        "peekaboo-anthropic/claude-fable-5")
                #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
            }
    }

    @Test
    @MainActor
    func `Streaming signed reasoning keeps tail emitted after signature`() async throws {
        let stream = AsyncThrowingStream<TextStreamDelta, any Error> { continuation in
            continuation.yield(.reasoning("streamed signed thinking ", type: "thinking"))
            continuation.yield(.reasoning("", signature: "sig-stream-tail", type: "thinking"))
            continuation.yield(.reasoning("tail", type: "thinking"))
            continuation.yield(.done(finishReason: .stop))
            continuation.finish()
        }
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.opus47))

        let output = try await agentService.collectStreamOutput(
            from: StreamTextResult(
                stream: stream,
                model: .anthropic(.opus47),
                settings: GenerationSettings()),
            model: .anthropic(.opus47),
            eventHandler: nil,
            stepIndex: 0)

        let reasoningBlock = try #require(output.reasoningBlocks.first)
        #expect(reasoningBlock.text == "streamed signed thinking tail")
        #expect(reasoningBlock.signature == "sig-stream-tail")
    }

    @Test
    @MainActor
    func `Nonstreaming reasoning only terminal response is rejected`() async throws {
        let provider = NativeReasoningOnlyProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5))

        let loopConfiguration = PeekabooAgentService.StreamingLoopConfiguration(
            model: .anthropic(.fable5),
            provider: provider,
            tools: [],
            sessionId: "reasoning-only-test",
            eventHandler: nil,
            enhancementOptions: nil)
        let thrownError = await #expect(throws: TachikomaError.self) {
            _ = try await agentService.runGenerationLoop(
                configuration: loopConfiguration,
                maxSteps: 1,
                initialMessages: [.user("think only")])
        }

        #expect(thrownError?.localizedDescription.contains("empty terminal response") == true)
    }

    @Test
    @MainActor
    func `Nonstreaming resume strips Anthropic reasoning when switching providers`() async throws {
        let provider = CapturingRequestProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))
        let sessionId = "resume-provider-switch-\(UUID().uuidString)"
        let now = Date()
        try agentService.sessionManager.saveSession(AgentSession(
            id: sessionId,
            modelName: LanguageModel.anthropic(.fable5).description,
            messages: [
                .system("Test system prompt"),
                .user("Test task"),
                ModelMessage(
                    role: .assistant,
                    content: [.text("private signed thinking")],
                    channel: .thinking,
                    metadata: .init(customData: [
                        "anthropic.thinking.type": "thinking",
                        "anthropic.thinking.model": "claude-fable-5",
                        "anthropic.thinking.signature": "sig-private",
                        "tachikoma.reasoning.provider": "anthropic",
                        "tachikoma.reasoning.model": "claude-fable-5",
                        "tachikoma.reasoning.base_url": "sha256:test",
                    ])),
                ModelMessage(
                    role: .assistant,
                    content: [.text("")],
                    metadata: .init(customData: ["tachikoma.internal.boundary": "reasoning_only"])),
            ],
            metadata: SessionMetadata(),
            createdAt: now,
            updatedAt: now))

        do {
            _ = try await agentService.resumeSession(
                sessionId: sessionId,
                model: .openai(.gpt55),
                maxSteps: 1,
                enhancementOptions: nil)
            try await agentService.deleteSession(id: sessionId)
        } catch {
            try? await agentService.deleteSession(id: sessionId)
            throw error
        }

        let requestMessages = try #require(provider.firstRequestMessages)
        #expect(!requestMessages.contains { $0.channel == .thinking })
        #expect(!requestMessages.contains {
            $0.metadata?.customData?["tachikoma.internal.boundary"] == "reasoning_only"
        })
    }

    @Test
    @MainActor
    func `Streaming resume strips Anthropic reasoning for a Peekaboo OpenAI custom provider`() async throws {
        try await self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "custom-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-openai": {
                  "name": "Local OpenAI",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "https://example.test/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "claude-opus-4-7": {
                      "name": "Claude-shaped OpenAI model",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let provider = CapturingRequestProvider(
                    modelId: "local-openai/claude-opus-4-7",
                    baseURL: "https://example.test/v1")
                let sessionStore = try IsolatedAgentSessionStore()
                defer { sessionStore.cleanup() }
                let agentService = try PeekabooAgentService(
                    services: self.makeServices(),
                    defaultModel: .custom(provider: provider),
                    sessionManager: sessionStore.manager)
                let anthropic = try AnthropicCompatibleProvider(
                    modelId: "local-openai/claude-opus-4-7",
                    baseURL: "https://anthropic.example.test/v1",
                    configuration: TachikomaConfiguration(loadFromEnvironment: false),
                    apiKey: "synthetic-only")
                let selection = CapturingRequestProvider(modelId: "proxy/local-openai/claude-opus-4-7")
                let signedTurn = try Self.savedThinking(
                    modelId: anthropic.modelId, baseURL: anthropic.baseURL, provider: "anthropic-compatible")
                let legacy = ModelMessage(
                    role: .assistant, content: [.text("unknown origin")], channel: .thinking,
                    metadata: .init(customData: [
                        "anthropic.thinking.type": "thinking",
                        "anthropic.thinking.signature": "unbound",
                    ]))
                let compatible = agentService.providerRequestMessages(
                    [signedTurn, legacy, Self.reasoningBoundary],
                    model: .custom(provider: selection),
                    provider: anthropic,
                    configuration: TachikomaConfiguration(loadFromEnvironment: false))
                #expect(compatible == [signedTurn])

                let endpointIdentity = try #require(
                    PeekabooAgentService.canonicalEndpointIdentity(provider.baseURL))
                let sessionId = "resume-streaming-provider-switch-\(UUID().uuidString)"
                let now = Date()
                try agentService.sessionManager.saveSession(AgentSession(
                    id: sessionId,
                    modelName: LanguageModel.anthropic(.fable5).description,
                    messages: [
                        .system("Test system prompt"),
                        .user("Test task"),
                        ModelMessage(role: .assistant, content: [
                            .reasoning(.init(id: "private-opaque", encryptedContent: "fixture")),
                            .text("visible reply"),
                        ]),
                        ModelMessage(role: .assistant, content: [
                            .reasoning(.init(id: "private-only", encryptedContent: "fixture")),
                        ]),
                        ModelMessage(
                            role: .assistant,
                            content: [.text("private signed thinking")],
                            channel: .thinking,
                            metadata: .init(customData: [
                                "anthropic.thinking.type": "thinking",
                                "anthropic.thinking.model": provider.modelId,
                                "anthropic.thinking.signature": "sig-private",
                                "tachikoma.reasoning.provider": "custom-anthropic",
                                "tachikoma.reasoning.model": provider.modelId,
                                "tachikoma.reasoning.base_url": endpointIdentity,
                            ])),
                        ModelMessage(
                            role: .assistant,
                            content: [.text("")],
                            metadata: .init(customData: ["tachikoma.internal.boundary": "reasoning_only"])),
                    ],
                    metadata: SessionMetadata(),
                    createdAt: now,
                    updatedAt: now))

                do {
                    _ = try await agentService.resumeSession(
                        sessionId: sessionId,
                        model: .custom(provider: provider),
                        maxSteps: 1,
                        eventDelegate: CapturingAgentEventDelegate(),
                        enhancementOptions: nil)
                    try await agentService.deleteSession(id: sessionId)
                } catch {
                    try? await agentService.deleteSession(id: sessionId)
                    throw error
                }

                let requestMessages = try #require(provider.firstRequestMessages)
                let assistant = requestMessages.filter { $0.role == .assistant }
                #expect(assistant.map(\.content) == [[.text("visible reply")]])
                #expect(!requestMessages.contains { $0.channel == .thinking })
                #expect(!requestMessages.contains {
                    $0.metadata?.customData?["tachikoma.internal.boundary"] == "reasoning_only"
                })
            }
    }

    @Test(AuthorityTestIsolation(), arguments: [false, true], [nil, QueueMode.oneAtATime, .all])
    @MainActor
    func `Custom resume filters saved reasoning without changing history`(
        streaming: Bool,
        queueMode: QueueMode?) async throws
    {
        let provider = CapturingRequestProvider(
            modelId: "proxy/claude-opus-4-7",
            baseURL: "https://example.test/v1")
        let model = LanguageModel.custom(provider: provider)
        let store = try IsolatedAgentSessionStore()
        defer { store.cleanup() }
        let agent = try PeekabooAgentService(
            services: AuthorityTestSupport.services(),
            defaultModel: model,
            sessionManager: store.manager)
        let thinking = try Self.savedThinking(modelId: provider.modelId, baseURL: provider.baseURL)
        let opaque = ModelMessage.ContentPart.reasoning(.init(id: "private-opaque", encryptedContent: "fixture"))
        let mixed = ModelMessage(role: .assistant, content: [opaque, .text("visible reply")])
        let history: [ModelMessage] = [
            .system("Test system prompt"), .user("Test task"), mixed,
            .init(role: .assistant, content: [opaque]), thinking, Self.reasoningBoundary,
        ]
        let id = UUID().uuidString
        try store.manager.saveSession(AgentSession(
            id: id,
            modelName: LanguageModel.anthropic(.fable5).description,
            messages: history,
            metadata: SessionMetadata(),
            createdAt: Date(),
            updatedAt: Date()))

        let delegate = streaming ? CapturingAgentEventDelegate() : nil
        if let queueMode {
            _ = try await agent.continueSession(
                sessionId: id, userMessage: "preview", model: model, dryRun: true, queueMode: queueMode,
                eventDelegate: delegate, enhancementOptions: nil)
            #expect(provider.firstRequestMessages == nil)
            _ = try await agent.continueSession(
                sessionId: id, userMessage: "continue", model: model, maxSteps: 1, queueMode: queueMode,
                eventDelegate: delegate, enhancementOptions: nil)
        } else {
            _ = try await agent.resumeSession(
                sessionId: id, model: model, maxSteps: 1, eventDelegate: delegate, enhancementOptions: nil)
        }

        let request = try #require(provider.firstRequestMessages)
        #expect(provider.didStream == streaming)
        let assistant = request.filter { $0.role == .assistant }
        #expect(assistant.map(\.content) == [[.text("visible reply")]])
        #expect(assistant.first?.id == mixed.id)
        #expect(!request.contains { $0.channel == .thinking })
        #expect(!request.contains { $0.metadata?.customData?["tachikoma.internal.boundary"] == "reasoning_only" })
        let saved = try await store.manager.loadSession(id: id)
        #expect(saved?.messages.contains { $0.id == thinking.id && $0.channel == .thinking } == true)
        #expect(saved?.messages.contains { $0.id == mixed.id && $0.content == mixed.content } == true)
    }

    @Test(AuthorityTestIsolation(), arguments: [false, true], ["proxy/claude-opus-4-7", "proxy/sonnet"])
    @MainActor
    func `Anthropic SDK resume keeps only matching signed thinking`(streaming: Bool, modelId: String) async throws {
        let provider = CapturingRequestProvider(modelId: modelId, baseURL: "https://example.test/v1")
        let model = LanguageModel.custom(provider: AnthropicIdentityProvider(wrapped: provider))
        let store = try IsolatedAgentSessionStore()
        defer { store.cleanup() }
        let agent = try PeekabooAgentService(
            services: AuthorityTestSupport.services(),
            defaultModel: model,
            sessionManager: store.manager)
        let signed = try Self.savedThinking(modelId: provider.modelId, baseURL: provider.baseURL)
        let boundary = Self.reasoningBoundary
        let id = UUID().uuidString
        try store.manager.saveSession(AgentSession(
            id: id,
            modelName: model.description,
            messages: [
                .system("Test system prompt"), .user("Test task"), signed, boundary,
                Self.savedThinking(modelId: provider.modelId, baseURL: provider.baseURL, signature: nil),
                Self.reasoningBoundary,
                Self.savedThinking(modelId: "other-model", baseURL: provider.baseURL),
                Self.reasoningBoundary,
                Self.savedThinking(modelId: provider.modelId, baseURL: "https://other.test/v1"),
                Self.reasoningBoundary,
            ],
            metadata: SessionMetadata(),
            createdAt: Date(),
            updatedAt: Date()))

        _ = try await agent.resumeSession(
            sessionId: id, model: model, maxSteps: 1,
            eventDelegate: streaming ? CapturingAgentEventDelegate() : nil,
            enhancementOptions: nil)

        let request = try #require(provider.firstRequestMessages)
        #expect(provider.didStream == streaming)
        let assistant = request.filter { $0.role == .assistant }
        #expect(assistant.map(\.id) == [signed.id, boundary.id])
        #expect(assistant.first?.metadata?.customData?["anthropic.thinking.signature"] == "fixture-signature")
    }

    private static func savedThinking(
        modelId: String,
        baseURL: String?,
        provider: String = "custom-anthropic",
        signature: String? = "fixture-signature") throws -> ModelMessage
    {
        var metadata = try [
            "anthropic.thinking.type": "thinking",
            "anthropic.thinking.model": modelId,
            "tachikoma.reasoning.provider": provider,
            "tachikoma.reasoning.model": modelId,
            "tachikoma.reasoning.base_url": #require(PeekabooAgentService.canonicalEndpointIdentity(baseURL)),
        ]
        metadata["anthropic.thinking.signature"] = signature
        return ModelMessage(
            role: .assistant, content: [.text("private thinking")], channel: .thinking,
            metadata: .init(customData: metadata))
    }

    private static var reasoningBoundary: ModelMessage {
        ModelMessage(
            role: .assistant, content: [.text("")],
            metadata: .init(customData: ["tachikoma.internal.boundary": "reasoning_only"]))
    }

    @Test(AuthorityTestIsolation())
    @MainActor
    func `Native providers retain their own reasoning on resume`() throws {
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setAPIKey("fixture", for: .openai)
        let anthropic = try AnthropicProvider(
            model: .opus47, configuration: configuration, authOverride: .apiKey("fixture"))
        let openAI = try OpenAIResponsesProvider(model: .gpt55, configuration: configuration)
        let agent = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services())
        let signed = try Self.savedThinking(
            modelId: anthropic.modelId, baseURL: anthropic.baseURL, provider: "anthropic")
        let boundary = Self.reasoningBoundary
        let opaque = ModelMessage(role: .assistant, content: [
            .reasoning(.init(id: "rs_fixture", encryptedContent: "opaque")),
        ])
        let visible = ModelMessage(role: .assistant, content: [.text("visible reply")])
        let messages = [signed, boundary, opaque, visible]
        let anthropicRequest = agent.providerRequestMessages(
            messages, model: .anthropic(.opus47), provider: anthropic, configuration: configuration)
        let openAIRequest = agent.providerRequestMessages(
            messages, model: .openai(.gpt55), provider: openAI, configuration: configuration)
        #expect(anthropicRequest == [signed, boundary, visible])
        #expect(openAIRequest == [opaque, visible])

        let proxyConfiguration = TachikomaConfiguration(loadFromEnvironment: false)
        proxyConfiguration.setAPIKey("fixture", for: .openai)
        proxyConfiguration.setBaseURL("https://example.test/v1", for: .openai)
        let proxy = try OpenAIResponsesProvider(model: .gpt55, configuration: proxyConfiguration)
        for model in [LanguageModel.openai(.gpt55), .custom(provider: proxy)] {
            let request = agent.providerRequestMessages(
                messages, model: model, provider: proxy, configuration: proxyConfiguration)
            #expect(request == [visible])
        }

        let unknown = CapturingRequestProvider(modelId: anthropic.modelId, baseURL: anthropic.baseURL)
        let overridden = agent.providerRequestMessages(
            messages, model: .anthropic(.opus47), provider: unknown, configuration: configuration)
        #expect(overridden == [visible])
        let endpoint = try #require(anthropic.baseURL)
        let compatibleThinking = try Self.savedThinking(
            modelId: anthropic.modelId, baseURL: endpoint, provider: "anthropic-compatible")
        let overriddenCompatible = agent.providerRequestMessages(
            [compatibleThinking, boundary, visible],
            model: .anthropicCompatible(modelId: anthropic.modelId, baseURL: endpoint),
            provider: unknown,
            configuration: configuration)
        #expect(overriddenCompatible == [visible])

        let compatible = try OpenAICompatibleProvider(
            modelId: "proxy/claude-opus-4-7",
            baseURL: "https://example.test/v1",
            configuration: configuration,
            apiKey: "fixture")
        for model in [
            LanguageModel.custom(provider: compatible),
            .openaiCompatible(modelId: compatible.modelId, baseURL: "https://example.test/v1"),
        ] {
            let request = agent.providerRequestMessages(
                messages, model: model, provider: compatible, configuration: configuration)
            #expect(request == [visible])
        }
    }

    @Test
    func `Provider sanitization preserves legacy signed thinking for non Fable Anthropic`() {
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        let legacyThinking = ModelMessage(
            role: .assistant,
            content: [.text("legacy signed thinking")],
            channel: .thinking,
            metadata: .init(customData: [
                "anthropic.thinking.type": "thinking",
                "anthropic.thinking.signature": "sig-legacy",
            ]))

        let opusMessages = [legacyThinking].sanitizedForProviderContext(
            model: .anthropic(.opus47),
            configuration: configuration)
        let fableMessages = [legacyThinking].sanitizedForProviderContext(
            model: .anthropic(.fable5),
            configuration: configuration)

        #expect(opusMessages == [legacyThinking])
        #expect(fableMessages.isEmpty)
    }

    @Test
    func `Provider sanitization drops boundary when paired reasoning is filtered`() {
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        let mismatchedThinking = ModelMessage(
            role: .assistant,
            content: [.text("fable-only thinking")],
            channel: .thinking,
            metadata: .init(customData: [
                "anthropic.thinking.type": "thinking",
                "anthropic.thinking.model": "claude-fable-5",
                "anthropic.thinking.signature": "sig-fable",
                "tachikoma.reasoning.provider": "anthropic",
                "tachikoma.reasoning.model": "claude-fable-5",
                "tachikoma.reasoning.base_url": "sha256:test",
            ]))
        let boundary = ModelMessage(
            role: .assistant,
            content: [.text("")],
            metadata: .init(customData: ["tachikoma.internal.boundary": "reasoning_only"]))

        let sanitized = [mismatchedThinking, boundary].sanitizedForProviderContext(
            model: .anthropic(.opus47),
            configuration: configuration)

        #expect(sanitized.isEmpty)
    }

    @Test
    @MainActor
    func `Custom OpenAI provider reasoning stays generic`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "custom-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-openai": {
                  "name": "Local OpenAI",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "https://example.test/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "claude-fable-5": {
                      "name": "Fable-shaped OpenAI model",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try PeekabooAgentService(services: services)
                let provider = ConfigurableReasoningReplayProvider(
                    modelId: "local-openai/claude-fable-5",
                    baseURL: "https://example.test/v1")
                var messages = [ModelMessage.user("hello")]

                _ = agentService.appendResponseHistory(
                    from: ProviderResponse(
                        text: "done",
                        finishReason: .stop,
                        reasoning: [
                            ProviderReasoningBlock(
                                text: "openai-compatible reasoning",
                                signature: "sig-openai-compatible",
                                type: "thinking"),
                        ]),
                    model: .custom(provider: provider),
                    configuration: TachikomaConfiguration(loadFromEnvironment: false),
                    peekabooConfiguration: services.configuration,
                    to: &messages)

                let reasoningMessage = try #require(messages.first { $0.channel == .thinking })
                let customData = reasoningMessage.metadata?.customData ?? [:]
                #expect(customData["tachikoma.reasoning.provider"] == nil)
                #expect(customData["tachikoma.reasoning.type"] == "thinking")
            }
    }

    @Test
    @MainActor
    func `Nonstreaming repeated response text still records current assistant turn`() async throws {
        let provider = RepeatedTextReasoningProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5))

        let result = try await agentService.executeTask(
            "repeat done",
            maxSteps: 2,
            model: .anthropic(.fable5),
            enhancementOptions: nil)

        let doneAssistantTurns = result.messages.filter { message in
            message.role == .assistant &&
                message.channel != .thinking &&
                message.content.contains { $0 == .text("Done") }
        }
        #expect(doneAssistantTurns.count == 2)
    }

    @Test
    @MainActor
    func `Nonstreaming content filter does not emit blocked text`() async throws {
        let provider = ContentFilterProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.fable5))

        await #expect(throws: (any Error).self) {
            _ = try await agentService.executeTask(
                "trigger filter",
                maxSteps: 1,
                model: .anthropic(.fable5),
                eventDelegate: delegate,
                enhancementOptions: nil)
        }

        #expect(!delegate.events.containsAssistantMessage("blocked partial text"))
    }

    @Test
    @MainActor
    func `Streaming buffered provider content filter does not emit blocked text`() async throws {
        let provider = ContentFilterProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))

        await #expect(throws: (any Error).self) {
            _ = try await agentService.executeTask(
                "trigger filter",
                maxSteps: 1,
                model: .openai(.gpt55),
                eventDelegate: delegate,
                enhancementOptions: nil)
        }

        #expect(!delegate.events.containsAssistantMessage("blocked partial text"))
    }

    @Test
    @MainActor
    func `Streaming buffered provider content filter does not emit blocked thinking text`() async throws {
        let provider = ContentFilterProvider(text: "Let me expose blocked partial text")
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))

        await #expect(throws: (any Error).self) {
            _ = try await agentService.executeTask(
                "trigger filter",
                maxSteps: 1,
                model: .openai(.gpt55),
                eventDelegate: delegate,
                enhancementOptions: nil)
        }

        #expect(!delegate.events.containsAssistantMessage("Let me expose blocked partial text"))
        #expect(!delegate.events.containsThinkingMessage("Let me expose blocked partial text"))
    }

    @Test
    @MainActor
    func `Streaming buffered provider preserves thinking text classification`() async throws {
        let provider = PlanningTextStreamProvider(text: "Let me plan this")
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))

        _ = try await agentService.executeTask(
            "stream planning text",
            maxSteps: 1,
            model: .openai(.gpt55),
            eventDelegate: delegate,
            enhancementOptions: nil)

        #expect(delegate.events.containsThinkingMessage("Let me plan this"))
        #expect(!delegate.events.containsAssistantMessage("Let me plan this"))
    }

    @Test
    @MainActor
    func `Streaming buffered provider content filter does not emit buffered tool events`() async throws {
        let provider = try ContentFilterProvider(toolCall: AgentToolCall(
            id: "filtered-tool",
            name: "missing_test_tool",
            arguments: ["query": "blocked"]))
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))

        await #expect(throws: (any Error).self) {
            _ = try await agentService.executeTask(
                "trigger filter",
                maxSteps: 1,
                model: .openai(.gpt55),
                eventDelegate: delegate,
                enhancementOptions: nil)
        }

        #expect(delegate.events.firstIndexOfToolStart("missing_test_tool") == nil)
        #expect(delegate.events.firstIndexOfToolCompletion("missing_test_tool") == nil)
    }

    @Test
    @MainActor
    func `Streaming custom OpenAI content filter does not emit blocked text`() async throws {
        let provider = ContentFilterProvider(modelId: "custom-openai/test-model")
        try await self.withIsolatedAgentEnvironment(
            [:],
            configurationJSON: """
            {
              "customProviders": {
                "custom-openai": {
                  "name": "Custom OpenAI",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "https://custom.openai.example/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "test-model": {
                      "name": "test-model",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let delegate = CapturingAgentEventDelegate()
                let agentService = try PeekabooAgentService(
                    services: PeekabooServices(),
                    defaultModel: .custom(provider: provider))

                await #expect(throws: (any Error).self) {
                    _ = try await agentService.executeTask(
                        "trigger filter",
                        maxSteps: 1,
                        model: .custom(provider: provider),
                        eventDelegate: delegate,
                        enhancementOptions: nil)
                }

                #expect(!delegate.events.containsAssistantMessage("blocked partial text"))
            }
    }

    @Test
    @MainActor
    func `Streaming safe provider emits assistant text before later tool events`() async throws {
        let provider = IncrementalToolStreamProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .anthropic(.opus47))

        _ = try await agentService.executeTask(
            "stream before tool",
            maxSteps: 2,
            model: .anthropic(.opus47),
            eventDelegate: delegate,
            enhancementOptions: nil)

        let assistantIndex = try #require(delegate.events.firstIndexOfAssistantMessage("before tool"))
        let toolIndex = try #require(delegate.events.firstIndexOfToolStart("missing_test_tool"))
        #expect(assistantIndex < toolIndex)
    }

    @Test
    @MainActor
    func `Streaming buffered provider replays assistant text before tool events`() async throws {
        let provider = IncrementalToolStreamProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let delegate = CapturingAgentEventDelegate()
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55))

        _ = try await agentService.executeTask(
            "stream before tool",
            maxSteps: 2,
            model: .openai(.gpt55),
            eventDelegate: delegate,
            enhancementOptions: nil)

        let assistantIndex = try #require(delegate.events.firstIndexOfAssistantMessage("before tool"))
        let toolIndex = try #require(delegate.events.firstIndexOfToolStart("missing_test_tool"))
        #expect(assistantIndex < toolIndex)
    }

    @Test
    @MainActor
    func `Nonstreaming OpenRouter reasoning is replayed before tool continuation`() async throws {
        let provider = OpenRouterReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openRouter(modelId: "anthropic/claude-fable-5"))

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: LanguageModel.openRouter(modelId: "anthropic/claude-fable-5"),
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessage = try #require(secondRequestMessages.first { message in
            message.channel == .thinking
        })

        #expect(reasoningMessage.content == [.text("raw openrouter thinking")])
        #expect(reasoningMessage.metadata?.customData?["openrouter.reasoning_details"] == #"{"type":"reasoning"}"#)
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "openrouter")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "anthropic/claude-fable-5")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
    }

    @Test
    @MainActor
    func `Nonstreaming Kimi reasoning is replayed before tool continuation`() async throws {
        let provider = KimiReasoningReplayProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .kimi(.k26))

        _ = try await agentService.executeTask(
            "Use a tool, then continue.",
            maxSteps: 2,
            model: .kimi(.k26),
            enhancementOptions: nil)

        let secondRequestMessages = try #require(provider.secondRequestMessages)
        let reasoningMessage = try #require(secondRequestMessages.first { message in
            message.channel == .thinking
        })

        #expect(reasoningMessage.content == [.text("native Kimi thought")])
        #expect(reasoningMessage.metadata?.customData?["kimi.reasoning_content"] == "native Kimi thought")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.provider"] == "kimi")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.model"] == "kimi-k2.6")
        #expect(reasoningMessage.metadata?.customData?["tachikoma.reasoning.base_url"] != nil)
    }

    @Test
    @MainActor
    func `Gemini only credentials initialize Gemini default agent`() throws {
        try self.withIsolatedAgentEnvironment(["GEMINI_API_KEY": "test-gemini-key"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.google(.gemini35Flash).description)
        }
    }

    @Test
    @MainActor
    func `MiniMax only credentials initialize MiniMax default agent`() throws {
        try self.withIsolatedAgentEnvironment(["MINIMAX_API_KEY": "test-minimax-key"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.minimax(.m27).description)
        }
    }

    @Test
    @MainActor
    func `Kimi only credentials initialize Kimi default agent`() throws {
        try self.withIsolatedAgentEnvironment(["MOONSHOT_API_KEY": "test-kimi-key"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.kimi(.k26).description)
        }
    }

    @Test
    @MainActor
    func `xAI only credentials initialize Grok default agent`() throws {
        try self.withIsolatedAgentEnvironment(["X_AI_API_KEY": "test-xai-key"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.grok(.grok43).description)
        }
    }

    @Test
    @MainActor
    func `Auth-only Anthropic credentials keep the compatible agent fallback`() throws {
        try self.withIsolatedAgentEnvironment([
            "ANTHROPIC_API_KEY": "test-anthropic-key",
        ]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.anthropic(.opus48).description)
        }
    }

    @Test
    @MainActor
    func `Saved Anthropic model pin wins over the current generated provider list`() throws {
        try self.withIsolatedAgentEnvironment(
            ["ANTHROPIC_API_KEY": "test-anthropic-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "openai/gpt-5.6,anthropic/claude-opus-5"
              },
              "agent": {
                "defaultModel": "claude-opus-4-8"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.anthropic(.opus48).description)
            }
    }

    @Test
    @MainActor
    func `Saved current provider generation preserves available model order`() throws {
        try self.withIsolatedAgentEnvironment([
            "OPENAI_API_KEY": "test-openai-key",
            "ANTHROPIC_API_KEY": "test-anthropic-key",
        ], configurationJSON: """
        {
          "aiProviders": {
            "providers": "openai/gpt-5.6,anthropic/claude-opus-5"
          }
        }
        """) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.openai(.gpt56Sol).description)
        }
    }

    @Test
    @MainActor
    func `Saved custom provider initializes default agent`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == "Custom/local-proxy/mini")
            }
    }

    @Test
    @MainActor
    func `Saved custom provider default preserves model alias metadata`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "alias": {
                      "name": "same",
                      "supportsVision": false,
                      "supportsTools": true
                    },
                    "same": {
                      "name": "wrong",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModelSelection == "local-proxy/alias")
                #expect(agentService.defaultLanguageModel.modelId == "local-proxy/alias")
                #expect(!agentService.defaultLanguageModel.supportsVision)
                #expect(agentService.resolveConfiguredModel("local-proxy/alias")?.modelId == "local-proxy/alias")
            }
    }

    @Test(arguments: [
        (#""agent": { "defaultModel": "local-proxy/mini" }"#, "OPENAI_API_KEY", "test-openai-key"),
        (
            #""aiProviders": { "providers": "local-proxy/mini,anthropic/claude-opus-4-8" }"#,
            "ANTHROPIC_API_KEY",
            "test-anthropic-key"),
    ])
    @MainActor
    func `Configured custom model wins over built-in credentials`(
        selection: String, credential: String, value: String) throws
    {
        try self.withIsolatedAgentEnvironment(
            [credential: value, "PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              \(selection),
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == "Custom/local-proxy/mini")
            }
    }

    @Test
    @MainActor
    func `Settings-style custom default wins over built-in credentials`() throws {
        try self.withIsolatedAgentEnvironment(
            [
                "OPENAI_API_KEY": "test-openai-key",
                "PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret",
            ],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "local-proxy/mini,ollama/llava:latest"
              },
              "agent": {
                "defaultModel": "mini"
              },
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == "Custom/local-proxy/mini")
            }
    }

    @Test
    @MainActor
    func `Ambiguous Settings-style custom default disables agent service`() throws {
        try self.withIsolatedAgentEnvironment(
            ["OPENAI_API_KEY": "test-openai-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "proxy-a/mini,proxy-b/mini"
              },
              "agent": {
                "defaultModel": "mini"
              },
              "customProviders": {
                "proxy-a": {
                  "name": "Proxy A",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "mini": {
                      "name": "Mini A",
                      "supportsVision": false,
                      "supportsTools": true
                    }
                  }
                },
                "proxy-b": {
                  "name": "Proxy B",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8318/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "mini": {
                      "name": "Mini B",
                      "supportsVision": false,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Environment provider list overrides ambiguous saved default`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_AI_PROVIDERS": "proxy-b/mini,proxy-a/mini"],
            configurationJSON: """
            {
              "agent": {
                "defaultModel": "mini"
              },
              "customProviders": {
                "proxy-a": {
                  "name": "Proxy A",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "mini": {
                      "name": "Mini A",
                      "supportsVision": false,
                      "supportsTools": true
                    }
                  }
                },
                "proxy-b": {
                  "name": "Proxy B",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8318/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "mini": {
                      "name": "Mini B",
                      "supportsVision": false,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModelSelection == "proxy-b/mini")
                #expect(agentService.defaultModel == "Custom/proxy-b/mini")
            }
    }

    @Test
    @MainActor
    func `Saved custom provider does not override built-in credentials`() throws {
        try self.withIsolatedAgentEnvironment(
            [
                "GEMINI_API_KEY": "test-gemini-key",
                "PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret",
            ],
            configurationJSON: """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "Display Name",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.google(.gemini35Flash).description)
            }
    }

    @Test
    @MainActor
    func `Non-tool custom provider does not initialize agent`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true,
                      "supportsTools": false
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Explicit custom provider list initializes default agent`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "local-proxy/mini"
              },
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == "Custom/local-proxy/mini")
            }
    }

    @Test
    @MainActor
    func `Missing custom default credentials fall back to available built-in`() throws {
        try self.withIsolatedAgentEnvironment(
            ["OPENAI_API_KEY": "test-openai-key"],
            configurationJSON: """
            {
              "agent": {
                "defaultModel": "local-proxy/mini"
              },
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_MISSING_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.openai(.gpt56Sol).description)
            }
    }

    @Test
    @MainActor
    func `MiniMax China only credentials initialize MiniMax China default agent`() throws {
        try self.withIsolatedAgentEnvironment(["MINIMAX_CN_API_KEY": "test-minimax-cn-key"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.minimaxCN(.m27).description)
        }
    }

    @Test
    @MainActor
    func `Unavailable custom alias does not fall through to hosted provider`() throws {
        try self.withIsolatedAgentEnvironment(
            ["X_AI_API_KEY": "test-xai-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "xai/mini"
              },
              "customProviders": {
                "xai": {
                  "name": "Custom xAI Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_MISSING_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "Proxy Mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Generated custom provider selection does not fall through to shadowed hosted provider`() throws {
        try self.withIsolatedAgentEnvironment(
            ["X_AI_API_KEY": "test-xai-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "xai/mini,ollama/llava:latest"
              },
              "agent": {
                "defaultModel": "xai/mini"
              },
              "customProviders": {
                "xai": {
                  "name": "Custom xAI Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_MISSING_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "Proxy Mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `MiniMax China configured default can reuse shared MiniMax key`() throws {
        try self.withIsolatedAgentEnvironment(
            ["MINIMAX_API_KEY": "test-minimax-key"],
            configurationJSON: """
            {
              "agent": {
                "defaultModel": "minimax-cn/MiniMax-M2.7"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.minimaxCN(.m27).description)
            }
    }

    @Test
    @MainActor
    func `Generated default model does not block Gemini default agent`() throws {
        try self.withIsolatedAgentEnvironment(
            ["GEMINI_API_KEY": "test-gemini-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "anthropic/claude-opus-4-7,ollama/llava:latest"
              },
              "agent": {
                "defaultModel": "claude-opus-4-7"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.google(.gemini35Flash).description)
            }
    }

    @Test
    @MainActor
    func `Generated default model does not block MiniMax default agent`() throws {
        try self.withIsolatedAgentEnvironment(
            ["MINIMAX_API_KEY": "test-minimax-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "anthropic/claude-opus-4-7,ollama/llava:latest"
              },
              "agent": {
                "defaultModel": "claude-opus-4-7"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.minimax(.m27).description)
            }
    }

    @Test
    @MainActor
    func `Explicit environment provider list does not fall back to unrelated credentials`() throws {
        try self.withIsolatedAgentEnvironment([
            "PEEKABOO_AI_PROVIDERS": "openai/gpt-5.5",
            "GEMINI_API_KEY": "test-gemini-key",
        ]) {
            let services = self.makeServices()

            #expect(services.agent == nil)
        }
    }

    @Test
    @MainActor
    func `Empty environment provider list does not block available credentials`() throws {
        try self.withIsolatedAgentEnvironment([
            "PEEKABOO_AI_PROVIDERS": "   ",
            "GEMINI_API_KEY": "test-gemini-key",
        ]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.google(.gemini35Flash).description)
        }
    }

    @Test
    @MainActor
    func `Explicit config provider list does not fall back to unrelated credentials`() throws {
        try self.withIsolatedAgentEnvironment(
            ["GEMINI_API_KEY": "test-gemini-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "openai/gpt-5.5"
              },
              "agent": {
                "defaultModel": "gpt-5.5"
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Explicit provider list does not fall back to custom default`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "openai/gpt-5.5"
              },
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "gpt-5.5-mini",
                      "supportsVision": true,
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Configured Ollama provider initializes local default agent`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "ollama/llama3.3"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.ollama(.llama33).description)
        }
    }

    @Test
    @MainActor
    func `Unhandled hosted provider does not borrow unrelated credentials`() throws {
        try self.withIsolatedAgentEnvironment(
            ["GEMINI_API_KEY": "test-gemini-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "mistral/mistral-large-latest"
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }

    @Test
    @MainActor
    func `Explicit provider list initializes server-redirected Grok model`() throws {
        try self.withIsolatedAgentEnvironment(
            ["X_AI_API_KEY": "test-xai-key"],
            configurationJSON: """
            {
              "aiProviders": {
                "providers": "xai/grok-code-fast-1"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.grok(.custom("grok-code-fast-1")).description)
            }
    }

    @Test
    @MainActor
    func `Bare Ollama provider initializes local default agent`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "ollama"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.ollama(.llama33).description)
        }
    }

    @Test
    @MainActor
    func `Configured Ollama vision fallback does not initialize agent`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "ollama/llava:latest"]) {
            let services = self.makeServices()

            #expect(services.agent == nil)
        }
    }

    @Test
    @MainActor
    func `Agent skips vision-only provider before tool-capable provider`() throws {
        try self.withIsolatedAgentEnvironment([
            "PEEKABOO_AI_PROVIDERS": "ollama/qwen2.5vl:latest,anthropic/claude-sonnet-4-5-20250929",
            "ANTHROPIC_API_KEY": "test-anthropic-key",
        ]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.anthropic(.sonnet45).description)
        }
    }

    @Test
    @MainActor
    func `Configured Ollama provider tolerates comma whitespace`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "openai/gpt-5.5, ollama/llama3.3"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.ollama(.llama33).description)
        }
    }

    @Test
    @MainActor
    func `Configured LM Studio provider initializes local default agent`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "lmstudio/openai/gpt-oss-120b"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.lmstudio(.gptOSS120B).description)
            #expect(agentService.defaultModelSelection == "lmstudio/openai/gpt-oss-120b")
        }
    }

    @Test
    @MainActor
    func `Default model selection preserves OpenRouter provider identity`() throws {
        let agentService = try PeekabooAgentService(
            services: self.makeServices(),
            defaultModel: .openRouter(modelId: "openai/gpt-oss-120b"))

        #expect(agentService.defaultModelSelection == "openrouter/openai/gpt-oss-120b")
    }

    @Test
    @MainActor
    func `Hyphenated LM Studio provider matches unqualified configured default`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_AI_PROVIDERS": "lm-studio/openai/gpt-oss-120b"],
            configurationJSON: """
            {
              "agent": {
                "defaultModel": "openai/gpt-oss-120b"
              }
            }
            """) {
                let services = self.makeServices()
                let agentService = try #require(services.agent as? PeekabooAgentService)

                #expect(agentService.defaultModel == LanguageModel.lmstudio(.gptOSS120B).description)
            }
    }

    @Test
    @MainActor
    func `Bare LM Studio provider initializes local default agent`() throws {
        try self.withIsolatedAgentEnvironment(["PEEKABOO_AI_PROVIDERS": "lmstudio"]) {
            let services = self.makeServices()
            let agentService = try #require(services.agent as? PeekabooAgentService)

            #expect(agentService.defaultModel == LanguageModel.lmstudio(.gptOSS120B).description)
        }
    }

    @Test
    @MainActor
    func `Custom default model initialization`() throws {
        let mockServices = self.makeServices()
        let customModel = LanguageModel.openai(.gpt55)
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: customModel)

        #expect(agentService.defaultModel == customModel.description)
    }

    @Test
    @MainActor
    func `Resume rejects stored custom model without tool support`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "text-proxy": {
                  "name": "Text Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "text-only": {
                      "name": "Text only",
                      "supportsTools": false
                    }
                  }
                }
              }
            }
            """) {
                let sessionStore = try IsolatedAgentSessionStore()
                defer { sessionStore.cleanup() }
                let service = try PeekabooAgentService(
                    services: self.makeServices(),
                    defaultModel: .openai(.gpt55),
                    sessionManager: sessionStore.manager)
                let configured = try #require(service.resolveConfiguredModel("text-proxy/text-only"))
                let identity = service.persistedModelIdentity(for: configured)
                let selection = try #require(identity.selection)
                let endpointIdentity = try #require(identity.endpointIdentity)
                let providerIdentity = try #require(identity.providerIdentity)
                #expect(!configured.supportsTools)
                let now = Date()
                let session = AgentSession(
                    id: "resume-text-only-\(UUID().uuidString)",
                    modelName: identity.displayName,
                    modelSelection: selection,
                    modelEndpointIdentity: endpointIdentity,
                    modelProviderIdentity: providerIdentity,
                    messages: [.system("Test system prompt"), .user("Test task")],
                    metadata: SessionMetadata(),
                    createdAt: now,
                    updatedAt: now)

                #expect(throws: PeekabooError.self) {
                    _ = try service.resolveContinuationModel(explicitModel: nil, session: session)
                }
            }
    }

    @Test
    @MainActor
    func `Stored custom provider model round trips without credentials`() throws {
        try self.withIsolatedAgentEnvironment(
            ["PEEKABOO_CUSTOM_PROVIDER_KEY": "resolved-secret"],
            configurationJSON: """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "test-key"
                  },
                  "models": {
                    "mini": {
                      "name": "Mini",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let sessionStore = try IsolatedAgentSessionStore()
                defer { sessionStore.cleanup() }
                let service = try PeekabooAgentService(
                    services: self.makeServices(),
                    defaultModel: .openai(.gpt55),
                    sessionManager: sessionStore.manager)
                let configured = try #require(service.resolveConfiguredModel("local-proxy/mini"))
                let identity = service.persistedModelIdentity(for: configured)
                let selection = try #require(identity.selection)
                let now = Date()
                let session = AgentSession(
                    id: "resume-custom-\(UUID().uuidString)",
                    modelName: identity.displayName,
                    modelSelection: selection,
                    modelEndpointIdentity: identity.endpointIdentity,
                    modelProviderIdentity: identity.providerIdentity,
                    messages: [.system("Test system prompt"), .user("Test task")],
                    metadata: SessionMetadata(),
                    createdAt: now,
                    updatedAt: now)

                let resolved = try service.resolveContinuationModel(explicitModel: nil, session: session)

                #expect(selection == "local-proxy/mini")
                #expect(!selection.contains("resolved-secret"))
                #expect(resolved.modelId == configured.modelId)
            }
    }

    private func withIsolatedAgentEnvironment(
        _ overrides: [String: String],
        configurationJSON: String? = nil,
        body: () throws -> Void) throws
    {
        let keys = [
            "PEEKABOO_CONFIG_DIR",
            "PEEKABOO_CONFIG_DISABLE_MIGRATION",
            "PEEKABOO_AI_PROVIDERS",
            "OPENAI_API_KEY",
            "ANTHROPIC_API_KEY",
            "GEMINI_API_KEY",
            "GOOGLE_API_KEY",
            "X_AI_API_KEY",
            "XAI_API_KEY",
            "GROK_API_KEY",
            "PEEKABOO_CUSTOM_PROVIDER_KEY",
            "PEEKABOO_MISSING_PROVIDER_KEY",
            "MINIMAX_API_KEY",
            "MINIMAX_CN_API_KEY",
            "MOONSHOT_API_KEY",
            "KIMI_API_KEY",
            "PEEKABOO_OLLAMA_BASE_URL",
            "OLLAMA_BASE_URL",
        ]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, getenv(key).map { String(cString: $0) })
        })
        defer {
            for key in keys {
                if case let value?? = previous[key] {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
            TachikomaConfiguration.current.removeAPIKey(for: .grok)
            ConfigurationManager.shared.resetForTesting()
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-agent-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        if let configurationJSON {
            try configurationJSON.write(
                to: tempDir.appendingPathComponent("config.json"),
                atomically: true,
                encoding: .utf8)
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        setenv("PEEKABOO_CONFIG_DIR", tempDir.path, 1)
        setenv("PEEKABOO_CONFIG_DISABLE_MIGRATION", "1", 1)
        unsetenv("PEEKABOO_AI_PROVIDERS")
        unsetenv("OPENAI_API_KEY")
        unsetenv("ANTHROPIC_API_KEY")
        unsetenv("GEMINI_API_KEY")
        unsetenv("GOOGLE_API_KEY")
        unsetenv("X_AI_API_KEY")
        unsetenv("XAI_API_KEY")
        unsetenv("GROK_API_KEY")
        unsetenv("PEEKABOO_CUSTOM_PROVIDER_KEY")
        unsetenv("PEEKABOO_MISSING_PROVIDER_KEY")
        unsetenv("MINIMAX_API_KEY")
        unsetenv("MINIMAX_CN_API_KEY")
        unsetenv("MOONSHOT_API_KEY")
        unsetenv("KIMI_API_KEY")
        unsetenv("PEEKABOO_OLLAMA_BASE_URL")
        unsetenv("OLLAMA_BASE_URL")
        TachikomaConfiguration.current.removeAPIKey(for: .grok)
        for (key, value) in overrides {
            setenv(key, value, 1)
        }
        ConfigurationManager.shared.resetForTesting()

        try body()
    }

    private func withIsolatedAgentEnvironment(
        _ overrides: [String: String],
        configurationJSON: String? = nil,
        body: () async throws -> Void) async throws
    {
        let keys = [
            "PEEKABOO_CONFIG_DIR",
            "PEEKABOO_CONFIG_DISABLE_MIGRATION",
            "PEEKABOO_AI_PROVIDERS",
            "OPENAI_API_KEY",
            "ANTHROPIC_API_KEY",
            "GEMINI_API_KEY",
            "GOOGLE_API_KEY",
            "X_AI_API_KEY",
            "XAI_API_KEY",
            "GROK_API_KEY",
            "PEEKABOO_CUSTOM_PROVIDER_KEY",
            "PEEKABOO_MISSING_PROVIDER_KEY",
            "MINIMAX_API_KEY",
            "MINIMAX_CN_API_KEY",
            "MOONSHOT_API_KEY",
            "KIMI_API_KEY",
            "PEEKABOO_OLLAMA_BASE_URL",
            "OLLAMA_BASE_URL",
        ]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, getenv(key).map { String(cString: $0) })
        })
        defer {
            for key in keys {
                if case let value?? = previous[key] {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
            TachikomaConfiguration.current.removeAPIKey(for: .grok)
            ConfigurationManager.shared.resetForTesting()
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-agent-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        if let configurationJSON {
            try configurationJSON.write(
                to: tempDir.appendingPathComponent("config.json"),
                atomically: true,
                encoding: .utf8)
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        setenv("PEEKABOO_CONFIG_DIR", tempDir.path, 1)
        setenv("PEEKABOO_CONFIG_DISABLE_MIGRATION", "1", 1)
        unsetenv("PEEKABOO_AI_PROVIDERS")
        unsetenv("OPENAI_API_KEY")
        unsetenv("ANTHROPIC_API_KEY")
        unsetenv("GEMINI_API_KEY")
        unsetenv("GOOGLE_API_KEY")
        unsetenv("X_AI_API_KEY")
        unsetenv("XAI_API_KEY")
        unsetenv("GROK_API_KEY")
        unsetenv("PEEKABOO_CUSTOM_PROVIDER_KEY")
        unsetenv("PEEKABOO_MISSING_PROVIDER_KEY")
        unsetenv("MINIMAX_API_KEY")
        unsetenv("MINIMAX_CN_API_KEY")
        unsetenv("MOONSHOT_API_KEY")
        unsetenv("KIMI_API_KEY")
        unsetenv("PEEKABOO_OLLAMA_BASE_URL")
        unsetenv("OLLAMA_BASE_URL")
        for (key, value) in overrides {
            setenv(key, value, 1)
        }
        ConfigurationManager.shared.resetForTesting()
        defer { ConfigurationManager.shared.resetForTesting() }

        try await body()
    }
}

extension PeekabooAgentServiceTests {
    @Test
    @MainActor
    func `Model parameter precedence in executeTask`() async throws {
        let mockServices = self.makeServices()
        let defaultModel = LanguageModel.anthropic(.opus47)
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: defaultModel)

        let eventDelegate = MockEventDelegate()

        let customModel = LanguageModel.openai(.gpt55)

        do {
            let result = try await agentService.executeTask(
                "test task",
                maxSteps: 1,
                sessionId: nil,
                model: customModel,
                eventDelegate: eventDelegate)

            #expect(result.metadata.modelName == customModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Model parameter falls back to default when nil`() async throws {
        let mockServices = self.makeServices()
        let defaultModel = LanguageModel.anthropic(.opus47)
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: defaultModel)

        let eventDelegate = MockEventDelegate()

        do {
            let result = try await agentService.executeTask(
                "test task",
                maxSteps: 1,
                sessionId: nil,
                model: nil, // Should fall back to default
                eventDelegate: eventDelegate)

            #expect(result.metadata.modelName == defaultModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Streaming execution respects model parameter`() async throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        let customModel = LanguageModel.openai(.gpt55)
        _ = MockEventDelegate()

        do {
            let result = try await agentService.executeTaskStreaming(
                "test task",
                sessionId: nil,
                model: customModel)
            { _ in
            }

            #expect(result.metadata.modelName == customModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Resume session respects model parameter`() async throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        let customModel = LanguageModel.anthropic(.opus47)

        do {
            let result = try await agentService.resumeSession(
                sessionId: "test-session-id",
                model: customModel,
                eventDelegate: nil)

            #expect(result.metadata.modelName == customModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Dry run execution reports requested model`() async throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: .anthropic(.opus47))

        let result = try await agentService.executeTask(
            "describe state",
            maxSteps: 1,
            sessionId: nil,
            model: .openai(.gpt55),
            dryRun: true,
            eventDelegate: nil)

        #expect(result.metadata.modelName == LanguageModel.openai(.gpt55).description)
        #expect(result.content.contains("Dry run"))
    }

    @Test
    @MainActor
    func `Dry run metadata omits compatible endpoint credentials`() async throws {
        let sessionStore = try IsolatedAgentSessionStore()
        defer { sessionStore.cleanup() }
        let compatibleModel = LanguageModel.openaiCompatible(
            modelId: "private-model",
            baseURL: "https://agent-user:pw-value@example.invalid/v1?marker=query-value#fragment-value")
        let agentService = try PeekabooAgentService(
            services: self.makeServices(),
            defaultModel: compatibleModel,
            sessionManager: sessionStore.manager)

        let taskResult = try await agentService.executeTask(
            "describe state",
            maxSteps: 1,
            model: compatibleModel,
            dryRun: true,
            eventDelegate: nil)
        let audioResult = try await agentService.executeTaskWithAudio(
            audioContent: AudioContent(duration: 1, transcript: "describe audio"),
            maxSteps: 1,
            dryRun: true,
            eventDelegate: nil)

        #expect(taskResult.metadata.modelName == "OpenAI-Compatible/private-model")
        #expect(audioResult.metadata.modelName == "OpenAI-Compatible/private-model")
        #expect(!taskResult.metadata.modelName.contains("pw-value"))
        #expect(!taskResult.metadata.modelName.contains("query-value"))
        #expect(!audioResult.metadata.modelName.contains("pw-value"))
        #expect(!audioResult.metadata.modelName.contains("query-value"))
    }
}

extension PeekabooAgentServiceTests {
    @Test(arguments: [
        #""agent": { "defaultModel": "openai/gpt-5.5" }"#,
        #""aiProviders": { "providers": "openai/gpt-5.5" }"#,
    ])
    @MainActor
    func `Unknown model on shadowing custom provider does not use hosted fallback`(selection: String) throws {
        try self.withIsolatedAgentEnvironment(
            [
                "OPENAI_API_KEY": "hosted-openai-key",
                "PEEKABOO_CUSTOM_PROVIDER_KEY": "custom-secret",
            ],
            configurationJSON: """
            {
              \(selection),
              "customProviders": {
                "openai": {
                  "name": "Custom OpenAI Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PEEKABOO_CUSTOM_PROVIDER_KEY}"
                  },
                  "models": {
                    "mini": {
                      "name": "Proxy Mini",
                      "supportsTools": true
                    }
                  }
                }
              }
            }
            """) {
                let services = self.makeServices()

                #expect(services.agent == nil)
            }
    }
}

struct PeekabooAgentResumeTests {
    @Test
    @MainActor
    func `Resume session respects max steps`() async throws {
        let provider = StepCountingProvider()
        let configuration = TachikomaConfiguration(loadFromEnvironment: false)
        configuration.setProviderFactoryOverride { _, _ in provider }

        let previousConfiguration = TachikomaConfiguration.default
        TachikomaConfiguration.default = configuration
        defer {
            TachikomaConfiguration.default = previousConfiguration
        }

        let sessionStore = try IsolatedAgentSessionStore()
        defer { sessionStore.cleanup() }
        let agentService = try PeekabooAgentService(
            services: PeekabooServices(),
            defaultModel: .openai(.gpt55),
            sessionManager: sessionStore.manager)
        let sessionId = "resume-max-steps-\(UUID().uuidString)"
        let now = Date()
        try agentService.sessionManager.saveSession(AgentSession(
            id: sessionId,
            modelName: LanguageModel.openai(.gpt55).description,
            messages: [
                .system("Test system prompt"),
                .user("Test task"),
            ],
            metadata: SessionMetadata(),
            createdAt: now,
            updatedAt: now))

        let thrownError = await #expect(throws: PeekabooAgentService.AgentStepLimitExceededError.self) {
            _ = try await agentService.resumeSession(
                sessionId: sessionId,
                model: .openai(.gpt55),
                maxSteps: 1,
                enhancementOptions: nil)
        }
        let error = try #require(thrownError)

        #expect(provider.requestCount == 1)
        #expect(error.sessionId == sessionId)
        let loadedSession = try await agentService.getSessionInfo(sessionId: sessionId)
        #expect(loadedSession?.metadata.customData["status"] == "max_steps_exhausted")
        #expect(loadedSession?.messages.contains { message in
            message.content.contains { part in
                if case .toolResult = part {
                    true
                } else {
                    false
                }
            }
        } == true)
        try await agentService.deleteSession(id: sessionId)
    }
}

private final class StepCountingProvider: ModelProvider, @unchecked Sendable {
    let modelId = "step-counting-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var _requestCount = 0

    var requestCount: Int {
        self.lock.withLock { self._requestCount }
    }

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        let requestCount = self.lock.withLock {
            self._requestCount += 1
            return self._requestCount
        }
        return ProviderResponse(
            text: "step \(requestCount)",
            finishReason: .toolCalls,
            toolCalls: [
                AgentToolCall(
                    id: "missing-tool-\(requestCount)",
                    name: "missing_test_tool",
                    arguments: [:]),
            ])
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let response = try await self.generateText(request: request)
        return AsyncThrowingStream { continuation in
            continuation.yield(TextStreamDelta(type: .textDelta, content: response.text))
            continuation.yield(TextStreamDelta(type: .done))
            continuation.finish()
        }
    }
}

private final class ConfigurableReasoningReplayProvider: ModelProvider, @unchecked Sendable {
    let modelId: String
    let baseURL: String?
    let apiKey: String? = nil
    let capabilities: ModelCapabilities
    private let reasoningText: String
    private let reasoningSignature: String

    private let lock = NSLock()
    private var requestCount = 0
    private var capturedSecondRequestMessages: [ModelMessage]?

    init(
        modelId: String = "reasoning-replay-provider",
        baseURL: String? = nil,
        maxOutputTokens: Int = 4096,
        reasoningText: String = "signed fable thinking",
        reasoningSignature: String = "sig-fable")
    {
        self.modelId = modelId
        self.baseURL = baseURL
        self.capabilities = ModelCapabilities(maxOutputTokens: maxOutputTokens)
        self.reasoningText = reasoningText
        self.reasoningSignature = reasoningSignature
    }

    var secondRequestMessages: [ModelMessage]? {
        self.lock.withLock { self.capturedSecondRequestMessages }
    }

    func generateText(request: ProviderRequest) async throws -> ProviderResponse {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            if self.requestCount == 2 {
                self.capturedSecondRequestMessages = request.messages
            }
            return self.requestCount
        }

        if requestNumber == 1 {
            return ProviderResponse(
                text: "",
                finishReason: .toolCalls,
                toolCalls: [
                    AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:]),
                ],
                reasoning: [
                    ProviderReasoningBlock(
                        text: self.reasoningText,
                        signature: self.reasoningSignature,
                        type: "thinking"),
                ],
                assistantMessages: [
                    ModelMessage(role: .assistant, content: [
                        .toolCall(AgentToolCall(
                            id: "missing-tool",
                            name: "missing_test_tool",
                            arguments: [:])),
                    ]),
                ])
        }

        return ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let response = try await self.generateText(request: request)
        return AsyncThrowingStream { continuation in
            if !response.text.isEmpty {
                continuation.yield(.text(response.text))
            }
            continuation.yield(.done(finishReason: response.finishReason))
            continuation.finish()
        }
    }
}

private final class StreamingReasoningReplayProvider: ModelProvider, @unchecked Sendable {
    let modelId: String
    let baseURL: String?
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var requestCount = 0
    private var capturedSecondRequestMessages: [ModelMessage]?

    var secondRequestMessages: [ModelMessage]? {
        self.lock.withLock { self.capturedSecondRequestMessages }
    }

    init(
        modelId: String = "streaming-reasoning-replay-provider",
        baseURL: String? = nil)
    {
        self.modelId = modelId
        self.baseURL = baseURL
    }

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            if self.requestCount == 2 {
                self.capturedSecondRequestMessages = request.messages
            }
            return self.requestCount
        }

        return AsyncThrowingStream { continuation in
            if requestNumber == 1 {
                continuation.yield(.reasoning("streamed signed thinking one", type: "thinking"))
                continuation.yield(.reasoning("", signature: "sig-stream-one", type: "thinking"))
                continuation.yield(.reasoning("streamed signed thinking two", type: "thinking"))
                continuation.yield(.reasoning("", signature: "sig-stream-two", type: "thinking"))
                continuation.yield(TextStreamDelta(
                    type: .toolCall,
                    toolCall: AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:])))
                continuation.yield(.done(finishReason: .toolCalls))
            } else {
                continuation.yield(.text("done"))
                continuation.yield(.done(finishReason: .stop))
            }
            continuation.finish()
        }
    }
}

private final class IncrementalToolStreamProvider: ModelProvider, @unchecked Sendable {
    let modelId = "incremental-tool-stream-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var requestCount = 0

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request _: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            return self.requestCount
        }

        return AsyncThrowingStream { continuation in
            if requestNumber == 1 {
                continuation.yield(.text("before tool"))
                continuation.yield(TextStreamDelta(
                    type: .toolCall,
                    toolCall: AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:])))
                continuation.yield(.done(finishReason: .toolCalls))
            } else {
                continuation.yield(.text("done"))
                continuation.yield(.done(finishReason: .stop))
            }
            continuation.finish()
        }
    }
}

private final class NativeReasoningOnlyProvider: ModelProvider, @unchecked Sendable {
    let modelId = "native-reasoning-only-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        ProviderResponse(
            text: "",
            finishReason: .stop,
            assistantMessages: [
                ModelMessage(
                    role: .assistant,
                    content: [.text("native thinking only")],
                    channel: .thinking,
                    metadata: .init(customData: [
                        "anthropic.thinking.type": "thinking",
                        "anthropic.thinking.model": "claude-fable-5",
                        "anthropic.thinking.signature": "sig-native",
                        "tachikoma.reasoning.provider": "anthropic",
                        "tachikoma.reasoning.model": "claude-fable-5",
                        "tachikoma.reasoning.base_url": "sha256:test",
                    ])),
            ])
    }

    func streamText(request _: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.reasoning("streamed native thinking", signature: "sig-native-stream", type: "thinking"))
            continuation.yield(.done(finishReason: .stop))
            continuation.finish()
        }
    }
}

private struct AnthropicIdentityProvider: PeekabooCustomProviderIdentityProviding {
    let wrapped: any ModelProvider
    let providerTypeIdentity = "anthropic"
    var providerID: String {
        ProviderParser.parse(self.modelId)?.provider ?? ""
    }

    var resolvedModelID: String {
        ProviderParser.parse(self.modelId)?.model ?? self.modelId
    }

    var modelId: String {
        self.wrapped.modelId
    }

    var baseURL: String? {
        self.wrapped.baseURL
    }

    var apiKey: String? {
        nil
    }

    var capabilities: ModelCapabilities {
        self.wrapped.capabilities
    }

    func generateText(request: ProviderRequest) async throws -> ProviderResponse {
        try await self.wrapped.generateText(request: request)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        try await self.wrapped.streamText(request: request)
    }
}

private final class CapturingRequestProvider: ModelProvider, @unchecked Sendable {
    let modelId: String
    let baseURL: String?
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var streamed = false

    var didStream: Bool {
        self.lock.withLock { self.streamed }
    }

    private var capturedFirstRequestMessages: [ModelMessage]?

    init(modelId: String = "capturing-request-provider", baseURL: String? = nil) {
        self.modelId = modelId
        self.baseURL = baseURL
    }

    var firstRequestMessages: [ModelMessage]? {
        self.lock.withLock { self.capturedFirstRequestMessages }
    }

    func generateText(request: ProviderRequest) async throws -> ProviderResponse {
        self.captureFirstRequest(request)
        return ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        self.lock.withLock { self.streamed = true }
        self.captureFirstRequest(request)
        return AsyncThrowingStream { continuation in
            continuation.yield(.text("done"))
            continuation.yield(.done(finishReason: .stop))
            continuation.finish()
        }
    }

    private func captureFirstRequest(_ request: ProviderRequest) {
        self.lock.withLock {
            if self.capturedFirstRequestMessages == nil {
                self.capturedFirstRequestMessages = request.messages
            }
        }
    }
}

private final class RepeatedTextReasoningProvider: ModelProvider, @unchecked Sendable {
    let modelId = "repeated-text-reasoning-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var requestCount = 0

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            return self.requestCount
        }

        if requestNumber == 1 {
            return ProviderResponse(
                text: "Done",
                finishReason: .toolCalls,
                toolCalls: [
                    AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:]),
                ])
        }

        return ProviderResponse(
            text: "Done",
            finishReason: .stop,
            reasoning: [
                ProviderReasoningBlock(
                    text: "second response thinking",
                    signature: "sig-repeat",
                    type: "thinking"),
            ])
    }

    func streamText(request _: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("Done"))
            continuation.yield(.done(finishReason: .stop))
            continuation.finish()
        }
    }
}

private final class ContentFilterProvider: ModelProvider, @unchecked Sendable {
    let modelId: String
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()
    private let text: String
    private let toolCall: AgentToolCall?

    init(
        modelId: String = "content-filter-provider",
        text: String = "blocked partial text",
        toolCall: AgentToolCall? = nil)
    {
        self.modelId = modelId
        self.text = text
        self.toolCall = toolCall
    }

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        ProviderResponse(
            text: self.text,
            finishReason: .contentFilter,
            toolCalls: self.toolCall.map { [$0] })
    }

    func streamText(request _: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text(self.text))
            if let toolCall = self.toolCall {
                continuation.yield(TextStreamDelta(type: .toolCall, toolCall: toolCall))
            }
            continuation.yield(.done(finishReason: .contentFilter))
            continuation.finish()
        }
    }
}

private final class PlanningTextStreamProvider: ModelProvider, @unchecked Sendable {
    let modelId = "planning-text-stream-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()
    private let text: String

    init(text: String) {
        self.text = text
    }

    func generateText(request _: ProviderRequest) async throws -> ProviderResponse {
        ProviderResponse(
            text: self.text,
            finishReason: .stop)
    }

    func streamText(request _: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text(self.text))
            continuation.yield(.done(finishReason: .stop))
            continuation.finish()
        }
    }
}

private final class OpenRouterReasoningReplayProvider: ModelProvider, @unchecked Sendable {
    let modelId = "openrouter-reasoning-replay-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var requestCount = 0
    private var capturedSecondRequestMessages: [ModelMessage]?

    var secondRequestMessages: [ModelMessage]? {
        self.lock.withLock { self.capturedSecondRequestMessages }
    }

    func generateText(request: ProviderRequest) async throws -> ProviderResponse {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            if self.requestCount == 2 {
                self.capturedSecondRequestMessages = request.messages
            }
            return self.requestCount
        }

        if requestNumber == 1 {
            return ProviderResponse(
                text: "",
                finishReason: .toolCalls,
                toolCalls: [
                    AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:]),
                ],
                reasoning: [
                    ProviderReasoningBlock(
                        text: "raw openrouter thinking",
                        type: "openrouter_reasoning",
                        rawJSON: #"{"type":"reasoning"}"#),
                ])
        }

        return ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let response = try await self.generateText(request: request)
        return AsyncThrowingStream { continuation in
            if !response.text.isEmpty {
                continuation.yield(.text(response.text))
            }
            continuation.yield(.done(finishReason: response.finishReason))
            continuation.finish()
        }
    }
}

private final class KimiReasoningReplayProvider: ModelProvider, @unchecked Sendable {
    let modelId = "kimi-reasoning-replay-provider"
    let baseURL: String? = nil
    let apiKey: String? = nil
    let capabilities = ModelCapabilities()

    private let lock = NSLock()
    private var requestCount = 0
    private var capturedSecondRequestMessages: [ModelMessage]?

    var secondRequestMessages: [ModelMessage]? {
        self.lock.withLock { self.capturedSecondRequestMessages }
    }

    func generateText(request: ProviderRequest) async throws -> ProviderResponse {
        let requestNumber = self.lock.withLock {
            self.requestCount += 1
            if self.requestCount == 2 {
                self.capturedSecondRequestMessages = request.messages
            }
            return self.requestCount
        }

        if requestNumber == 1 {
            return ProviderResponse(
                text: "",
                finishReason: .toolCalls,
                toolCalls: [
                    AgentToolCall(
                        id: "missing-tool",
                        name: "missing_test_tool",
                        arguments: [:]),
                ],
                reasoning: [
                    ProviderReasoningBlock(
                        text: "native Kimi thought",
                        type: "kimi_reasoning_content"),
                ])
        }

        return ProviderResponse(text: "done", finishReason: .stop)
    }

    func streamText(request: ProviderRequest) async throws -> AsyncThrowingStream<TextStreamDelta, any Error> {
        let response = try await self.generateText(request: request)
        return AsyncThrowingStream { continuation in
            if !response.text.isEmpty {
                continuation.yield(.text(response.text))
            }
            continuation.yield(.done(finishReason: response.finishReason))
            continuation.finish()
        }
    }
}

@MainActor
private final class CapturingAgentEventDelegate: AgentEventDelegate {
    private(set) var events: [AgentEvent] = []

    func agentDidEmitEvent(_ event: AgentEvent) {
        self.events.append(event)
    }
}

extension [AgentEvent] {
    fileprivate func containsAssistantMessage(_ expected: String) -> Bool {
        self.contains { event in
            if case let .assistantMessage(content) = event {
                return content == expected
            }
            return false
        }
    }

    fileprivate func containsThinkingMessage(_ expected: String) -> Bool {
        self.contains { event in
            if case let .thinkingMessage(content) = event {
                return content == expected
            }
            return false
        }
    }

    fileprivate func firstIndexOfAssistantMessage(_ expected: String) -> Int? {
        self.firstIndex { event in
            if case let .assistantMessage(content) = event {
                return content == expected
            }
            return false
        }
    }

    fileprivate func firstIndexOfToolStart(_ expected: String) -> Int? {
        self.firstIndex { event in
            if case let .toolCallStarted(name, _) = event {
                return name == expected
            }
            return false
        }
    }

    fileprivate func firstIndexOfToolCompletion(_ expected: String) -> Int? {
        self.firstIndex { event in
            if case let .toolCallCompleted(name, _) = event {
                return name == expected
            }
            return false
        }
    }

    fileprivate func containsCompleted(summary expected: String) -> Bool {
        self.contains {
            if case let .completed(
                summary,
                _) = $0
            {
                summary == expected
            } else {
                false
            }
        }
    }
}

@MainActor
private class MockEventDelegate: AgentEventDelegate {
    var events: [AgentEvent] = []

    func agentDidEmitEvent(_ event: AgentEvent) {
        self.events.append(event)
    }
}

struct ModelSelectionExecutionPathTests {
    @MainActor
    private func makeServices() -> PeekabooServices {
        PeekabooServices()
    }

    @Test
    @MainActor
    func `executeWithStreaming uses provided model`() async throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        let customModel = LanguageModel.openai(.gpt55)
        let eventDelegate = MockEventDelegate()

        do {
            let result = try await agentService.executeTask(
                "test streaming execution",
                maxSteps: 1,
                sessionId: nil as String?,
                model: customModel,
                eventDelegate: eventDelegate)

            #expect(result.metadata.modelName == customModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `executeWithoutStreaming uses provided model`() async throws {
        let mockServices = self.makeServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        let customModel = LanguageModel.anthropic(.opus47)

        do {
            let result = try await agentService.executeTask(
                "test non-streaming execution",
                maxSteps: 1,
                sessionId: nil as String?,
                model: customModel,
                eventDelegate: nil as (any AgentEventDelegate)?)

            #expect(result.metadata.modelName == customModel.description)
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test
    @MainActor
    func `Model consistency across multiple calls`() async throws {
        let mockServices = PeekabooServices()
        let agentService = try PeekabooAgentService(services: mockServices)

        let models: [LanguageModel] = [
            .openai(.gpt55),
            .anthropic(.opus47),
        ]

        for model in models {
            do {
                let result = try await agentService.executeTask(
                    "test model \(model.description)",
                    maxSteps: 1,
                    sessionId: nil,
                    model: model,
                    eventDelegate: nil)

                #expect(result.metadata.modelName == model.description)
            } catch {
                #expect(!error.localizedDescription.isEmpty)
            }
        }
    }
}

struct ModelSelectionEdgeCasesTests {
    @Test
    @MainActor
    func `Dry run execution respects model parameter`() async throws {
        let mockServices = PeekabooServices()
        let defaultModel = LanguageModel.openai(.gpt55)
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: defaultModel)

        let result = try await agentService.executeTask(
            "dry run test",
            maxSteps: 1,
            dryRun: true,
            eventDelegate: nil)

        #expect(result.metadata.modelName == defaultModel.description)
        #expect(result.content.contains("Dry run completed"))
    }

    @Test
    @MainActor
    func `Audio task execution model handling`() async throws {
        let mockServices = PeekabooServices()
        let defaultModel = LanguageModel.openai(.gpt55)
        let agentService = try PeekabooAgentService(
            services: mockServices,
            defaultModel: defaultModel)

        let audioContent = AudioContent(
            duration: 5.0,
            transcript: "test audio transcript")

        let result = try await agentService.executeTaskWithAudio(
            audioContent: audioContent,
            maxSteps: 1,
            dryRun: true,
            eventDelegate: nil)

        #expect(result.metadata.modelName == defaultModel.description)
        #expect(result.content.contains("Dry run completed"))
        #expect(result.sessionId == nil)
        #expect(result.metadata.context["dry_run"] == "true")
        #expect(result.metadata.context["session_persistence"] == "disabled")
    }
}
