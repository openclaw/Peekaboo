import Foundation
import Testing
@testable import Peekaboo

@Suite(.tags(.unit, .fast))
struct RunningBundleMonitorTests {
    private let directory: URL
    private let bundleURL: URL
    private let executableURL: URL

    init() throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.bundleURL = self.directory.appendingPathComponent("Peekaboo.app")
        self.executableURL = self.bundleURL.appendingPathComponent("Contents/MacOS/Peekaboo")
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    @Test
    func `the original executable is current`() throws {
        defer { self.removeFixture() }
        try self.writeBundle()
        let monitor = self.captureMonitor()

        #expect(monitor.status() == .current)
    }

    @Test(arguments: [true, false])
    func `a rename swap is replaced only when the new bundle is trusted`(isTrusted: Bool) throws {
        defer { self.removeFixture() }
        try self.writeBundle()
        let monitor = self.captureMonitor(isTrusted: isTrusted)

        try self.moveBundleAway()
        try self.writeBundle()

        #expect(monitor.status() == (isTrusted ? .replaced : .untrusted))
    }

    @Test
    func `a bundle moved away is missing`() throws {
        defer { self.removeFixture() }
        try self.writeBundle()
        let monitor = self.captureMonitor()

        try self.moveBundleAway()

        #expect(monitor.status() == .missing)
    }

    @Test
    func `an uncaptured identity always reports current`() throws {
        defer { self.removeFixture() }
        let monitor = self.captureMonitor()
        #expect(monitor.status() == .current)

        try self.writeBundle()
        #expect(monitor.status() == .current)
    }

    @Test
    func `an unsigned replacement is untrusted`() throws {
        defer { self.removeFixture() }
        try self.writeBundle()
        let monitor = RunningBundleMonitor(bundleURL: self.bundleURL, executableURL: self.executableURL)

        try self.moveBundleAway()
        try self.writeBundle()

        #expect(monitor.status() == .untrusted)
    }

    @Test
    func `a signing requirement accepts only the same app`() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let requirement = try #require(BundleSigningRequirement(bundleURL: calculator))

        #expect(requirement.isSatisfied(by: calculator))
        #expect(!requirement.isSatisfied(by: textEdit))
    }

    private func captureMonitor(isTrusted: Bool = true) -> RunningBundleMonitor {
        RunningBundleMonitor(bundleURL: self.bundleURL, executableURL: self.executableURL) { _ in isTrusted }
    }

    private func writeBundle() throws {
        try FileManager.default.createDirectory(
            at: self.executableURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data().write(to: self.executableURL)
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
