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

    private struct Entry {
        let cachedAt: Date
        let windowBounds: CGRect
        let result: CachedElements
    }

    private let ttl: TimeInterval
    private let now: () -> Date
    private var entries: [Key: Entry] = [:]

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

    public func elements(for key: Key, windowBounds: CGRect?, invalidatedThrough: Date? = nil) -> [DetectedElement]? {
        self.result(for: key, windowBounds: windowBounds, invalidatedThrough: invalidatedThrough)?.elements
    }

    public func result(for key: Key, windowBounds: CGRect?, invalidatedThrough: Date? = nil) -> CachedElements? {
        guard let entry = self.entries[key] else { return nil }

        guard let windowBounds, Self.isUsable(windowBounds), entry.windowBounds == windowBounds else {
            self.entries.removeValue(forKey: key)
            return nil
        }

        if let invalidatedThrough, entry.cachedAt <= invalidatedThrough {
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
        self.entries[key] = Entry(
            cachedAt: self.now(),
            windowBounds: windowBounds,
            result: CachedElements(
                elements: elements,
                truncationInfo: truncationInfo,
                isDialog: isDialog))
    }

    private static func isUsable(_ bounds: CGRect) -> Bool {
        !bounds.isInfinite && bounds.origin.x.isFinite && bounds.origin.y.isFinite &&
            bounds.size.width > 0 && bounds.size.height > 0 &&
            bounds.maxX.isFinite && bounds.maxY.isFinite
    }

    public func removeAll() {
        self.entries.removeAll()
    }
}
