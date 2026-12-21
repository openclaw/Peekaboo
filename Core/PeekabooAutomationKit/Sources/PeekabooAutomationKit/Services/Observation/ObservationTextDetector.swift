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
        guard let bitmap = self.getBitmapRep(from: image),
              let pixels = self.pixelRect(for: rect, imageSize: image.size, bitmap: bitmap)
        else {
            return EdgeDensityResult(density: 0, hasText: false)
        }

        if let quickResult = self.performQuickCheck(pixels, in: bitmap) {
            return quickResult
        }

        guard let buffer = self.extractRegionAsBuffer(pixels, from: bitmap) else {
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

    private func pixelRect(for rect: NSRect, imageSize: NSSize, bitmap: NSBitmapImageRep) -> NSRect? {
        guard imageSize.width > 0, imageSize.height > 0, !rect.isEmpty else { return nil }

        // The placer already converted drawing coordinates to top-left image points.
        let bounds = NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        let scale = CGAffineTransform(scaleX: bounds.width / imageSize.width, y: bounds.height / imageSize.height)
        let pixels = rect.applying(scale).integral.intersection(bounds)
        return pixels.isEmpty ? nil : pixels
    }

    private func performQuickCheck(_ rect: NSRect, in bitmap: NSBitmapImageRep) -> EdgeDensityResult? {
        let lastX = rect.maxX - 1
        let lastY = rect.maxY - 1
        let points = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: lastX, y: rect.minY),
            CGPoint(x: rect.midX, y: rect.midY),
            CGPoint(x: rect.minX, y: lastY),
            CGPoint(x: lastX, y: lastY),
        ]

        var brightnesses: [Float] = []
        for point in points {
            if let color = bitmap.colorAt(x: Int(point.x), y: Int(point.y)) {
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

    private func extractRegionAsBuffer(_ rect: NSRect, from bitmap: NSBitmapImageRep) -> vImage_Buffer? {
        let width = Int(rect.width)
        let height = Int(rect.height)
        let targetWidth = min(width, self.maxBufferWidth)
        let targetHeight = min(height, self.maxBufferHeight)

        let bufferSize = targetWidth * targetHeight
        guard let bufferData = malloc(bufferSize) else { return nil }

        var buffer = vImage_Buffer()
        buffer.data = bufferData
        buffer.width = vImagePixelCount(targetWidth)
        buffer.height = vImagePixelCount(targetHeight)
        buffer.rowBytes = targetWidth

        let pixelData = bufferData.assumingMemoryBound(to: UInt8.self)

        for y in 0..<targetHeight {
            let sourceY = Int(rect.minY) + (y * height) / targetHeight
            for x in 0..<targetWidth {
                let sourceX = Int(rect.minX) + (x * width) / targetWidth

                if let color = bitmap.colorAt(x: sourceX, y: sourceY) {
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

    private func calculateBrightness(_ color: NSColor) -> Float {
        guard let rgbColor = color.usingColorSpace(.deviceRGB) else {
            return 0.5
        }

        return Float(rgbColor.redComponent) * 0.299 +
            Float(rgbColor.greenComponent) * 0.587 +
            Float(rgbColor.blueComponent) * 0.114
    }
}
