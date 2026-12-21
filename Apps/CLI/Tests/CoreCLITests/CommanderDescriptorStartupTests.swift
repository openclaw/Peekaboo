import Commander
import Testing
@testable import PeekabooCLI

@MainActor
struct CommanderDescriptorStartupTests {
    private struct ExplicitCommand: ParsableCommand, CommanderSignatureProviding {
        static let commandDescription = CommandDescription(commandName: "explicit")
        static var initializations = 0
        static var signatures = 0

        init() {
            Self.initializations += 1
        }

        static func commanderSignature() -> CommandSignature {
            self.signatures += 1
            return CommandSignature()
        }
    }

    private struct ReflectedCommand: ParsableCommand {
        static let commandDescription = CommandDescription(commandName: "reflected")
        static var initializations = 0

        init() {
            Self.initializations += 1
        }
    }

    @Test
    func `static signatures do not require a command instance`() {
        let before = ExplicitCommand.initializations
        _ = CommanderRegistryBuilder.buildDescriptor(for: ExplicitCommand.self)
        #expect(ExplicitCommand.initializations == before)
    }

    private static func makeCache() -> CommanderRegistryBuilder.Cache {
        CommanderRegistryBuilder.Cache(entries: [
            .init(type: ExplicitCommand.self, category: .core),
            .init(type: ReflectedCommand.self, category: .core),
            .init(type: AppCommand.self, category: .system),
        ])
    }

    @Test(arguments: [
        [], ["--version"], ["--log-level", "debug", "-V"], ["--json", "--version"], ["--help"], ["help"],
    ])
    func `root discovery builds no descriptors`(arguments: [String]) {
        let cache = Self.makeCache()
        let signatures = ExplicitCommand.signatures
        let initializations = ReflectedCommand.initializations
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["pb"] + arguments, cache: cache)
        }
        #expect(exitCode == .success)
        #expect(ExplicitCommand.signatures == signatures)
        #expect(ReflectedCommand.initializations == initializations)
    }

    @Test
    func `routing and help skip unrelated roots`() throws {
        let cache = Self.makeCache()
        let signatures = ExplicitCommand.signatures
        let initializations = ReflectedCommand.initializations
        let resolved = try CommanderRuntimeRouter.resolve(argv: ["pb", "app", "list"], cache: cache)
        #expect(ObjectIdentifier(resolved.type) == ObjectIdentifier(AppCommand.ListSubcommand.self))
        let exitCode = #expect(throws: ExitCode.self) {
            _ = try CommanderRuntimeRouter.resolve(argv: ["pb", "help", "app", "list"], cache: cache)
        }
        #expect(exitCode == .success)
        #expect(ExplicitCommand.signatures == signatures)
        #expect(ReflectedCommand.initializations == initializations)
    }

    @Test
    func `completion and learn catalogs reuse routed descriptors`() throws {
        let cache = Self.makeCache()
        let signatures = ExplicitCommand.signatures
        let initializations = ReflectedCommand.initializations
        _ = try CommanderRuntimeRouter.resolve(argv: ["pb", "explicit"], cache: cache)
        #expect(ExplicitCommand.signatures == signatures + 1)
        #expect(ReflectedCommand.initializations == initializations)

        let document = CompletionScriptDocument
            .make(descriptors: CommanderRegistryBuilder.buildDescriptors(cache: cache))
        let summaries = CommanderRegistryBuilder.buildCommandSummaries(cache: cache)
        #expect(document.commands.map(\.name) == ["help", "app", "explicit", "reflected"])
        #expect(summaries.map(\.name) == ["explicit", "reflected", "app"])
        #expect(ExplicitCommand.signatures == signatures + 1)
        #expect(ReflectedCommand.initializations == initializations + 1)
    }
}
