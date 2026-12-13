import Foundation
import os
import QuartzCore

@MainActor
public final class PerformanceMonitor {
    public static let shared = PerformanceMonitor()
    private let logger = Logger(subsystem: "boo.peekaboo.visualizer", category: "PerformanceMonitor")

    private init() {}

    func recordAnimationStart(type: String) -> AnimationTracker {
        AnimationTracker(type: type, startTime: CACurrentMediaTime())
    }

    func recordAnimationComplete(tracker: AnimationTracker) {
        if let duration = tracker.slowDuration(at: CACurrentMediaTime()) {
            self.logger.warning("Slow animation detected: \(tracker.type) took \(duration)s")
        }
    }
}

struct AnimationTracker: Sendable {
    let type: String
    let startTime: CFTimeInterval

    func slowDuration(at endTime: CFTimeInterval) -> String? {
        let duration = endTime - self.startTime
        guard duration > 1 else { return nil }
        return String(format: "%.2f", duration)
    }
}
