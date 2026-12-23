import Commander
import Testing
@testable import PeekabooCLI

@MainActor
struct CommanderRuntimeRouterHelpPathTests {
    @Test(arguments: [
        ["peekaboo", "--junk", "--help"],
        ["peekaboo", "--junk", "-h"],
        ["peekaboo", "--json", "--help"],
        ["peekaboo", "help", "--junk"],
        ["peekaboo", "--junk", "--version"],
        ["peekaboo", "--junk", "-V"],
        ["peekaboo", "--json", "--version"],
        ["peekaboo", "--log-level", "debug", "--version"],
        ["peekaboo", "--logLevel=debug", "-V"],
        ["peekaboo", "--bridge-socket", "/tmp/missing.sock", "--help"],
        ["peekaboo", "--input-strategy", "actionOnly", "-h"],
    ])
    func `root early-exit flags ignore preceding root options`(arguments: [String]) {
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: arguments)
        }
        #expect(exitCode == .success)
    }

    @Test
    func `help resolves longest matching command prefix`() {
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "help", "app", "list", "extra-token"])
        }
        #expect(exitCode == .success)
    }

    @Test
    func `help ignores option-like trailing tokens`() {
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "help", "app", "quit", "--pid", "123"])
        }
        #expect(exitCode == .success)
    }

    @Test(arguments: [
        ["peekaboo", "--junk", "click", "--help"],
        ["peekaboo", "--junk", "app", "--help"],
        ["peekaboo", "--unknown=1", "app", "list", "--help"],
    ])
    func `option-leading command help retains the command path`(arguments: [String]) {
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: arguments)
        }
        #expect(exitCode == .success)
    }

    @Test
    func `help before the terminator wins over capture action arguments`() {
        #expect(throws: ExitCode.success) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "capture", "action", "--command", "echo", "-h"])
        }
    }

    @Test
    func `help tokens after double dash stay in capture action command tail`() throws {
        let resolved = try CommanderRuntimeRouter.resolve(
            argv: ["peekaboo", "capture", "action", "--", "/bin/echo", "--help"]
        )

        #expect(ObjectIdentifier(resolved.type) == ObjectIdentifier(CaptureActionCommand.self))
        #expect(resolved.parsedValues.positional == ["/bin/echo", "--help"])
        #expect(resolved.parsedValues.options["command"] == nil)
    }

    @Test(arguments: [
        ["peekaboo", "--help", "does-not-exist"],
        ["peekaboo", "does-not-exist", "--help"],
        ["peekaboo", "--junk", "does-not-exist", "--help"],
    ])
    func `unknown command with a help flag falls back to root help`(arguments: [String]) throws {
        #expect(try CommanderRuntimeRouter.helpPath(arguments: Array(arguments.dropFirst())) == [])
        #expect(throws: ExitCode.success) {
            _ = try CommanderRuntimeRouter.resolve(argv: arguments)
        }
    }

    @Test
    func `explicit help reports an unknown command without executing it`() {
        #expect(throws: CommanderProgramError.unknownCommand("does-not-exist")) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "help", "does-not-exist"])
        }
    }

    @Test(arguments: [
        ["peekaboo", "--log-level", "--help"],
        ["peekaboo", "--logLevel", "--help"],
        ["peekaboo", "--bridge-socket", "--help"],
        ["peekaboo", "--bridgeSocket", "--help"],
        ["peekaboo", "--input-strategy", "--help"],
        ["peekaboo", "--inputStrategy", "--help"],
    ])
    func `help wins even when a runtime option is missing its value`(arguments: [String]) {
        #expect(throws: ExitCode.success) {
            _ = try CommanderRuntimeRouter.resolve(argv: arguments)
        }
    }

    @Test(arguments: [
        ["--help", "capture", "video"],
        ["capture", "-h", "video"],
        ["capture", "video", "fixture.mp4", "--path", "--help"],
        ["--bridge-socket", "--help", "capture", "video"],
        ["--bridge-socket", "--input-strategy", "actionOnly", "capture", "video", "--help"],
        ["--bridge-socket", "", "capture", "video", "-h"],
        ["help", "capture", "video", "--path", ""],
    ])
    func `help finds the deepest command without binding values`(arguments: [String]) throws {
        #expect(try CommanderRuntimeRouter.helpPath(arguments: arguments) == ["capture", "video"])
        #expect(throws: ExitCode.success) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo"] + arguments)
        }
    }

    @Test(arguments: [
        ["config", "credential", "set", "FIXTURE", "--help"],
        ["config", "credential", "set", "FIXTURE", "-h"],
        ["config", "provider", "add", "fixture", "--api-key", "--help"],
    ])
    func `credential help exits before binding deprecated argv inputs`(arguments: [String]) throws {
        #expect(try CommanderRuntimeRouter.helpPath(arguments: arguments) == Array(arguments.prefix(3)))
        #expect(throws: ExitCode.success) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo"] + arguments)
        }
    }

    @Test(arguments: [
        ["peekaboo", "--log-level=--help"],
        ["peekaboo", "--logLevel=--help"],
    ])
    func `attached help token remains a runtime option value`(arguments: [String]) {
        let error = #expect(throws: CommanderProgramError.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: arguments)
        }
        #expect(error == .unknownCommand(arguments[1]))
    }

    @Test
    func `early-exit flags after double dash remain ordinary arguments`() {
        do {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "--junk", "--", "--help"])
            Issue.record("Expected an argument error")
        } catch let exitCode as ExitCode {
            #expect(exitCode != .success)
        } catch {
            // Any ordinary parser error proves the root help short-circuit did not run.
        }
    }

    @Test
    func `leaf version remains an option error`() {
        do {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo", "click", "--version"])
            Issue.record("Expected an option error")
        } catch let exitCode as ExitCode {
            #expect(exitCode != .success)
        } catch {
            // Expected: version is a root early-exit flag, not a leaf command option.
        }
    }
}
