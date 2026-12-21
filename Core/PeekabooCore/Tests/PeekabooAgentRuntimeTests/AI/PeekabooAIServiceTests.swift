//
//  PeekabooAIServiceTests.swift
//  PeekabooCore
//

import AppKit
import Foundation
import Tachikoma
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooAutomation
@testable import PeekabooCore
@testable import PeekabooVisualizer

struct PeekabooAIServiceTests {
    @Test
    @MainActor
    func `Respects configured provider default`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"anthropic/claude-opus-4-7"}}"#)
        { service in
            #expect(service.resolvedDefaultModel == .anthropic(.opus47))
            #expect(service.availableModels() == [.anthropic(.opus47)])
        }
    }

    @Test
    @MainActor
    func `Uses provider list ordering for default model`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"anthropic/claude-opus-4-7,openai/gpt-5.5"}}"#)
        { service in
            #expect(service.availableModels() == [.anthropic(.opus47), .openai(.gpt55)])
            #expect(service.resolvedDefaultModel == .anthropic(.opus47))
        }
    }

    @Test
    @MainActor
    func `Uses configured vision model for nil-model analysis`() throws {
        try self.withIsolatedAIService(
            configJSON: """
            {
              "aiProviders": { "providers": "openai/gpt-5.6,anthropic/claude-opus-5" },
              "agent": { "visionModel": "anthropic/claude-opus-5" }
            }
            """) { service in
                #expect(service.resolvedDefaultVisionModel == .openai(.gpt56Sol))
                let analysisModel = try service.resolvedAnalysisVisionModel()
                #expect(analysisModel == .anthropic(.opus5))
            }
    }

    @Test
    @MainActor
    func `Nil-model analysis uses the first vision model without a vision override`() throws {
        try self.withIsolatedAIService(
            configJSON: """
            {
              "aiProviders": { "providers": "openai/gpt-5.6,anthropic/claude-opus-5" }
            }
            """) { service in
                #expect(service.resolvedDefaultVisionModel == .openai(.gpt56Sol))
                let analysisModel = try service.resolvedAnalysisVisionModel()
                #expect(analysisModel == .openai(.gpt56Sol))
            }
    }

    @Test
    @MainActor
    func `Saved vision model is used when supportsVision is false`() throws {
        try self.withIsolatedAIService(
            configJSON: """
            {
              "aiProviders": { "providers": "openai/gpt-5.6,ollama/llama3.2" },
              "agent": { "visionModel": "ollama/llama3.2" }
            }
            """) { service in
                #expect(service.resolvedDefaultVisionModel == .openai(.gpt56Sol))
                #expect(service.resolvedDefaultVisionModel?.supportsVision == true)
                let analysisModel = try service.resolvedAnalysisVisionModel()
                #expect(analysisModel == .ollama(.llama32))
                #expect(analysisModel.supportsVision == false)
                #expect(analysisModel != service.resolvedDefaultVisionModel)
            }
    }

    @Test
    @MainActor
    func `An unreadable saved vision model is not replaced`() throws {
        try self.withIsolatedAIService(
            configJSON: """
            {
              "aiProviders": { "providers": "openai/gpt-5.6" },
              "agent": { "visionModel": "not a model" }
            }
            """) { service in
                do {
                    _ = try service.resolvedAnalysisVisionModel()
                    Issue.record("The unreadable saved model was replaced")
                } catch {
                    #expect(error.localizedDescription.contains("not a model"))
                    #expect(error.localizedDescription.contains("Same as agent model"))
                    #expect(!error.localizedDescription.contains("gpt-5.6"))
                }
            }
    }

    @Test
    @MainActor
    func `Parses Ollama provider/model entries without defaulting to Llama`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"ollama/qwen2.5vl:latest"}}"#)
        { service in
            #expect(service.resolvedDefaultModel == .ollama(.custom("qwen2.5vl:latest")))
            #expect(service.availableModels() == [.ollama(.custom("qwen2.5vl:latest"))])
        }
    }

    @Test
    @MainActor
    func `Environment provider list overrides config for Ollama models`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"anthropic/claude-opus-4-7"}}"#,
            environment: ["PEEKABOO_AI_PROVIDERS": "ollama/qwen2.5vl:latest"])
        { service in
            #expect(service.resolvedDefaultModel == .ollama(.custom("qwen2.5vl:latest")))
            #expect(service.availableModels() == [.ollama(.custom("qwen2.5vl:latest"))])
        }
    }

    @Test
    @MainActor
    func `Automatically loads configuration when resolving providers`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"anthropic/claude-opus-4-7"}}"#,
            preload: false)
        { service in
            #expect(service.availableModels() == [.anthropic(.opus47)])
            #expect(service.resolvedDefaultModel == .anthropic(.opus47))
        }
    }

    @Test
    @MainActor
    func `Auth-only Anthropic fallback remains zero-retention compatible`() throws {
        try self.withIsolatedAIService(environment: ["ANTHROPIC_API_KEY": "fixture"]) { service in
            #expect(service.resolvedDefaultModel == .anthropic(.opus48))
            #expect(service.availableModels() == [.anthropic(.opus48)])
        }
    }

    @Test
    @MainActor
    func `Saved current provider generation selects Opus 5`() throws {
        try self.withIsolatedAIService(
            configJSON: #"{"aiProviders":{"providers":"openai/gpt-5.6,anthropic/claude-opus-5"}}"#,
            environment: ["ANTHROPIC_API_KEY": "fixture"])
        { service in
            #expect(service.resolvedDefaultModel == .anthropic(.opus5))
            #expect(service.availableModels() == [.anthropic(.opus5)])
        }
    }

    @Test
    @MainActor
    func `Falls back to Gemini when only Gemini key is present`() throws {
        try self.withIsolatedAIService(environment: ["GEMINI_API_KEY": "fixture"]) { service in
            #expect(service.resolvedDefaultModel == .google(.gemini35Flash))
            #expect(service.availableModels() == [.google(.gemini35Flash)])
        }
    }

    @Test
    @MainActor
    func `Falls back to MiniMax when only MiniMax key is present`() throws {
        try self.withIsolatedAIService(environment: ["MINIMAX_API_KEY": "fixture"]) { service in
            #expect(service.resolvedDefaultModel == .minimax(.m27))
            #expect(service.availableModels() == [.minimax(.m27)])
        }
    }

    @Test
    @MainActor
    func `Lists the default models when no config or keys are present`() throws {
        try self.withIsolatedAIService { service in
            #expect(service.resolvedDefaultModel == .openai(.gpt56Sol))
            #expect(service.availableModels() == [.openai(.gpt56Sol), .anthropic(.opus5)])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != nil, "OPENAI_API_KEY not configured"))
    @MainActor
    func `Generate text with default model`() async throws {
        let service = PeekabooAIService()

        let result = try await service.generateText(prompt: "Say 'Hello test' and nothing else")
        #expect(result.lowercased().contains("hello"))
        #expect(result.lowercased().contains("test"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != nil, "OPENAI_API_KEY not configured"))
    @MainActor
    func `Analyze image data`() async throws {
        let service = PeekabooAIService()

        // Create a simple test image (1x1 red pixel)
        let imageData = self.createTestImageData()

        let result = try await service.analyzeImage(
            imageData: imageData,
            question: "What color is this image? Answer with just the color name.")

        #expect(!result.isEmpty)
        // The AI should recognize it's a red image
        #expect(result.lowercased().contains("red") || result.lowercased().contains("color"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != nil, "OPENAI_API_KEY not configured"))
    @MainActor
    func `Analyze image file`() async throws {
        let service = PeekabooAIService()

        // Create a temporary test image file
        let tempDir = FileManager.default.temporaryDirectory
        let imagePath = tempDir.appendingPathComponent("test_image_\(UUID().uuidString).png").path

        let imageData = self.createTestImageData()
        try imageData.write(to: URL(fileURLWithPath: imagePath))

        defer {
            try? FileManager.default.removeItem(atPath: imagePath)
        }

        let result = try await service.analyzeImageFile(
            at: imagePath,
            question: "Is there an image? Answer yes or no.")

        #expect(!result.isEmpty)
        #expect(result.lowercased().contains("yes") || result.lowercased().contains("image"))
    }

    @Test
    @MainActor
    func `Image file URL expands leading tilde only`() {
        let homePath = PeekabooAIService.imageFileURL(for: "~/Desktop/image.png").path
        #expect(homePath == NSString(string: "~/Desktop/image.png").expandingTildeInPath)

        let embeddedTildePath = "/tmp/peekaboo-image~literal.png"
        #expect(PeekabooAIService.imageFileURL(for: embeddedTildePath).path == embeddedTildePath)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != nil, "OPENAI_API_KEY not configured"))
    @MainActor
    func `Use custom model for generation`() async throws {
        let service = PeekabooAIService()

        let result = try await service.generateText(
            prompt: "Say 'Model test' and nothing else",
            model: .openai(.gpt55))

        #expect(result.lowercased().contains("model"))
        #expect(result.lowercased().contains("test"))
    }

    @MainActor
    private func withIsolatedAIService(
        configJSON: String? = nil,
        environment: [String: String] = [:],
        preload: Bool = true,
        _ body: @MainActor (PeekabooAIService) throws -> Void) throws
    {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try configJSON?.write(to: tempDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        let isolatedKeys = [
            "PEEKABOO_CONFIG_DIR",
            "PEEKABOO_CONFIG_DISABLE_MIGRATION",
            "PEEKABOO_AI_PROVIDERS",
            "OPENAI_API_KEY",
            "OPENAI_ACCESS_TOKEN",
            "OPENAI_REFRESH_TOKEN",
            "ANTHROPIC_API_KEY",
            "ANTHROPIC_ACCESS_TOKEN",
            "ANTHROPIC_REFRESH_TOKEN",
            "GEMINI_API_KEY",
            "GOOGLE_API_KEY",
            "X_AI_API_KEY",
            "XAI_API_KEY",
            "GROK_API_KEY",
            "MINIMAX_API_KEY",
            "MINIMAX_CN_API_KEY",
            "MOONSHOT_API_KEY",
            "KIMI_API_KEY",
            "OPENROUTER_API_KEY",
        ]
        let savedKeys = isolatedKeys.map { key in
            (key, getenv(key).map { String(cString: $0) })
        }
        for key in isolatedKeys {
            unsetenv(key)
        }
        setenv("PEEKABOO_CONFIG_DIR", tempDir.path, 1)
        setenv("PEEKABOO_CONFIG_DISABLE_MIGRATION", "1", 1)
        for (key, value) in environment {
            precondition(isolatedKeys.contains(key))
            setenv(key, value, 1)
        }
        defer {
            for (key, value) in savedKeys {
                if let value {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
            ConfigurationManager.shared.resetForTesting()
        }

        ConfigurationManager.shared.resetForTesting()
        if preload {
            _ = ConfigurationManager.shared.loadConfiguration()
        }
        try body(PeekabooAIService())
    }

    private func createTestImageData() -> Data {
        // Create a simple 1x1 red pixel PNG
        let width = 1
        let height = 1
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel

        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        // Set red pixel (RGBA)
        pixels[0] = 255 // R
        pixels[1] = 0 // G
        pixels[2] = 0 // B
        pixels[3] = 255 // A

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue)
        else {
            return Data()
        }

        guard let cgImage = context.makeImage() else {
            return Data()
        }

        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        guard let tiffData = nsImage.tiffRepresentation,
              let bitmapRep = NSBitmapImageRep(data: tiffData),
              let pngData = bitmapRep.representation(using: .png, properties: [:])
        else {
            return Data()
        }

        return pngData
    }
}
