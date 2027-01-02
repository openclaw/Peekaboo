import CoreGraphics
import Foundation
import PeekabooFoundation
import Testing
@_spi(Testing) @testable import PeekabooAutomationKit

@MainActor
struct ScreenCaptureWindowShareabilityTests {
    @Test
    func `non-shareable windows report a capture diagnostic instead of a display fallback`() throws {
        let error = try #require(ScreenCaptureKitOperator.nonShareableWindowError(
            windowID: 42,
            sharingState: WindowSharingState.none))
        let message = try #require(error.errorDescription)

        #expect(message.contains("42"))
        #expect(message.contains("sharing disabled"))
        #expect(message.contains("kCGWindowSharingState = 0"))
    }

    @Test(arguments: [WindowSharingState?.none, WindowSharingState.readOnly, WindowSharingState.readWrite])
    func `shareable or unknown windows keep the normal capture path`(sharingState: WindowSharingState?) {
        #expect(ScreenCaptureKitOperator.nonShareableWindowError(
            windowID: 42,
            sharingState: sharingState) == nil)
    }
}
