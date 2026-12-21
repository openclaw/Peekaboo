import Darwin
import Foundation
import PeekabooFoundation

final class WatchCaptureSessionStore {
    let outputRoot: URL
    let autocleanMinutes: Int
    let managedAutoclean: Bool
    let sessionId: String
    private let fileManager = FileManager.default
    private var directoryLock: CaptureDirectory?

    init(outputRoot: URL, autocleanMinutes: Int, managedAutoclean: Bool, sessionId: String) {
        self.outputRoot = outputRoot
        self.autocleanMinutes = autocleanMinutes
        self.managedAutoclean = managedAutoclean
        self.sessionId = sessionId
    }

    func prepareOutputRoot() throws {
        try self.fileManager.createDirectory(
            at: self.outputRoot,
            withIntermediateDirectories: true)
        let contents = try self.fileManager.contentsOfDirectory(
            at: self.outputRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        let staleArtifacts = contents.filter { url in
            url.lastPathComponent == "contact.png" ||
                url.lastPathComponent == "metadata.json" ||
                url.lastPathComponent == "action.json" ||
                (url.lastPathComponent.hasPrefix("keep-") && url.pathExtension.lowercased() == "png")
        }
        guard staleArtifacts.isEmpty else {
            let names = staleArtifacts.map(\.lastPathComponent).sorted().prefix(5).joined(separator: ", ")
            throw PeekabooError.fileIOError(
                "Capture output directory already contains capture artifacts (\(names)); choose an empty directory")
        }
        try self.prepareRetention()
    }

    private func prepareRetention() throws {
        let managed = self.managedAutoclean && Self.isGeneratedSession(self.outputRoot)
        let url = managed ? self.outputRoot : self.outputRoot.resolvingSymlinksInPath()
        guard let directory = CaptureDirectory(url) else {
            throw PeekabooError.fileIOError("Could not inspect capture output directory for autoclean")
        }
        if !managed {
            guard try directory.isMarked else { return }
            guard directory.tryLock(), directory.removeMarker() else {
                throw PeekabooError.fileIOError("Could not exclude capture output directory from autoclean")
            }
            return
        }
        guard directory.isOwned, directory.tryLock() else {
            throw PeekabooError.fileIOError("Could not lock capture output directory")
        }
        self.directoryLock = directory
        if try self.fileManager.contentsOfDirectory(atPath: url.path).isEmpty {
            directory.mark()
        }
    }

    func performAutoclean() -> WatchWarning? {
        guard self.managedAutoclean, self.autocleanMinutes > 0,
              Self.isGeneratedSession(self.outputRoot) else { return nil }
        let root = self.outputRoot.deletingLastPathComponent()
        guard let contents = try? self.fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else { return nil }

        let deadline = Date().addingTimeInterval(TimeInterval(-self.autocleanMinutes) * 60)
        var removed = 0
        for url in contents {
            guard url.lastPathComponent != self.outputRoot.lastPathComponent,
                  Self.isGeneratedSession(url),
                  let directory = CaptureDirectory(url),
                  directory.isOwned, directory.tryLock(), directory.hasMatchingMarker,
                  directory.isOlder(than: deadline),
                  directory.removeArtifacts(at: url)
            else { continue }
            removed += 1
        }

        guard removed > 0 else { return nil }
        return WatchWarning(
            code: .autoclean,
            message: "Autoclean removed \(removed) old capture sessions",
            details: ["session": self.sessionId])
    }

    func writeJSON(_ value: some Encodable, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
    }

    private static func isGeneratedSession(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard url.deletingLastPathComponent().lastPathComponent == "capture-sessions",
              let id = UUID(uuidString: String(name.dropFirst("capture-".count))) else { return false }
        return name == "capture-\(id.uuidString)"
    }
}

private final class CaptureDirectory {
    private static let marker = "org.peekaboo.capture-session"
    private let descriptor: Int32
    private let identity: stat
    private let markerValue: [UInt8]

    init?(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        self.identity = info
        self.markerValue = Array("v1:\(info.st_dev):\(info.st_ino):\(url.lastPathComponent)".utf8)
    }

    deinit {
        close(self.descriptor)
    }

    func tryLock() -> Bool {
        flock(self.descriptor, LOCK_EX | LOCK_NB) == 0
    }

    func mark() {
        _ = fsetxattr(self.descriptor, Self.marker, self.markerValue, self.markerValue.count, 0, XATTR_CREATE)
    }

    var isOwned: Bool {
        self.identity.st_uid == geteuid()
    }

    var isMarked: Bool {
        get throws {
            if fgetxattr(self.descriptor, Self.marker, nil, 0, 0, 0) >= 0 {
                return true
            }
            switch errno {
            case ENOATTR, ENOTSUP:
                return false
            default:
                throw PeekabooError.fileIOError("Could not read capture output directory ownership marker")
            }
        }
    }

    var hasMatchingMarker: Bool {
        var bytes = [UInt8](repeating: 0, count: self.markerValue.count)
        let count = fgetxattr(self.descriptor, Self.marker, &bytes, self.markerValue.count, 0, 0)
        return count == self.markerValue.count && bytes == self.markerValue
    }

    func removeMarker() -> Bool {
        fremovexattr(self.descriptor, Self.marker, 0) == 0
    }

    func isOlder(than deadline: Date) -> Bool {
        var info = stat()
        guard fstat(self.descriptor, &info) == 0 else { return false }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return modified < deadline.timeIntervalSince1970
    }

    func removeArtifacts(at url: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path),
              names.allSatisfy(self.isCaptureArtifact),
              self.matches(url) else { return false }
        for name in names {
            guard unlinkat(self.descriptor, name, 0) == 0 else { return false }
        }
        return self.matches(url) && rmdir(url.path) == 0
    }

    private func isCaptureArtifact(_ name: String) -> Bool {
        guard ["action.json", "metadata.json", "contact.png"].contains(name) ||
            name.wholeMatch(of: /keep-[0-9]{4,}\.png/) != nil else { return false }
        var file = stat()
        return fstatat(self.descriptor, name, &file, AT_SYMLINK_NOFOLLOW) == 0 &&
            file.st_mode & S_IFMT == S_IFREG && file.st_uid == geteuid()
    }

    private func matches(_ url: URL) -> Bool {
        var current = stat()
        return lstat(url.path, &current) == 0 && current.st_dev == self.identity.st_dev &&
            current.st_ino == self.identity.st_ino
    }
}
