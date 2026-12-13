import Testing
@testable import PeekabooVisualizer

struct AnimationTimingTests {
    @Test
    func `slow warning requires more than one second`() {
        let tracker = AnimationTracker(type: "Slide", startTime: 0)
        #expect(tracker.slowDuration(at: 1) == nil)
        #expect(tracker.slowDuration(at: Double(1).nextUp) == "1.00")
        #expect(tracker.slowDuration(at: 1.236) == "1.24")
    }

    @Test
    @MainActor
    func `minimum precedes scaling`() {
        let coordinator = VisualizerCoordinator()
        #expect(coordinator.scaledDuration(for: 1, minimum: 2) == coordinator.scaledDuration(2))
        #expect(coordinator.scaledDuration(for: 3, minimum: 2, applySlowdown: false) == 3 * coordinator
            .animationSpeedScale)
    }
}
