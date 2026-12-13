import Foundation
import Subprocess
#if canImport(System)
import System
#else
import SystemPackage
#endif

enum TestChildProcess {
    enum Executable {
        case desktopFixture
        case shipping
    }

    struct Result {
        let standardOutput: String
        let standardError: String
        let status: TerminationStatus
    }

    static func runPeekaboo(
        _ arguments: [String],
        executable: Executable = .desktopFixture,
        environment extraEnvironment: [String: String] = [:],
        executablePathOverride: String? = nil,
        workingDirectory: URL? = nil,
        standardInput: String? = nil,
        isolateFromRemoteHosts: Bool = true
    ) async throws -> Result {
        let binaryURL = try Self.peekabooBinaryURL(executable)
        var environmentOverrides: [Environment.Key: String?] = [:]

        // Keep CLI runtime smoke tests deterministic: avoid opportunistically switching to
        // a remote GUI runtime when a bridge socket happens to exist on the machine.
        if let envKey = Environment.Key(rawValue: "PEEKABOO_NO_REMOTE") {
            if isolateFromRemoteHosts, extraEnvironment["PEEKABOO_NO_REMOTE"] == nil {
                environmentOverrides[envKey] = "1"
            } else if !isolateFromRemoteHosts {
                environmentOverrides.updateValue(nil, forKey: envKey)
            }
        }

        for (key, value) in extraEnvironment {
            if let envKey = Environment.Key(rawValue: key) {
                environmentOverrides[envKey] = value
            }
        }
        let environment = Environment.inherit.updating(environmentOverrides)

        if let standardInput {
            let collected = try await Subprocess.run(
                .path(FilePath(binaryURL.path)),
                arguments: Arguments(
                    executablePathOverride: executablePathOverride,
                    remainingValues: arguments
                ),
                environment: environment,
                workingDirectory: workingDirectory.map { FilePath($0.path) },
                input: .string(standardInput, using: UTF8.self),
                output: .string(limit: .max),
                error: .string(limit: .max)
            )
            return Result(
                standardOutput: collected.standardOutput,
                standardError: collected.standardError,
                status: collected.terminationStatus
            )
        }

        let collected = try await Subprocess.run(
            .path(FilePath(binaryURL.path)),
            arguments: Arguments(
                executablePathOverride: executablePathOverride,
                remainingValues: arguments
            ),
            environment: environment,
            workingDirectory: workingDirectory.map { FilePath($0.path) },
            output: .string(limit: .max),
            error: .string(limit: .max)
        )
        return Result(
            standardOutput: collected.standardOutput,
            standardError: collected.standardError,
            status: collected.terminationStatus
        )
    }

    static func peekabooBinaryURL(_ executable: Executable = .shipping) throws -> URL {
        if executable == .shipping, let override = ProcessInfo.processInfo.environment["PEEKABOO_CLI_BINARY"],
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }

        let packageRoot = Self.packageRootURL()
        let potentialPaths = [
            packageRoot.appendingPathComponent(Self.currentArchitectureBuildPath),
            packageRoot.appendingPathComponent(".build/debug/peekaboo"),
            packageRoot.appendingPathComponent(Self.fallbackArchitectureBuildPath)
        ]

        let binaries = potentialPaths.map { url in
            switch executable {
            case .desktopFixture: url.deletingLastPathComponent().appendingPathComponent("DesktopLaneCLI")
            case .shipping: url
            }
        }
        if let match = binaries.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return match
        }

        throw RuntimeError(
            "Unable to locate peekaboo binary. Checked: \n\(binaries.map(\.path).joined(separator: "\n"))"
        )
    }

    static func canLocatePeekabooBinary() -> Bool {
        (try? self.peekabooBinaryURL()) != nil
    }

    private static func packageRootURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        // .../Apps/CLI/Tests/CLIRuntimeTests/Support/TestChildProcess.swift
        for _ in 0..<4 {
            url.deleteLastPathComponent()
        }
        return url
    }

    private static var currentArchitectureBuildPath: String {
        #if arch(arm64)
        ".build/arm64-apple-macosx/debug/peekaboo"
        #elseif arch(x86_64)
        ".build/x86_64-apple-macosx/debug/peekaboo"
        #else
        ".build/debug/peekaboo"
        #endif
    }

    private static var fallbackArchitectureBuildPath: String {
        #if arch(arm64)
        ".build/x86_64-apple-macosx/debug/peekaboo"
        #else
        ".build/arm64-apple-macosx/debug/peekaboo"
        #endif
    }
}

struct RuntimeError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) {
        self.message = message
    }

    var description: String {
        self.message
    }
}
