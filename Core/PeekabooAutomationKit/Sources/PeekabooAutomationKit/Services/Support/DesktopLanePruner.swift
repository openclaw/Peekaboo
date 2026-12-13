import Darwin
import Foundation

/// Best-effort housekeeping after admission and execution have finished. A failed
/// probe, busy lane or unsafe file never changes the result of the operation.
final class DesktopLanePruner {
    static let removalLimit = 32
    static let scanLimit = 512
    private var nextSweep: ContinuousClock.Instant?

    /// Actor-confined. Only a partial sweep retains a stream, so a prefix of live
    /// windows cannot starve later entries in a long-running host.
    private var stream: UnsafeMutablePointer<DIR>?

    deinit {
        self.endScan()
    }

    func pruneIfDue(at root: URL) {
        let now = ContinuousClock.now
        if let nextSweep, now < nextSweep {
            return
        }
        self.nextSweep = now.advanced(by: .seconds(60))
        self.prune(at: root)
    }

    func prune(
        at root: URL,
        observe: (pid_t) -> SystemIdentityResolver.ProcessStartIdentityObservation =
            SystemIdentityResolver.processStartIdentityObservation)
    {
        if self.stream == nil {
            let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { return }
            self.stream = fdopendir(descriptor)
            if self.stream == nil {
                close(descriptor)
            }
        }
        guard let stream = self.stream else { return }
        let directory = dirfd(stream)
        var info = stat()
        var current = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
              lstat(root.path, &current) == 0,
              current.st_dev == info.st_dev, current.st_ino == info.st_ino
        else {
            self.endScan()
            return
        }

        // Scan outside the global lane. Death of a specific generation is permanent.
        var candidates: [String] = []
        var exhausted = false
        defer {
            if exhausted {
                self.endScan()
            }
        }
        for _ in 0..<Self.scanLimit {
            guard let entry = readdir(stream) else {
                exhausted = true
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name, let identity = Self.process(for: name) else { continue }
            switch observe(identity.processIdentifier) {
            case .absent:
                break
            case let .identity(current):
                guard current > 0, current != identity.processStartIdentity else { continue }
            case .permissionDenied, .unavailable:
                continue
            }
            candidates.append(name)
            if candidates.count == Self.removalLimit {
                break
            }
        }
        guard !candidates.isEmpty else { return }

        // Every scoped opener already holds global.lock before it opens even a
        // turnstile. Exclude those openers, including ones that haven't flocked yet.
        guard let gate = Self.tryLock("global.turnstile.lock", in: directory) else { return }
        let global = Self.tryLock("global.lock", in: directory)
        close(gate)
        guard let global else { return }
        defer { close(global) }
        for name in candidates {
            guard let descriptor = Self.tryLock(name, in: directory) else { continue }
            defer { close(descriptor) }
            unlinkat(directory, name, 0)
        }
    }

    private func endScan() {
        if let stream {
            closedir(stream)
        }
        self.stream = nil
    }

    private static func tryLock(_ name: String, in directory: Int32) -> Int32? {
        let descriptor = openat(directory, name, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var file = stat()
        var path = stat()
        guard fstat(descriptor, &file) == 0,
              file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              file.st_uid == geteuid(), file.st_nlink == 1, file.st_size == 0,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0,
              fstatat(directory, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              path.st_dev == file.st_dev, path.st_ino == file.st_ino,
              path.st_nlink == 1, path.st_uid == geteuid(), path.st_size == 0
        else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private static func process(for name: String) -> ApplicationProcessIdentity? {
        let suffix = name.hasSuffix(".turnstile.lock") ? ".turnstile.lock" : ".lock"
        guard name.hasSuffix(suffix) else { return nil }
        let fields = name.dropLast(suffix.count).split(separator: "-", omittingEmptySubsequences: false)
        switch fields.first {
        case "process":
            guard fields.count == 3 else { return nil }
        case "window":
            guard fields.count == 4, let window = UInt32(fields[3]),
                  window > 0, String(window) == fields[3] else { return nil }
        default:
            return nil
        }
        guard let pid = pid_t(fields[1]), pid > 0, String(pid) == fields[1],
              let generation = UInt64(fields[2]), generation > 0, String(generation) == fields[2]
        else { return nil }
        return ApplicationProcessIdentity(processIdentifier: pid, processStartIdentity: generation)
    }
}
