import ApplicationServices
import CoreGraphics
import Foundation
import PeekabooFoundation
import Testing
@testable @_spi(Testing) import PeekabooAutomationKit

@Suite(.serialized)
@MainActor
struct ElementDetectionServiceDetachedObservationTests {
    @Test(arguments: [true, false])
    func `invalidation during a detached read prevents reuse`(local: Bool) async throws {
        let state = RunnerState()
        let snapshots = InMemorySnapshotManager()
        let cache = ElementDetectionCache(now: { state.now })
        let key = try #require(cache.key(windowID: 42, processID: 123, processStartIdentity: 7, allowWebFocus: false))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let service = ElementDetectionService(
            snapshotManager: snapshots,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                if state.requests.count == 1 {
                    signal.finish()
                    for await _ in resume {}
                }
                return Self.completeResult(request)
            })

        @MainActor
        func inspect() async throws -> DetachedAXObservationOutcome {
            try await service.cachedOrRunDetachedAXObservation(
                cacheKey: key,
                cachedContext: Self.cachedContext,
                makeRequest: { state.makeRequest(timeoutSeconds: 20) })
        }

        let pending = Task { try await inspect() }
        for await _ in started {}
        state.now.addTimeInterval(0.1)
        if local {
            service.invalidateCache()
        } else {
            _ = try await snapshots.invalidateImplicitLatestSnapshot(through: state.now)
        }
        state.now.addTimeInterval(0.1)
        release.finish()
        let first = try await pending.value
        #expect(!first.usedCache)
        #expect(cache.retainedEntryCount == 0)
        let second = try await inspect()
        #expect(!second.usedCache)
        let third = try await inspect()
        #expect(third.usedCache)
        #expect(state.requests.count == 2)
    }

    @Test
    func `late watermarks use observation start while TTL uses completion`() async throws {
        let state = RunnerState()
        let cache = ElementDetectionCache(now: { state.now })
        let key = try #require(cache.key(windowID: 42, processID: 123, processStartIdentity: 7, allowWebFocus: false))
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.now.addTimeInterval(2)
                return Self.completeResult(request)
            })

        let start = state.now
        _ = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: key, cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 20) })
        state.now.addTimeInterval(1.5)
        #expect(cache.result(for: key, windowBounds: Self.cachedContext.windowBounds) != nil)
        #expect(cache.result(for: key, windowBounds: Self.cachedContext.windowBounds, invalidatedThrough: start) == nil)
    }

    @Test
    func `cached elements follow window moves and resizes across displays`() async throws {
        let cache = ElementDetectionCache(now: { Date(timeIntervalSince1970: 1000) })
        let key = try #require(cache.key(windowID: 42, processID: 123, processStartIdentity: 7, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                return Self.completeResult(request)
            })

        let original = CGRect(x: 10, y: 20, width: 800, height: 600)
        let moved = original.offsetBy(dx: 1000, dy: 0)
        let resized = CGRect(x: 1010, y: 20, width: 900, height: 600)
        let negative = resized.offsetBy(dx: -2000, dy: -500)
        for (index, bounds) in [original, moved, resized, negative].enumerated() {
            let context = CachedDetachedAXObservationContext(
                processStartIdentity: 7, windowID: 42, windowTitle: "Fixture", windowBounds: bounds)
            for expectedHit in [false, true] {
                let outcome = try await service.cachedOrRunDetachedAXObservation(
                    cacheKey: key, cachedContext: context,
                    makeRequest: { state.makeRequest(timeoutSeconds: 20, bounds: bounds) })
                #expect(outcome.usedCache == expectedHit)
                #expect(state.requests.count == index + 1)
                #expect(outcome.windowBounds == bounds)
                let field = try #require(outcome.elements.first)
                #expect(field.bounds.minX == bounds.minX + 20)
                let rect = ObservationAnnotationCoordinateMapper.drawingRect(
                    for: field, imageSize: bounds.size, logicalBounds: bounds)
                #expect(rect == CGRect(x: 20, y: 550, width: 200, height: 30))
            }
        }
    }

    @Test
    func `unreliable window geometry always requires a new traversal`() async throws {
        let valid = try #require(Self.cachedContext.windowBounds)
        let invalid: [CGRect?] = [
            nil, .zero, .infinite,
            CGRect(x: 10, y: 20, width: -800, height: 600),
            CGRect(x: CGFloat.infinity, y: 20, width: 800, height: 600),
        ]
        for bounds in invalid {
            try await self.assertUncacheable(current: bounds, observed: bounds)
        }
        try await self.assertUncacheable(current: valid, observed: nil)
        try await self.assertUncacheable(current: nil, observed: valid)
        try await self.assertUncacheable(current: valid, observed: valid.offsetBy(dx: 1, dy: 0))
    }

    private func assertUncacheable(current: CGRect?, observed: CGRect?) async throws {
        let cache = ElementDetectionCache()
        let key = try #require(cache.key(windowID: 42, processID: 123, processStartIdentity: 7, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                return DetachedAXObservationResult(
                    elements: [Self.partialElement],
                    windowID: request.windowID,
                    windowTitle: "Fixture",
                    windowBounds: observed,
                    isDialog: false,
                    truncationInfo: nil)
            })
        let context = CachedDetachedAXObservationContext(
            processStartIdentity: 7, windowID: 42, windowTitle: "Fixture", windowBounds: current)
        for _ in 0..<2 {
            let outcome = try await service.cachedOrRunDetachedAXObservation(
                cacheKey: key, cachedContext: context,
                makeRequest: { state.makeRequest(timeoutSeconds: 20, bounds: current) })
            #expect(!outcome.usedCache)
        }
        #expect(state.requests.count == 2)
        #expect(cache.result(for: key, windowBounds: observed) == nil)
    }

    @Test
    func `explicit timeout above twenty seconds reaches delayed worker and incomplete read is retried`() async throws {
        let cache = ElementDetectionCache()
        let cacheKey = try #require(cache.key(windowID: 42, processID: 123, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                if state.requests.count == 1 {
                    return try await ElementDetectionTimeoutRunner.runDetached(
                        targetProcessIdentifier: request.processIdentifier,
                        targetProcessStartIdentity: request.expectedProcessStartIdentity,
                        seconds: request.timing.hardTimeoutSeconds)
                    {
                        try Self.resolutionFailure(
                            request,
                            delay: 0.02)
                    }
                }
                return Self.completeResult(request)
            })

        let first = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 60) })

        #expect(first.usedCache == false)
        #expect(first.truncationInfo?.incompleteAccessibilityRead == true)
        #expect(first.truncationInfo?.deadlineReached == false)
        #expect(state.requests.map(\.timing.hardTimeoutSeconds) == [60])
        #expect(cache.result(for: cacheKey, windowBounds: Self.cachedContext.windowBounds) == nil)

        let second = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 60) })
        #expect(second.usedCache == false)
        #expect(second.elements.map(\.id) == ["elem_complete"])
        #expect(state.requests.map(\.timing.hardTimeoutSeconds) == [60, 60])
        #expect(cache.result(for: cacheKey, windowBounds: Self.cachedContext.windowBounds)?.elements
            .map(\.id) == ["elem_complete"])

        let third = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: {
                Issue.record("A complete cached result must not rebuild or rerun the AX request")
                return state.makeRequest(timeoutSeconds: 60)
            })
        #expect(third.usedCache)
        #expect(third.elements.map(\.id) == ["elem_complete"])
        #expect(state.requests.count == 2)
        #expect(state.requestBuildCount == 2)
    }

    @Test
    func `resolve window failure after deadline is reported honestly and retried`() async throws {
        let cache = ElementDetectionCache()
        let cacheKey = try #require(cache.key(windowID: 42, processID: 123, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                if state.requests.count == 1 {
                    return try Self.resolutionFailure(
                        request,
                        delay: 0.03)
                }
                return Self.completeResult(request)
            })

        let first = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 0.01) })

        #expect(first.usedCache == false)
        #expect(first.truncationInfo?.deadlineReached == true)
        #expect(first.truncationInfo?.incompleteAccessibilityRead == false)
        #expect(cache.result(for: cacheKey, windowBounds: Self.cachedContext.windowBounds) == nil)

        let second = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 0.01) })
        #expect(second.usedCache == false)
        #expect(second.elements.map(\.id) == ["elem_complete"])

        let third = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: {
                Issue.record("A complete cached retry must not rebuild the AX request")
                return state.makeRequest(timeoutSeconds: 0.01)
            })
        #expect(third.usedCache)
        #expect(state.requests.count == 2)
        #expect(state.requestBuildCount == 2)
    }

    @Test
    func `cached detached observation preserves the worker dialog verdict`() async throws {
        let cache = ElementDetectionCache()
        let cacheKey = try #require(cache.key(windowID: 42, processID: 123, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                return Self.completeResult(request, isDialog: true)
            })

        let first = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 20) })
        #expect(!first.usedCache)
        #expect(first.isDialog)

        let second = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: {
                Issue.record("A complete cached dialog result must not rerun the AX request")
                return state.makeRequest(timeoutSeconds: 20)
            })
        #expect(second.usedCache)
        #expect(second.isDialog)
        #expect(state.requests.count == 1)
        #expect(state.requestBuildCount == 1)
    }

    @Test
    func `application scoped fallback is never cached without truncation metadata`() async throws {
        let cache = ElementDetectionCache()
        let cacheKey = try #require(cache.key(windowID: 42, processID: 123, allowWebFocus: false))
        let state = RunnerState()
        let service = ElementDetectionService(
            snapshotManager: nil,
            applicationService: nil,
            axTreeCache: cache,
            detachedAXObservationRunner: { request in
                state.requests.append(request)
                return DetachedAXObservationResult(
                    elements: [Self.partialElement],
                    windowID: nil,
                    windowTitle: "Application-scoped partial semantics",
                    windowBounds: nil,
                    isDialog: false,
                    truncationInfo: nil,
                    isApplicationScopedFallback: true)
            })

        let first = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 20) })
        #expect(first.isApplicationScopedFallback)
        #expect(first.windowID == nil)
        #expect(first.elements.map(\.id) == [Self.partialElement.id])
        #expect(cache.result(for: cacheKey, windowBounds: Self.cachedContext.windowBounds) == nil)

        let second = try await service.cachedOrRunDetachedAXObservation(
            cacheKey: cacheKey,
            cachedContext: Self.cachedContext,
            makeRequest: { state.makeRequest(timeoutSeconds: 20) })
        #expect(second.isApplicationScopedFallback)
        #expect(state.requests.count == 2)
    }

    private static let cachedContext = CachedDetachedAXObservationContext(
        processStartIdentity: 7,
        windowID: 42,
        windowTitle: "Cached fixture",
        windowBounds: CGRect(x: 10, y: 20, width: 800, height: 600))

    private nonisolated static func resolutionFailure(
        _ request: DetachedAXObservationRequest,
        delay: TimeInterval) throws -> DetachedAXObservationResult
    {
        try DetachedAXObservationWorker.inspect(
            request,
            resolveWindow: { _, _, deadline in
                // The worker must use the cooperative budget, not the hard escape timer.
                #expect(deadline <= ContinuousClock.now.advanced(
                    by: .seconds(request.timing.cooperativeDeadlineSeconds)))
                Thread.sleep(forTimeInterval: delay)
                throw PeekabooError.windowNotFound(criteria: "injected AX window resolution failure")
            },
            exactWindowUnavailableResult: { request, deadlineReached in
                DetachedAXObservationResult(
                    elements: [],
                    windowID: request.windowID,
                    windowTitle: "Injected fixture",
                    windowBounds: request.expectedWindowBounds,
                    isDialog: false,
                    truncationInfo: DetachedAXObservationWorker.exactWindowResolutionFailureTruncation(
                        deadlineReached: deadlineReached))
            },
            validateIdentity: { _ in })
    }

    private nonisolated static let partialElement = DetectedElement(
        id: "elem_partial",
        type: .button,
        label: "Partial",
        value: nil,
        bounds: CGRect(x: 30, y: 40, width: 100, height: 30),
        isEnabled: true,
        isSelected: nil,
        attributes: [:])

    private nonisolated static func completeResult(
        _ request: DetachedAXObservationRequest,
        isDialog: Bool = false) -> DetachedAXObservationResult
    {
        DetachedAXObservationResult(
            elements: [
                DetectedElement(
                    id: "elem_complete",
                    type: .textField,
                    label: "Complete",
                    value: "Complete",
                    bounds: CGRect(
                        x: (request.expectedWindowBounds?.minX ?? 0) + 20,
                        y: (request.expectedWindowBounds?.minY ?? 0) + 20,
                        width: 200, height: 30),
                    isEnabled: true,
                    isSelected: nil,
                    attributes: [:]),
            ],
            windowID: request.windowID,
            windowTitle: "Injected fixture",
            windowBounds: request.expectedWindowBounds,
            isDialog: isDialog,
            truncationInfo: nil)
    }
}

@MainActor
private final class RunnerState {
    var requests: [DetachedAXObservationRequest] = []
    var requestBuildCount = 0
    var now = Date(timeIntervalSince1970: 1000)

    func makeRequest(
        timeoutSeconds: TimeInterval,
        bounds: CGRect? = CGRect(x: 10, y: 20, width: 800, height: 600)) -> DetachedAXObservationRequest
    {
        self.requestBuildCount += 1
        return DetachedAXObservationRequest(
            processIdentifier: 123,
            expectedProcessStartIdentity: 7,
            windowID: 42,
            windowTitle: "Fixture",
            expectedWindowBounds: bounds,
            windowMutationIdentity: WindowMutationIdentity(
                windowID: 42,
                ownerProcessIdentifier: 123,
                ownerProcessStartIdentity: 7,
                capturedBounds: bounds),
            includeMenuBarElements: false,
            appIsActive: false,
            traversalBudget: AXTraversalBudget(),
            timing: DetachedAXObservationTiming(hardTimeoutSeconds: timeoutSeconds))
    }
}
