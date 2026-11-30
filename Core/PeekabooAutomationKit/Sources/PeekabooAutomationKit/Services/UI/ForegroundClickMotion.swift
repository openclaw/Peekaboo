import CoreGraphics
import Foundation
import PeekabooFoundation

/// Local CLI dispatch carries authorization from the original, unscoped coordinate selector.
@_spi(ForegroundInput) public enum ForegroundClickMotionAuthorization {
    @TaskLocal public static var isUnscopedCoordinate = false
}

enum ForegroundClickMotion {
    typealias PathProvider = @MainActor (CGPoint, () -> CGPoint?) -> [Step]
    struct Step {
        let point: CGPoint
        let delay: TimeInterval
    }

    static func isEnabled(environment: [String: String]) -> Bool {
        environment["PEEKABOO_CURVED_CLICK_MOTION"] == "1"
    }

    @MainActor
    static func systemPath(to end: CGPoint, currentLocation: () -> CGPoint?) -> [Step] {
        guard self.isEnabled(environment: ProcessInfo.processInfo.environment),
              CGPreflightPostEventAccess(),
              let start = currentLocation()
        else { return [] }

        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        // Quartz event locations and display bounds share global points, including on Retina.
        guard CGGetDisplaysWithPoint(start, 1, &display, &count) == .success, count == 1 else { return [] }
        return self.steps(from: start, to: end, displays: [CGDisplayBounds(display)], enabled: true) {
            Double.random(in: 0..<1)
        }
    }

    static func steps(
        from start: CGPoint,
        to end: CGPoint,
        displays: [CGRect],
        enabled: Bool,
        random: () -> Double) -> [Step]
    {
        // A single display is convex. Across displays, the bounding rectangle can contain gaps.
        guard enabled,
              let bounds = displays.first(where: { $0.contains(start) && $0.contains(end) })
        else { return [] }
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance.isFinite, distance >= 1 else { return [] }

        if distance > 500 {
            let angle = 2 * Double.pi * random()
            let radius = 120 * sqrt(random())
            let waypoint = CGPoint(x: end.x + radius * cos(angle), y: end.y + radius * sin(angle))
            if bounds.contains(waypoint), hypot(end.x - waypoint.x, end.y - waypoint.y) >= 1 {
                let approach = self.curve(from: start, to: waypoint, in: bounds, correction: false, random: random)
                let correction = self.curve(from: waypoint, to: end, in: bounds, correction: true, random: random)
                if !approach.isEmpty, !correction.isEmpty {
                    return approach + correction
                }
            }
        }
        return self.curve(from: start, to: end, in: bounds, correction: false, random: random)
    }

    @MainActor
    static func follow(
        _ steps: [Step],
        currentLocation: () -> CGPoint?,
        startingAt: CGPoint? = nil,
        validateActivity: (UInt32) throws -> Void,
        onCursorLoss: () -> Void = {},
        validateBeforeMove: () throws -> Void = {},
        move: (CGPoint) throws -> Void) async throws
    {
        guard !steps.isEmpty else { return }
        var lastWritten = startingAt ?? currentLocation()
        var postedMoves: UInt32 = 0
        for step in steps {
            try await Task.sleep(for: .seconds(step.delay))
            // A focus probe can block. Check input ownership after it returns.
            try validateBeforeMove()
            try Task.checkCancellation()
            if let lastWritten {
                try self.requireCursor(at: lastWritten, currentLocation: currentLocation, onLoss: onCursorLoss)
            }
            // Quartz can publish the counters for several earlier moves together.
            try validateActivity(postedMoves)
            try move(step.point)
            lastWritten = step.point
            postedMoves += 1
        }
        // Allow Quartz to deliver the final move before reading the physical cursor.
        try await Task.sleep(for: .milliseconds(16))
        try Task.checkCancellation()
        if let lastWritten {
            try self.requireCursor(at: lastWritten, currentLocation: currentLocation, onLoss: onCursorLoss)
        }
        try validateActivity(postedMoves)
    }

    @MainActor
    private static func requireCursor(
        at point: CGPoint,
        currentLocation: () -> CGPoint?,
        onLoss: () -> Void) throws
    {
        guard let actual = currentLocation(), CursorRestorationOwnership.pointsMatch(actual, point) else {
            onLoss()
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "The cursor did not reach the authorized click point.")
        }
    }

    private static func curve(
        from start: CGPoint,
        to end: CGPoint,
        in bounds: CGRect,
        correction: Bool,
        random: () -> Double) -> [Step]
    {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        let spread = min(distance / 8, correction ? 9 : 110)
        let side = random() < 0.5 ? -1.0 : 1.0
        let duration = correction ? 0.12 : min(0.68, 0.07 + distance / 1800)
        let count = Int((duration * 60).rounded())
        let interval = duration / Double(count)

        func control(at fraction: CGFloat, offset: CGFloat) -> CGPoint {
            let anchor = CGPoint(x: start.x + fraction * dx, y: start.y + fraction * dy)
            func offsetPoint(_ bend: CGFloat) -> CGPoint {
                CGPoint(
                    x: min(bounds.maxX.nextDown, max(bounds.minX, anchor.x - bend * dy / distance)),
                    y: min(bounds.maxY.nextDown, max(bounds.minY, anchor.y + bend * dx / distance)))
            }
            let preferred = offsetPoint(offset)
            return preferred == anchor ? offsetPoint(-offset) : preferred
        }

        let first = control(at: 0.28, offset: side * spread * (0.5 + 0.5 * random()))
        let second = control(at: 0.72, offset: side * spread * (0.5 + 0.5 * random()))
        let steps = (1...count).map { index in
            let fraction = Double(index) / Double(count)
            // Ease the Bézier parameter so the cursor accelerates and decelerates on each leg.
            let t = fraction * fraction * (3 - 2 * fraction)
            let u = 1 - t
            let point = index == count ? end : CGPoint(
                x: u * u * u * start.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * end.x,
                y: u * u * u * start.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * end.y)
            return Step(point: point, delay: interval)
        }
        return steps.allSatisfy { bounds.contains($0.point) } ? steps : []
    }
}
