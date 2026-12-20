import CoreGraphics
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@Suite(.serialized)
struct ObscuredWindowCaptureFallbackTests {
    private static func obscuredWindow(
        id: Int,
        title: String = "Background",
        bounds: CGRect = CGRect(x: 100, y: 100, width: 600, height: 400),
        index: Int = 0) -> ServiceWindowInfo
    {
        ServiceWindowInfo(
            windowID: id,
            title: title,
            bounds: bounds,
            isMinimized: true,
            isMainWindow: false,
            index: index,
            isOffScreen: true,
            layer: 0,
            isOnScreen: false)
    }

    @Test
    func `default capture filter still rejects off-screen windows`() {
        let window = Self.obscuredWindow(id: 1)
        #expect(!WindowFiltering.isRenderable(window, mode: .capture))
        #expect(WindowFiltering.isRenderableIgnoringScreenVisibility(window))
    }

    @Test
    func `bestWindow falls back to an obscured window when nothing is on screen`() {
        let obscured = Self.obscuredWindow(id: 2, title: "Foreground")
        #expect(ObservationTargetResolver.captureCandidates(from: [obscured]).isEmpty)
        #expect(ObservationTargetResolver.bestWindow(from: [obscured])?.windowID == 2)
    }

    @Test
    func `fallback still ignores windows that fail non-screen criteria`() {
        let tooSmall = Self.obscuredWindow(id: 3, bounds: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(ObservationTargetResolver.bestWindow(from: [tooSmall]) == nil)
    }
}
