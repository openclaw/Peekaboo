import Darwin
import Foundation
import PeekabooAutomationKit

/// All services in one test process must see the same domain, including detached tasks
/// and independently created coordinators.
@objc(PeekabooDesktopLaneTestRoot)
final class DesktopLaneTestRoot: NSObject, DesktopLaneRootProviding {
    static let directory: URL = {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-test-lanes-\(UUID().uuidString)", isDirectory: true)
        atexit {
            try? FileManager.default.removeItem(at: DesktopLaneTestRoot.directory)
        }
        return root
    }()
}
