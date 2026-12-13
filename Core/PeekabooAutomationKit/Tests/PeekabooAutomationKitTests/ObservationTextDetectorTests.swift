import AppKit
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct ObservationTextDetectorTests {
    @Test(arguments: [false, true])
    func `sobel distinguishes sparse noise from strokes`(strokes: Bool) throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 80, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 320, bitsPerPixel: 24))
        let pixels = try #require(bitmap.bitmapData)
        memset(pixels, 100, bitmap.bytesPerRow * bitmap.pixelsHigh)
        if strokes {
            for column in stride(from: 10, through: 80, by: 10) {
                for row in 28..<52 {
                    let width = row == 28 || row == 39 ? 8 : 2
                    memset(pixels + row * bitmap.bytesPerRow + column * 3, 255, width * 3)
                }
            }
        }
        // Intermediate center contrast forces the full Sobel pass for both images.
        memset(pixels + 39 * bitmap.bytesPerRow + 50 * 3, 175, 3)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        let rect = NSRect(origin: .zero, size: image.size)
        let detector = AcceleratedTextDetector()
        let result = detector.analyzeRegion(rect, in: image)
        #expect(result.density > 0 && result.density < 1)
        #expect(result.hasText == strokes)
        #expect(detector.scoreRegionForLabelPlacement(rect, in: image) == (strokes ? 0 : 1))
    }
}
