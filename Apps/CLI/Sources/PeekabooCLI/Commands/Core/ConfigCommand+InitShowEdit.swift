import Commander
import Foundation
import PeekabooCore
import PeekabooFoundation
import Tachikoma

enum PeekabooConfigMessages {
    static func initGuidance(path: String) -> [String] {
        [
            "[ok] Configuration file created at: \(path)",
            "",
            "Next steps (no secrets written yet):",
            "  peekaboo config credential set openai       # secure no-echo prompt",
            "  peekaboo config credential set anthropic",
            "  peekaboo config credential set grok         # aliases: xai",
            "  peekaboo config credential set gemini",
            "  peekaboo config login openai          # OAuth, no key stored",
            "  peekaboo config login anthropic",
            "",
            "Use 'peekaboo config show --effective' to see detected env/creds,",
            "and 'peekaboo config edit' to tweak the JSONC file if needed.",
        ]
    }
}

@available(macOS 14.0, *)
@MainActor
extension ConfigCommand {
    /// Create a default configuration file.
    struct InitCommand: ConfigRuntimeCommand {
        static let commandDescription = CommandDescription(
            commandName: "init",
            abstract: "Create a default configuration file"
        )

        @Flag(name: .long, help: "Force overwrite existing configuration")
        var force = false
        @Option(name: .customLong("timeout"), help: "Validation timeout (bare values are milliseconds; default 30s)")
        var timeout: CLIDuration = .seconds(30)
        @RuntimeStorage var runtime: CommandRuntime?

        private var io: ConfigCommandOutput {
            self.output
        }

        mutating func run(using runtime: CommandRuntime) async throws {
            self.prepare(using: runtime)
            let path = self.configPath
            try self.ensureWritableConfig(at: path)
            try self.createConfiguration(at: path)
            if !self.jsonOutput {
                let reporter = ProviderStatusReporter(timeoutSeconds: self.timeout.seconds)
                await reporter.printSummary()
            }
        }

        private func ensureWritableConfig(at path: String) throws {
            guard FileManager.default.fileExists(atPath: path), !self.force else { return }
            self.io.error(
                code: "FILE_IO_ERROR",
                message: "Configuration file already exists. Use --force to overwrite.",
                details: "Path: \(path)",
                textLines: [
                    "Configuration file already exists at: \(path)",
                    "Use --force to overwrite."
                ]
            )
            throw ExitCode.failure
        }

        private func createConfiguration(at path: String) throws {
            do {
                try self.configManager.createDefaultConfiguration()
                self.io.success(
                    message: "Configuration file created successfully",
                    data: ["path": path],
                    textLines: PeekabooConfigMessages.initGuidance(path: path)
                )
            } catch {
                self.io.error(
                    code: "FILE_IO_ERROR",
                    message: error.localizedDescription,
                    details: "Path: \(path)",
                    textLines: ["[error] Failed to create configuration file: \(error)"]
                )
                throw ExitCode.failure
            }
        }
    }

    /// Display the current configuration.
    struct ShowCommand: ConfigRuntimeCommand {
        static let commandDescription = CommandDescription(
            commandName: "show",
            abstract: "Display current configuration"
        )

        @Flag(name: .long, help: "Show effective configuration (merged with environment)")
        var effective = false
        @Option(name: .customLong("timeout"), help: "Validation timeout (bare values are milliseconds; default 30s)")
        var timeout: CLIDuration = .seconds(30)
        @RuntimeStorage var runtime: CommandRuntime?

        mutating func run(using runtime: CommandRuntime) async throws {
            self.prepare(using: runtime)

            if !self.effective {
                try self.showRawConfiguration()
                return
            }

            try self.showEffectiveConfiguration()
            if !self.jsonOutput {
                let reporter = ProviderStatusReporter(timeoutSeconds: self.timeout.seconds)
                await reporter.printSummary()
            }
        }

        private func showRawConfiguration() throws {
            guard FileManager.default.fileExists(atPath: self.configPath) else {
                if self.jsonOutput {
                    outputError(
                        message: "No configuration file found",
                        code: .FILE_IO_ERROR,
                        details: "Path: \(self.configPath). Run 'peekaboo config init' to create one.",
                        logger: self.logger
                    )
                } else {
                    print("No configuration file found at: \(self.configPath)")
                    print("Run 'peekaboo config init' to create one.")
                }
                throw ExitCode.failure
            }

            do {
                let contents = try String(contentsOfFile: self.configPath, encoding: .utf8)
                if self.jsonOutput {
                    guard let config = self.configManager.loadConfiguration() else {
                        outputError(
                            message: "Failed to parse configuration file",
                            code: .FILE_IO_ERROR,
                            logger: self.logger
                        )
                        throw ExitCode.failure
                    }

                    outputSuccessCodable(data: config, logger: self.logger)
                } else {
                    print(contents)
                }
            } catch {
                if error is ExitCode {
                    throw error
                }

                if self.jsonOutput {
                    outputError(
                        message: error.localizedDescription,
                        code: .FILE_IO_ERROR,
                        logger: self.logger
                    )
                } else {
                    print("Failed to read configuration file: \(error)")
                }
                throw ExitCode.failure
            }
        }

        private func showEffectiveConfiguration() throws {
            _ = self.configManager.loadConfiguration()

            let effectiveConfig: [String: Any] = [
                "aiProviders": [
                    "providers": self.configManager.getAIProviders(),
                    "openaiApiKey": self.configManager.getOpenAIAPIKey() != nil ? "***SET***" : "NOT SET",
                    "ollamaBaseUrl": self.configManager.getOllamaBaseURL(),
                ],
                "defaults": [
                    "savePath": self.configManager.getDefaultSavePath(),
                ],
                "logging": [
                    "level": self.configManager.getLogLevel(),
                    "path": self.configManager.getLogPath(),
                ],
                "configFile": FileManager.default.fileExists(atPath: self.configPath) ? self.configPath : "NOT FOUND",
                "credentialsFile": FileManager.default.fileExists(atPath: self.credentialsPath) ? self
                    .credentialsPath : "NOT FOUND",
            ]

            if self.jsonOutput {
                let successOutput = SuccessOutput(
                    success: true,
                    data: effectiveConfig,
                    debugLogs: self.logger.getDebugLogs()
                )
                outputJSON(successOutput, logger: self.logger)
            } else {
                print("Effective Configuration (after merging all sources):")
                print(String(repeating: "=", count: 50))
                print()
                print("AI Providers:")
                print("  Providers: \(self.configManager.getAIProviders())")
                print("  OpenAI API Key: \(self.configManager.getOpenAIAPIKey() != nil ? "***SET***" : "NOT SET")")
                print("  Ollama Base URL: \(self.configManager.getOllamaBaseURL())")
                print()
                print("Defaults:")
                print("  Save Path: \(self.configManager.getDefaultSavePath())")
                print()
                print("Logging:")
                print("  Level: \(self.configManager.getLogLevel())")
                print("  Path: \(self.configManager.getLogPath())")
                print()
                print("Files:")
                let configFilePath = FileManager.default.fileExists(atPath: self.configPath)
                    ? self.configPath
                    : "NOT FOUND"
                let credentialsFilePath = FileManager.default.fileExists(atPath: self.credentialsPath)
                    ? self.credentialsPath
                    : "NOT FOUND"

                print("  Config File: \(configFilePath)")
                print("  Credentials: \(credentialsFilePath)")
            }
        }
    }

    /// Display configured provider credential status.
    struct StatusCommand: ConfigRuntimeCommand {
        static let commandDescription = CommandDescription(
            commandName: "status",
            abstract: "Display provider credential status"
        )

        @Option(name: .customLong("timeout"), help: "Validation timeout (bare values are milliseconds; default 30s)")
        var timeout: CLIDuration = .seconds(30)
        @RuntimeStorage var runtime: CommandRuntime?

        mutating func run(using runtime: CommandRuntime) async throws {
            self.prepare(using: runtime)
            let reporter = ProviderStatusReporter(timeoutSeconds: self.timeout.seconds)
            if self.jsonOutput {
                let summary = await reporter.summary()
                let response = ResultEnvelope(
                    success: true,
                    data: summary,
                    debug_logs: self.logger.getDebugLogs()
                )
                outputJSONCodable(response, logger: self.logger)
            } else {
                await reporter.printSummary()
            }
        }
    }

    /// Open configuration in an editor.
    struct EditCommand: ConfigRuntimeCommand, RuntimeBackedCommand {
        static let commandDescription = CommandDescription(
            commandName: "edit",
            abstract: "Open configuration file in your default editor"
        )

        @Option(name: .long, help: "Editor to use (defaults to $EDITOR or nano)")
        var editor: String?
        @Option(
            name: .customLong("timeout"),
            help: "Optional editor wait timeout (bare values are milliseconds). Omit to wait until the editor exits."
        )
        var timeout: CLIDuration?
        @Flag(name: .customLong("print-path"), help: "Print the configuration path and exit without opening an editor")
        var printPath: Bool = false
        var runtimeOptions = CommandRuntimeOptions()
        @RuntimeStorage var runtime: CommandRuntime?

        static func editorProcessArguments(editor: String, configPath: String) -> [String] {
            ["--", editor, configPath]
        }

        func runWithoutRuntimeIfPossible() -> Bool {
            guard self.printPath else { return false }
            if self.jsonOutput {
                outputJSONCodable(ResultEnvelope(success: true, data: ["path": self.configPath]), logger: .shared)
            } else {
                print(self.configPath)
            }
            return true
        }

        mutating func run(using runtime: CommandRuntime) async throws {
            self.prepare(using: runtime)
            if self.runWithoutRuntimeIfPossible() {
                return
            }

            if !FileManager.default.fileExists(atPath: self.configPath) {
                self.output.info(["No configuration file found. Creating default configuration..."])
                try self.configManager.createDefaultConfiguration()
            }

            let editorCommand = self.editor ?? self.defaultEditor()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = Self.editorProcessArguments(editor: editorCommand, configPath: self.configPath)

            if self.jsonOutput {
                process.standardOutput = FileHandle.standardError
            }

            do {
                try process.run()
                if let timeout = self.timeout {
                    try waitForProcessExit(process, timeoutSeconds: timeout.seconds)
                } else {
                    process.waitUntilExit()
                }

                guard process.terminationStatus == 0 else {
                    if self.jsonOutput {
                        let errorOutput = ErrorOutput(
                            error: true,
                            code: "EDITOR_FAILED",
                            message: "Editor exited with status \(process.terminationStatus)",
                            details: editorCommand
                        )
                        outputJSON(errorOutput, logger: self.logger)
                    } else {
                        print("[error] Editor exited with status \(process.terminationStatus)")
                    }
                    throw ExitCode.failure
                }

                self.output.info(["[ok] Configuration saved."])
                guard self.configManager.loadConfiguration() != nil else {
                    if self.jsonOutput {
                        self.output.error(
                            code: "VALIDATION_ERROR",
                            message: "The edited configuration could not be loaded. Please check your changes.",
                            details: "Path: \(self.configPath)"
                        )
                        throw ExitCode.failure
                    }
                    print("[warn] Configuration may be invalid. Please check your changes.")
                    return
                }

                self.output.success(
                    message: "Configuration edited successfully",
                    data: ["editor": editorCommand, "path": self.configPath],
                    textLines: ["[ok] Configuration is valid."]
                )
            } catch ProcessWaitError.timedOut {
                let seconds = Int((self.timeout?.seconds ?? 0).rounded(.up))
                if self.jsonOutput {
                    let errorOutput = ErrorOutput(
                        error: true,
                        code: "EDITOR_TIMEOUT",
                        message: "Editor timed out after \(seconds)s",
                        details: editorCommand
                    )
                    outputJSON(errorOutput, logger: self.logger)
                } else {
                    print("[error] Editor timed out after \(seconds)s")
                }
                throw ExitCode.failure
            } catch let error as ExitCode {
                throw error
            } catch {
                if self.jsonOutput {
                    let errorOutput = ErrorOutput(
                        error: true,
                        code: "FILE_IO_ERROR",
                        message: error.localizedDescription,
                        details: nil
                    )
                    outputJSON(errorOutput, logger: self.logger)
                } else {
                    print("Failed to open editor: \(error)")
                }
                throw ExitCode.failure
            }
        }
    }
}
