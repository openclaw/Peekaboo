import Commander
import Foundation
import Testing
@testable import PeekabooCLI

@MainActor
struct CommanderArgumentPolicyTests {
    @Test
    func `registered targets`() throws {
        var count = 0
        func visit(_ descriptor: CommanderCommandDescriptor, path: [String]) throws {
            let path = path + [descriptor.metadata.name]
            let signature = descriptor.metadata.signature
            let targets = signature.arguments.map { _ in "fixture" }
            let options = signature.options.filter { !$0.isOptional }.flatMap { [$0.names[0].commandLineToken, "x"] }
            for (index, argument) in signature.arguments.enumerated() {
                count += 1
                for blank in ["", "  ", "\n"] {
                    var args = targets
                    args[index] = blank
                    #expect(throws: CommanderProgramError.parsingError(.missingArgument(argument.label))) {
                        _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo"] + path + options + args)
                    }
                }
                for helper in ["--help", "-h"] {
                    #expect(try CommanderRuntimeRouter.helpPath(arguments: path + targets + [helper]) == path)
                }
            }
            for child in descriptor.subcommands {
                try visit(child, path: path)
            }
        }
        for root in CommanderRegistryBuilder.buildDescriptors() {
            try visit(root, path: [])
        }
        print("Checked \(count) positional targets")
        #expect(count > 0)
    }

    @Test
    func `registered values`() throws {
        var count = 0
        var spellings = 0
        var boundaries = 0
        var commands = 0
        func visit(_ descriptor: CommanderCommandDescriptor, path: [String]) throws {
            let path = path + [descriptor.metadata.name]
            commands += 1
            let signature = descriptor.metadata.signature
            let parser = CommandParser(signature: signature)
            let options = signature.options
            let names = (options.flatMap(\.names) + signature.flags.flatMap(\.names)).map(\.commandLineToken)
            let required = signature.arguments.filter { !$0.isOptional }.map { _ in "target" }
                + options.filter { !$0.isOptional }.flatMap { [$0.names[0].commandLineToken, "value"] }
            for option in options {
                count += 1
                for spelling in option.names.map(\.commandLineToken) {
                    spellings += 1
                    let prefix = required + [spelling]
                    let acceptsBlank = path == ["dialog", "file"] && spelling == "--path"
                    #expect(option.allowsEmptyValues == acceptsBlank)
                    for help in ["--help", "-h"] {
                        #expect(try CommanderRuntimeRouter.helpPath(arguments: path + [spelling, help]) == path)
                    }
                    let blanks = [[""], [" \t"], ["\n"], ["\u{2003}"]]
                    var invalid = [[spelling]]
                    if !acceptsBlank {
                        invalid += blanks.map { [spelling] + $0 }
                        if spelling.hasPrefix("--") {
                            invalid += [[spelling + "="], [spelling + "=  "]]
                        }
                    }
                    for boundary in names + ["--help", "-h", "--unknown-flag"] {
                        invalid.append([spelling, boundary])
                        if names.contains(boundary) {
                            invalid.append([spelling, boundary + "=x"])
                        }
                    }
                    for tokens in invalid {
                        boundaries += 1
                        do {
                            _ = try parser.parse(arguments: required + tokens)
                            Issue.record("Accepted missing value for \(path) \(tokens)")
                            return
                        } catch CommanderError.missingValue(option: spelling) {}
                    }
                    for value in ["-1.5", "-1001234567", "- first item", "-5d", "-foo bar", "-a\nb"] {
                        let values = try parser.parse(arguments: prefix + [value])
                        #expect(values.options[option.label]?.last == value)
                    }
                    if spelling.hasPrefix("--") {
                        let attached = try parser.parse(arguments: required + [spelling + "=--help"])
                        #expect(attached.options[option.label]?.last == "--help")
                    }
                }
            }
            for child in descriptor.subcommands {
                try visit(child, path: path)
            }
        }
        for root in CommanderRegistryBuilder.buildDescriptors() {
            try visit(root, path: [])
        }
        print("Checked \(commands) commands, \(count) options, \(spellings) spellings, \(boundaries) rejections")
        #expect(count > 0)
    }

    @Test(arguments: [
        ["live", "--path", ""],
        ["live", "--path="],
        ["video", "fixture.mp4", "--path", ""],
        ["live", "--bridge-socket", "  "],
    ])
    func `capture rejects before runtime`(_ arguments: [String]) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appendingPathComponent("fixture.mp4")
        let original = Data("synthetic".utf8)
        try original.write(to: fixture)
        let args = arguments.map { $0 == "fixture.mp4" ? fixture.path : $0 }
        let option = args.contains("--bridge-socket") ? "--bridge-socket" : "--path"
        let factory = CommanderRuntimeExecutor.RuntimeFactory { _ in
            Issue.record("Capture reached runtime discovery")
            throw ExitCode(1)
        }
        await #expect(throws: CommanderProgramError.parsingError(.missingValue(option: option))) {
            try await CommanderRuntimeExecutor.resolveAndRun(
                arguments: ["peekaboo", "capture"] + args,
                runtimeFactory: factory
            )
        }
        #expect(try Data(contentsOf: fixture) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["fixture.mp4"])
    }

    @Test(arguments: [
        ["--bridge-socket", "  ", "--version"],
        ["--bridge-socket="],
        ["--inputStrategy"],
        ["capture", "video", "  "],
        ["app", "quit", ""],
        ["press", "a", "\t"],
        ["capture", "action", "--", "", "echo"],
        ["capture", "action", "--"],
        ["capture", "action", "--command", " "],
        ["capture", "action", "--command", "--json"],
    ])
    func `blank targets`(_ arguments: [String]) {
        #expect(throws: CommanderProgramError.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["peekaboo"] + arguments)
        }
    }

    @Test
    func `raw child arguments stay literal`() throws {
        for tokens in [["--", "echo"], ["--command", "echo"], ["--command=echo"]] {
            let input = try CaptureActionCommand.parse(tokens + ["", " ", "--json", "--", "-h"])
            #expect(input.command == ["echo", "", " ", "--json", "--", "-h"])
        }
    }

    @Test
    func `dialog file blank path keeps current directory`() throws {
        for tokens in [["--path", ""], ["--path= "]] {
            let command = try DialogCommand.FileSubcommand.parse(tokens + ["--foreground"])
            #expect(command.path == nil)
        }
    }

    @Test
    func `dash text reaches dialog`() throws {
        let input = try DialogCommand.InputSubcommand.parse(["--text", "- milk", "--app", "Fixture"])
        #expect(input.text == "- milk")
    }
}
