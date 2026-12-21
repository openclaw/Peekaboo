import AppKit
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct ObservationTextDetectorTests {
    @Test(arguments: [1, 2], [1, 2])
    func `quick check and Sobel sample the candidate at bitmap scale`(scaleX: Int, scaleY: Int) throws {
        let bitmap = try self.whiteBitmap(scaleX: scaleX, scaleY: scaleY)
        let pixels = try #require(bitmap.bitmapData)
        for row in (10 * scaleY)..<(30 * scaleY) {
            memset(pixels + row * bitmap.bytesPerRow + 70 * scaleX * 3, 0, 10 * scaleX * 3)
        }
        for row in (50 * scaleY)..<(70 * scaleY) {
            memset(pixels + row * bitmap.bytesPerRow + 30 * scaleX * 3, 175, 10 * scaleX * 3)
        }
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        let detector = AcceleratedTextDetector()
        let topRight = NSRect(x: 60, y: 10, width: 20, height: 20)
        let bottomLeft = NSRect(x: 20, y: 50, width: 20, height: 20)

        #expect(detector.analyzeRegion(topRight, in: image).density == 1)
        let sobel = detector.analyzeRegion(bottomLeft, in: image)
        #expect(sobel.density == 2 / Float(20 * scaleX))
        #expect(sobel.hasText)
        #expect(detector.scoreRegionForLabelPlacement(topRight, in: image) == 0)
        #expect(detector.scoreRegionForLabelPlacement(bottomLeft, in: image) == 0)
        #expect(detector.scoreRegionForLabelPlacement(topRight.offsetBy(dx: 0, dy: 40), in: image) == 1)
        #expect(detector.scoreRegionForLabelPlacement(bottomLeft.offsetBy(dx: 0, dy: -40), in: image) == 1)
    }

    @Test
    func `quick check stays inside the clipped pixel bounds`() throws {
        let bitmap = try self.whiteBitmap(scaleX: 2, scaleY: 2)
        let pixels = try #require(bitmap.bitmapData)
        memset(pixels + 159 * bitmap.bytesPerRow + 199 * 3, 0, 3)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        let detector = AcceleratedTextDetector()
        let clipped = NSRect(x: 90, y: 70, width: 12, height: 12)
        let adjacent = NSRect(x: 90, y: 70, width: 9.5, height: 9.5)

        #expect(detector.scoreRegionForLabelPlacement(clipped, in: image) == 0)
        #expect(detector.scoreRegionForLabelPlacement(adjacent, in: image) == 1)
    }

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
        for row in 39...40 {
            memset(pixels + row * bitmap.bytesPerRow + 50 * 3, 175, 3)
        }
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        let rect = NSRect(origin: .zero, size: image.size)
        let detector = AcceleratedTextDetector()
        let result = detector.analyzeRegion(rect, in: image)
        #expect(result.density > 0 && result.density < 1)
        #expect(result.hasText == strokes)
        #expect(detector.scoreRegionForLabelPlacement(rect, in: image) == (strokes ? 0 : 1))
    }

    private func whiteBitmap(scaleX: Int, scaleY: Int) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 100 * scaleX, pixelsHigh: 80 * scaleY, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 24))
        let pixels = try #require(bitmap.bitmapData)
        memset(pixels, 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        bitmap.size = NSSize(width: 100, height: 80)
        return bitmap
    }
}
