import Foundation

extension SnapshotManager {
    /// Get element by ID from snapshot
    public func getElement(snapshotId: String, elementId: String) async throws -> UIElement? {
        guard let snapshotPath = try self.ownedSnapshotURL(for: snapshotId) else {
            throw SnapshotError.snapshotNotFound
        }
        guard let snapshotData = await self.snapshotActor.loadSnapshot(snapshotId: snapshotId, from: snapshotPath)
        else {
            throw SnapshotError.snapshotNotFound
        }
        return snapshotData.uiMap[elementId]
    }

    /// Find elements matching a query
    public func findElements(snapshotId: String, matching query: String) async throws -> [UIElement] {
        guard let snapshotPath = try self.ownedSnapshotURL(for: snapshotId) else {
            throw SnapshotError.snapshotNotFound
        }
        guard let snapshotData = await self.snapshotActor.loadSnapshot(snapshotId: snapshotId, from: snapshotPath)
        else {
            throw SnapshotError.snapshotNotFound
        }

        return snapshotData.elements(matching: query)
    }

    public func getUIAutomationSnapshot(snapshotId: String) async throws -> UIAutomationSnapshot? {
        guard let snapshotPath = try self.ownedSnapshotURL(for: snapshotId) else { return nil }
        return await self.snapshotActor.loadSnapshot(snapshotId: snapshotId, from: snapshotPath)
    }
}

extension UIAutomationSnapshot {
    func elements(matching query: String) -> [UIElement] {
        let lowercaseQuery = query.lowercased()
        var matches = self.uiMap.values.filter { element in
            [element.title, element.label, element.value, element.role]
                .compactMap(\.self).joined(separator: " ").lowercased().contains(lowercaseQuery)
        }

        func coordinate(_ value: CGFloat) -> CGFloat {
            value.isNaN ? .infinity : value
        }

        matches.sort { coordinate($0.frame.origin.y) < coordinate($1.frame.origin.y) }
        var start = 0
        while start < matches.count {
            let top = coordinate(matches[start].frame.origin.y)
            var end = start + 1
            while end < matches.count {
                let next = coordinate(matches[end].frame.origin.y)
                guard next == top || next - top < 10 else { break }
                end += 1
            }
            matches[start..<end].sort { lhs, rhs in
                let left = lhs.frame.origin
                let right = rhs.frame.origin
                return (coordinate(left.x), coordinate(left.y), lhs.id) <
                    (coordinate(right.x), coordinate(right.y), rhs.id)
            }
            start = end
        }
        return matches
    }
}
