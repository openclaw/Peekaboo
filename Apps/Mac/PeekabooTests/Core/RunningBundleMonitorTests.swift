import Foundation
import Testing
@testable import Peekaboo

@Suite(.tags(.unit, .fast))
struct RunningBundleMonitorTests {
    private let directory: URL
    private let bundleURL: URL
    private let executableURL: URL
    private let bundleIdentifier = "boo.peekaboo.monitor-test"

    init() throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.bundleURL = self.directory.appendingPathComponent("Peekaboo.app")
        self.executableURL = self.bundleURL.appendingPathComponent("Contents/MacOS/Peekaboo")
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    @Test
    func `the original executable is current`() throws {
        defer { self.removeFixture() }
        try self.writeBundle(identifier: self.bundleIdentifier)
        let monitor = self.captureMonitor()

        #expect(monitor.status() == .current)
    }

    @Test(arguments: [true, false])
    func `a rename swap is replaced only for the original bundle identifier`(sameIdentifier: Bool) throws {
        defer { self.removeFixture() }
        try self.writeBundle(identifier: self.bundleIdentifier)
        let monitor = self.captureMonitor()

        try self.moveBundleAway()
        try self.writeBundle(identifier: sameIdentifier ? self.bundleIdentifier : "boo.peekaboo.other-app")

        #expect(monitor.status() == (sameIdentifier ? .replaced : .missing))
    }

    @Test
    func `a bundle moved away is missing`() throws {
        defer { self.removeFixture() }
        try self.writeBundle(identifier: self.bundleIdentifier)
        let monitor = self.captureMonitor()

        try self.moveBundleAway()

        #expect(monitor.status() == .missing)
    }

    @Test
    func `an uncaptured identity always reports current`() throws {
        defer { self.removeFixture() }
        let monitor = self.captureMonitor()
        #expect(monitor.status() == .current)

        try self.writeBundle(identifier: self.bundleIdentifier)
        #expect(monitor.status() == .current)
    }

    private func captureMonitor() -> RunningBundleMonitor {
        RunningBundleMonitor(
            bundleURL: self.bundleURL,
            executableURL: self.executableURL,
            bundleIdentifier: self.bundleIdentifier)
    }

    private func writeBundle(identifier: String) throws {
        try FileManager.default.createDirectory(
            at: self.executableURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data().write(to: self.executableURL)
        let plist = try PropertyListEncoder().encode(["CFBundleIdentifier": identifier])
        try plist.write(to: self.bundleURL.appendingPathComponent("Contents/Info.plist"))
    }

    private func moveBundleAway() throws {
        try FileManager.default.moveItem(
            at: self.bundleURL,
            to: self.directory.appendingPathComponent("Moved Peekaboo.app"))
    }

    private func removeFixture() {
        try? FileManager.default.removeItem(at: self.directory)
    }
}
