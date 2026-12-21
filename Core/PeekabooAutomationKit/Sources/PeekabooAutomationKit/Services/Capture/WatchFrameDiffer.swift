import CoreGraphics
import Foundation

enum WatchFrameDiffer {
    struct LumaBuffer {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    struct DiffResult {
        let changePercent: Double
        let boundingBoxes: [CGRect]
        let downgraded: Bool
    }

    struct DiffInput {
        let strategy: WatchCaptureOptions.DiffStrategy
        let diffBudgetMs: Int?
        let previous: LumaBuffer?
        let current: LumaBuffer
        let deltaThreshold: UInt8
        let originalSize: CGSize
    }

    static func makeLumaBuffer(from image: CGImage, maxWidth: CGFloat) -> LumaBuffer {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1, maxWidth / max(width, height))
        let targetSize = CGSize(width: width * scale, height: height * scale)
        let w = Int(targetSize.width)
        let h = Int(targetSize.height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let context = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else {
            return LumaBuffer(width: 1, height: 1, pixels: [0])
        }
        context.draw(image, in: CGRect(origin: .zero, size: targetSize))
        return LumaBuffer(width: w, height: h, pixels: pixels)
    }

    static func computeChange(using input: DiffInput) -> DiffResult {
        guard let previous = input.previous else {
            // First frame: force 100% change and a full-frame box so downstream logic always keeps it.
            return self.fullFrameChange(originalSize: input.originalSize)
        }

        guard previous.width == input.current.width,
              previous.height == input.current.height
        else {
            // Luma coordinates are incomparable after a geometry change. Treat the current frame as wholly changed
            // instead of truncating unequal buffers and publishing a partial percentage or misplaced motion box.
            return self.fullFrameChange(originalSize: input.originalSize)
        }

        if input.deltaThreshold > 0,
           previous.pixels.count > 1,
           previous.pixels.count == input.current.pixels.count,
           memcmp(previous.pixels, input.current.pixels, previous.pixels.count) == 0
        {
            return DiffResult(changePercent: 0, boundingBoxes: [], downgraded: false)
        }

        // Motion boxes use the pixel threshold even when quality mode measures change with SSIM.
        let pixelDiff = self.computePixelDelta(
            previous: previous,
            current: input.current,
            deltaThreshold: input.deltaThreshold,
            originalSize: input.originalSize)

        var changePercent: Double
        switch input.strategy {
        case .fast:
            changePercent = pixelDiff.changePercent
        case .quality:
            if let budget = input.diffBudgetMs {
                let start = DispatchTime.now().uptimeNanoseconds
                let ssim = self.computeSSIM(previous: previous, current: input.current)
                let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                if elapsedMs > budget {
                    // Guardrail: fall back to fast diff if SSIM is too slow to keep the session responsive.
                    changePercent = pixelDiff.changePercent
                    return DiffResult(
                        changePercent: changePercent,
                        boundingBoxes: pixelDiff.boundingBoxes,
                        downgraded: true)
                } else {
                    changePercent = max(0, min(100, (1 - ssim) * 100))
                }
            } else {
                let ssim = self.computeSSIM(previous: previous, current: input.current)
                changePercent = max(0, min(100, (1 - ssim) * 100))
            }
        }

        return DiffResult(
            changePercent: changePercent,
            boundingBoxes: pixelDiff.boundingBoxes,
            downgraded: false)
    }

    private static func fullFrameChange(originalSize: CGSize) -> DiffResult {
        DiffResult(
            changePercent: 100.0,
            boundingBoxes: [CGRect(origin: .zero, size: originalSize)],
            downgraded: false)
    }

    static func computeSSIM(previous: LumaBuffer, current: LumaBuffer) -> Double {
        let count = min(previous.pixels.count, current.pixels.count)
        if count == 0 {
            return 0
        }

        var meanX: Double = 0
        var meanY: Double = 0
        for idx in 0..<count {
            meanX += Double(previous.pixels[idx])
            meanY += Double(current.pixels[idx])
        }
        meanX /= Double(count)
        meanY /= Double(count)

        var varianceX: Double = 0
        var varianceY: Double = 0
        var covariance: Double = 0
        for idx in 0..<count {
            let x = Double(previous.pixels[idx]) - meanX
            let y = Double(current.pixels[idx]) - meanY
            varianceX += x * x
            varianceY += y * y
            covariance += x * y
        }
        varianceX /= Double(count - 1)
        varianceY /= Double(count - 1)
        covariance /= Double(count - 1)

        let c1 = pow(0.01 * 255.0, 2.0)
        let c2 = pow(0.03 * 255.0, 2.0)

        let numerator = (2 * meanX * meanY + c1) * (2 * covariance + c2)
        let denominator = (meanX * meanX + meanY * meanY + c1) * (varianceX + varianceY + c2)

        guard denominator != 0 else { return 0 }
        return numerator / denominator
    }

    private static func computePixelDelta(
        previous: LumaBuffer,
        current: LumaBuffer,
        deltaThreshold: UInt8,
        originalSize: CGSize) -> DiffResult
    {
        let count = min(previous.pixels.count, current.pixels.count)
        if count == 0 {
            return DiffResult(changePercent: 0, boundingBoxes: [], downgraded: false)
        }

        var changed = 0
        var firstChanged = count
        var lastChanged = 0
        var mask = Array(repeating: false, count: count)
        for idx in 0..<count {
            let diff = abs(Int(previous.pixels[idx]) - Int(current.pixels[idx]))
            if diff >= deltaThreshold {
                changed += 1
                firstChanged = min(firstChanged, idx)
                lastChanged = idx
                mask[idx] = true
            }
        }

        let percent = (Double(changed) / Double(count)) * 100.0
        if changed == 0 {
            return DiffResult(changePercent: percent, boundingBoxes: [], downgraded: false)
        }

        let boxes = self.extractBoundingBoxes(
            mask: &mask,
            changedRange: firstChanged...lastChanged,
            changedCount: changed,
            frame: current,
            originalSize: originalSize)
        return DiffResult(changePercent: percent, boundingBoxes: boxes, downgraded: false)
    }

    /// Extract axis-aligned bounding boxes for connected components in the diff mask.
    private static func extractBoundingBoxes(
        mask: inout [Bool],
        changedRange: ClosedRange<Int>,
        changedCount: Int,
        frame: LumaBuffer,
        originalSize: CGSize) -> [CGRect]
    {
        let width = frame.width
        let height = frame.height
        guard width > 0, height > 0 else { return [] }
        let scaleX = originalSize.width / CGFloat(width)
        let scaleY = originalSize.height / CGFloat(height)
        if changedCount == mask.count, changedCount == width * height {
            // Preserve the component projection even when the scale is fractional.
            return [CGRect(x: 0, y: 0, width: CGFloat(width) * scaleX, height: CGFloat(height) * scaleY)]
        }

        let maxBoxes = 5
        var collected: [CGRect] = []
        var stack: [Int] = []

        // Clear pixels when pushing them so the mask doubles as the visited set.
        for seed in changedRange where mask[seed] {
            // Row-major discovery makes this the topmost row of the component.
            let minY = seed / width
            guard minY < height else { break }
            mask[seed] = false
            stack.append(seed)
            var minX = width
            var maxX = 0
            var maxY = minY

            while let pixel = stack.popLast() {
                let cx = pixel % width
                let cy = pixel / width
                minX = min(minX, cx)
                maxX = max(maxX, cx)
                maxY = max(maxY, cy)
                if cx > 0, mask[pixel - 1] {
                    mask[pixel - 1] = false
                    stack.append(pixel - 1)
                }
                if cx + 1 < width, mask[pixel + 1] {
                    mask[pixel + 1] = false
                    stack.append(pixel + 1)
                }
                if cy > 0, mask[pixel - width] {
                    mask[pixel - width] = false
                    stack.append(pixel - width)
                }
                if cy + 1 < height, mask[pixel + width] {
                    mask[pixel + width] = false
                    stack.append(pixel + width)
                }
            }
            collected.append(CGRect(
                x: CGFloat(minX) * scaleX,
                y: CGFloat(minY) * scaleY,
                width: CGFloat(maxX - minX + 1) * scaleX,
                height: CGFloat(maxY - minY + 1) * scaleY))
        }

        guard collected.count > 1 else { return collected }

        collected.sort { lhs, rhs in
            let lhsArea = lhs.width * lhs.height
            let rhsArea = rhs.width * rhs.height
            if lhsArea == rhsArea {
                return lhs.origin.y < rhs.origin.y
            }
            return lhsArea > rhsArea
        }

        // Fractional projections can round differently if the union order changes.
        let unionRect = collected.dropFirst().reduce(collected[0]) { partialResult, rect in
            partialResult.union(rect)
        }

        var result: [CGRect] = [unionRect]
        for rect in collected {
            guard result.count < maxBoxes else { break }
            if rect.equalTo(unionRect) {
                continue
            }
            result.append(rect)
        }

        return result
    }
}
