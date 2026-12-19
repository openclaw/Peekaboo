import CoreGraphics
import Testing
@testable import PeekabooAutomationKit

struct WatchFrameDifferTests {
    @Test(arguments: [CaptureOptions.DiffStrategy.fast, .quality])
    func `identical luma has no motion`(strategy: CaptureOptions.DiffStrategy) {
        let result = self.diff([0, 4, 25, 255], strategy: strategy)
        #expect(result.changePercent == 0)
        #expect(result.boundingBoxes.isEmpty)
        #expect(!result.downgraded)
    }

    @Test
    func `equal bytes with different geometry still force a full frame`() {
        let result = self.diff([0, 4, 25, 255], width: 4)
        #expect(result.changePercent == 100)
        #expect(result.boundingBoxes == [CGRect(x: 0, y: 0, width: 4, height: 1)])
    }

    @Test
    func `zero threshold still counts every pixel`() {
        let result = self.diff([0, 4, 25, 255], threshold: 0)
        #expect(result.changePercent == 100)
    }

    @Test
    func `subthreshold motion still contributes to quality score`() {
        let result = self.diff([0, 4, 25, 245], strategy: .quality)
        #expect(result.changePercent > 0)
        #expect(result.boundingBoxes.isEmpty)
    }

    @Test(arguments: [CaptureOptions.DiffStrategy.fast, .quality])
    func `motion follows edges without joining diagonals or wrapping rows`(strategy: CaptureOptions.DiffStrategy) {
        let pixels: [UInt8] = [
            1, 0, 1, 0, 0, 1,
            1, 1, 1, 0, 1, 0,
            0, 0, 0, 1, 0, 0,
            0, 1, 0, 0, 0, 0,
        ]
        let result = self.motion(pixels, width: 6, strategy: strategy)

        // The last speck extends the union even though it falls outside the four highlights.
        #expect(result.boundingBoxes == [
            CGRect(x: 0, y: 0, width: 6, height: 4),
            CGRect(x: 0, y: 0, width: 3, height: 2),
            CGRect(x: 5, y: 0, width: 1, height: 1),
            CGRect(x: 4, y: 1, width: 1, height: 1),
            CGRect(x: 3, y: 2, width: 1, height: 1),
        ])
    }

    @Test
    func `a surrounding component appears only once alongside the enclosed speck`() {
        let pixels: [UInt8] = [
            1, 1, 1, 1, 1,
            1, 0, 0, 0, 1,
            1, 0, 1, 0, 1,
            1, 0, 0, 0, 1,
            1, 1, 1, 1, 1,
        ]
        let result = self.motion(pixels, width: 5)
        #expect(result.boundingBoxes == [
            CGRect(x: 0, y: 0, width: 5, height: 5),
            CGRect(x: 2, y: 2, width: 1, height: 1),
        ])
    }

    @Test
    func `fractional projections merge in highlight order with stable ties`() {
        let result = self.motion([1, 0, 0, 0, 1, 1, 0, 1, 1], width: 9, originalWidth: 15)
        let scale = CGFloat(15) / 9
        let left = CGRect(x: 0, y: 0, width: scale, height: 1)
        let middle = CGRect(x: 4 * scale, y: 0, width: 2 * scale, height: 1)
        let right = CGRect(x: 7 * scale, y: 0, width: 2 * scale, height: 1)
        let union = middle.union(right).union(left)
        #expect(result.boundingBoxes == [union, middle, right, left])
    }

    @Test
    func `a fully changed mask uses the same projection as other components`() {
        let result = self.motion([1, 1, 1, 1, 1, 1, 1], width: 7, originalWidth: 29)
        let scale = CGFloat(29) / 7
        #expect(result.changePercent == 100)
        #expect(result.boundingBoxes == [CGRect(x: 0, y: 0, width: 7 * scale, height: 1)])
    }

    private func motion(
        _ pixels: [UInt8],
        width: Int,
        originalWidth: Int? = nil,
        strategy: CaptureOptions.DiffStrategy = .fast) -> WatchFrameDiffer.DiffResult
    {
        let height = pixels.count / width
        return WatchFrameDiffer.computeChange(using: .init(
            strategy: strategy,
            diffBudgetMs: nil,
            previous: .init(width: width, height: height, pixels: .init(repeating: 0, count: pixels.count)),
            current: .init(width: width, height: height, pixels: pixels),
            deltaThreshold: 1,
            originalSize: CGSize(width: originalWidth ?? width, height: height)))
    }

    private func diff(
        _ pixels: [UInt8],
        strategy: CaptureOptions.DiffStrategy = .fast,
        width: Int = 2,
        threshold: UInt8 = 18) -> WatchFrameDiffer.DiffResult
    {
        WatchFrameDiffer.computeChange(using: .init(
            strategy: strategy,
            diffBudgetMs: nil,
            previous: .init(width: 2, height: 2, pixels: [0, 4, 25, 255]),
            current: .init(width: width, height: pixels.count / width, pixels: pixels),
            deltaThreshold: threshold,
            originalSize: CGSize(width: width, height: pixels.count / width)))
    }
}
