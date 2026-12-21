import CoreGraphics
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct ScreenServiceCoordinateTests {
    @Test(arguments: [
        (CGRect(x: 0, y: 0, width: 1440, height: 900), CGPoint.zero),
        (CGRect(x: 0, y: 900, width: 1440, height: 900), CGPoint(x: 0, y: -900)),
        (CGRect(x: 0, y: -768, width: 1024, height: 768), CGPoint(x: 0, y: 900)),
        (CGRect(x: -1440, y: 0, width: 1440, height: 900), CGPoint(x: -1440, y: 0)),
        (CGRect(x: 1440, y: 120, width: 1280, height: 720), CGPoint(x: 1440, y: 60)),
    ])
    func `Classic screen metadata uses global logical bounds`(frame: CGRect, expectedOrigin: CGPoint) {
        let display = LegacyScreenCaptureOperator.screenDisplayInfo(
            index: 1,
            appKitFrame: frame,
            primaryScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scaleFactor: 2)

        #expect(display.bounds == CGRect(origin: expectedOrigin, size: frame.size))
        #expect(display.index == 1)
        #expect(display.scaleFactor == 2)
    }

    @Test
    func `Screen lookup converts global display bounds before vertical matching`() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let above = CGRect(x: 0, y: 900, width: 1440, height: 900)
        let below = CGRect(x: 0, y: -900, width: 1440, height: 900)

        #expect(ScreenService.screenIndex(
            containingGlobalDisplayBounds: CGRect(x: 100, y: -800, width: 300, height: 200),
            appKitScreenFrames: [primary, above, below],
            primaryScreenFrame: primary) == 1)
        #expect(ScreenService.screenIndex(
            containingGlobalDisplayBounds: CGRect(x: 100, y: 1500, width: 300, height: 200),
            appKitScreenFrames: [primary, above, below],
            primaryScreenFrame: primary) == 2)
    }

    @Test
    func `Screen lookup falls back to largest overlap`() {
        let primary = CGRect(x: 0, y: 0, width: 100, height: 100)
        let right = CGRect(x: 100, y: 0, width: 100, height: 100)

        #expect(ScreenService.screenIndex(
            containingGlobalDisplayBounds: CGRect(x: -80, y: 10, width: 120, height: 80),
            appKitScreenFrames: [primary, right],
            primaryScreenFrame: primary) == 0)
    }
}
