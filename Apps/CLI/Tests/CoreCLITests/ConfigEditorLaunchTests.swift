import Commander
import Darwin
import Foundation
import PeekabooCore
import Testing
@testable import PeekabooCLI

@Suite(.tags(.safe), .serialized)
struct ConfigEditorLaunchTests {
    @Test
    func `EditCommand terminates env options before an option-like editor`() {
        let arguments = ConfigCommand.EditCommand.editorProcessArguments(
            editor: "-S/usr/bin/touch /tmp/pwned",
            configPath: "/tmp/config.json"
        )

        #expect(arguments == ["--", "-S/usr/bin/touch /tmp/pwned", "/tmp/config.json"])
    }

    @Test
    func `EditCommand preserves a normal editor after the env option terminator`() {
        let arguments = ConfigCommand.EditCommand.editorProcessArguments(
            editor: "/usr/bin/nano",
            configPath: "/tmp/config.json"
        )

        #expect(arguments == ["--", "/usr/bin/nano", "/tmp/config.json"])
    }

    @Test
    func `EditCommand leaves the editor wait unbounded unless timeout is set`() {
        let command = ConfigCommand.EditCommand()
        #expect(command.timeout == nil)
    }

    @Test(arguments: [false, true])
    func `CLI print-path does not create configuration or launch an editor`(json: Bool) async throws {
        try await self.withTempConfigDir { dir in
            let arguments = [
                "peekaboo", "config", "edit", "--print-path",
                "--editor", dir.appendingPathComponent("missing-editor").path,
            ] + (json ? ["--json"] : [])
            let output = try await captureStandardOutputBytes {
                try await CommanderRuntimeExecutor.resolveAndRun(
                    arguments: arguments,
                    runtimeFactory: .init { _ in
                        Issue.record("Path lookup must not start services or migrate configuration")
                        throw ExitCode.failure
                    }
                )
            }
            let path = dir.appendingPathComponent("config.json").path
            if json {
                let response = try JSONDecoder().decode(ResultEnvelope<[String: String]>.self, from: output)
                #expect(response.success)
                #expect(response.data["path"] == path)
            } else {
                #expect(String(data: output, encoding: .utf8) == path + "\n")
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }

    @Test
    func `First edit returns one JSON success after the editor exits`() async throws {
        try await self.withTempConfigDir { dir in
            let editor = try self.makeEditor(in: dir, script: "test -s \"$1\" || exit 2")
            var command = ConfigCommand.EditCommand()
            command.editor = editor
            let output = try await captureStandardOutputBytes {
                try await command.run(using: self.makeRuntime(jsonOutput: true))
            }
            let response = try JSONDecoder().decode(ResultEnvelope<[String: String]>.self, from: output)
            #expect(response.success)
            #expect(response.data["path"] == dir.appendingPathComponent("config.json").path)
            #expect(response.data["editor"] == editor)
            #expect(response.data["message"] == "Configuration edited successfully")
        }
    }

    @Test
    func `First edit returns only the editor failure in JSON`() async throws {
        try await self.withTempConfigDir { dir in
            let editor = try self.makeEditor(in: dir, script: "exit 7")
            let response = try await self.failedEdit(editor: editor)
            #expect(response.error?.code == "EDITOR_FAILED")
            #expect(response.error?.message.contains("status 7") == true)
        }
    }

    @Test
    func `Invalid edits fail even when the editor exits successfully`() async throws {
        try await self.withTempConfigDir { dir in
            let config = dir.appendingPathComponent("config.json")
            try Data("{}".utf8).write(to: config)
            let editor = try self.makeEditor(in: dir, script: "printf '{' > \"$1\"")
            let response = try await self.failedEdit(editor: editor)
            #expect(response.error?.code == "VALIDATION_ERROR")
            #expect(try Data(contentsOf: config) == Data("{".utf8))
        }
    }

    @Test
    func `Editor stdout cannot contaminate JSON for an existing configuration`() async throws {
        try await self.withTempConfigDir { dir in
            try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
            var command = ConfigCommand.EditCommand()
            command.editor = try self.makeEditor(in: dir, script: "echo editing")
            let output = try await captureStandardOutputBytes {
                try await command.run(using: self.makeRuntime(jsonOutput: true))
            }
            let response = try JSONDecoder().decode(JSONResponse.self, from: output)
            #expect(response.success)
        }
    }

    private func makeEditor(in directory: URL, script: String) throws -> String {
        let editor = directory.appendingPathComponent("editor")
        try ("#!/bin/sh\n" + script + "\n").write(to: editor, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: editor.path)
        return editor.path
    }

    private func failedEdit(editor: String) async throws -> JSONResponse {
        var command = ConfigCommand.EditCommand()
        command.editor = editor
        let output = try await captureStandardOutputBytes {
            let exit = await #expect(throws: ExitCode.self) {
                try await command.run(using: self.makeRuntime(jsonOutput: true))
            }
            #expect(exit == .failure)
        }
        let response = try JSONDecoder().decode(JSONResponse.self, from: output)
        #expect(!response.success)
        return response
    }

    @Test
    func `EditCommand bounds a non-exiting editor`() async throws {
        try await self.withTempConfigDir { dir in
            let fileManager = FileManager.default
            let editor = dir.appendingPathComponent("hanging-editor")
            let pidFile = dir.appendingPathComponent("editor.pid")
            let script = """
            #!/bin/sh
            printf '%s\\n' "$$" > "\(pidFile.path)"
            trap '' TERM
            exec /bin/sleep 60
            """
            try script.write(to: editor, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: editor.path)

            var command = ConfigCommand.EditCommand()
            command.editor = editor.path
            // Give the shell time to record its PID under CPU contention before the timeout reaps it.
            command.timeout = .seconds(3)

            let runtime = self.makeRuntime()
            let startedAt = ContinuousClock.now
            let exitCode = await #expect(throws: ExitCode.self) {
                try await command.run(using: runtime)
            }
            #expect(exitCode == ExitCode.failure)
            // The three-second timeout permits two more seconds of termination cleanup.
            // Leave generous scheduling headroom while staying far below the editor's 60-second natural exit.
            #expect(startedAt.duration(to: .now) < .seconds(20))

            let pidText = try String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = try #require(Int32(pidText))
            errno = 0
            #expect(kill(pid, 0) == -1)
            #expect(errno == ESRCH)
        }
    }

    private func makeRuntime(jsonOutput: Bool = false) -> CommandRuntime {
        CommandRuntime(
            configuration: .init(verbose: false, jsonOutput: jsonOutput, logLevel: nil),
            services: PeekabooServices()
        )
    }

    private func withTempConfigDir(_ body: (URL) async throws -> Void) async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-config-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let environmentKeys = [
            "PEEKABOO_CONFIG_DIR",
            "PEEKABOO_CONFIG_NONINTERACTIVE",
            "PEEKABOO_CONFIG_DISABLE_MIGRATION",
        ]
        let previous = Dictionary(uniqueKeysWithValues: environmentKeys.map { key in
            (key, getenv(key).map { String(cString: $0) })
        })

        setenv("PEEKABOO_CONFIG_DIR", tempDir.path, 1)
        setenv("PEEKABOO_CONFIG_NONINTERACTIVE", "1", 1)
        setenv("PEEKABOO_CONFIG_DISABLE_MIGRATION", "1", 1)
        PeekabooCore.ConfigurationManager.shared.resetForTesting()

        defer {
            for key in environmentKeys {
                if case let value?? = previous[key] {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
            PeekabooCore.ConfigurationManager.shared.resetForTesting()
            try? FileManager.default.removeItem(at: tempDir)
        }

        try await body(tempDir)
    }
}
