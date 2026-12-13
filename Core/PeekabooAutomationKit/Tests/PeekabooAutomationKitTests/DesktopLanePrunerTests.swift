import Darwin
import Foundation
import Testing
@testable import PeekabooAutomationKit

struct DesktopLanePrunerTests {
    private static let globals = ["global.lock", "global.turnstile.lock"]
    private static let dead = [
        "process-101-42.lock", "process-101-42.turnstile.lock",
        "window-101-42-1.lock", "window-101-42-1.turnstile.lock",
    ]

    @Test
    func `removes only known dead generations`() throws {
        let preserved = [
            "process-102-42.lock", "window-102-42-1.turnstile.lock",
            "process-103-42.lock", "window-104-42-1.lock", "process-105-42.lock",
            "other-101-42.lock", "process-101-42.lock.old", "process-101-42-1.lock",
            "process-101-42.turnstile.turnstile.lock", "window-101-42.lock", "window-101-42-1-2.lock",
            "process-0-42.lock", "process--101-42.lock", "process-101-0.lock", "process-101-042.lock",
            "process-0101-42.lock", "process-+101-42.lock", "process-101-18446744073709551616.lock",
            "window-101-42-0.lock", "window-101-42-4294967296.lock", "window-101-42-01.lock",
        ]
        let root = try Self.seed(preserved + Self.dead + ["process-102-41.lock", "window-102-41-1.lock"])
        defer { try? FileManager.default.removeItem(at: root) }

        DesktopLanePruner().prune(at: root) { pid in
            switch pid {
            case 101: .absent
            case 102: .identity(42)
            case 103: .permissionDenied
            case 104: .unavailable
            case 105: .identity(0)
            default: .absent
            }
        }
        #expect(try Self.files(root) == Set(preserved + Self.globals))
    }

    @Test(arguments: Self.globals + Self.dead)
    func `held locks are skipped`(_ held: String) throws {
        let root = try Self.seed(Self.dead)
        defer { try? FileManager.default.removeItem(at: root) }
        let descriptor = open(root.appendingPathComponent(held).path, O_RDONLY)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_SH | LOCK_NB) == 0)

        DesktopLanePruner().prune(at: root) { _ in .absent }
        let remaining = Self.globals.contains(held) ? Self.dead : [held]
        #expect(try Self.files(root) == Set(remaining + Self.globals))

        try #require(flock(descriptor, LOCK_UN) == 0)
        DesktopLanePruner().prune(at: root) { _ in .absent }
        #expect(try Self.files(root) == Set(Self.globals))
    }

    @Test
    func `refuses links and foreign contents`() throws {
        let manager = FileManager.default
        let root = try Self.seed(["foreign", "target", "process-101-1.lock"])
        defer { try? manager.removeItem(at: root) }
        try Data("keep".utf8).write(to: root.appendingPathComponent("process-101-1.lock"))
        try manager.createSymbolicLink(
            at: root.appendingPathComponent("process-101-2.lock"),
            withDestinationURL: root.appendingPathComponent("target"))
        try manager.linkItem(
            at: root.appendingPathComponent("foreign"),
            to: root.appendingPathComponent("process-101-3.lock"))
        try manager.createDirectory(
            at: root.appendingPathComponent("window-101-4-1.lock"),
            withIntermediateDirectories: false)
        let before = try Self.files(root)
        DesktopLanePruner().prune(at: root) { _ in .absent }
        #expect(try Self.files(root) == before)
    }

    @Test
    func `sweep is bounded and rate limited`() throws {
        let count = DesktopLanePruner.removalLimit + 5
        let root = try Self.seed((1...count).map { "process-\(getpid())-\($0).lock" })
        defer { try? FileManager.default.removeItem(at: root) }
        let pruner = DesktopLanePruner()
        pruner.pruneIfDue(at: root)
        #expect(try Self.files(root).count == Self.globals.count + 5)
        pruner.pruneIfDue(at: root)
        #expect(try Self.files(root).count == Self.globals.count + 5)
    }

    @Test
    func `coordinator prunes after releasing its claims`() async throws {
        let pid = getpid()
        let start = try #require(SystemIdentityResolver.processStartIdentity(pid))
        let live = "process-\(pid)-\(start).lock"
        let reused = "window-\(pid)-\(start - 1)-1.turnstile.lock"
        let root = try Self.seed([live, reused])
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root, prune: true)
        try await coordinator.run(scope: .global, access: .write) {
            let during = try Self.files(root)
            #expect(during.contains(reused))
        }
        #expect(try Self.files(root) == Set(Self.globals + [live]))
    }

    @Test
    func `sweep resumes beyond retained entries`() throws {
        let count = DesktopLanePruner.scanLimit + 50
        let root = try Self.seed((1...count).map { "process-\($0)-42.lock" })
        defer { try? FileManager.default.removeItem(at: root) }
        let pruner = DesktopLanePruner()
        var seen: Set<pid_t> = []
        for _ in 0..<2 {
            pruner.prune(at: root) { pid in
                seen.insert(pid)
                return .identity(42)
            }
        }
        #expect(seen.count == count)
    }

    @Test
    func `failure still sweeps and rethrows`() async throws {
        struct TargetExited: Error {}
        let root = try Self.seed(["process-\(getpid())-1.lock"])
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root, prune: true)
        await #expect(throws: TargetExited.self) {
            try await coordinator.run(scope: .global, access: .read) { throw TargetExited() }
        }
        #expect(try Self.files(root) == Set(Self.globals))
    }

    private static func seed(_ files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        for file in self.globals + files {
            try Data().write(to: root.appendingPathComponent(file))
        }
        return root
    }

    private static func files(_ root: URL) throws -> Set<String> {
        try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
    }
}
