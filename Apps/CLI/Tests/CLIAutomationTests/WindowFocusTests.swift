import Foundation
import PeekabooCore
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

@MainActor
@Suite(.tags(.safe))
struct WindowFocusOptionsTests {
    @Test
    func `window focus command help includes Space options`() async throws {
        let output = try await InProcessCommandRunner.runShared(["window", "focus", "--help"]).combinedOutput

        #expect(output.contains("Bring a window to the foreground"))
        #expect(output.contains("--space-switch"))
        #expect(!output.contains("--no-space-switch"))
        #expect(output.contains("--bring-to-current-space"))
        #expect(output.contains("Switch to the window's Space if on a different Space"))
        #expect(output.contains("Bring window to current Space instead of switching"))
    }

    @Test(arguments: [[], ["--space-switch"], ["--bring-to-current-space"]])
    func `Window focus forwards opt-in Space options`(flags: [String]) async throws {
        let command = try WindowCommand.FocusSubcommand.parse(["--app", "Finder"] + flags)
        let window = ServiceWindowInfo(
            windowID: 77,
            title: "Fixture",
            bounds: CGRect(x: 0, y: 0, width: 300, height: 200)
        )
        .withMutationIdentityForTesting(ownerProcessIdentifier: 42, ownerProcessStartIdentity: 7)
        let result = try await ensureFocused(
            preparedWindow: window,
            applicationName: "Finder",
            options: command.focusOptions.asFocusOptions,
            services: TestServicesFactory.makePeekabooServices(),
            focusResultProvider: { windowID, options, _ in
                #expect(windowID == 77)
                #expect(options.switchSpace == flags.contains("--space-switch"))
                #expect(options.bringToCurrentSpace == flags.contains("--bring-to-current-space"))
                return .dispatchedUnverified(
                    delivery: .init(mechanism: .composite, mode: .foreground),
                    evidence: .deliveryAccepted
                )
            }
        )
        #expect(result.outcome != nil)
    }
}

#if !PEEKABOO_SKIP_AUTOMATION
private enum WindowFocusTestConfig {
    @preconcurrency
    nonisolated static func enabled() -> Bool {
        ProcessInfo.processInfo.environment["RUN_WINDOW_FOCUS_TESTS"]?.lowercased() == "true"
    }
}

@Suite(
    .serialized,
    .tags(.automation),
    .enabled(if: CLITestEnvironment.runAutomationActions && WindowFocusTestConfig.enabled())
)
struct WindowFocusTests {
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

    @Test
    func `click command has focus options`() async throws {
        let output = try await runPeekabooCommand(["click", "--help"])

        #expect(output.contains("--no-auto-focus"))
        #expect(output.contains("--focus-timeout"))
        #expect(output.contains("--focus-retry-count"))
        #expect(output.contains("--space-switch"))
        #expect(output.contains("--bring-to-current-space"))
        #expect(output.contains("Disable automatic focus before interaction"))
    }

    @Test
    func `type command has focus options`() async throws {
        let output = try await runPeekabooCommand(["type", "--help"])

        #expect(output.contains("--no-auto-focus"))
        #expect(output.contains("--focus-timeout"))
        #expect(output.contains("--focus-retry-count"))
        #expect(output.contains("--space-switch"))
        #expect(output.contains("--bring-to-current-space"))
    }

    @Test
    func `menu command has focus options`() async throws {
        let output = try await runPeekabooCommand(["menu", "--help"])

        #expect(output.contains("--no-auto-focus"))
        #expect(output.contains("--focus-timeout"))
        #expect(output.contains("--focus-retry-count"))
        #expect(output.contains("--space-switch"))
        #expect(output.contains("--bring-to-current-space"))
    }

    // MARK: - Focus Options Behavior Tests

    @Test
    func `type with custom focus timeout`() async throws {
        let output = try await runPeekabooCommand([
            "type", "test",
            "--focus-timeout", "2.5",
            "--json"
        ])

        let data = try JSONDecoder().decode(JSONResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }

    @Test
    func `menu with focus retry count`() async throws {
        let output = try await runPeekabooCommand([
            "menu", "File > New",
            "--app", "TextEdit",
            "--focus-retry-count", "5",
            "--json"
        ])

        let data = try JSONDecoder().decode(JSONResponse.self, from: Data(output.utf8))
        #expect(data.success == true || data.error != nil)
    }
}

// MARK: - Test Helpers

private struct JSONResponse: Codable {
    let success: Bool
    let error: String?
}
#endif
