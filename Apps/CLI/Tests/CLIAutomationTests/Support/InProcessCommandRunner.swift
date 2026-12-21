import Commander
import Darwin
import Foundation
import PeekabooCore
import Testing
@testable import PeekabooCLI

actor InProcessRunGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var isLocked = false
    private var waiters: [Waiter] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await self.acquire()
        defer { self.release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        guard self.isLocked else {
            self.isLocked = true
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = self.waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = self.waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func release() {
        guard !self.waiters.isEmpty else {
            self.isLocked = false
            return
        }
        let waiter = self.waiters.removeFirst()
        waiter.continuation.resume()
    }
}

struct CommandRunResult {
    let stdout: String
    let stderr: String
    let exitStatus: Int32

    var combinedOutput: String {
        self.stdout.isEmpty ? self.stderr : self.stdout
    }

    func validateExitStatus(allowedExitCodes: Set<Int32>, arguments: [String]) throws {
        guard allowedExitCodes.contains(self.exitStatus) else {
            throw CommandExecutionError(
                status: self.exitStatus,
                stdout: self.stdout,
                stderr: self.stderr,
                arguments: arguments
            )
        }
    }
}

struct CommandExecutionError: Error, CustomStringConvertible {
    let status: Int32
    let stdout: String
    let stderr: String
    let arguments: [String]

    var description: String {
        "Command \(self.arguments.joined(separator: " ")) failed with exit code \(self.status)." +
            "\nstdout: \(self.stdout)\nstderr: \(self.stderr)"
    }
}

enum InProcessCommandRunner {
    private static let gate = InProcessRunGate()

    /// Exercise command routing with an owned mutation journal, without native CLI startup.
    static func runWithOwnedRuntime(
        _ arguments: [String],
        services: any PeekabooServiceProviding
    ) async throws -> CommandRunResult {
        try await self.gate.run {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-command-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            defer { try? FileManager.default.removeItem(at: directory) }

            let result = try await self.redirectOutput {
                do {
                    try await CommanderRuntimeExecutor.resolveAndRun(
                        arguments: ["peekaboo"] + arguments,
                        runtimeFactory: .init { options in
                            CommandRuntime(
                                configuration: options.makeConfiguration(),
                                services: services,
                                interactionMutationTracker: InteractionMutationTracker(
                                    desktopMutationWatermarkStore: DesktopMutationWatermarkStore(
                                        directoryURL: directory
                                    )
                                )
                            )
                        }
                    )
                    return EXIT_SUCCESS
                } catch let exit as ExitCode {
                    return exit.rawValue
                }
            }
            return CommandRunResult(
                stdout: String(data: result.1, encoding: .utf8) ?? "",
                stderr: String(data: result.2, encoding: .utf8) ?? "",
                exitStatus: result.0
            )
        }
    }

    static func run(
        _ arguments: [String],
        services: any PeekabooServiceProviding,
        standardInput: String? = nil,
        spaceService: (any SpaceCommandSpaceService)? = nil
    ) async throws -> CommandRunResult {
        try await self.gate.run {
            try await CommandRuntime.withInjectedServices(services) {
                if let spaceService {
                    try await SpaceCommandEnvironment.withSpaceService(spaceService) {
                        try await self.execute(arguments: arguments, standardInput: standardInput)
                    }
                } else {
                    try await self.execute(arguments: arguments, standardInput: standardInput)
                }
            }
        }
    }

    /// Run the CLI using the default shared services (no overrides).
    static func runWithSharedServices(_ arguments: [String]) async throws -> CommandRunResult {
        // Use stubbed services in tests to avoid driving the real UI while still exercising
        // command wiring and JSON formatting.
        let services = TestServicesFactory.makePeekabooServices()

        return try await self.gate.run {
            try await CommandRuntime.withInjectedServices(services) {
                try await self.execute(arguments: arguments)
            }
        }
    }

    /// Convenience helper for tests that rely on the shared service stack and expect specific exit codes.
    static func runShared(
        _ arguments: [String],
        allowedExitCodes: Set<Int32> = [0]
    ) async throws -> CommandRunResult {
        let result = try await self.runWithSharedServices(arguments)
        try result.validateExitStatus(allowedExitCodes: allowedExitCodes, arguments: arguments)
        return result
    }

    static func withExclusiveProcessOutput<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await self.gate.run(operation)
    }

    static func captureCommandOutput(
        _ operation: @Sendable () async throws -> Void
    ) async throws -> CommandRunResult {
        try await self.gate.run {
            let result = try await self.redirectOutput {
                do {
                    try await operation()
                    return EXIT_SUCCESS
                } catch let exit as ExitCode {
                    return exit.rawValue
                }
            }
            return CommandRunResult(
                stdout: String(data: result.1, encoding: .utf8) ?? "",
                stderr: String(data: result.2, encoding: .utf8) ?? "",
                exitStatus: result.0
            )
        }
    }

    private static func execute(arguments: [String], standardInput: String? = nil) async throws -> CommandRunResult {
        try await self.captureOutput {
            var exitStatus: Int32 = 0
            var stdoutData = Data()
            var stderrData = Data()

            let result: (Int32, Data, Data) = try await self.redirectOutput(standardInput: standardInput) {
                await executePeekabooCLI(arguments: ["peekaboo"] + arguments)
            }

            exitStatus = result.0
            stdoutData = result.1
            stderrData = result.2

            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""

            return CommandRunResult(stdout: stdout, stderr: stderr, exitStatus: exitStatus)
        }
    }

    private static func captureOutput(
        _ operation: () async throws -> CommandRunResult
    ) async throws -> CommandRunResult {
        try await operation()
    }

    private static func redirectOutput(
        standardInput: String? = nil,
        _ body: () async throws -> Int32
    ) async throws -> (Int32, Data, Data) {
        let output = try CommandOutputFiles()
        defer { output.close() }

        let originalStdout = dup(STDOUT_FILENO)
        guard originalStdout >= 0 else { throw currentPOSIXError() }
        defer {
            fflush(stdout)
            _ = dup2(originalStdout, STDOUT_FILENO)
            close(originalStdout)
        }
        let originalStderr = dup(STDERR_FILENO)
        guard originalStderr >= 0 else { throw currentPOSIXError() }
        defer {
            fflush(stderr)
            _ = dup2(originalStderr, STDERR_FILENO)
            close(originalStderr)
        }
        let originalStdin: Int32
        if standardInput == nil {
            originalStdin = -1
        } else {
            originalStdin = dup(STDIN_FILENO)
            guard originalStdin >= 0 else {
                throw CocoaError(.fileReadUnknown)
            }
        }

        defer {
            if originalStdin >= 0 {
                let restoreResult = dup2(originalStdin, STDIN_FILENO)
                assert(restoreResult >= 0)
                clearerr(stdin)
                close(originalStdin)
            }
        }

        if let standardInput {
            var pathTemplate = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-cli-stdin.XXXXXX")
                .path
                .utf8CString
            let inputFile = pathTemplate.withUnsafeMutableBufferPointer { buffer in
                mkstemp(buffer.baseAddress!)
            }
            guard inputFile >= 0 else { throw currentPOSIXError() }

            let inputPath = pathTemplate.withUnsafeBufferPointer { buffer in
                String(cString: buffer.baseAddress!)
            }
            guard unlink(inputPath) == 0 else {
                let error = currentPOSIXError()
                close(inputFile)
                throw error
            }

            do {
                try Data(standardInput.utf8).withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let bytesWritten = Darwin.write(
                            inputFile,
                            buffer.baseAddress!.advanced(by: offset),
                            buffer.count - offset
                        )
                        if bytesWritten < 0, errno == EINTR {
                            continue
                        }
                        guard bytesWritten > 0 else {
                            throw currentPOSIXError()
                        }
                        offset += bytesWritten
                    }
                }
                guard lseek(inputFile, 0, SEEK_SET) >= 0,
                      dup2(inputFile, STDIN_FILENO) >= 0
                else {
                    throw currentPOSIXError()
                }
            } catch {
                close(inputFile)
                throw error
            }
            close(inputFile)
            clearerr(stdin)
        }

        fflush(stdout)
        fflush(stderr)
        guard dup2(output.stdout.fileDescriptor, STDOUT_FILENO) >= 0,
              dup2(output.stderr.fileDescriptor, STDERR_FILENO) >= 0
        else { throw currentPOSIXError() }

        let exitStatus = try await body()
        fflush(stdout)
        fflush(stderr)
        let data = try output.read()
        return (exitStatus, data.stdout, data.stderr)
    }
}

private struct CommandOutputFiles {
    let stdout: FileHandle
    let stderr: FileHandle

    init() throws {
        self.stdout = try Self.makeOutputFile()
        self.stderr = try Self.makeOutputFile()
    }

    func read() throws -> (stdout: Data, stderr: Data) {
        try self.stdout.seek(toOffset: 0)
        try self.stderr.seek(toOffset: 0)
        return try (self.stdout.readToEnd() ?? Data(), self.stderr.readToEnd() ?? Data())
    }

    func close() {
        try? self.stdout.close()
        try? self.stderr.close()
    }

    private static func makeOutputFile() throws -> FileHandle {
        var template = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-cli-output.XXXXXX").path.utf8CString
        let descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard descriptor >= 0 else { throw currentPOSIXError() }
        let path = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard unlink(path) == 0 else {
            let error = currentPOSIXError()
            Darwin.close(descriptor)
            throw error
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}

private func currentPOSIXError() -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
}

enum ExternalCommandRunner {
    enum Error: Swift.Error, LocalizedError {
        case executableNotFound(String)
        case peekabooCLIPathMissing
        case jsonPayloadMissing(output: String)

        var errorDescription: String? {
            switch self {
            case let .executableNotFound(path):
                "Unable to find executable at \(path)"
            case .peekabooCLIPathMissing:
                "PEEKABOO_CLI_PATH was not set (unable to run Peekaboo CLI as an external process)."
            case let .jsonPayloadMissing(output):
                "Expected JSON payload was not found in command output:\n\(output)"
            }
        }
    }

    @discardableResult
    static func runPeekabooCLI(
        _ arguments: [String],
        allowedExitCodes: Set<Int32> = [0],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> CommandRunResult {
        guard let executablePath = environment["PEEKABOO_CLI_PATH"], !executablePath.isEmpty else {
            throw Error.peekabooCLIPathMissing
        }
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw Error.executableNotFound(executablePath)
        }

        let process = Process()
        process.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment
        process.environment?["PEEKABOO_DESKTOP_LANE_ROOT_FOR_TESTS"] =
            ProcessInfo.processInfo.environment["PEEKABOO_DESKTOP_LANE_ROOT_FOR_TESTS"]

        let output = try CommandOutputFiles()
        defer { output.close() }
        process.standardOutput = output.stdout
        process.standardError = output.stderr

        try process.run()
        process.waitUntilExit()

        let data = try output.read()
        let result = CommandRunResult(
            stdout: String(data: data.stdout, encoding: .utf8) ?? "",
            stderr: String(data: data.stderr, encoding: .utf8) ?? "",
            exitStatus: process.terminationStatus
        )
        try result.validateExitStatus(
            allowedExitCodes: allowedExitCodes,
            arguments: ["peekaboo"] + arguments
        )
        return result
    }

    static func decodeJSONResponse<T: Decodable>(
        from result: CommandRunResult,
        as type: T.Type
    ) throws -> T {
        let combinedOutput: String = if result.stdout.isEmpty {
            result.stderr
        } else if result.stderr.isEmpty {
            result.stdout
        } else {
            result.stdout + "\n" + result.stderr
        }

        guard let jsonString = Self.extractFirstJSONObject(from: combinedOutput),
              let data = jsonString.data(using: .utf8)
        else {
            throw Error.jsonPayloadMissing(output: combinedOutput)
        }

        let decoder = JSONDecoder()
        return try decoder.decode(T.self, from: data)
    }

    private static func extractFirstJSONObject(from output: String) -> String? {
        guard let firstBraceIndex = output.firstIndex(of: "{") else { return nil }
        var depth = 0
        var currentIndex = firstBraceIndex
        while currentIndex < output.endIndex {
            let character = output[currentIndex]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(output[firstBraceIndex...currentIndex])
                }
            }
            output.formIndex(after: &currentIndex)
        }
        return nil
    }
}
