import Commander
import Foundation

struct CommanderResolvedCommand {
    let metadata: CommandDescriptor
    let type: any ParsableCommand.Type
    let parsedValues: ParsedValues
}

@MainActor
enum CommanderRuntimeRouter {
    /// Resolves full argv, including an executable name or path at index zero.
    static func resolve(
        argv: [String],
        cache: CommanderRegistryBuilder.Cache = .shared
    ) throws -> CommanderResolvedCommand {
        let trimmedArgs = Self.trimmedArguments(from: argv)
        guard let rootName = trimmedArgs.first else {
            self.printRootHelp()
            throw ExitCode.success
        }
        if try Self.handleHelpRequest(arguments: trimmedArgs, cache: cache) {
            throw ExitCode.success
        }
        if rootName.hasPrefix("-") {
            do {
                _ = try CommandParser(signature: Self.rootSignature).parse(arguments: trimmedArgs)
            } catch let error as CommanderError {
                if case .missingValue = error {
                    throw CommanderProgramError.parsingError(error)
                }
            }
        }
        if Self.handleVersionRequest(arguments: trimmedArgs) {
            throw ExitCode.success
        }
        if let migrationError = CommanderMigrationAdvisor.commandError(for: trimmedArgs) {
            throw migrationError
        }
        guard let root = cache.root(named: rootName) else {
            throw CommanderProgramError.unknownCommand(rootName)
        }
        if try Self.handleBareInvocation(arguments: trimmedArgs, descriptor: root) {
            throw ExitCode.success
        }
        let program = Program(descriptors: [root.metadata])
        let input = CommanderArguments(
            self.normalizedDefaultSubcommandArguments(trimmedArgs),
            captureAction: trimmedArgs.starts(with: ["capture", "action"])
        )
        let invocation: CommandInvocation
        do {
            invocation = try program.resolve(arguments: input.tokens)
        } catch let error as CommanderProgramError {
            let shouldAdviseOptions = switch error {
            case .parsingError(.unknownOption):
                true
            case .missingSubcommand(command: "clipboard"):
                true
            default:
                false
            }
            if shouldAdviseOptions,
               let migrationError = CommanderMigrationAdvisor.optionError(for: trimmedArgs) {
                throw migrationError
            }
            throw error
        }
        let match = self.matchingPrefix(of: invocation.path, from: root)
        guard match.path == invocation.path else {
            throw CommanderProgramError.unknownCommand(invocation.path.joined(separator: ":"))
        }
        do {
            return try CommanderResolvedCommand(
                metadata: match.descriptor.metadata,
                type: match.descriptor.type,
                parsedValues: input.validated(invocation.parsedValues, signature: invocation.descriptor.signature)
            )
        } catch {
            throw CommanderProgramError.parsingError(error)
        }
    }

    private static func matchingPrefix(
        of path: [String],
        from root: CommanderCommandDescriptor
    ) -> (descriptor: CommanderCommandDescriptor, path: [String]) {
        var descriptor = root
        var matched = [root.metadata.name]
        for token in path.dropFirst() {
            guard let child = descriptor.subcommands.first(where: { $0.metadata.name == token }) else { break }
            matched.append(token)
            descriptor = child
        }
        return (descriptor, matched)
    }

    private static func trimmedArguments(from argv: [String]) -> [String] {
        Array(argv.dropFirst())
    }

    private static func normalizedDefaultSubcommandArguments(_ arguments: [String]) -> [String] {
        guard arguments.first == "agent", arguments.count > 1 else { return arguments }
        let token = arguments[1]
        let explicitSubcommands = Set(["run", "resume", "sessions", "chat"])
        guard !token.hasPrefix("-"), !explicitSubcommands.contains(token) else { return arguments }
        var normalized = arguments
        normalized.insert("run", at: 1)
        return normalized
    }

    static func helpPath(
        arguments: [String],
        cache: CommanderRegistryBuilder.Cache = .shared
    ) throws -> [String]? {
        let tokens = arguments.prefix { $0 != "--" }
        let explicit = tokens.first?.caseInsensitiveCompare("help") == .orderedSame
        let hasHelpFlag = tokens.contains(where: Self.isHelpToken)
        guard explicit || hasHelpFlag else { return nil }
        var remaining = tokens.dropFirst(explicit ? 1 : 0)
        var path: [String] = []
        var descriptor: CommanderCommandDescriptor?
        while let token = remaining.popFirst() {
            if self.isHelpToken(token) {
                continue
            }
            if token.hasPrefix("-") {
                if self.runtimeOptionConsumesFollowingValue(token), let next = remaining.first {
                    let parser = CommandParser(signature: Self.rootSignature)
                    if next.allSatisfy(\.isWhitespace) || (try? parser.parse(arguments: [token, next])) != nil {
                        remaining.removeFirst()
                    }
                } else if descriptor != nil, !self.runtimeFlagNames.contains(token),
                          !self.runtimeValueOptionNames.contains(String(token.prefix { $0 != "=" })) {
                    break
                }
                continue
            }
            if let parent = descriptor {
                guard let child = parent.subcommands.first(where: { $0.metadata.name == token }) else { break }
                descriptor = child
            } else {
                guard let root = cache.root(named: token) else {
                    if hasHelpFlag {
                        return []
                    }
                    throw CommanderProgramError.unknownCommand(token)
                }
                descriptor = root
            }
            path.append(token)
        }
        return path
    }

    private static func handleHelpRequest(
        arguments: [String],
        cache: CommanderRegistryBuilder.Cache
    ) throws -> Bool {
        guard let path = try self.helpPath(arguments: arguments, cache: cache) else { return false }
        if let name = path.first, let root = cache.root(named: name) {
            self.printCommandHelp(self.matchingPrefix(of: path, from: root).descriptor, path: path)
        } else {
            self.printRootHelp()
        }
        return true
    }

    private static func handleVersionRequest(arguments: [String]) -> Bool {
        let searchable = Array(arguments.prefix { $0 != "--" })
        guard let index = searchable.firstIndex(where: Self.isVersionToken),
              self.containsOnlyLeadingRuntimeOptions(Array(searchable.prefix(index))) else { return false }

        let jsonTokens = Set(["--json", "-j", "--json-output", "--jsonOutput"])
        if searchable.contains(where: jsonTokens.contains) {
            outputSuccessCodable(data: Version.metadata, logger: .shared)
        } else {
            print(Version.fullVersion)
        }
        return true
    }

    private static let rootSignature = CommandSignature(
        flags: [.make(label: "version", names: [.long("version"), .short("V")])]
    ).withPeekabooRuntimeFlags()

    private static let runtimeValueOptionNames: Set<String> = Set(CommanderRuntimeRouter.rootSignature.options
        .flatMap { option in
            option.names.map(\.commandLineToken)
        })

    private static let runtimeFlagNames: Set<String> = Set(CommanderRuntimeRouter.rootSignature.flags.flatMap { flag in
        flag.names.map(\.commandLineToken)
    })

    private static func runtimeOptionConsumesFollowingValue(_ token: String) -> Bool {
        !token.contains("=") && self.runtimeValueOptionNames.contains(token)
    }

    private static func containsOnlyLeadingRuntimeOptions(_ tokens: [String]) -> Bool {
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            guard token.hasPrefix("-") else { return false }
            index += 1
            if self.runtimeOptionConsumesFollowingValue(token) {
                guard index < tokens.count else { return false }
                index += 1
            }
        }
        return true
    }

    private static func containsOnlyRecognizedRuntimeOptions(_ tokens: [String]) -> Bool {
        let signature = CommandSignature().withPeekabooRuntimeFlags()
        return (try? CommandParser(signature: signature).parse(arguments: tokens)) != nil
    }

    private static func handleBareInvocation(
        arguments: [String],
        descriptor: CommanderCommandDescriptor
    ) throws -> Bool {
        let token = descriptor.metadata.name
        let description = descriptor.type.commandDescription
        guard description.showHelpOnEmptyInvocation else { return false }
        let trailingArguments = Array(arguments.dropFirst())
        if let emptyInvocationError = CommanderEmptyInvocationPolicy.error(for: descriptor) {
            guard self.containsOnlyRecognizedRuntimeOptions(trailingArguments) else { return false }
            if !trailingArguments.contains(where: Self.isJSONOutputToken) {
                self.printCommandHelp(descriptor, path: [token])
            }
            throw emptyInvocationError
        }
        guard trailingArguments.isEmpty else { return false }
        self.printCommandHelp(descriptor, path: [token])
        if !descriptor.metadata.subcommands.isEmpty {
            throw CommanderProgramError.missingSubcommand(command: token)
        }
        return true
    }

    private static func isHelpToken(_ token: String) -> Bool {
        token == "--help" || token == "-h"
    }

    private static func isVersionToken(_ token: String) -> Bool {
        token == "--version" || token == "-V"
    }

    private static func isJSONOutputToken(_ token: String) -> Bool {
        token == "--json" || token == "-j" || token == "--json-output" || token == "--jsonOutput"
    }

    private static func printRootHelp() {
        let theme = self.makeHelpTheme()
        print(self.renderRootUsageCard(theme: theme))
        print("")

        let groupedByCategory = Dictionary(grouping: CommandRegistry.definitions(), by: \.category)

        for category in CommandRegistryEntry.Category.allCases {
            guard let commands = groupedByCategory[category], !commands.isEmpty else { continue }
            print(theme.heading(category.displayName))
            let rows = self.renderCommandList(for: commands.map { ($0.name, $0.abstract) }, theme: theme)
            rows.forEach { print($0) }
            print("")
        }

        print(self.renderGlobalFlagsSection(theme: theme))
        print("")
        print(theme.dim("Use `peekaboo help <command>` or `peekaboo <command> --help` for detailed options."))
    }

    private static func printCommandHelp(_ descriptor: CommanderCommandDescriptor, path: [String]) {
        let theme = self.makeHelpTheme()
        print(self.renderCommandHelp(descriptor, path: path, theme: theme))
    }
}
