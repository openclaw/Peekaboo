import CoreGraphics
import Foundation
import PeekabooFoundation
import Testing
@_spi(ForegroundInput) @testable import PeekabooAutomationKit

@MainActor
struct ForegroundClickMotionTests {
    private let display = CGRect(x: -100, y: -50, width: 1100, height: 600)
    private let start = CGPoint(x: 0, y: 200)

    enum Mode: CaseIterable, Sendable {
        case disabled, enabled, launchEnvironment
    }

    @Test(arguments: Mode.allCases)
    func `positioned click moves to the exact point before the original click`(mode: Mode) async throws {
        let enabled = switch mode {
        case .disabled: false
        case .enabled: true
        case .launchEnvironment: ForegroundClickMotion.isEnabled(environment: ProcessInfo.processInfo.environment)
        }
        let end = CGPoint(x: 150.25, y: 200.5)
        let driver = ClickRecordingSyntheticInputDriver()
        driver.location = self.start
        driver.activityToken = .trackedZero
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in
                ForegroundClickMotion.steps(
                    from: self.start, to: point, displays: [self.display], enabled: enabled, random: { 0.25 })
            })
        let result = try await ForegroundClickMotionAuthorization.$isUnscopedCoordinate.withValue(true) {
            try await service.click(target: .coordinates(end), clickType: .double, snapshotId: nil)
        }
        let click = ClickRecordingSyntheticInputDriver.Event.click(point: end, button: .left, count: 2)
        if enabled {
            #expect(driver.events.count > 2)
            #expect(Array(driver.events.suffix(3)) == [.move(end), .currentLocation, click])
        } else {
            #expect(driver.events == [click])
        }
        #expect(result.outcome.delivery?.mode == .foreground)
    }

    @Test
    func `coordinates without authorization dispatch directly even with a motion path`() async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in [.init(point: point, delay: 0)] })
        _ = try await service.click(target: .coordinates(end), clickType: .single, snapshotId: nil)
        #expect(driver.events == [.click(point: end, button: .left, count: 1)])
    }

    @Test
    func `a foreground long press uses one positioning move and hold`() async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        driver.location = self.start
        driver.activityToken = .trackedZero
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in [.init(point: point, delay: 0)] })
        _ = try await ForegroundClickMotionAuthorization.$isUnscopedCoordinate.withValue(true) {
            try await service.click(target: .coordinates(end), clickType: .longPress, snapshotId: nil)
        }
        #expect(driver.events == [.move(end), .hold(point: end, button: .left, duration: 1.2)])
    }

    @Test
    func `a composite typing focus click keeps its direct path`() async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in [.init(point: point, delay: 0)] })
        _ = try await service.clickOwned(target: .coordinates(end), clickType: .single, snapshotId: nil)
        #expect(driver.events == [.click(point: end, button: .left, count: 1)])
    }

    @Test
    func `a failed cursor readback refuses before the original click`() async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in [.init(point: point, delay: 0)] })
        await #expect(throws: DesktopActionFailure.self) {
            try await ForegroundClickMotionAuthorization.$isUnscopedCoordinate.withValue(true) {
                try await service.click(target: .coordinates(end), clickType: .single, snapshotId: nil)
            }
        }
        #expect(Array(driver.events.suffix(2)) == [.move(end), .currentLocation])
    }

    enum Interference: CaseIterable, Sendable {
        case keyboard, pointerDrift, extraMove
    }

    @Test(arguments: Interference.allCases)
    func `shared input or cursor drift refuses the click`(interference: Interference) async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        driver.location = self.start
        driver.activityToken = .trackedZero
        driver.onMove = { [weak driver] in
            guard let driver else { return }
            switch interference {
            case .keyboard:
                driver.activityToken = .trackedZero.afterKeyboardInput()
            case .pointerDrift:
                driver.location = self.start
            case .extraMove:
                driver.activityToken = .trackedZero.afterMouseMove().afterMouseMove()
            }
        }
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in [.init(point: point, delay: 0)] })
        await #expect(throws: DesktopActionFailure.self) {
            try await ForegroundClickMotionAuthorization.$isUnscopedCoordinate.withValue(true) {
                try await service.click(target: .coordinates(end), clickType: .single, snapshotId: nil)
            }
        }
        #expect(Array(driver.events.suffix(2)) == [.move(end), .currentLocation])
    }

    @Test
    func `a delayed batch of owned move counters allows the exact click`() async throws {
        let end = CGPoint(x: 150, y: 200)
        let driver = ClickRecordingSyntheticInputDriver()
        driver.location = self.start
        driver.activityToken = .trackedZero
        driver.onMove = { [weak driver] in
            guard let driver, driver.location == end else { return }
            driver.activityToken = .trackedZero.afterMouseMove().afterMouseMove()
        }
        let service = ClickService(
            syntheticInputDriver: driver,
            foregroundClickPath: { point, _ in
                [.init(point: CGPoint(x: 80, y: 210), delay: 0), .init(point: point, delay: 0)]
            })
        _ = try await ForegroundClickMotionAuthorization.$isUnscopedCoordinate.withValue(true) {
            try await service.click(target: .coordinates(end), clickType: .single, snapshotId: nil)
        }
        #expect(driver.events.last == .click(point: end, button: .left, count: 1))
    }

    @Test
    func `only explicit opt in enables movement`() {
        #expect(!ForegroundClickMotion.isEnabled(environment: [:]))
        #expect(!ForegroundClickMotion.isEnabled(environment: ["PEEKABOO_CURVED_CLICK_MOTION": "0"]))
        #expect(ForegroundClickMotion.isEnabled(environment: ["PEEKABOO_CURVED_CLICK_MOTION": "1"]))
    }

    @Test(arguments: [0.0, 0.5])
    func `long moves correct from a waypoint on either side`(angle: Double) {
        let end = CGPoint(x: 800, y: 200)
        var draws = [angle, 0.25].makeIterator()
        let steps = ForegroundClickMotion.steps(
            from: self.start, to: end, displays: [self.display], enabled: true, random: { draws.next() ?? 0.25 })
        let points = steps.map(\.point)
        let waypointX = angle == 0 ? 860.0 : 740.0
        #expect(points.dropLast().contains { abs($0.x - waypointX) < 0.001 && abs($0.y - end.y) < 0.001 })
        #expect(points.last == end)
        #expect(points.count <= 48)
        #expect(steps.reduce(0) { $0 + $1.delay } <= 0.81)
    }

    @Test
    func `an offscreen waypoint gives way to one inward curve at the display edge`() {
        let start = CGPoint(x: 0, y: self.display.minY)
        let end = CGPoint(x: 980, y: start.y)
        var draws = [0.0, 0.25].makeIterator()
        let points = ForegroundClickMotion.steps(
            from: start, to: end, displays: [self.display], enabled: true, random: { draws.next() ?? 0.25 })
            .map(\.point)
        #expect(points.allSatisfy { self.display.contains($0) && $0.x <= end.x })
        #expect(points.contains { $0.y > start.y })
        #expect(points.last == end)
    }

    @Test
    func `separate displays stationary and subpoint moves use the original click`() {
        let otherDisplay = CGRect(x: -400, y: -300, width: 300, height: 400)
        for end in [CGPoint(x: -250, y: 0), self.start, CGPoint(x: 0.5, y: 200)] {
            let steps = ForegroundClickMotion.steps(
                from: self.start, to: end, displays: [self.display, otherDisplay], enabled: true, random: { 0.25 })
            #expect(steps.isEmpty)
        }
    }
}
