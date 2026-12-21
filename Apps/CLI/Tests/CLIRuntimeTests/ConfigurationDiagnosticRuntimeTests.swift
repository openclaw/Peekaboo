import Foundation
import Subprocess
import Testing

struct ConfigurationDiagnosticRuntimeTests {
    private struct Envelope: Decodable {
        let success: Bool
    }

    enum Fixture: String, CaseIterable {
        case truncated = "{"
        case wrongType = #"{"agent":{"maxTokens":"wrong"}}"#
        case splitNumber = #"{"agent":{"maxTokens":1/**/2}}"#
        case splitBoolean = #"{"agent":{"showThoughts":tr/**/ue}}"#
        case unclosedComment = "{} /* unfinished"
        case valid = "{} /* valid */"
    }

    @Test(arguments: [
        ["config", "validate"],
        ["config", "provider", "list"],
        ["tools"],
    ], Fixture.allCases)
    func `configuration diagnostics`(arguments: [String], fixture: Fixture) async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(fixture.rawValue.utf8).write(to: root.appendingPathComponent("config.json"))
        let result = try await TestChildProcess.runPeekaboo(
            arguments + ["--json", "--no-remote"],
            environment: [
                "PEEKABOO_CONFIG_DIR": root.path,
                "PEEKABOO_CONFIG_DISABLE_MIGRATION": "1",
                "PEEKABOO_CHECK_BUILD_STALENESS": "0",
            ]
        )

        let valid = fixture == .valid
        let success = valid || arguments != ["config", "validate"]
        #expect(result.status == .exited(success ? 0 : 1))
        let warnings = result.standardError.split(separator: "\n").filter { $0.hasPrefix("Warning: ") }
        #expect(warnings.count == (valid ? 0 : 1))
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(result.standardOutput.utf8))
        #expect(envelope.success == success)
    }

    @Test
    func `migration keeps JSON output intact`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent(".config/peekaboo")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let original = Data(#"{"agent":{"maxTokens":42}}"#.utf8)
        try original.write(to: legacy.appendingPathComponent("config.json"))
        let destination = root.appendingPathComponent("current")
        let result = try await TestChildProcess.runPeekaboo(
            ["config", "validate", "--json", "--no-remote"],
            environment: [
                "HOME": root.path,
                "CFFIXED_USER_HOME": root.path,
                "PEEKABOO_CONFIG_DIR": destination.path,
                "PEEKABOO_CONFIG_DISABLE_MIGRATION": "0",
                "PEEKABOO_CHECK_BUILD_STALENESS": "0",
            ]
        )

        #expect(result.status == .exited(0))
        #expect(try Data(contentsOf: destination.appendingPathComponent("config.json")) == original)
        #expect(result.standardError.contains("Migrated configuration from \(legacy.path)"))
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(result.standardOutput.utf8))
        #expect(envelope.success)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
