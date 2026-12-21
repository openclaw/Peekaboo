import Darwin
import Foundation
import Testing

extension Tag {
    // Test categories
    @Tag static var fast: Self
    @Tag static var unit: Self
    @Tag static var integration: Self
    @Tag static var safe: Self
    @Tag static var automation: Self
    @Tag static var regression: Self

    // Feature areas
    @Tag static var permissions: Self
    @Tag static var applicationFinder: Self
    @Tag static var windowManager: Self
    @Tag static var imageCapture: Self
    @Tag static var models: Self
    @Tag static var jsonOutput: Self
    @Tag static var logger: Self
    @Tag static var browserFiltering: Self
    @Tag static var screenshot: Self
    @Tag static var multiWindow: Self
    @Tag static var focus: Self
    @Tag static var imageAnalysis: Self
    @Tag static var formats: Self
    @Tag static var multiDisplay: Self

    // Performance & reliability
    @Tag static var performance: Self
    @Tag static var concurrency: Self
    @Tag static var memory: Self
    @Tag static var flaky: Self

    // Execution environment
    @Tag static var localOnly: Self
    @Tag static var ciOnly: Self
    @Tag static var requiresDisplay: Self
    @Tag static var requiresPermissions: Self
    @Tag static var requiresNetwork: Self
}

nonisolated struct CLITestEnvironment {
    let allowsRead: Bool
    let allowsActions: Bool
    let allowsDisplayCapture: Bool

    init(environment: [String: String]) {
        #if PEEKABOO_SKIP_AUTOMATION
        self.allowsRead = false
        self.allowsActions = false
        #else
        func flag(_ key: String) -> Bool {
            environment[key]?.lowercased() == "true"
        }

        let all = flag("RUN_AUTOMATION_TESTS") || flag("RUN_LOCAL_TESTS")
        self.allowsRead = all || flag("RUN_AUTOMATION_READ")
        self.allowsActions = all || flag("RUN_AUTOMATION_ACTIONS")
        #endif
        self.allowsDisplayCapture = self.allowsActions && environment["PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS"] == "true"
    }

    private static var current: Self {
        Self(environment: ProcessInfo.processInfo.environment)
    }

    static var runAutomationRead: Bool {
        self.current.allowsRead
    }

    static var runAutomationActions: Bool {
        self.current.allowsActions
    }

    static var runDisplayCapture: Bool {
        self.current.allowsDisplayCapture
    }
}

enum CLIOutputCapture {
    static func suppressStderr<T>(_ body: () throws -> T) rethrows -> T {
        let originalFD = dup(STDERR_FILENO)
        guard originalFD != -1 else {
            return try body()
        }

        var pipeFD: [Int32] = [0, 0]
        guard pipe(&pipeFD) == 0 else {
            close(originalFD)
            return try body()
        }

        let readFD = pipeFD[0]
        let writeFD = pipeFD[1]

        dup2(writeFD, STDERR_FILENO)
        close(writeFD)

        let captureGroup = DispatchGroup()
        captureGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while read(readFD, &buffer, buffer.count) > 0 {}
            captureGroup.leave()
        }

        defer {
            dup2(originalFD, STDERR_FILENO)
            close(originalFD)
            captureGroup.wait()
            close(readFD)
        }

        return try body()
    }
}
