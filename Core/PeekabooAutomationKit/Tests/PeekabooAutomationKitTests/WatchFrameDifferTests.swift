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
