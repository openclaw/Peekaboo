import Foundation
import PeekabooFoundation

/// Short-lived cache for immutable element detection results.
///
/// AX trees are expensive to rebuild, but UI can mutate immediately after automation actions.
/// Keep this cache intentionally small and TTL-based. Callers can also bound reuse with the shared
/// desktop-mutation watermark so an otherwise-live entry cannot outlast a UI change.
@_spi(Testing) public final class ElementDetectionCache {
    public struct Key: Hashable, Sendable {
        public let windowID: Int
        public let processID: pid_t
        public let processStartIdentity: UInt64
        public let allowWebFocus: Bool
        public let includeMenuBarElements: Bool

        public init(
            windowID: Int,
            processID: pid_t,
            processStartIdentity: UInt64 = 0,
            allowWebFocus: Bool,
            includeMenuBarElements: Bool = false)
        {
            self.windowID = windowID
            self.processID = processID
            self.processStartIdentity = processStartIdentity
            self.allowWebFocus = allowWebFocus
            self.includeMenuBarElements = includeMenuBarElements
        }
    }

    public struct CachedElements: Sendable {
        public let elements: [DetectedElement]
        public let truncationInfo: DetectionTruncationInfo?
        public let isDialog: Bool?

        public init(
            elements: [DetectedElement],
            truncationInfo: DetectionTruncationInfo? = nil,
            isDialog: Bool? = nil)
        {
            self.elements = elements
            self.truncationInfo = truncationInfo
            self.isDialog = isDialog
        }
    }

    struct Observation {
        let key: Key
        fileprivate let invalidatedThrough: Date?
        fileprivate let startedAt: Date
        fileprivate let generation: UInt64
    }

    private struct Entry {
        let startedAt: Date
        let cachedAt: Date
        let windowBounds: CGRect
        let result: CachedElements
    }

    private static let capacity = 16
    private var generation: UInt64 = 0
    private var nextSweep = Date.distantPast
    private let ttl: TimeInterval
    private let now: () -> Date
    private var entries: [Key: Entry] = [:]

    public var retainedEntryCount: Int {
        self.entries.count
    }

    public init(ttl: TimeInterval = 1.5, now: @escaping () -> Date = Date.init) {
        self.ttl = ttl
        self.now = now
    }

    public func key(
        windowID: Int?,
        processID: pid_t,
        processStartIdentity: UInt64 = 0,
        allowWebFocus: Bool,
        includeMenuBarElements: Bool = false,
        appIsActive: Bool = false) -> Key?
    {
        guard let windowID else { return nil }
        return Key(
            windowID: windowID,
            processID: processID,
            processStartIdentity: processStartIdentity,
            allowWebFocus: allowWebFocus,
            includeMenuBarElements: ElementDetectionService.shouldCollectMenuBarElements(
                requested: includeMenuBarElements, appIsActive: appIsActive))
    }

    func beginObservation(for key: Key, invalidatedThrough: Date?) -> Observation {
        Observation(
            key: key,
            invalidatedThrough: invalidatedThrough,
            startedAt: self.now(),
            generation: self.generation)
    }

    func result(for observation: Observation, windowBounds: CGRect?) -> CachedElements? {
        self.result(
            for: observation.key,
            windowBounds: windowBounds,
            invalidatedThrough: observation.invalidatedThrough)
    }

    public func elements(for key: Key, windowBounds: CGRect?, invalidatedThrough: Date? = nil) -> [DetectedElement]? {
        self.result(for: key, windowBounds: windowBounds, invalidatedThrough: invalidatedThrough)?.elements
    }

    public func result(for key: Key, windowBounds: CGRect?, invalidatedThrough: Date? = nil) -> CachedElements? {
        guard let entry = self.entries[key] else { return nil }

        guard let windowBounds, Self.isUsable(windowBounds), entry.windowBounds == windowBounds else {
            self.entries.removeValue(forKey: key)
            return nil
        }

        if let invalidatedThrough, entry.startedAt <= invalidatedThrough {
            self.entries.removeValue(forKey: key)
            return nil
        }

        if self.now().timeIntervalSince(entry.cachedAt) <= self.ttl {
            return entry.result
        }

        self.entries.removeValue(forKey: key)
        return nil
    }

    public func store(
        _ elements: [DetectedElement],
        truncationInfo: DetectionTruncationInfo? = nil,
        isDialog: Bool? = nil,
        for key: Key,
        windowBounds: CGRect?)
    {
        self.store(
            CachedElements(elements: elements, truncationInfo: truncationInfo, isDialog: isDialog),
            for: self.beginObservation(for: key, invalidatedThrough: nil),
            windowBounds: windowBounds,
            invalidatedThrough: nil)
    }

    func store(
        _ result: CachedElements,
        for observation: Observation,
        windowBounds: CGRect?,
        invalidatedThrough: Date?)
    {
        guard observation.generation == self.generation,
              observation.invalidatedThrough == invalidatedThrough,
              invalidatedThrough.map({ $0 < observation.startedAt }) ?? true
        else { return }

        let key = observation.key
        let truncationInfo = result.truncationInfo
        if truncationInfo?.deadlineReached == true || truncationInfo?.incompleteAccessibilityRead == true {
            // A retry may use a longer timeout or the target may recover from a transient AX refusal.
            // Remove any older entry too: replaying stale completeness is less honest than recollecting.
            self.entries.removeValue(forKey: key)
            return
        }
        guard let windowBounds, Self.isUsable(windowBounds) else {
            self.entries.removeValue(forKey: key)
            return
        }
        let now = self.now()
        if now > self.nextSweep {
            self.entries = self.entries.filter { now.timeIntervalSince($0.value.cachedAt) <= self.ttl }
            self.nextSweep = now.addingTimeInterval(self.ttl)
        }
        if self.entries.count >= Self.capacity, self.entries[key] == nil,
           let oldest = self.entries.min(by: { $0.value.cachedAt < $1.value.cachedAt })
        {
            self.entries.removeValue(forKey: oldest.key)
        }
        self.entries[key] = Entry(
            startedAt: observation.startedAt,
            cachedAt: now,
            windowBounds: windowBounds,
            result: result)
    }

    private static func isUsable(_ bounds: CGRect) -> Bool {
        !bounds.isInfinite && bounds.origin.x.isFinite && bounds.origin.y.isFinite &&
            bounds.size.width > 0 && bounds.size.height > 0 &&
            bounds.maxX.isFinite && bounds.maxY.isFinite
    }

    public func removeAll() {
        self.generation &+= 1
        self.entries.removeAll()
    }
}
