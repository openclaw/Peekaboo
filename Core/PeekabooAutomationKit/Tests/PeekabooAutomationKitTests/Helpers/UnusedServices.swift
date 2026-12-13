import AppKit
import CoreGraphics
import PeekabooFoundation
@testable import PeekabooAutomationKit

@available(macOS 14.0, *)
@MainActor
final class UnusedApplicationService: ApplicationServiceProtocol {
    func listApplications() async throws -> UnifiedToolOutput<ServiceApplicationListData> {
        fatalError("unused")
    }

    func findApplication(identifier: String) async throws -> ServiceApplicationInfo {
        fatalError("unused")
    }

    func listWindows(
        for appIdentifier: String,
        timeout: Float?) async throws -> UnifiedToolOutput<ServiceWindowListData>
    {
        fatalError("unused")
    }

    func getFrontmostApplication() async throws -> ServiceApplicationInfo {
        fatalError("unused")
    }

    func isApplicationRunning(identifier: String) async -> Bool {
        fatalError("unused")
    }

    func launchApplication(identifier: String) async throws -> ServiceApplicationInfo {
        fatalError("unused")
    }

    func activateApplication(identifier: String) async throws {
        fatalError("unused")
    }

    func quitApplication(identifier: String, force: Bool) async throws -> Bool {
        fatalError("unused")
    }

    func hideApplication(identifier: String) async throws {
        fatalError("unused")
    }

    func unhideApplication(identifier: String) async throws {
        fatalError("unused")
    }

    func hideOtherApplications(identifier: String) async throws {
        fatalError("unused")
    }

    func showAllApplications() async throws {
        fatalError("unused")
    }
}

@available(macOS 14.0, *)
@MainActor
final class UnusedSnapshotManager: SnapshotManagerProtocol {
    func createSnapshot() async throws -> String {
        fatalError("unused")
    }

    func storeDetectionResult(snapshotId: String, result: ElementDetectionResult) async throws {
        fatalError("unused")
    }

    func getDetectionResult(snapshotId: String) async throws -> ElementDetectionResult? {
        fatalError("unused")
    }

    func getMostRecentSnapshot() async -> String? {
        fatalError("unused")
    }

    func getMostRecentSnapshot(applicationBundleId: String) async -> String? {
        fatalError("unused")
    }

    func invalidateImplicitLatestSnapshot() async throws -> String? {
        fatalError("unused")
    }

    func listSnapshots() async throws -> [SnapshotInfo] {
        fatalError("unused")
    }

    func cleanSnapshot(snapshotId: String) async throws {
        fatalError("unused")
    }

    func cleanSnapshotsOlderThan(days: Int) async throws -> Int {
        fatalError("unused")
    }

    func cleanAllSnapshots() async throws -> Int {
        fatalError("unused")
    }

    func getSnapshotStoragePath() -> String {
        fatalError("unused")
    }

    func storeScreenshot(_: SnapshotScreenshotRequest) async throws {
        fatalError("unused")
    }

    func storeAnnotatedScreenshot(snapshotId: String, annotatedScreenshotPath: String) async throws {
        fatalError("unused")
    }

    func getElement(snapshotId: String, elementId: String) async throws -> UIElement? {
        fatalError("unused")
    }

    func findElements(snapshotId: String, matching query: String) async throws -> [UIElement] {
        fatalError("unused")
    }

    func getUIAutomationSnapshot(snapshotId: String) async throws -> UIAutomationSnapshot? {
        fatalError("unused")
    }
}

@available(macOS 14.0, *)
@MainActor
class UnusedUIAutomationService: UIAutomationServiceProtocol {
    func detectElements(in imageData: Data, snapshotId: String?, windowContext: WindowContext?) async throws
        -> ElementDetectionResult
    {
        fatalError("unused")
    }

    func click(target: ClickTarget, clickType: ClickType, snapshotId: String?) async throws {
        fatalError("unused")
    }

    func type(text: String, target: String?, clearExisting: Bool, typingDelay: Int, snapshotId: String?) async throws {
        fatalError("unused")
    }

    func typeActions(_ actions: [TypeAction], cadence: TypingCadence, snapshotId: String?) async throws -> TypeResult {
        fatalError("unused")
    }

    func scroll(_ request: ScrollRequest) async throws {
        fatalError("unused")
    }

    func hotkey(keys: String, holdDuration: Int) async throws {
        fatalError("unused")
    }

    func swipe(from: CGPoint, to: CGPoint, duration: Int, steps: Int, profile: MouseMovementProfile) async throws {
        fatalError("unused")
    }

    func hasAccessibilityPermission() async -> Bool {
        fatalError("unused")
    }

    func waitForElement(
        target: ClickTarget,
        timeout: TimeInterval,
        snapshotId: String?) async throws -> WaitForElementResult
    {
        fatalError("unused")
    }

    func drag(_: DragOperationRequest) async throws {
        fatalError("unused")
    }

    func moveMouse(to: CGPoint, duration: Int, steps: Int, profile: MouseMovementProfile) async throws {
        fatalError("unused")
    }

    func getFocusedElement() -> UIFocusInfo? {
        fatalError("unused")
    }

    func findElement(matching criteria: UIElementSearchCriteria, in appName: String?) async throws -> DetectedElement {
        fatalError("unused")
    }
}
