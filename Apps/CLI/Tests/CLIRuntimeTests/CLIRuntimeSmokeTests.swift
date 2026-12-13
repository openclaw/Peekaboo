import Foundation
import Subprocess
import Testing
@testable import PeekabooCLI

@preconcurrency
enum CLIRuntimeEnvironment {
    static var shouldRunSmokeTests: Bool {
        ProcessInfo.processInfo.environment["RUN_LOCAL_TESTS"] != nil &&
            TestChildProcess.canLocatePeekabooBinary()
    }

    nonisolated static var runAmbientStateTests: Bool {
        self.allowsAmbientStateTests(environment: ProcessInfo.processInfo.environment)
    }

    nonisolated static func allowsAmbientStateTests(environment: [String: String]) -> Bool {
        environment["PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS"] == "true"
    }
}

struct CLIRuntimeSmokeTests {
    @discardableResult
    private static func ensureLocalRuntimeAvailable() -> Bool {
        if TestChildProcess.canLocatePeekabooBinary() {
            return true
        }
        Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI runtime smoke tests.")
        return false
    }

    @Test
    func `ambient state tests require explicit opt in`() {
        #expect(!CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [:]))
        #expect(!CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [
            "PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS": "false",
        ]))
        #expect(!CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [
            "PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS": "1",
        ]))
        #expect(!CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [
            "PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS": "TRUE",
        ]))
        #expect(!CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [
            "PEEKABOO_INCLUDE_CLIPBOARD_TESTS": "true",
            "RUN_AUTOMATION_ACTIONS": "true",
            "RUN_LOCAL_TESTS": "true",
        ]))
        #expect(CLIRuntimeEnvironment.allowsAmbientStateTests(environment: [
            "PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS": "true",
        ]))
    }

    @Test
    func `raw CLI version is stable across processes and working copy changes`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-version-stability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let fakeGit = temporaryDirectory.appendingPathComponent("git")
        let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let environment = ["PATH": "\(temporaryDirectory.path):\(inheritedPath)"]

        try Self.writeFakeGit(to: fakeGit, identity: "first")
        let first = try await TestChildProcess.runPeekaboo(
            ["--version"],
            executable: .shipping,
            environment: environment
        )
        try await Task.sleep(for: .seconds(1.1))
        try Self.writeFakeGit(to: fakeGit, identity: "second")
        let second = try await TestChildProcess.runPeekaboo(
            ["--version"],
            executable: .shipping,
            environment: environment
        )

        #expect(first.status == .exited(0))
        #expect(second.status == .exited(0))
        #expect(first.standardError.isEmpty)
        #expect(second.standardError.isEmpty)
        #expect(first.standardOutput == second.standardOutput)
        if ProcessInfo.processInfo.environment["PEEKABOO_CLI_BINARY"] == nil {
            #expect(first.standardOutput.contains("(unknown/unknown, built: unknown)"))
        }
    }

    private static func writeFakeGit(to url: URL, identity: String) throws {
        let script = """
        #!/bin/sh
        case "$*" in
          "rev-parse HEAD") echo "\(identity)-commit" ;;
          "status --porcelain") exit 0 ;;
          "show -s --format=%ci HEAD") echo "2026-01-01 00:00:00 +0000" ;;
          "rev-parse --abbrev-ref HEAD") echo "\(identity)-branch" ;;
          *) exit 2 ;;
        esac
        """
        try Data(script.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test
    func `version JSON exposes one explicit source commit`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["--version", "--json"], executable: .shipping)

        #expect(result.status == .exited(0))
        #expect(result.standardError.isEmpty)
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any]
        )
        let data = try #require(object["data"] as? [String: Any])
        let sourceCommit = try #require(data["sourceCommit"] as? String)
        if ProcessInfo.processInfo.environment["PEEKABOO_CLI_BINARY"] == nil {
            #expect(sourceCommit == "unknown")
        } else {
            #expect(sourceCommit == "unknown" || sourceCommit.range(
                of: #"^[0-9a-f]{40}$"#,
                options: .regularExpression
            ) != nil)
        }
    }

    @Test
    func `peekaboo app list emits JSON via Commander`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["app", "list", "--json", "--no-remote"])

        if result.status == .exited(0) {
            #expect(result.standardOutput.contains("\"apps\""))
            let object = try JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8))
            guard let json = object as? [String: Any] else {
                Issue.record("Expected JSON object output from list apps.")
                return
            }
            #expect(json["success"] as? Bool == true)
            #expect(json["data"] is [String: Any])
            return
        }

        // Local smoke runs may surface expected permission failures.
        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let success = json["success"] as? Bool,
              success == false,
              let error = json["error"] as? [String: Any],
              let code = error["code"] as? String
        else {
            Issue.record("Expected successful app list JSON or structured permission error JSON.")
            return
        }
        #expect(code == "PERMISSION_ERROR_SCREEN_RECORDING")
    }

    @Test
    func `peekaboo window list requires --app or --pid`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["window", "list", "--json", "--no-remote"])
        #expect(result.status != .exited(0))
        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let error = json["error"] as? [String: Any]
        else {
            Issue.record("Expected JSON parse-error output from window list.")
            return
        }
        #expect(json["success"] as? Bool == false)
        #expect(error["code"] as? String == "INVALID_INPUT")
        #expect((error["message"] as? String)?.contains("Either --app or --pid") == true)
    }

    @Test
    func `peekaboo parse errors honor JSON mode`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["tools", "--bogus", "--json", "--no-remote"])
        #expect(result.status == .exited(1))

        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let error = json["error"] as? [String: Any]
        else {
            Issue.record("Expected JSON parse-error output.")
            return
        }

        #expect(json["success"] as? Bool == false)
        #expect(error["code"] as? String == "INVALID_ARGUMENT")
        #expect((error["message"] as? String)?.contains("Unknown option --bogus") == true)
    }

    @Test
    func `peekaboo tools emits standard JSON envelope`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["tools", "--json", "--no-remote"])
        #expect(result.status == .exited(0))

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from tools command.")
            return
        }

        #expect(json["success"] as? Bool == true)
        let dataPayload = json["data"] as? [String: Any]
        let tools = dataPayload?["tools"] as? [[String: Any]]
        let names = Set(tools?.compactMap { $0["name"] as? String } ?? [])

        #expect(tools?.isEmpty == false)
        #expect((dataPayload?["count"] as? Int ?? 0) > 0)
        #expect(names.contains("clipboard"))
        #expect(names.contains("capture"))
        #expect(names.contains("paste"))
        #expect(names.contains("set_value"))
        #expect(names.contains("action"))
        #expect(names.contains("press"))
        #expect(!names.contains("hotkey"))
        #expect(!names.contains("swipe"))
    }

    @Test
    func `peekaboo tools rejects unknown subcommands in JSON mode`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["tools", "extra", "--json", "--no-remote"])
        #expect(result.status == .exited(1))
        #expect(result.standardError.isEmpty)

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let error = json["error"] as? [String: Any]
        else {
            Issue.record("Expected JSON parse-error output from tools command.")
            return
        }

        #expect(json["success"] as? Bool == false)
        #expect(error["code"] as? String == "INVALID_ARGUMENT")
        #expect((error["message"] as? String)?.contains("Unknown subcommand 'extra'") == true)
    }

    @Test
    func `peekaboo browser status emits standard JSON envelope`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["browser", "status", "--json", "--no-remote"])
        #expect(result.status == .exited(0))

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let payload = json["data"] as? [String: Any]
        else {
            Issue.record("Expected JSON object output from browser status.")
            return
        }

        #expect(json["success"] as? Bool == true)
        #expect(payload["tool"] as? String == "browser")
        #expect(payload["isError"] as? Bool == false)
        let text = try #require(payload["text"] as? String)
        #expect(text.contains("Chrome DevTools MCP Status"))
        #expect(text.contains("Run `peekaboo browser connect --channel stable --foreground`."))
        #expect(text.contains("pass `--browser-url`"))
        #expect(!text.contains("Run browser {"))
        #expect(!text.contains("pass browser_url"))
    }

    @Test
    func `peekaboo browser disconnected status prints CLI-native recovery instructions`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["browser", "status", "--no-remote"])

        #expect(result.status == .exited(0))
        #expect(result.standardError.isEmpty)
        #expect(result.standardOutput.contains(
            "Run `peekaboo browser connect --channel stable --foreground`."
        ))
        #expect(result.standardOutput.contains("pass `--browser-url`"))
        #expect(!result.standardOutput.contains("Run browser {"))
        #expect(!result.standardOutput.contains("pass browser_url"))
    }

    @Test
    func `peekaboo config show effective emits only JSON in JSON mode`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo([
            "config",
            "show",
            "--effective",
            "--json",
            "--no-remote",
        ])
        #expect(result.status == .exited(0))

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from config show --effective.")
            return
        }

        #expect(json["success"] as? Bool == true)
        #expect(json["data"] is [String: Any])
        #expect(json["debug_logs"] is [Any])
        #expect(result.standardOutput.contains("Providers:") == false)
    }

    @Test
    func `peekaboo config errors emit standard JSON envelope`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo([
            "config",
            "provider",
            "add",
            "bad id",
            "--type",
            "openai",
            "--name",
            "Bad",
            "--base-url",
            "https://example.com",
            "--api-key",
            "dummy",
            "--json",
            "--no-remote",
        ])
        #expect(result.status == .exited(1))

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let error = json["error"] as? [String: Any]
        else {
            Issue.record("Expected JSON object output from config error.")
            return
        }

        #expect(json["success"] as? Bool == false)
        #expect(error["code"] as? String == "INVALID_ID")
        #expect(json["debug_logs"] is [Any])
    }

    @Test
    func `peekaboo menubar list emits standard JSON envelope`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["menubar", "list", "--json", "--no-remote"])

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from menubar list command.")
            return
        }

        if result.status != .exited(0) {
            #expect(json["success"] as? Bool == false)
            return
        }

        #expect(json["success"] as? Bool == true)
        let dataPayload = json["data"] as? [String: Any]
        #expect(dataPayload?["items"] is [[String: Any]])
        #expect(dataPayload?["count"] as? Int == (dataPayload?["items"] as? [[String: Any]])?.count)
    }

    @Test
    func `peekaboo permissions status emits standard JSON envelope`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["permissions", "status", "--json", "--no-remote"])
        #expect(result.status == .exited(0))

        let data = Data(result.standardOutput.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from list permissions command.")
            return
        }

        #expect(json["success"] as? Bool == true)
        let dataPayload = json["data"] as? [String: Any]
        #expect(dataPayload?["permissions"] is [[String: Any]])
    }

    @Test
    func `peekaboo dialog list emits structured JSON success or error`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["dialog", "list", "--json", "--no-remote"])

        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              let success = json["success"] as? Bool
        else {
            Issue.record("Expected JSON object output from dialog list command.")
            return
        }

        if success {
            #expect(result.status == .exited(0))
            #expect(json["data"] is [String: Any])
        } else {
            #expect(result.status != .exited(0))
            let error = json["error"] as? [String: Any]
            #expect((error?["code"] as? String)?.isEmpty == false)
        }
    }

    @Test(.enabled(if: CLIRuntimeEnvironment.runAmbientStateTests))
    func `peekaboo clipboard get JSON includes exact text`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let text = "Peekaboo exact clipboard text \(UUID().uuidString)"

        try await Self.withSavedClipboard {
            let setResult = try await TestChildProcess.runPeekaboo([
                "clipboard",
                "set",
                "--text",
                text,
                "--json",
                "--no-remote",
            ])
            #expect(setResult.status == .exited(0))

            let getResult = try await TestChildProcess.runPeekaboo([
                "clipboard",
                "get",
                "--json",
                "--no-remote",
            ])
            #expect(getResult.status == .exited(0))
            let payload = try Self.jsonDataPayload(from: getResult.standardOutput)
            #expect(payload["text"] as? String == text)
            #expect(payload["textPreview"] as? String == text)

            let stdoutJSONResult = try await TestChildProcess.runPeekaboo([
                "clipboard",
                "get",
                "--output",
                "-",
                "--json",
                "--no-remote",
            ])
            #expect(stdoutJSONResult.status == .exited(0))
            let stdoutJSONPayload = try Self.jsonDataPayload(from: stdoutJSONResult.standardOutput)
            #expect(stdoutJSONPayload["text"] as? String == text)

            let stdoutResult = try await TestChildProcess.runPeekaboo([
                "clipboard",
                "get",
                "--output",
                "-",
                "--no-remote",
            ])
            #expect(stdoutResult.status == .exited(0))
            #expect(stdoutResult.standardOutput == text)
        }
    }

    @Test
    func `peekaboo mcp help renders only runnable transport examples without starting server`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["mcp", "--help"])
        #expect(result.status == .exited(0))
        #expect(result.standardOutput.contains("Start Peekaboo as an MCP server"))
        #expect(result.standardOutput.contains("peekaboo mcp serve --transport stdio"))
        #expect(!result.standardOutput.contains("peekaboo mcp serve --transport http"))
    }

    @Test
    func `peekaboo agent fails when no provider credentials exist`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo([
            "agent",
            "list files",
            "--dry-run",
        ], environment: ["PEEKABOO_DISABLE_AGENT": "1", "PEEKABOO_NO_REMOTE": "1"])
        #expect(result.status == .exited(1))
        #expect(result.standardOutput.contains("Agent service not available"))
    }

    @Test
    func `peekaboo agent dry run bypasses unavailable configured default and credentials`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try """
        {
          "aiProviders": {
            "providers": "openai/gpt-5.5"
          }
        }
        """.write(
            to: tempDir.appendingPathComponent("config.json"),
            atomically: true,
            encoding: .utf8
        )

        let result = try await TestChildProcess.runPeekaboo([
            "agent",
            "say hi",
            "--dry-run",
            "--model",
            "gemini-3-flash",
            "--json",
            "--no-remote",
        ], environment: [
            "PEEKABOO_CONFIG_DIR": tempDir.path,
            "PEEKABOO_CONFIG_DISABLE_MIGRATION": "1",
            "OPENAI_API_KEY": "",
            "ANTHROPIC_API_KEY": "",
            "MINIMAX_API_KEY": "",
            "GEMINI_API_KEY": "dummy",
        ])

        #expect(result.status == .exited(0))
        #expect(result.standardError.isEmpty)
        let response = try #require(
            JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any]
        )
        let resultPayload = try #require(response["result"] as? [String: Any])
        let metadata = try #require(resultPayload["metadata"] as? [String: Any])
        #expect(response["success"] as? Bool == true)
        #expect(resultPayload["dryRun"] as? Bool == true)
        #expect(resultPayload["instruction"] as? String == "say hi")
        #expect(resultPayload["modelExecution"] as? String == "skipped")
        #expect((resultPayload["toolCalls"] as? [Any])?.isEmpty == true)
        #expect(resultPayload["sessionId"] is NSNull)
        #expect(metadata["toolCallCount"] as? Int == 0)
        #expect(metadata["modelName"] as? String == "not_invoked")
    }

    @Test(arguments: [false, true])
    func `peekaboo agent dry run is explicit for shorthand and run JSON`(noDesktopContext: Bool) async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }

        let authorityCases: [(arguments: [String], requestedForeground: Bool, policy: String)] = [
            (arguments: [], requestedForeground: false, policy: "background_only"),
            (
                arguments: ["--allow-foreground"],
                requestedForeground: true,
                policy: "foreground_allowed"
            ),
            (
                arguments: ["--allow-temporary-clipboard"],
                requestedForeground: false,
                policy: "background_only"
            ),
        ]
        for prefix in [["agent"], ["agent", "run"]] {
            for authorityCase in authorityCases {
                let arguments = prefix + ["  Inspect TextEdit  ", "--dry-run", "--json", "--no-remote"] +
                    authorityCase.arguments + (noDesktopContext ? ["--no-desktop-context"] : [])
                let result = try await TestChildProcess.runPeekaboo(arguments)
                let repeated = try await TestChildProcess.runPeekaboo(arguments)
                #expect(result.status == .exited(0))
                #expect(result.standardError.isEmpty)
                #expect(repeated.status == .exited(0))
                #expect(repeated.standardError.isEmpty)
                #expect(result.standardOutput == repeated.standardOutput)

                let response = try #require(
                    JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any]
                )
                let payload = try #require(response["result"] as? [String: Any])
                let trace = try #require(payload["executionTrace"] as? [String: Any])
                let authority = try #require(payload["uiAuthority"] as? [String: Any])
                #expect(response["success"] as? Bool == true)
                #expect(payload["dryRun"] as? Bool == true)
                #expect(payload["instruction"] as? String == "Inspect TextEdit")
                #expect(payload["modelExecution"] as? String == "skipped")
                #expect(payload["automaticDesktopContext"] as? Bool == !noDesktopContext)
                #expect((payload["toolCalls"] as? [Any])?.isEmpty == true)
                #expect((trace["entries"] as? [Any])?.isEmpty == true)
                #expect(trace["totalCallCount"] as? Int == 0)
                #expect(payload["sessionId"] is NSNull)
                #expect(authority["requestedForeground"] as? Bool == authorityCase.requestedForeground)
                #expect(authority["effectivePolicy"] as? String == authorityCase.policy)
                #expect(authority["backgroundOnly"] as? Bool == !authorityCase.requestedForeground)
                let requestedClipboard = authorityCase.arguments.contains("--allow-temporary-clipboard")
                #expect(authority["requestedTemporaryClipboard"] as? Bool == requestedClipboard)
                #expect(authority["temporaryClipboardPaste"] as? Bool ==
                    (requestedClipboard || authorityCase.requestedForeground))
            }
        }
    }

    @Test(arguments: [false, true])
    func `peekaboo agent dry run is explicit for shorthand and run human output`(noDesktopContext: Bool) async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }

        let authorityCases: [(arguments: [String], requested: String, policy: String)] = [
            (arguments: [], requested: "no", policy: "background_only"),
            (arguments: ["--allow-foreground"], requested: "yes", policy: "foreground_allowed"),
            (arguments: ["--allow-temporary-clipboard"], requested: "no", policy: "background_only"),
        ]
        for prefix in [["agent"], ["agent", "run"]] {
            for authorityCase in authorityCases {
                let clipboardPermitted = authorityCase.requested == "yes" ||
                    authorityCase.arguments.contains("--allow-temporary-clipboard")
                let result = try await TestChildProcess.runPeekaboo(
                    prefix + ["  Inspect TextEdit  ", "--dry-run", "--simple", "--no-remote"] +
                        authorityCase.arguments + (noDesktopContext ? ["--no-desktop-context"] : [])
                )
                #expect(result.status == .exited(0))
                #expect(result.standardError.isEmpty)
                #expect(result.standardOutput == """
                Dry run preview
                Instruction: Inspect TextEdit
                Requested foreground UI: \(authorityCase.requested)
                Effective UI authority: \(authorityCase.policy)
                Temporary clipboard paste: \(clipboardPermitted ? "yes" : "no")
                Automatic desktop context: \(noDesktopContext ? "no" : "yes")
                Model execution: skipped
                Tool calls: 0
                Session saved: no

                """)
            }
        }
    }

    @Test
    func `peekaboo taskless dry run is typed invalid usage`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }

        for prefix in [["agent"], ["agent", "run"]] {
            let jsonResult = try await TestChildProcess.runPeekaboo(
                prefix + ["--dry-run", "--json", "--no-remote"]
            )
            #expect(jsonResult.status == .exited(1))
            #expect(jsonResult.standardError.isEmpty)
            let response = try #require(
                JSONSerialization.jsonObject(with: Data(jsonResult.standardOutput.utf8)) as? [String: Any]
            )
            let error = try #require(response["error"] as? [String: Any])
            let debugLogs = response["debug_logs"] as? [String] ?? []
            #expect(response["success"] as? Bool == false)
            #expect(error["code"] as? String == "VALIDATION_ERROR")
            #expect((error["message"] as? String)?.contains("Task argument is required for --dry-run.") == true)
            #expect(!debugLogs.contains { $0.contains("Runtime host:") })
            #expect(!jsonResult.standardOutput.contains("Runtime host:"))

            let humanResult = try await TestChildProcess.runPeekaboo(
                prefix + ["--dry-run", "--simple", "--no-remote"]
            )
            #expect(humanResult.status == .exited(1))
            #expect(humanResult.standardOutput.isEmpty)
            #expect(humanResult.standardError.contains("Task argument is required for --dry-run."))
            #expect(!humanResult.standardError.contains("Runtime host:"))
        }
    }

    @Test
    @MainActor
    func `peekaboo learn prints comprehensive guide`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["learn", "--no-remote"])
        #expect(result.status == .exited(0))
        #expect(result.standardOutput.contains("# Peekaboo Comprehensive Guide"))
        #expect(result.standardOutput.contains("## Commander Command Signatures"))
        #expect(!result.standardOutput.contains("#### `shell`"))
        #expect(!result.standardOutput.contains("- **System**: shell"))
        #expect(!result.standardOutput.contains("type --app"))
        #expect(!result.standardOutput.contains("****"))
        #expect(result.standardOutput.contains("explicit fresh exact non-dialog snapshot receipt"))
        #expect(result.standardOutput.contains(TypeCommand.clearHelp))
        #expect(!result.standardOutput.contains("Clear the field before typing (Cmd+A, Delete)"))

        let clipboardMarker = try #require(result.standardOutput.range(of: "#### `clipboard`"))
        let clipboardTail = result.standardOutput[clipboardMarker.lowerBound...]
        let nextTool = clipboardTail.dropFirst().range(of: "\n#### `")?.lowerBound ?? clipboardTail.endIndex
        let clipboardSection = clipboardTail[..<nextTool]
        let compactClipboard = clipboardSection.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(compactClipboard.contains("Available actions are `status`, `get` and `save`"))
        #expect(compactClipboard.contains("Options: `status`, `get`, `save`"))
        #expect(!clipboardSection.contains("**Examples:**"))
        #expect(!clipboardSection.contains(#""action": "set""#))
        #expect(!clipboardSection.contains("peekaboo clipboard set"))

        let registeredRoots = Set(CommandRegistry.definitions().map(\.name))
        let expression = try NSRegularExpression(pattern: #"\bpeekaboo ([a-z][a-z0-9-]*)"#)
        let output = result.standardOutput
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        let documentedRoots: Set<String> = Set(expression.matches(in: output, range: range)
            .compactMap { match -> String? in
                guard let rootRange = Range(match.range(at: 1), in: output) else { return nil }
                return String(output[rootRange])
            })
        let unavailableRoots = documentedRoots.subtracting(registeredRoots).sorted()

        #expect(documentedRoots.contains("click"))
        #expect(unavailableRoots.isEmpty, "Learn documents unavailable CLI roots: \(unavailableRoots)")
    }

    @Test
    func `tools describe emits policy-usable background schemas`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }

        for toolName in ["app", "window", "clipboard"] {
            let result = try await TestChildProcess.runPeekaboo([
                "tools",
                "describe",
                toolName,
                "--json",
                "--no-remote",
            ])
            #expect(result.status == .exited(0))
            #expect(result.standardError.isEmpty)
            let payload = try Self.jsonDataPayload(from: result.standardOutput)
            let description = try #require(payload["description"] as? String)
            let schema = try #require(payload["input_schema"] as? [String: Any])
            let properties = try #require(schema["properties"] as? [String: Any])
            let action = try #require(properties["action"] as? [String: Any])
            let actions = try Set(#require(action["enum"] as? [String]))

            switch toolName {
            case "app":
                #expect(actions == Set(["launch", "quit", "hide", "list"]))
                #expect(properties["foreground"] == nil)
                #expect(!description.contains(#""action": "focus""#))
                #expect(!description.contains(#""action": "switch""#))
                #expect(description.contains("foreground-capable Agent session"))
            case "window":
                #expect(!actions.contains("focus"))
                #expect(properties["foreground"] == nil)
                #expect(description.contains("focus: Unavailable under background-only authority"))
            case "clipboard":
                #expect(actions == Set(["status", "get", "save"]))
                #expect(properties["text"] == nil)
                #expect(description.contains("persistently"))
                #expect(description.contains("shared clipboard state"))
            default:
                Issue.record("Unexpected tool \(toolName)")
            }
        }
    }

    @Test(.enabled(if: CLIRuntimeEnvironment.runAmbientStateTests))
    func `peekaboo visualizer emits JSON (success or error)`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let result = try await TestChildProcess.runPeekaboo(["visualizer", "--json", "--no-remote"])

        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        #expect(!payload.isEmpty)

        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from visualizer command.")
            return
        }

        guard let success = json["success"] as? Bool else {
            Issue.record("Visualizer JSON output missing 'success' field.")
            return
        }

        let exitedSuccessfully = result.status == .exited(0)
        #expect(exitedSuccessfully == success)
    }

    @Test
    func `peekaboo visualizer fails fast when visual feedback is disabled`() async throws {
        guard Self.ensureLocalRuntimeAvailable() else { return }
        let startTime = Date()
        let result = try await TestChildProcess.runPeekaboo(
            ["visualizer", "--json", "--no-remote"],
            environment: ["PEEKABOO_VISUAL_FEEDBACK": "false"]
        )
        let duration = Date().timeIntervalSince(startTime)

        let payload = !result.standardOutput.isEmpty ? result.standardOutput : result.standardError
        let data = Data(payload.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any] else {
            Issue.record("Expected JSON object output from visualizer command.")
            return
        }

        #expect(json["success"] as? Bool == false)
        #expect(result.status == .exited(1))
        #expect(duration < 1.0)
    }

    private static func withSavedClipboard(_ body: () async throws -> Void) async throws {
        let slot = "cli-runtime-smoke-\(UUID().uuidString)"
        let saveResult = try await TestChildProcess.runPeekaboo([
            "clipboard",
            "save",
            "--slot",
            slot,
            "--json",
            "--no-remote",
        ])

        guard saveResult.status == .exited(0) else {
            Issue.record("Unable to save current clipboard before smoke test; skipping clipboard mutation check.")
            return
        }

        do {
            try await body()
            _ = try await TestChildProcess.runPeekaboo([
                "clipboard",
                "restore",
                "--slot",
                slot,
                "--json",
                "--no-remote",
            ])
        } catch {
            _ = try? await TestChildProcess.runPeekaboo([
                "clipboard",
                "restore",
                "--slot",
                slot,
                "--json",
                "--no-remote",
            ])
            throw error
        }
    }

    private static func jsonDataPayload(from output: String) throws -> [String: Any] {
        let data = Data(output.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let json = object as? [String: Any],
              json["success"] as? Bool == true,
              let payload = json["data"] as? [String: Any]
        else {
            Issue.record("Expected successful JSON envelope.")
            return [:]
        }
        return payload
    }
}
