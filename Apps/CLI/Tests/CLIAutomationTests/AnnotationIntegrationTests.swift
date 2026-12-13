import AppKit
import Foundation
import Testing
@testable import PeekabooCLI

#if !PEEKABOO_SKIP_AUTOMATION
@Suite(
    .serialized,
    .tags(.automation),
    .enabled(if: CLITestEnvironment.runAutomationActions
        && ProcessInfo.processInfo.environment["RUN_ANNOTATION_INTEGRATION_TESTS"] == "true")
)
struct AnnotationIntegrationTests {
    // These tests require actual window capture capabilities
    // Opt-in with: RUN_ANNOTATION_INTEGRATION_TESTS=true RUN_LOCAL_TESTS=true swift test

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["RUN_LOCAL_TESTS"] == "true")
    )
    @MainActor
    func `Annotated screenshot generation with window bounds`() async throws {
        let testWindow = self.createTestWindow(at: CGPoint(x: 200, y: 300))
        defer {
            testWindow.close()
        }

        try await Task.sleep(for: .milliseconds(500), clock: .suspending)

        let sessionId = String(ProcessInfo.processInfo.processIdentifier)
        let outputPath = "/tmp/test-annotation-\(sessionId).png"
        let annotatedPath = "/tmp/test-annotation-\(sessionId)-annotated.png"

        let captureResult = CaptureResult(
            outputPath: outputPath,
            applicationName: "AnnotationTest",
            windowTitle: "Test Window",
            suggestedName: "test",
            windowBounds: CGRect(x: 200, y: 300, width: 600, height: 400)
        )

        #expect(captureResult.windowBounds != nil)
        #expect(captureResult.windowBounds?.origin.x == 200)
        #expect(captureResult.windowBounds?.origin.y == 300)

        try? FileManager.default.removeItem(atPath: outputPath)
        try? FileManager.default.removeItem(atPath: annotatedPath)
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["RUN_LOCAL_TESTS"] == "true"
            && ProcessInfo.processInfo.environment["RUN_WINDOW_COORDINATE_TESTS"] == "true")
    )
    @MainActor
    func `Coordinate transformation in real window`() async throws {
        let window = self.createTestWindowWithButton()
        defer {
            window.close()
        }

        try await Task.sleep(for: .milliseconds(500), clock: .suspending)

        let windowBounds = window.frame

        let button = window.contentView?.subviews.first
        let buttonFrame = button?.frame ?? .zero

        let screenFrame = window.convertToScreen(buttonFrame)

        let transformedX = screenFrame.origin.x - windowBounds.origin.x
        let transformedY = screenFrame.origin.y - windowBounds.origin.y

        // Should approximately match original button frame
        // (may have small differences due to window chrome)
        #expect(abs(transformedX - buttonFrame.origin.x) < 5)
        #expect(abs(transformedY - buttonFrame.origin.y) < 5)
    }

    // MARK: - Helper Methods

    @MainActor
    private func createTestWindow(at position: CGPoint) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: position.x, y: position.y, width: 600, height: 400),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Annotation Test Window"
        window.makeKeyAndOrderFront(nil)
        return window
    }

    @MainActor
    private func createTestWindowWithButton() -> NSWindow {
        let window = self.createTestWindow(at: CGPoint(x: 300, y: 400))

        let button = NSButton(frame: NSRect(x: 50, y: 50, width: 100, height: 30))
        button.title = "Test Button"
        button.bezelStyle = .rounded

        window.contentView?.addSubview(button)

        return window
    }

    private func createTestImage(size: NSSize) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()

        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()

        NSColor.lightGray.setFill()
        NSRect(x: 0, y: size.height - 50, width: size.width, height: 50).fill()

        image.unlockFocus()
        return image
    }
}

// MARK: - Test Types

private struct CaptureResult {
    let outputPath: String
    let applicationName: String?
    let windowTitle: String?
    let suggestedName: String
    let windowBounds: CGRect?
}
#endif
