import Commander
import CoreGraphics
import Foundation
import PeekabooAutomationKitTestSupport
import PeekabooCore
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

struct CaptureLiveBehaviorTests {
    private enum SelectorSurface: CaseIterable {
        case live
        case action
    }

    @Test
    func `resolveMode defaults to window when targeting app pid title or index`() throws {
        var cmd = CaptureLiveCommand()
        cmd.app = "Safari"
        #expect(try cmd.resolveMode() == .window)

        cmd.app = nil
        cmd.pid = 123
        #expect(try cmd.resolveMode() == .window)

        cmd.pid = nil
        cmd.windowTitle = "Log"
        #expect(try cmd.resolveMode() == .window)

        cmd.windowTitle = nil
        cmd.windowIndex = 0
        #expect(try cmd.resolveMode() == .window)
    }

    @Test
    func `resolveMode defaults to frontmost when no targeting`() throws {
        let cmd = CaptureLiveCommand()
        #expect(try cmd.resolveMode() == .frontmost)
    }

    @Test
    func `resolveMode uses area when region is provided`() throws {
        var cmd = CaptureLiveCommand()
        cmd.region = "10,20,300,200"
        #expect(try cmd.resolveMode() == .area)
        #expect(try cmd.parseRegion() == CGRect(x: 10, y: 20, width: 300, height: 200))
    }

    @Test
    func `resolveMode accepts region alias for area`() throws {
        var cmd = CaptureLiveCommand()
        cmd.mode = "region"
        cmd.region = "10,20,300,200"
        #expect(try cmd.resolveMode() == .area)
    }

    @Test
    func `resolveMode rejects invalid mode`() {
        var cmd = CaptureLiveCommand()
        cmd.mode = "banana"
        #expect(throws: ValidationError.self) {
            _ = try cmd.resolveMode()
        }
    }

    @Test
    func `parseRegion rejects malformed or empty dimensions`() {
        var invalid = CaptureLiveCommand()
        invalid.region = "1,2,3"
        #expect(throws: PeekabooError.self) {
            _ = try invalid.parseRegion()
        }

        var zero = CaptureLiveCommand()
        zero.region = "1,2,0,4"
        #expect(throws: PeekabooError.self) {
            _ = try zero.parseRegion()
        }
    }

    @Test
    func `parseRegion rejects non-finite values`() {
        for region in ["nan,2,3,4", "1,inf,3,4", "1,2,inf,4", "1,2,3,-inf"] {
            var live = CaptureLiveCommand()
            live.region = region
            #expect(throws: PeekabooError.self, "live \(region)") {
                _ = try live.parseRegion()
            }

            var action = CaptureActionCommand()
            action.region = region
            #expect(throws: PeekabooError.self, "action \(region)") {
                _ = try action.parseRegion()
            }
        }
    }

    @Test
    @MainActor
    func `capture live and action reject simultaneous title and index selectors`() throws {
        for surface in SelectorSurface.allCases {
            #expect(throws: ValidationError.self) {
                _ = try Self.selector(for: surface, title: "Draft", index: 0)
            }
        }
    }

    @Test
    @MainActor
    func `capture live and action reject duplicate exact title matches`() throws {
        let windows = [
            AutomationTestFixtures.window(windowID: 101, title: "Draft", index: 0),
            AutomationTestFixtures.window(windowID: 102, title: "Draft", index: 1),
        ]
        let expectedMessage =
            "Capture selector test window title 'Draft' is ambiguous " +
            "(id=101 index=0 'Draft'; id=102 index=1 'Draft'). " +
            "Select one --window-id or --window-index explicitly."

        for surface in SelectorSurface.allCases {
            let selector = try Self.selector(for: surface, title: "Draft")
            for inventory in [windows, Array(windows.reversed())] {
                do {
                    _ = try ExactWindowSelectorResolver.select(
                        from: inventory,
                        selector: selector,
                        operation: "Capture selector test",
                        vocabulary: .commandLine
                    )
                    Issue.record("Expected duplicate exact title selection to fail")
                } catch let error as ExactWindowSelectorResolutionError {
                    #expect(error.message == expectedMessage)
                }
            }
        }
    }

    @Test
    func `capture commands reject invalid diff strategy`() {
        var live = CaptureLiveCommand()
        live.diffStrategy = "slow"
        #expect(throws: ValidationError.self) {
            _ = try live.buildOptions()
        }

        var video = CaptureVideoCommand()
        video.diffStrategy = "slow"
        #expect(throws: ValidationError.self) {
            _ = try video.buildOptions()
        }
    }

    @Test
    @MainActor
    func `invalid resolution caps refuse live and action before dispatch`() async throws {
        let runtime = CommandRuntime(
            configuration: .init(verbose: false, jsonOutput: true, logLevel: nil),
            services: OwnerPolicyFixtureServices(ownerAware: true)
        )
        for cap in [Double.nan, .infinity, -.infinity, -1, 0, 0.5, 1e30] {
            var live = CaptureLiveCommand()
            live.resolutionCap = cap
            #expect(throws: PeekabooError.self) {
                _ = try live.buildOptions()
            }

            var action = CaptureActionCommand()
            action.runtime = runtime
            action.app = "Fixture"
            action.captureFocus = .foreground
            action.resolutionCap = cap
            action.command = ["/usr/bin/true"]
            let error = await #expect(throws: PeekabooError.self) {
                _ = try await action.executeActionCapture()
            }
            #expect(error?.localizedDescription.contains("resolution-cap") == true)
            #expect(action.captureFocusOutcome == nil)
            #expect(!action.captureMutationDispatched)
            #expect(!action.childCommandDispatched)
        }
        var live = CaptureLiveCommand()
        live.resolutionCap = 320.9
        #expect(try live.buildOptions().resolutionCap == 320)
    }

    @Test
    func `live cadence rejects nonfinite out of range and inverted rates`() {
        for idle in [Double.nan, 0, 0.099, 5.001] {
            var command = CaptureLiveCommand()
            command.idleFps = idle
            #expect(throws: CaptureCadenceValidationError.self) {
                _ = try command.buildOptions()
            }
        }

        for active in [Double.infinity, 0, 0.499, 15.001] {
            var command = CaptureLiveCommand()
            command.activeFps = active
            #expect(throws: CaptureCadenceValidationError.self) {
                _ = try command.buildOptions()
            }
        }

        var inverted = CaptureLiveCommand()
        inverted.idleFps = 5
        inverted.activeFps = 4
        #expect(throws: CaptureCadenceValidationError.self) {
            _ = try inverted.buildOptions()
        }
    }

    @Test
    func `cadence validation maps to a pre-dispatch validation error`() {
        let error = CaptureCadenceValidationError.activeBelowIdle(active: 4, idle: 5)
        #expect(CaptureLiveCommand().mapErrorToCode(error) == .VALIDATION_ERROR)
    }

    @Test
    func `Commander preserves negative cadence for shared validation`() throws {
        let command = try CaptureLiveCommand.parse(["--idle-fps", "-1"])
        #expect(command.idleFps == -1)
        #expect(throws: CaptureCadenceValidationError.self) {
            _ = try command.buildOptions()
        }
    }

    @Test
    func `Commander cadence metadata declares the complete validation contract`() {
        let live = CaptureLiveCommand.commanderSignature()
        let action = CaptureActionCommand.commanderSignature()

        for signature in [live, action] {
            let idleHelp = signature.options.first { $0.label == "idleFps" }?.help
            let activeHelp = signature.options.first { $0.label == "activeFps" }?.help
            #expect(idleHelp == "Idle FPS (default 2; finite range 0.1...5)")
            #expect(activeHelp == "Active FPS (default 8; finite range 0.5...15; must be >= idle FPS)")
        }
    }

    @Test
    func `human output preserves nonzero tiny frame deltas`() {
        #expect(CaptureLiveCommand.formatChangePercent(0) == "0.00")
        #expect(CaptureLiveCommand.formatChangePercent(0.004) == "0.004")
        #expect(CaptureLiveCommand.formatChangePercent(0.012) == "0.01")
    }

    @MainActor
    private static func selector(
        for surface: SelectorSurface,
        title: String?,
        index: Int? = nil
    ) throws -> InteractionTargetSelector {
        switch surface {
        case .live:
            var command = CaptureLiveCommand()
            command.app = "Fixture"
            command.windowTitle = title
            command.windowIndex = index
            return try command.validatedCaptureWindowSelector()
        case .action:
            var command = CaptureActionCommand()
            command.app = "Fixture"
            command.windowTitle = title
            command.windowIndex = index
            return try command.validatedCaptureWindowSelector()
        }
    }
}
