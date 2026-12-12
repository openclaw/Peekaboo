import Foundation
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct SnapshotElementSearchTests {
    @Test(arguments: [false, true])
    func `search uses anchored rows`(inMemory: Bool) async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storage) }
        let manager: any SnapshotManagerProtocol = inMemory
            ? InMemorySnapshotManager() : SnapshotManager(snapshotStorageURL: storage)
        let snapshotID = try await manager.createSnapshot()

        func button(_ id: String, _ left: CGFloat, _ top: CGFloat) -> DetectedElement {
            DetectedElement(
                id: id, type: .button, label: "Save", value: "File",
                bounds: CGRect(x: left, y: top, width: 20, height: 20))
        }

        func search(_ buttons: [DetectedElement]) async throws -> [String] {
            let result = ElementDetectionResult(
                snapshotId: snapshotID, screenshotPath: "", elements: DetectedElements(buttons: buttons),
                metadata: DetectionMetadata(detectionTime: 0, elementCount: buttons.count, method: "test"))
            try await manager.storeDetectionResult(snapshotId: snapshotID, result: result)
            return try await manager.findElements(snapshotId: snapshotID, matching: "sAVE fILE").map(\.id)
        }

        let first = button("A", 2, 0)
        let second = button("B", 1, 6)
        let third = button("C", 0, 12)
        for order in [
            [first, second, third],
            [first, third, second],
            [second, first, third],
            [second, third, first],
            [third, first, second],
            [third, second, first],
        ] {
            #expect(try await search(order) == ["B", "A", "C"])
        }
        let rows = [
            button("D", 5, 10),
            button("C", 0, 11),
            button("B", 6, 0),
            button("A", 1, 9),
            button("E", 5, 10),
        ]
        #expect(try await search(rows) == ["A", "B", "C", "D", "E"])
    }
}
