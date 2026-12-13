import Accelerate
import AppKit
import CoreGraphics
import Foundation
import PeekabooFoundation

@MainActor
final class AcceleratedTextDetector {
    struct EdgeDensityResult {
        let density: Float
        let hasText: Bool
    }

    private let sobelXKernel: [Int16] = [
        -1, 0, 1,
        -2, 0, 2,
        -1, 0, 1,
    ]

    private let sobelYKernel: [Int16] = [
        -1, -2, -1,
        0, 0, 0,
        1, 2, 1,
    ]

    private let maxBufferWidth: Int = 200
    private let maxBufferHeight: Int = 100

    private let edgeThreshold: UInt8 = 30

    private let logger: ObservationAnnotationLog

    init(logger: ObservationAnnotationLog = .disabled) {
        self.logger = logger
    }

    func analyzeRegion(_ rect: NSRect, in image: NSImage) -> EdgeDensityResult {
        if let quickResult = performQuickCheck(rect, in: image) {
            return quickResult
        }

        guard let buffer = extractRegionAsBuffer(rect, from: image) else {
            return EdgeDensityResult(density: 0, hasText: false)
        }

        defer { free(buffer.data) }
        let density = self.edgeDensity(in: buffer)
        return EdgeDensityResult(density: density, hasText: density > 0.03)
    }

    /// Scores a region for label placement (higher = better)
    func scoreRegionForLabelPlacement(_ rect: NSRect, in image: NSImage) -> Float {
        let result = self.analyzeRegion(rect, in: image)

        self.logger.verbose("Edge detection for region", category: "LabelPlacement", metadata: [
            "rect": "\(rect)",
            "density": result.density,
            "hasText": result.hasText,
        ])

        if result.hasText {
            return 0
        }
        if result.density < 0.01 {
            return 1
        }
        return exp(-result.density * 100.0)
    }

    private func performQuickCheck(_ rect: NSRect, in image: NSImage) -> EdgeDensityResult? {
        let points = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.midX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]

        guard let bitmap = getBitmapRep(from: image) else { return nil }

        var brightnesses: [Float] = []
        for point in points {
            if let color = getPixelColor(at: point, from: bitmap) {
                brightnesses.append(self.calculateBrightness(color))
            }
        }

        guard !brightnesses.isEmpty else { return nil }

        let minBrightness = brightnesses.min() ?? 0
        let maxBrightness = brightnesses.max() ?? 0
        let contrast = maxBrightness - minBrightness

        if contrast < 0.1 {
            return EdgeDensityResult(density: 0.0, hasText: false)
        }

        if contrast > 0.6 {
            return EdgeDensityResult(density: 1.0, hasText: true)
        }

        return nil
    }

    private func extractRegionAsBuffer(_ rect: NSRect, from image: NSImage) -> vImage_Buffer? {
        guard let bitmap = getBitmapRep(from: image) else { return nil }

        let imageRect = NSRect(origin: .zero, size: image.size)
        let clampedRect = rect.intersection(imageRect)

        guard !clampedRect.isEmpty else { return nil }

        let shouldDownsample = clampedRect.width > CGFloat(self.maxBufferWidth) ||
            clampedRect.height > CGFloat(self.maxBufferHeight)

        let targetWidth = shouldDownsample ? self.maxBufferWidth : Int(clampedRect.width)
        let targetHeight = shouldDownsample ? self.maxBufferHeight : Int(clampedRect.height)

        let bufferSize = targetWidth * targetHeight
        guard let bufferData = malloc(bufferSize) else { return nil }

        var buffer = vImage_Buffer()
        buffer.data = bufferData
        buffer.width = vImagePixelCount(targetWidth)
        buffer.height = vImagePixelCount(targetHeight)
        buffer.rowBytes = targetWidth

        let pixelData = bufferData.assumingMemoryBound(to: UInt8.self)

        for y in 0..<targetHeight {
            for x in 0..<targetWidth {
                let sourceX = Int(clampedRect.minX) + (x * Int(clampedRect.width)) / targetWidth
                let sourceY = Int(clampedRect.minY) + (y * Int(clampedRect.height)) / targetHeight

                if let color = bitmap.colorAt(x: sourceX, y: Int(image.size.height) - sourceY - 1) {
                    let brightness = self.calculateBrightness(color)
                    pixelData[y * targetWidth + x] = UInt8(brightness * 255)
                } else {
                    pixelData[y * targetWidth + x] = 128
                }
            }
        }

        return buffer
    }

    private func edgeDensity(in buffer: vImage_Buffer) -> Float {
        let pixelCount = Int(buffer.width * buffer.height)
        func gradient(_ kernel: [Int16]) -> [UInt8] {
            var source = buffer
            var pixels = [UInt8](repeating: 128, count: pixelCount)
            pixels.withUnsafeMutableBytes { bytes in
                var output = vImage_Buffer(
                    data: bytes.baseAddress, height: buffer.height, width: buffer.width, rowBytes: Int(buffer.width))
                _ = vImageConvolveWithBias_Planar8(
                    &source, &output, nil, 0, 0, kernel, 3, 3, 1, 128, 0, vImage_Flags(kvImageEdgeExtend))
            }
            return pixels
        }

        let horizontal = gradient(self.sobelXKernel)
        let vertical = gradient(self.sobelYKernel)
        var edges = 0
        for index in 0..<pixelCount {
            let magnitude = abs(Int(horizontal[index]) - 128) + abs(Int(vertical[index]) - 128)
            if min(magnitude, 255) > self.edgeThreshold {
                edges += 1
            }
        }
        return Float(edges) / Float(pixelCount)
    }

    private func getBitmapRep(from image: NSImage) -> NSBitmapImageRep? {
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData)
        else {
            return nil
        }
        return bitmap
    }

    private func getPixelColor(at point: CGPoint, from bitmap: NSBitmapImageRep) -> NSColor? {
        let x = Int(point.x)
        let y = Int(bitmap.size.height - point.y - 1) // Flip Y coordinate

        guard x >= 0, x < bitmap.pixelsWide,
              y >= 0, y < bitmap.pixelsHigh
        else {
            return nil
        }

        return bitmap.colorAt(x: x, y: y)
    }

    private func calculateBrightness(_ color: NSColor) -> Float {
        guard let rgbColor = color.usingColorSpace(.deviceRGB) else {
            return 0.5
        }

        return Float(rgbColor.redComponent) * 0.299 +
            Float(rgbColor.greenComponent) * 0.587 +
            Float(rgbColor.blueComponent) * 0.114
    }
}
