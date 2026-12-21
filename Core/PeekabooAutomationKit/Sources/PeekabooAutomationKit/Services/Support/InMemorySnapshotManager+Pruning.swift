import Darwin
import Foundation

extension InMemorySnapshotManager {
    func pruneIfNeeded() {
        let cutoff = Date().addingTimeInterval(-self.options.snapshotValidityWindow)
        let expired = self.entries.filter { $0.value.lastAccessedAt < cutoff }.map(\.key)
        for id in expired {
            self.removeEntry(forSnapshotId: id)
        }

        if self.entries.count <= self.options.maxSnapshots {
            return
        }

        let ordered = self.entries.sorted { $0.value.lastAccessedAt < $1.value.lastAccessedAt }
        let overflow = self.entries.count - self.options.maxSnapshots
        for pair in ordered.prefix(overflow) {
            self.removeEntry(forSnapshotId: pair.key)
        }
    }

    func removeEntry(forSnapshotId snapshotId: String) {
        guard let entry = self.entries.removeValue(forKey: snapshotId) else { return }
        self.mutationLeases.removeValue(forKey: snapshotId)
        if self.implicitLatestPreservation?.snapshotId == snapshotId {
            self.implicitLatestPreservation = nil
        }
        let managed = entry.managedArtifactPaths.union(entry.implicitArtifactPaths(snapshotId: snapshotId))
        for path in managed {
            Self.deleteArtifact(at: path, managed: true)
        }
        if self.options.deleteArtifactsOnCleanup {
            for path in entry.artifactPaths.subtracting(managed) {
                Self.deleteArtifact(at: path, managed: false)
            }
        }
    }

    func screenshotCount(for snapshotData: UIAutomationSnapshot) -> Int {
        var count = 0
        if snapshotData.screenshotPath != nil {
            count += 1
        }
        if let annotated = snapshotData.annotatedPath, annotated != snapshotData.screenshotPath {
            count += 1
        }
        return count
    }

    static let artifactDirectoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static var temporaryArtifactRoot: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-see", isDirectory: true)
            .standardizedFileURL
    }

    static func deleteArtifact(at path: String, managed: Bool) {
        guard !path.isEmpty, !path.utf8.contains(0) else { return }
        let rootURL = Self.temporaryArtifactRoot
        let parts = path.utf8.split(separator: UInt8(ascii: "/")).compactMap { String(bytes: $0, encoding: .utf8) }
        let rootDepth = rootURL.pathComponents.count - 1
        let root = "/" + parts.prefix(rootDepth).joined(separator: "/")
        guard root.caseInsensitiveCompare(rootURL.path) == .orderedSame else {
            if !managed {
                unlink(path)
            }
            return
        }

        let components = parts.dropFirst(rootDepth)
        guard let filename = components.last, !components.contains("..") else { return }
        let rootFD = open(root, self.artifactDirectoryFlags)
        guard rootFD >= 0 else { return }
        defer { close(rootFD) }
        let parent = components.count == 1 ? "." : components.dropLast().joined(separator: "/")
        let parentFD = openat(rootFD, parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parentFD >= 0 else { return }
        defer { close(parentFD) }
        unlinkat(parentFD, filename, 0)
        if managed, components.count == 2 {
            unlinkat(rootFD, parent, AT_REMOVEDIR)
        }
    }
}

extension InMemorySnapshotManager.Entry {
    @MainActor
    func implicitArtifactPaths(snapshotId: String) -> Set<String> {
        let directory = InMemorySnapshotManager.temporaryArtifactRoot
            .appendingPathComponent(snapshotId, isDirectory: true)
        let filenames = ["raw.png", "raw.jpg", "raw_annotated.png"]
        return self.artifactPaths.intersection(filenames.map { directory.appendingPathComponent($0).path })
    }
}
