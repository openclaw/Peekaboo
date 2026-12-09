import Foundation
import Testing
@testable import PeekabooAutomationKit

struct WindowTrackerTimingTests {
    @Test
    func `a poll interval past UInt64 nanoseconds stays a duration`() {
        let seconds = 20_000_000_000_000.0 / 1000.0
        #expect(WindowTrackerTiming.sleepDuration(seconds: seconds) == .seconds(seconds))
    }
}
