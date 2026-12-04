import Darwin
import Foundation
import Testing
@testable import PeekabooCLI

struct MCPStdioEOFTests {
    @Test(.timeLimit(.minutes(1)))
    func `one-shot stdio request flushes its response before EOF exit`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI runtime tests.")
            return
        }

        let request = #"{"jsonrpc":"2.0","method":"tools/list","id":1}"# + "\n"
        let result = try await TestChildProcess.runPeekaboo(
            ["mcp", "--no-remote"],
            standardInput: request
        )

        #expect(result.status == .exited(0))
        #expect(result.standardError.isEmpty)

        let responseLine = try #require(result.standardOutput.split(separator: "\n").first)
        let responseData = Data(responseLine.utf8)
        let response = try #require(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        #expect(response["jsonrpc"] as? String == "2.0")
        #expect(response["id"] as? Int == 1)
        #expect(response["result"] != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `one-shot malformed ID request flushes its protocol error before EOF exit`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI runtime tests.")
            return
        }

        let request = #"{"jsonrpc":"2.0","id":7}"# + "\n"
        let result = try await TestChildProcess.runPeekaboo(
            ["mcp", "--no-remote"],
            standardInput: request
        )

        #expect(result.status == .exited(0))
        let responseLine = try #require(result.standardOutput.split(separator: "\n").last)
        let responseData = Data(responseLine.utf8)
        let response = try #require(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        #expect(response["jsonrpc"] as? String == "2.0")
        #expect(response["id"] as? Int == 7)
        let error = try #require(response["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32700)
    }

    @Test(.timeLimit(.minutes(1)))
    func `clipboard stdout path refusal preserves JSON-RPC stream and filesystem`() async throws {
        guard TestChildProcess.canLocatePeekabooBinary() else {
            Issue.record("Build peekaboo (or set PEEKABOO_CLI_BINARY) before running CLI runtime tests.")
            return
        }

        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-mcp-clipboard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        let callRequest =
            #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"clipboard","# +
            #""arguments":{"action":"get","outputPath":"-"}},"id":41}"#
        let listRequest = #"{"jsonrpc":"2.0","method":"tools/list","id":42}"#
        let request = "\(callRequest)\n\(listRequest)\n"
        let child = try await TestChildProcess.runPeekaboo(
            ["mcp", "--no-remote"],
            workingDirectory: workingDirectory,
            standardInput: request
        )

        #expect(child.status == .exited(0))
        #expect(child.standardError.isEmpty)
        let lines = child.standardOutput.split(separator: "\n")
        #expect(lines.count == 2)

        var responses: [Int: [String: Any]] = [:]
        for line in lines {
            let data = Data(line.utf8)
            let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let id = try #require(response["id"] as? Int)
            responses[id] = response
        }

        let refusal = try #require(responses[41]?["result"] as? [String: Any])
        #expect(refusal["isError"] as? Bool == true)
        let metadata = try #require(refusal["_meta"] as? [String: Any])
        #expect(metadata["effect"] as? String == "refused")
        #expect(metadata["error_code"] as? String == "MCP_CLIPBOARD_STDOUT_UNAVAILABLE")
        #expect(metadata["mutation_dispatched"] as? Bool == false)
        #expect(metadata["retry_safe"] as? Bool == true)
        let content = try #require(refusal["content"] as? [[String: Any]])
        let message = try #require(content.first?["text"] as? String)
        #expect(message.contains("stdout carries JSON-RPC"))
        #expect(responses[42]?["result"] != nil)

        let literalDash = workingDirectory.appendingPathComponent("-")
        #expect(!FileManager.default.fileExists(atPath: literalDash.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: workingDirectory.path).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [SIGTERM, SIGINT])
    func `native stdio server exits normally on signal with stdin open`(signalNumber: Int32) async throws {
        try await MCPServeSignalHarness.withServer { child in
            let sleepRequest = #"{"jsonrpc":"2.0","method":"tools/call","# +
                #""params":{"name":"sleep","arguments":{"duration":60000}},"id":11}"#
            try child.sendRequest(sleepRequest)
            try child.sendRequest(#"{"jsonrpc":"2.0","method":"ping","id":12}"#)
            try await child.waitForResponse(id: 12)
            #expect(!child.hasResponse(id: 11))

            try child.sendSignal(signalNumber)
            let exit = try await child.waitForExit()

            // Stdin stays open and the sleep has not had time to finish.
            #expect(exit.reason == .exit)
            #expect(exit.status == 0)
        }
    }

    @Test
    @MainActor
    func `signal received before serve task installation cancels the task on installation`() async {
        let state = MCPServeSignalState()
        state.cancelServeTaskForSignal(SIGTERM)
        let serveTask = Task<Void, any Error> { try Task.checkCancellation() }
        state.store(serveTask)
        defer { state.clear() }

        await #expect(throws: CancellationError.self) { try await serveTask.value }
    }

    @Test
    @MainActor
    func `a repeated signal forces termination while the first only cancels the serve task`() async {
        let terminations = MCPServeSignalRecorder()
        let state = MCPServeSignalState(forceTerminate: { terminations.record($0) })
        let serveTask = Task<Void, any Error> { try await Task.sleep(for: .seconds(60)) }
        state.store(serveTask)
        defer { state.clear() }

        state.cancelServeTaskForSignal(SIGTERM)
        await #expect(throws: CancellationError.self) { try await serveTask.value }
        #expect(terminations.signals.isEmpty)

        // The drain is unbounded; a second signal must still be able to end the process.
        state.cancelServeTaskForSignal(SIGINT)
        #expect(terminations.signals == [SIGINT])
        #expect(state.receivedSignalNumber == SIGTERM)
    }
}

private final class MCPServeSignalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var recorded: [Int32] = []

    nonisolated var signals: [Int32] {
        self.lock.withLock { self.recorded }
    }

    nonisolated func record(_ signalNumber: Int32) {
        self.lock.withLock { self.recorded.append(signalNumber) }
    }
}

/// Holds stdin open while sending signals to the native stdio server.
private final class MCPServeSignalHarness: @unchecked Sendable {
    private let process: Process
    private let stdinHandle: FileHandle
    private let stdoutHandle: FileHandle
    private let stderrHandle: FileHandle
    private let lock = NSLock()
    private nonisolated(unsafe) var stdoutData = Data()
    private nonisolated(unsafe) var stderrData = Data()

    private init(process: Process, stdinHandle: FileHandle, stdoutHandle: FileHandle, stderrHandle: FileHandle) {
        self.process = process
        self.stdinHandle = stdinHandle
        self.stdoutHandle = stdoutHandle
        self.stderrHandle = stderrHandle
    }

    static func withServer(_ body: @MainActor (MCPServeSignalHarness) async throws -> Void) async throws {
        let child = try MCPServeSignalHarness.launch()
        do {
            try await body(child)
            await child.terminateForCleanup()
        } catch {
            await child.terminateForCleanup()
            throw error
        }
    }

    static func launch() throws -> MCPServeSignalHarness {
        let binary = try TestChildProcess.peekabooBinaryURL()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let process = Process()
        process.executableURL = binary
        process.arguments = ["mcp", "--no-remote"]
        var environment = ProcessInfo.processInfo.environment
        environment["PEEKABOO_NO_REMOTE"] = "1"
        process.environment = environment
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let harness = MCPServeSignalHarness(
            process: process,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            stderrHandle: stderrPipe.fileHandleForReading
        )
        try process.run()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                harness.appendStdout(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                harness.appendStderr(chunk)
            }
        }
        return harness
    }

    func sendRequest(_ request: String) throws {
        try self.stdinHandle.write(contentsOf: Data("\(request)\n".utf8))
    }

    func waitForResponse(id: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !self.hasResponse(id: id) {
            guard self.process.isRunning, ContinuousClock.now < deadline else {
                throw RuntimeError("MCP server did not answer ping: \(self.collectedStderr())")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let response = try #require(self.response(id: id))
        try #require(response["result"] != nil)
    }

    func sendSignal(_ signalNumber: Int32) throws {
        try #require(self.process.isRunning)
        let expected = try #require(self.process.executableURL).resolvingSymlinksInPath()
        let capacity = 4 * Int(MAXPATHLEN) // PROC_PIDPATHINFO_MAXSIZE is unavailable in Swift.
        var path = [UInt8](repeating: 0, count: capacity)
        try #require(proc_pidpath(self.process.processIdentifier, &path, UInt32(capacity)) > 0)
        let executablePath = try #require(String(bytes: path.prefix { $0 != 0 }, encoding: .utf8))
        let actual = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        // Send the signal to Peekaboo itself, since a launcher can report its own exit status.
        try #require(actual.path == expected.path)
        try #require(kill(self.process.processIdentifier, signalNumber) == 0)
    }

    func waitForExit() async throws -> (status: Int32, reason: Process.TerminationReason) {
        let deadline = ContinuousClock.now + .seconds(10)
        while self.process.isRunning {
            guard ContinuousClock.now < deadline else {
                throw RuntimeError("MCP server did not exit after signal: \(self.collectedStderr())")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return (self.process.terminationStatus, self.process.terminationReason)
    }

    func terminateForCleanup() async {
        if self.process.isRunning {
            _ = kill(self.process.processIdentifier, SIGKILL)
            let start = Date()
            while self.process.isRunning, Date().timeIntervalSince(start) < 5 {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        self.stdoutHandle.readabilityHandler = nil
        self.stderrHandle.readabilityHandler = nil
        try? self.stdinHandle.close()
    }

    func hasResponse(id: Int) -> Bool {
        self.response(id: id) != nil
    }

    private func response(id: Int) -> [String: Any]? {
        for line in self.collectedStdout().split(separator: "\n") {
            let response = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            if response?["id"] as? Int == id {
                return response
            }
        }
        return nil
    }

    /// Nonisolated boundary: these touch only the lock and the
    /// nonisolated(unsafe) byte buffers, so the nonisolated pipe
    /// readabilityHandler can call them while the harness otherwise keeps
    /// the test target default isolation.
    private nonisolated func appendStdout(_ chunk: Data) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.stdoutData.append(chunk)
    }

    private nonisolated func appendStderr(_ chunk: Data) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.stderrData.append(chunk)
    }

    private nonisolated func collectedStdout() -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        return String(bytes: self.stdoutData, encoding: .utf8) ?? ""
    }

    private nonisolated func collectedStderr() -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        return String(bytes: self.stderrData, encoding: .utf8) ?? ""
    }
}
