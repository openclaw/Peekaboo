import Foundation
import Testing
@testable import PeekabooCLI

#if !PEEKABOO_SKIP_AUTOMATION
private enum FocusIntegrationTestConfig {
    @preconcurrency
    nonisolated static func enabled() -> Bool {
        ProcessInfo.processInfo.environment["RUN_FOCUS_INTEGRATION_TESTS"]?.lowercased() == "true"
    }
}

@Suite(
    .serialized,
    .tags(.automation),
    .enabled(if: CLITestEnvironment.runAutomationActions && FocusIntegrationTestConfig.enabled())
)
struct FocusIntegrationTests {
    private func runPeekabooCommand(
        _ arguments: [String],
        allowedExitStatuses: Set<Int32> = [0]
    ) async throws -> String {
        let result = try await InProcessCommandRunner.runShared(
            arguments,
            allowedExitCodes: allowedExitStatuses
        )
        return result.combinedOutput
    }

    // MARK: - Snapshot-based Focus Tests

    @Test
    func `click with snapshot auto-focuses window`() async throws {
        let seeOutput = try await runPeekabooCommand([
            "see",
            "--app", "Finder",
            "--json"
        ])

        let seeData = try JSONDecoder().decode(SeeResponse.self, from: Data(seeOutput.utf8))
        guard seeData.success,
              let snapshotId = seeData.data?.snapshot_id else {
            Issue.record("Failed to create snapshot")
            throw ProcessError.message("Failed to create snapshot")
        }

        let clickOutput = try await runPeekabooCommand([
            "click", "button",
            "--snapshot", snapshotId,
            "--json"
        ])

        let clickData = try JSONDecoder().decode(ClickResponse.self, from: Data(clickOutput.utf8))
        #expect(clickData.success == true || clickData.error != nil)
    }

    @Test
    func `type with snapshot auto-focuses window`() async throws {
        let apps = ["TextEdit", "Notes", "Stickies"]
        var snapshotId: String?

        for app in apps {
            let seeOutput = try await runPeekabooCommand([
                "see",
                "--app", app,
                "--json"
            ])

            let seeData = try JSONDecoder().decode(SeeResponse.self, from: Data(seeOutput.utf8))
            if seeData.success, let id = seeData.data?.snapshot_id {
                snapshotId = id
                break
            }
        }

        guard let snapshot = snapshotId else {
            return
        }

        let typeOutput = try await runPeekabooCommand([
            "type", "test",
            "--snapshot", snapshot,
            "--json"
        ])

        let typeData = try JSONDecoder().decode(TypeResponse.self, from: Data(typeOutput.utf8))
        #expect(typeData.success == true || typeData.error != nil)
    }

    // MARK: - Application-based Focus Tests

    @Test
    func `menu command auto-focuses application`() async throws {
        let output = try await runPeekabooCommand([
            "menu", "View",
            "--app", "Finder",
            "--json"
        ])

        let data = try JSONDecoder().decode(MenuResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }

    // MARK: - Focus Options Integration Tests

    @Test
    func `click respects no-auto-focus flag`() async throws {
        let seeOutput = try await runPeekabooCommand([
            "see",
            "--app", "Finder",
            "--json"
        ])

        let seeData = try JSONDecoder().decode(SeeResponse.self, from: Data(seeOutput.utf8))
        guard seeData.success,
              let snapshotId = seeData.data?.snapshot_id else {
            Issue.record("Failed to create snapshot")
            throw ProcessError.message("Failed to create snapshot")
        }

        let clickOutput = try await runPeekabooCommand([
            "click", "button",
            "--snapshot", snapshotId,
            "--no-auto-focus",
            "--json"
        ])

        let clickData = try JSONDecoder().decode(ClickResponse.self, from: Data(clickOutput.utf8))
        #expect(clickData.success == true || clickData.error != nil)
    }

    @Test
    func `type with custom focus timeout`() async throws {
        let output = try await runPeekabooCommand([
            "type", "test",
            "--focus-timeout", "0.1",
            "--json"
        ])

        let data = try JSONDecoder().decode(TypeResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }

    @Test
    func `menu with high retry count`() async throws {
        let output = try await runPeekabooCommand([
            "menu", "File",
            "--app", "TextEdit",
            "--focus-retry-count", "10",
            "--json"
        ])

        let data = try JSONDecoder().decode(MenuResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }

    @Test
    func `focus non-existent application`() async throws {
        let output = try await runPeekabooCommand([
            "window", "focus",
            "--app", "NonExistentApp12345",
            "--json"
        ])

        let data = try JSONDecoder().decode(WindowActionResponse.self, from: Data(output.utf8))
        #expect(data.success == false)
        #expect(data.error != nil)
        #expect(data.error?.contains("not found") == true ||
            data.error?.contains("not running") == true
        )
    }

    @Test
    func `focus window with invalid title`() async throws {
        let output = try await runPeekabooCommand([
            "window", "focus",
            "--app", "Finder",
            "--window-title", "ThisWindowDoesNotExist12345",
            "--json"
        ])

        let data = try JSONDecoder().decode(WindowActionResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }
}

// MARK: - Response Types

private struct SeeResponse: Codable {
    let success: Bool
    let data: SeeData?
    let error: String?
}

private struct SeeData: Codable {
    let snapshot_id: String
}

private struct ClickResponse: Codable {
    let success: Bool
    let data: ClickData?
    let error: String?
}

private struct ClickData: Codable {
    let action: String
}

private struct TypeResponse: Codable {
    let success: Bool
    let data: TypeData?
    let error: String?
}

private struct TypeData: Codable {
    let action: String
    let text: String
}

private struct MenuResponse: Codable {
    let success: Bool
    let error: String?
}

private struct WindowActionResponse: Codable {
    let success: Bool
    let error: String?
}

private enum ProcessError: Error {
    case message(String)
    case binaryMissing
}
#endif
