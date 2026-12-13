#if DEBUG
import Darwin
import Foundation
import Security

extension DesktopOperationLaneCoordinator {
    /// The debug-only CLI test entry point accepts no path. Check the live SwiftPM
    /// driver because its child testing helper can itself be ad-hoc signed.
    @_spi(Testing)
    public static let isIsolatedTestCommand: Bool = {
        guard CommandLine.arguments.dropFirst().first == "_desktop-lane-test" else { return false }
        let runner = getppid()
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(runner, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
              let driver = pid_t(exactly: info.pbsi_ppid), driver > 1,
              let parentPath = RunningApplicationProcessIdentity.Readers.system.executablePath(runner),
              let driverPath = RunningApplicationProcessIdentity.Readers.system.executablePath(driver),
              DesktopOperationLaneCoordinator.isTestRunner(parentPath, driver: driverPath)
        else { return false }

        var code: SecCode?
        var requirement: SecRequirement?
        let attributes: NSDictionary = [kSecGuestAttributePid: driver]
        let source = "anchor apple and identifier \"com.apple.swift-package\""
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(source as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess && getppid() == runner
    }()

    static func isTestRunner(_ path: String, driver: String) -> Bool {
        let bin = URL(fileURLWithPath: driver).deletingLastPathComponent()
        let toolchain = bin.deletingLastPathComponent()
        let developer = toolchain.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return path == toolchain.appendingPathComponent("libexec/swift/pm/swiftpm-testing-helper").path
            || path == developer.appendingPathComponent("usr/bin/xctest").path
    }

    static let testCommandRoot: URL = {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-lanes-\(UUID().uuidString)", isDirectory: true)
        atexit {
            try? FileManager.default.removeItem(at: DesktopOperationLaneCoordinator.testCommandRoot)
        }
        return root
    }()
}
#endif
