import Foundation
import PeekabooFoundation
import PeekabooProtocols

/// Generates consistent IDs for UI elements
@MainActor
public final class ElementIDGenerator {
    /// Counter for each element category
    private var counters: [ElementCategory: Int] = [:]

    /// Lock for thread-safe counter access
    private let lock = NSLock()

    public init() {}

    /// Generate a unique ID for an element
    /// - Parameters:
    ///   - category: The element category
    ///   - index: Optional specific index (if nil, uses auto-increment)
    /// - Returns: Generated ID string (e.g., "B1", "T2")
    public func generateID(for category: ElementCategory, index: Int? = nil) -> String {
        self.lock.lock()
        defer { lock.unlock() }

        let prefix = category.idPrefix

        if let specificIndex = index {
            return "\(prefix)\(specificIndex)"
        }

        let currentCount = self.counters[category] ?? 0
        let nextIndex = currentCount + 1
        self.counters[category] = nextIndex

        return "\(prefix)\(nextIndex)"
    }

    /// Parse an ID to extract category and index
    /// - Parameter id: The ID string to parse
    /// - Returns: Tuple of category and index, or nil if invalid
    public func parseID(_ id: String) -> (category: ElementCategory, index: Int)? {
        guard !id.isEmpty else { return nil }

        let prefix = String(id.prefix(while: { $0.isLetter }))
        let indexString = String(id.dropFirst(prefix.count))

        guard !prefix.isEmpty,
              let index = Int(indexString) else { return nil }

        let category = self.findCategory(for: prefix)
        return (category, index)
    }

    /// Reset counters for a specific category or all categories
    public func resetCounters(for category: ElementCategory? = nil) {
        self.lock.lock()
        defer { lock.unlock() }

        if let category {
            self.counters[category] = 0
        } else {
            self.counters.removeAll()
        }
    }

    /// Get current counter value for a category
    public func currentCount(for category: ElementCategory) -> Int {
        self.lock.lock()
        defer { lock.unlock() }

        return self.counters[category] ?? 0
    }

    // MARK: - Private Methods

    private func findCategory(for prefix: String) -> ElementCategory {
        switch prefix {
        case "B":
            .button
        case "T":
            .textInput
        case "L":
            .link
        case "C":
            .checkbox
        case "R":
            .radioButton
        case "S":
            .slider
        case "M":
            .menu
        case "I":
            .image
        case "G":
            .container
        case "X":
            .text
        default:
            .custom(prefix)
        }
    }
}
