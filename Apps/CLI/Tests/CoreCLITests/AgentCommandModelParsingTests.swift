import Foundation
import PeekabooCore
import PeekabooFoundation
import Tachikoma
import Testing
@testable import PeekabooCLI

@Suite(.tags(.safe))
@MainActor
struct AgentCommandTests {
    @Test
    func `Resume without model uses persisted session selection`() throws {
        let latest = try AgentCommand.parse(["continue", "--resume"])
        let specific = try AgentCommand.parse([
            "continue",
            "--resume-session",
            "session-id",
        ])

        #expect(latest.shouldUsePersistedSessionModel(requestedModel: nil))
        #expect(specific.shouldUsePersistedSessionModel(requestedModel: nil))
    }

    @Test
    func `Explicit resume model still requires override preflight`() throws {
        let command = try AgentCommand.parse([
            "continue",
            "--resume-session",
            "session-id",
            "--model",
            "ollama/qwen3.5:9b",
        ])

        #expect(!command.shouldUsePersistedSessionModel(requestedModel: .ollama(.custom("qwen3.5:9b"))))
    }

    @Test
    func `Explicit OpenAI selections preserve their parsed model`() throws {
        let command = try AgentCommand.parse([])

        let selections: [(String, LanguageModel)] = [
            ("gpt-5.5", .openai(.gpt55)),
            ("gpt5.5", .openai(.gpt55)),
            ("gpt55", .openai(.gpt55)),
            ("gpt-5.5-mini", .openai(.gpt5Mini)),
            ("gpt-5.5-nano", .openai(.gpt5Nano)),
            ("gpt-5.4", .openai(.gpt54)),
            ("gpt5.4", .openai(.gpt54)),
            ("gpt54", .openai(.gpt54)),
            ("gpt-5.4-mini", .openai(.gpt54Mini)),
            ("gpt-5.4-nano", .openai(.gpt54Nano)),
            ("gpt-5", .openai(.gpt5)),
            ("gpt5", .openai(.gpt5)),
            ("gpt-5-pro", .openai(.gpt5Pro)),
            ("gpt-5-mini", .openai(.gpt5Mini)),
            ("gpt-5-nano", .openai(.gpt5Nano)),
            ("openai/gpt-5.5", .openai(.gpt55)),
            ("openai/gpt-5.4-mini", .openai(.gpt54Mini)),
            ("openai/gpt-5-pro", .openai(.gpt5Pro)),
        ]
        for (selection, expected) in selections {
            #expect(command.parseModelString(selection) == expected)
        }

        for selection in ["gpt", "openai", "openai/gpt", " GPT "] {
            #expect(command.parseModelString(selection) == .openai(.gpt56Sol))
        }

        #expect(command.parseModelString("gpt-5.1") == nil)
        #expect(command.parseModelString("gpt-5.2") == nil)
        #expect(command.parseModelString("gpt-4o") == nil)
        #expect(command.parseModelString("gpt-4o-mini") == nil)
        #expect(command.parseModelString("definitely-not-a-model") == nil)
    }

    @Test
    func `GPT-5_6 aliases preserve the selected tier`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("gpt-5.6") == .openai(.gpt56Sol))
        #expect(command.parseModelString("gpt-5.6-sol") == .openai(.gpt56Sol))
        #expect(command.parseModelString("gpt-5.6-terra") == .openai(.gpt56Terra))
        #expect(command.parseModelString("gpt-5.6-luna") == .openai(.gpt56Luna))
        #expect(command.parseModelString("gpt-5.6-mars") == nil)
    }

    @Test
    func `GPT-6 aliases preserve the selected tier`() throws {
        let command = try AgentCommand.parse([])
        #expect(command.parseModelString("gpt-6") == .openai(.gpt6Astra))
        #expect(command.parseModelString("gpt-6-astra") == .openai(.gpt6Astra))
        #expect(command.parseModelString("openai/gpt-6-sol") == .openai(.gpt6Sol))
        #expect(command.parseModelString("gpt6luna") == .openai(.gpt6Luna))
        #expect(command.parseModelString("gpt-6.1") == .openai(.gpt61Sol))
        #expect(command.parseModelString("openai/gpt-6.1-sol") == .openai(.gpt61Sol))
        #expect(command.parseModelString("gpt61sol") == .openai(.gpt61Sol))
        #expect(command.parseModelString("gpt-6.3-astra") == .openai(.gpt63Astra))
        #expect(command.parseModelString("openai/gpt-6.3-astra") == .openai(.gpt63Astra))
        #expect(command.parseModelString("gpt-6.2-astra") == .openai(.gpt62Astra))
        #expect(command.parseModelString("openai/gpt-6.2-astra") == .openai(.gpt62Astra))
        #expect(command.parseModelString("gpt-6.10-sol") == nil)
        #expect(command.parseModelString("gpt-6-terra") == nil)
    }

    @Test
    func `Supported Anthropic aliases parse current models`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("claude-opus-5") == .anthropic(.opus5))
        #expect(command.parseModelString("opus") == .anthropic(.opus5))
        #expect(command.parseModelString("claude-fable-5") == .anthropic(.fable5))
        #expect(command.parseModelString("fable") == .anthropic(.fable5))
        #expect(command.parseModelString("claude-sonnet-5") == .anthropic(.sonnet5))
        #expect(command.parseModelString("sonnet") == .anthropic(.sonnet5))
        #expect(command.parseModelString("claude-opus-4.8") == .anthropic(.opus48))
        #expect(command.parseModelString("claude-opus-4.7") == .anthropic(.opus47))
        #expect(command.parseModelString("claude-sonnet-4.6") == .anthropic(.sonnet46))
        #expect(command.parseModelString("claude-sonnet-4.5") == .anthropic(.sonnet45))
        #expect(command.parseModelString("Claude-Sonnet-4.5") == .anthropic(.sonnet45))
        #expect(command.parseModelString("claude") == .anthropic(.opus5))
        #expect(command.parseModelString("anthropic") == .anthropic(.opus5))
        #expect(command.parseModelString("claude-opus-4") == .anthropic(.opus4))
        #expect(command.parseModelString("claude-3-sonnet") == nil)
    }

    @Test
    func `Current and server-redirected Grok models are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("grok-4.3") == .grok(.grok43))
        #expect(command.parseModelString("xai/grok-4.3-latest") == .grok(.grok43))
        #expect(command.parseModelString("xai/grok-4.20-multi-agent-0309") == nil)
        #expect(command.parseModelString("grok-code-fast-1") == .grok(.custom("grok-code-fast-1")))
        #expect(command.parseModelString("xai/grok-code-fast-1") == .grok(.custom("grok-code-fast-1")))
        #expect(command.parseModelString("definitely-not-a-model") == nil)
    }

    @Test
    func `Local Ollama and LM Studio tool-capable models are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("ollama") == .ollama(.llama33))
        #expect(command.parseModelString("llama3.3") == .ollama(.llama33))
        #expect(command.parseModelString("ollama/llava") == nil)
        #expect(command.parseModelString("ollama/qwen2.5vl:3b") == nil)
        #expect(command.parseModelString("lmstudio") == .lmstudio(.gptOSS120B))
        #expect(command.parseModelString("lmstudio/openai/gpt-oss-120b") == .lmstudio(.gptOSS120B))
    }

    @Test
    @MainActor
    func `Tool-incapable models explain the tool requirement instead of claiming unsupported`() throws {
        // Missing tool support is distinct from an unrecognized model name.
        var command = try AgentCommand.parse([])
        command.model = "ollama/qwen2.5vl:3b"
        do {
            _ = try command.validatedModelSelection()
            Issue.record("expected a validation error for a tool-incapable model")
        } catch let error as PeekabooError {
            let message = error.localizedDescription
            #expect(message.contains("does not support tool calling"))
            #expect(message.contains("--analyze"))
            #expect(!message.contains("Allowed values"))
        }

        var unknown = try AgentCommand.parse([])
        unknown.model = "definitely-not-a-model-xyz"
        do {
            _ = try unknown.validatedModelSelection()
            Issue.record("expected a validation error for an unknown model")
        } catch let error as PeekabooError {
            #expect(error.localizedDescription.contains("Allowed values"))
        }
    }

    @Test
    @MainActor
    func `Configured custom model with tools disabled gives safe agent guidance`() throws {
        try self.withIsolatedConfiguration(
            """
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
                    "text-only": {
                      "name": "Text Only",
                      "supportsVision": false,
                      "supportsTools": false
                    }
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            var command = try AgentCommand.parse([])
            command.model = "local-proxy/text-only"

            do {
                _ = try command.validatedModelSelection(
                    configuration: PeekabooCore.ConfigurationManager.shared
                )
                Issue.record("expected a validation error for a configured tool-incapable model")
            } catch let error as PeekabooError {
                let message = error.localizedDescription
                #expect(message.contains("configured with supportsTools: false"))
                #expect(message.contains("requires tool calling"))
                #expect(!message.contains("Allowed values"))
                #expect(!message.contains("--analyze"))
            }
        }
    }

    @Test
    func `Current Gemini models are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("gemini-3.5-flash") == .google(.gemini35Flash))
        #expect(command.parseModelString("gemini-3.1-pro-preview") == .google(.gemini31ProPreview))
        #expect(command.parseModelString("gemini-3.1-flash-lite") == .google(.gemini31FlashLite))
        #expect(command.parseModelString("gemini-3-flash") == .google(.gemini3Flash))
        #expect(command.parseModelString("gemini") == .google(.gemini35Flash))
        #expect(command.parseModelString("gemini-2.5-pro") == .google(.gemini25Pro))
    }

    @Test
    func `Current MiniMax models are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("MiniMax-M2.7") == .minimax(.m27))
        #expect(command.parseModelString("minimax-m2.7-highspeed") == .minimax(.m27Highspeed))
        #expect(command.parseModelString("minimax") == .minimax(.m27))
        #expect(command.parseModelString("MiniMax-M3") == .minimax(.m3))
        #expect(command.parseModelString("minimax/MiniMax-M3") == .minimax(.m3))
        #expect(command.parseModelString("minimax/minimax-m3") == .minimax(.m3))
        #expect(command.parseModelString("minimax-cn/m2.7") == .minimaxCN(.m27))
        #expect(command.parseModelString("minimaxi/m2.7-highspeed") == .minimaxCN(.m27Highspeed))
        #expect(command.parseModelString("minimax-cn/MiniMax-M3") == .minimaxCN(.m3))
        #expect(command.parseModelString("minimax-cn/not-a-supported-model") == nil)
    }

    @Test
    func `Kimi (Moonshot) models are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("kimi/kimi-k2.6") == .kimi(.k26))
        #expect(command.parseModelString("kimi/kimi-k2.7-code") == .kimi(.k27Code))
        #expect(command.parseModelString("moonshot/kimi-k2.7-code-highspeed") == .kimi(.k27CodeHighspeed))
        #expect(command.parseModelString("kimi-k2.6") == .kimi(.k26))
        #expect(command.parseModelString("kimi/unknown-model") == nil)
    }

    @Test
    func `OpenRouter provider model IDs are accepted`() throws {
        let command = try AgentCommand.parse([])

        #expect(command
            .parseModelString("openrouter/xiaomi/mimo-v2.5-pro") == .openRouter(modelId: "xiaomi/mimo-v2.5-pro"))
        #expect(command.parseModelString("xiaomi/mimo-v2.5-pro") == .openRouter(modelId: "xiaomi/mimo-v2.5-pro"))
    }

    @Test
    func `Model string normalization trims whitespace`() throws {
        let command = try AgentCommand.parse([])

        #expect(command.parseModelString("  gpt-5  ") == .openai(.gpt5))
        #expect(command.parseModelString("\tgpt-5\n") == .openai(.gpt5))
        #expect(command.parseModelString(" claude-sonnet-4.5 ") == .anthropic(.sonnet45))
        #expect(command.parseModelString(" gemini-3-flash ") == .google(.gemini3Flash))
        #expect(command.parseModelString(" minimax-m2.7 ") == .minimax(.m27))
        #expect(command.parseModelString(" minimax-cn/m2.7 ") == .minimaxCN(.m27))
        #expect(command.parseModelString(" ollama/llama3.3 ") == .ollama(.llama33))
    }

    @Test
    @MainActor
    func `Configured custom provider model IDs are accepted`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PB_KEY}"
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
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let model = try #require(command.parseModelString(
                "local-proxy/mini",
                configuration: PeekabooCore.ConfigurationManager.shared
            ))

            #expect(model.modelId == "local-proxy/mini")
            #expect(model.supportsTools)
            if case let .custom(provider) = model {
                #expect(provider.apiKey == "resolved-value")
            } else {
                Issue.record("Expected custom provider model")
            }
        }
    }

    @Test
    @MainActor
    func `Unknown models do not escape custom provider shadows`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "customProviders": {
                "openai": {
                  "name": "Custom OpenAI",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PB_KEY}"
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
            """,
            environment: [
                "OPENAI_API_KEY": "hosted-key",
                "PB_KEY": "custom-key",
            ]
        ) {
            let command = try AgentCommand.parse([])
            let configuration = PeekabooCore.ConfigurationManager.shared

            #expect(command.parseModelString("openai/mini", configuration: configuration)?.modelId == "openai/mini")
            #expect(command.parseModelString("openai/gpt-5.5", configuration: configuration) == nil)
        }
    }

    @Test
    func `Implicit selection skips uncredentialed provider entries`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "aiProviders": {
                "providers": "openai/gpt-5.5,anthropic/claude-fable-5"
              }
            }
            """,
            environment: ["ANTHROPIC_API_KEY": "test-anthropic-key"]
        ) {
            let command = try AgentCommand.parse([])
            let service = PeekabooAIService(configuration: PeekabooCore.ConfigurationManager.shared)

            #expect(command.firstAvailableToolModel(from: service) == .anthropic(.fable5))
        }
    }

    @Test
    func `Implicit selection uses catalog-less configured custom default`() throws {
        try self.withIsolatedConfiguration(
            """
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
                    "apiKey": "${PB_KEY}"
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let service = PeekabooAIService(configuration: PeekabooCore.ConfigurationManager.shared)
            let model = try #require(command.configuredDefaultToolModel(
                from: service,
                configuration: PeekabooCore.ConfigurationManager.shared
            ))

            #expect(model.modelId == "local-proxy/mini")
            #expect(model.supportsTools)
        }
    }

    @Test
    func `Implicit custom default with tools disabled gives safe agent guidance`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "aiProviders": {
                "providers": "local-proxy/text-only,ollama/llava:latest"
              },
              "agent": {
                "defaultModel": "text-only"
              },
              "customProviders": {
                "local-proxy": {
                  "name": "Local Proxy",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PB_KEY}"
                  },
                  "models": {
                    "text-only": {
                      "name": "Text Only",
                      "supportsTools": false,
                      "supportsVision": false
                    }
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let configuration = PeekabooCore.ConfigurationManager.shared
            let service = PeekabooAIService(configuration: configuration)

            #expect(!configuration.hasExplicitAIProviderList())
            #expect(command
                .implicitToolModel(from: service, configuration: configuration, existingAgentModel: nil) == nil)
            let error = try #require(command.unavailableImplicitCustomModelToolCapabilityError(
                from: service,
                configuration: configuration
            ))
            let message = error.localizedDescription
            #expect(message.contains("local-proxy/text-only"))
            #expect(message.contains("configured with supportsTools: false"))
            #expect(message.contains("requires tool calling"))
            #expect(!message.contains("Allowed values"))
            #expect(!message.contains("--analyze"))
        }
    }

    @Test
    func `Ambiguous bare custom default refuses provider guess`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "aiProviders": {
                "providers": "proxy-a/text-only,proxy-b/text-only"
              },
              "agent": {
                "defaultModel": "text-only"
              },
              "customProviders": {
                "proxy-a": {
                  "name": "Proxy A",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8317/v1",
                    "apiKey": "${PB_KEY}"
                  },
                  "models": {
                    "text-only": {
                      "name": "Text Only A",
                      "supportsTools": false,
                      "supportsVision": false
                    }
                  }
                },
                "proxy-b": {
                  "name": "Proxy B",
                  "type": "openai",
                  "enabled": true,
                  "options": {
                    "baseURL": "http://localhost:8318/v1",
                    "apiKey": "${PB_KEY}"
                  },
                  "models": {
                    "text-only": {
                      "name": "Text Only B",
                      "supportsTools": true,
                      "supportsVision": false
                    }
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let configuration = PeekabooCore.ConfigurationManager.shared
            let service = PeekabooAIService(configuration: configuration)

            let error = try #require(command.unavailableImplicitCustomModelToolCapabilityError(
                from: service,
                configuration: configuration
            ))
            let message = error.localizedDescription
            #expect(message.contains("matches multiple custom-provider models"))
            #expect(message.contains("proxy-a/text-only"))
            #expect(message.contains("proxy-b/text-only"))
            #expect(message.contains("provider-qualified"))
            #expect(!message.contains("supportsTools: false"))
        }
    }

    @Test
    func `Explicit custom provider list with tools disabled gives safe agent guidance`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "aiProviders": {
                "providers": "local-proxy/text-only"
              },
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
                    "text-only": {
                      "name": "Text Only",
                      "supportsTools": false,
                      "supportsVision": false
                    }
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let configuration = PeekabooCore.ConfigurationManager.shared
            let service = PeekabooAIService(configuration: configuration)

            #expect(configuration.hasExplicitAIProviderList())
            #expect(command
                .implicitToolModel(from: service, configuration: configuration, existingAgentModel: nil) == nil)
            let error = try #require(command.unavailableImplicitCustomModelToolCapabilityError(
                from: service,
                configuration: configuration
            ))
            let message = error.localizedDescription
            #expect(message.contains("local-proxy/text-only"))
            #expect(message.contains("configured with supportsTools: false"))
            #expect(message.contains("requires tool calling"))
            #expect(!message.contains("Allowed values"))
            #expect(!message.contains("--analyze"))
        }
    }

    @Test
    func `Implicit selection does not escape explicit provider lists`() throws {
        try self.withIsolatedConfiguration(
            """
            {
              "aiProviders": {
                "providers": "openai/gpt-5.5"
              },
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
                    "apiKey": "${PB_KEY}"
                  }
                }
              }
            }
            """,
            environment: ["PB_KEY": "resolved-value"]
        ) {
            let command = try AgentCommand.parse([])
            let configuration = PeekabooCore.ConfigurationManager.shared
            let service = PeekabooAIService(configuration: configuration)

            #expect(configuration.hasExplicitAIProviderList())
            #expect(command.configuredDefaultToolModel(from: service, configuration: configuration)?
                .modelId == "local-proxy/mini")
            #expect(command
                .implicitToolModel(from: service, configuration: configuration, existingAgentModel: nil) == nil)
        }
    }

    private func withIsolatedConfiguration(
        _ configurationJSON: String,
        environment: [String: String] = [:],
        body: () throws -> Void
    ) throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try configurationJSON.write(
            to: tempDir.appendingPathComponent("config.json"),
            atomically: true,
            encoding: .utf8
        )

        let keys = [
            "PEEKABOO_CONFIG_DIR",
            "PEEKABOO_CONFIG_DISABLE_MIGRATION",
            "PEEKABOO_AI_PROVIDERS",
            "OPENAI_API_KEY",
            "ANTHROPIC_API_KEY",
            "GEMINI_API_KEY",
            "GOOGLE_API_KEY",
            "MINIMAX_API_KEY",
            "MINIMAX_CN_API_KEY",
            "MOONSHOT_API_KEY",
            "KIMI_API_KEY",
            "OPENROUTER_API_KEY",
            "X_AI_API_KEY",
            "XAI_API_KEY",
            "GROK_API_KEY",
            "MISTRAL_API_KEY",
            "GROQ_API_KEY",
            "TOGETHER_API_KEY",
            "REPLICATE_API_TOKEN",
            "AZURE_OPENAI_API_KEY",
            "AZURE_OPENAI_TOKEN",
            "AZURE_OPENAI_BEARER_TOKEN",
            "OLLAMA_API_KEY",
            "PB_KEY",
        ]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, getenv(key).map { String(cString: $0) })
        })

        setenv("PEEKABOO_CONFIG_DIR", tempDir.path, 1)
        setenv("PEEKABOO_CONFIG_DISABLE_MIGRATION", "1", 1)
        for key in keys where key != "PEEKABOO_CONFIG_DIR" && key != "PEEKABOO_CONFIG_DISABLE_MIGRATION" {
            unsetenv(key)
        }
        for (key, value) in environment {
            setenv(key, value, 1)
        }
        PeekabooCore.ConfigurationManager.shared.resetForTesting()
        _ = PeekabooCore.ConfigurationManager.shared.loadConfiguration()

        defer {
            for key in keys {
                if case let value?? = previous[key] {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
            PeekabooCore.ConfigurationManager.shared.resetForTesting()
            try? FileManager.default.removeItem(at: tempDir)
        }

        try body()
    }
}

@Suite(.tags(.safe))
@MainActor
struct ModelSelectionIntegrationTests {
    @Test
    func `Model parameter handling in AgentCommand`() throws {
        var command = try AgentCommand.parse([])
        command.model = "gpt-5"

        let parsedModel = command.model.flatMap { command.parseModelString($0) }
        #expect(parsedModel == .openai(.gpt5))

        command.model = "claude-opus-4.7"
        let parsedClaude = command.model.flatMap { command.parseModelString($0) }
        #expect(parsedClaude == .anthropic(.opus47))

        command.model = "gpt-4o"
        let remapped = command.model.flatMap { command.parseModelString($0) }
        #expect(remapped == nil)

        command.model = "gemini-3-flash"
        let parsedGemini = command.model.flatMap { command.parseModelString($0) }
        #expect(parsedGemini == .google(.gemini3Flash))
    }

    @Test
    func `Model description consistency`() throws {
        let command = try AgentCommand.parse([])

        let testCases: [(String, LanguageModel)] = [
            ("gpt-5.6", .openai(.gpt56Sol)),
            ("claude-opus-5", .anthropic(.opus5)),
            ("claude-fable-5", .anthropic(.fable5)),
            ("claude-opus-4.8", .anthropic(.opus48)),
            ("gemini-3.5-flash", .google(.gemini35Flash)),
            ("MiniMax-M2.7", .minimax(.m27)),
            ("MiniMax-M3", .minimax(.m3)),
            ("minimax/MiniMax-M3", .minimax(.m3)),
            ("kimi/kimi-k2.6", .kimi(.k26)),
            ("kimi/kimi-k2.7-code", .kimi(.k27Code)),
            ("ollama/llama3.3", .ollama(.llama33)),
            ("openrouter/xiaomi/mimo-v2.5-pro", .openRouter(modelId: "xiaomi/mimo-v2.5-pro")),
        ]

        for (input, expected) in testCases {
            let parsed = command.parseModelString(input)
            #expect(parsed == expected)
            #expect(!expected.description.isEmpty)
        }
    }

    @Test
    func `Validated model selection handles optional input`() throws {
        var command = try AgentCommand.parse([])
        #expect(try command.validatedModelSelection() == nil)

        command.model = "gpt-5.6"
        let parsed = try command.validatedModelSelection()
        #expect(parsed == .openai(.gpt56Sol))
    }

    @Test
    func `Current generation CLI model selections validate`() throws {
        let cases: [(input: String, expected: LanguageModel)] = [
            ("claude-opus-5", .anthropic(.opus5)),
            ("gpt-5.6", .openai(.gpt56Sol)),
            ("gpt-6.3-astra", .openai(.gpt63Astra)),
            ("openai/gpt-6.3-astra", .openai(.gpt63Astra)),
            ("gpt-6.2-astra", .openai(.gpt62Astra)),
            ("opus", .anthropic(.opus5)),
        ]

        for testCase in cases {
            let command = try AgentCommand.parse(["--model", testCase.input])
            #expect(try command.validatedModelSelection() == testCase.expected)
        }
    }

    @Test
    func `Invalid model option surfaces user-friendly error`() throws {
        var command = try AgentCommand.parse([])
        command.model = "gpt-4o"

        let error = #expect(throws: PeekabooError.self) {
            try command.validatedModelSelection()
        }

        if case let .invalidInput(message) = error {
            #expect(message.contains("Unsupported model"))
        } else {
            Issue.record("Expected invalidInput error")
        }
    }
}
