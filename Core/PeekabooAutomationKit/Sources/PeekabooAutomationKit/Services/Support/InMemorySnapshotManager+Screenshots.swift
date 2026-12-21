import CoreGraphics
import Darwin
import Foundation
import PeekabooFoundation

extension InMemorySnapshotManager {
    // MARK: - Screenshot + UI map helpers

    public func storeScreenshot(_ request: SnapshotScreenshotRequest) async throws {
        self.pruneIfNeeded()
        var entry = try self.requireEntry(for: request.snapshotId)
        try SnapshotPublicationBinding.validate(
            snapshotId: request.snapshotId,
            captureCoordinateContext: request.captureCoordinateContext)
        let storedPath = try self.storedArtifactPath(
            entry: &entry,
            sourcePath: request.screenshotPath,
            preferredName: "raw")

        entry.lastAccessedAt = Date()
        entry.detectionResult = nil
        entry.snapshotData.screenshotPath = storedPath
        entry.snapshotData.annotatedPath = nil
        entry.snapshotData.uiMap = [:]
        entry.snapshotData.applicationName = request.applicationName
        entry.snapshotData.applicationBundleId = request.applicationBundleId
        entry.snapshotData.applicationProcessId = request.applicationProcessId
        entry.snapshotData.windowTitle = request.windowTitle
        entry.snapshotData.windowBounds = request.windowBounds
        entry.snapshotData.windowID = request.windowID.flatMap { CGWindowID(exactly: $0) }
        entry.snapshotData.windowMutationIdentity = request.windowMutationIdentity
        entry.snapshotData.focusedElement = nil
        entry.snapshotData.captureCoordinateContext = request.captureCoordinateContext
        entry.snapshotData.lastUpdateTime = Date()
        self.publishScreenshotEntry(entry, snapshotId: request.snapshotId)
    }

    public func storeObservationSnapshot(_ request: SnapshotObservationPublicationRequest) async throws {
        var entry = try self.requireEntry(for: request.screenshot.snapshotId)
        try SnapshotPublicationBinding.validate(
            snapshotId: request.screenshot.snapshotId,
            detectionResult: request.detectionResult,
            captureCoordinateContext: request.screenshot.captureCoordinateContext)
        let storedRawPath = try self.storedArtifactPath(
            entry: &entry,
            sourcePath: request.screenshot.screenshotPath,
            preferredName: "raw")
        var storedAnnotatedPath: String?
        do {
            if let annotatedScreenshotPath = request.annotatedScreenshotPath {
                storedAnnotatedPath = try self.storedArtifactPath(
                    entry: &entry,
                    sourcePath: annotatedScreenshotPath,
                    preferredName: "annotated")
            }
        } catch {
            Self.deleteArtifact(at: storedRawPath, managed: true)
            throw error
        }

        // Pending visibility belongs to the outer mutation coordinator. Ordinary reservations are already visible;
        // web-focus observations must stay pending until their mutation and preservation boundary is published.
        entry.lastAccessedAt = Date()
        entry.snapshotData.screenshotPath = storedRawPath
        entry.snapshotData.annotatedPath = storedAnnotatedPath
        entry.snapshotData.uiMap = [:]
        entry.snapshotData.applicationName = request.screenshot.applicationName
        entry.snapshotData.applicationBundleId = request.screenshot.applicationBundleId
        entry.snapshotData.applicationProcessId = request.screenshot.applicationProcessId
        entry.snapshotData.windowTitle = request.screenshot.windowTitle
        entry.snapshotData.windowBounds = request.screenshot.windowBounds
        entry.snapshotData.windowID = request.screenshot.windowID.flatMap { CGWindowID(exactly: $0) }
        entry.snapshotData.windowMutationIdentity = request.screenshot.windowMutationIdentity
        entry.snapshotData.focusedElement = nil
        entry.snapshotData.captureCoordinateContext = request.screenshot.captureCoordinateContext
        entry.snapshotData.lastUpdateTime = Date()
        if let detectionResult = request.detectionResult {
            entry.snapshotData.applyDetectionResult(detectionResult)
            entry.detectionResult = ElementDetectionResult(
                snapshotId: detectionResult.snapshotId,
                screenshotPath: storedRawPath,
                elements: detectionResult.elements,
                metadata: detectionResult.metadata.withCaptureCoordinateContext(
                    entry.snapshotData.captureCoordinateContext))
        } else {
            entry.detectionResult = nil
        }

        self.publishScreenshotEntry(entry, snapshotId: request.screenshot.snapshotId)
    }

    public func storeAnnotatedScreenshot(snapshotId: String, annotatedScreenshotPath: String) async throws {
        self.pruneIfNeeded()
        var entry = try self.requireEntry(for: snapshotId)
        let storedPath = try self.storedArtifactPath(
            entry: &entry,
            sourcePath: annotatedScreenshotPath,
            preferredName: "annotated")

        entry.lastAccessedAt = Date()
        entry.snapshotData.annotatedPath = storedPath
        entry.snapshotData.lastUpdateTime = Date()
        self.publishScreenshotEntry(entry, snapshotId: snapshotId)
    }

    private func publishScreenshotEntry(_ entry: Entry, snapshotId: String) {
        var updated = entry
        if self.options.copyArtifactsOnStore {
            let superseded = entry.managedArtifactPaths.subtracting(entry.artifactPaths)
            updated.managedArtifactPaths.subtract(superseded)
            for path in superseded {
                Self.deleteArtifact(at: path, managed: true)
            }
        } else if let previous = self.entries[snapshotId] {
            updated.managedArtifactPaths.formUnion(previous.implicitArtifactPaths(snapshotId: snapshotId))
        }
        self.entries[snapshotId] = updated
        self.pruneIfNeeded()
    }

    public func getElement(snapshotId: String, elementId: String) async throws -> UIElement? {
        var entry = try self.requireEntry(for: snapshotId)
        entry.lastAccessedAt = Date()
        self.entries[snapshotId] = entry
        return entry.snapshotData.uiMap[elementId]
    }

    public func findElements(snapshotId: String, matching query: String) async throws -> [UIElement] {
        var entry = try self.requireEntry(for: snapshotId)
        entry.lastAccessedAt = Date()
        self.entries[snapshotId] = entry

        return entry.snapshotData.elements(matching: query)
    }

    public func getUIAutomationSnapshot(snapshotId: String) async throws -> UIAutomationSnapshot? {
        try self.validateSnapshotReference(snapshotId)
        guard var entry = self.entries[snapshotId] else { return nil }
        entry.lastAccessedAt = Date()
        self.entries[snapshotId] = entry
        return entry.snapshotData
    }

    private func storedArtifactPath(entry: inout Entry, sourcePath: String, preferredName: String) throws -> String {
        let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
        guard self.options.copyArtifactsOnStore else { return sourceURL.path }
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CaptureError.fileIOError("Snapshot artifact is not a regular file: \(sourceURL.path)")
        }
        let directory = try Self.createArtifactDirectory(in: Self.temporaryArtifactRoot)
        let pathExtension = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension
        let destinationURL = directory
            .appendingPathComponent(preferredName, isDirectory: false)
            .appendingPathExtension(pathExtension)
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            entry.managedArtifactPaths.insert(destinationURL.path)
            return destinationURL.path
        } catch {
            if (error as? CocoaError)?.code != .fileWriteFileExists {
                Self.deleteArtifact(at: destinationURL.path, managed: true)
            }
            throw CaptureError.fileIOError("Failed to copy snapshot artifact: \(error.localizedDescription)")
        }
    }

    static func createArtifactDirectory(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootFD = open(root.path, self.artifactDirectoryFlags)
        guard rootFD >= 0 else {
            throw CaptureError.fileIOError("Cannot open snapshot artifact root: \(root.path)")
        }
        defer { close(rootFD) }
        let name = "host-snapshot-\(UUID().uuidString)"
        guard mkdirat(rootFD, name, mode_t(S_IRWXU)) == 0 else {
            throw CaptureError.fileIOError("Cannot create snapshot artifact directory: \(name)")
        }
        return root.appendingPathComponent(name, isDirectory: true)
    }
}
