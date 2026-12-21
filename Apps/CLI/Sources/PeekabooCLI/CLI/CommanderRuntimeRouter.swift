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
        if Self.handleRootEarlyExitRequest(arguments: trimmedArgs) {
            throw ExitCode.success
        }
        if let migrationError = CommanderMigrationAdvisor.commandError(for: trimmedArgs) {
            throw migrationError
        }
        if try Self.handleHelpRequest(arguments: trimmedArgs, cache: cache) {
            throw ExitCode.success
        }
        guard let root = cache.root(named: rootName) else {
            throw CommanderProgramError.unknownCommand(rootName)
        }
        if try Self.handleBareInvocation(arguments: trimmedArgs, descriptor: root) {
            throw ExitCode.success
        }
        let program = Program(descriptors: [root.metadata])
        let invocation: CommandInvocation
        do {
            invocation = try program.resolve(arguments: self.normalizedDefaultSubcommandArguments(trimmedArgs))
        } catch let error as CommanderProgramError {
            let shouldAdviseOptions = switch error {
            case .parsingError:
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
        return CommanderResolvedCommand(
            metadata: match.descriptor.metadata,
            type: match.descriptor.type,
            parsedValues: invocation.parsedValues
        )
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

    private static func handleHelpRequest(
        arguments: [String],
        cache: CommanderRegistryBuilder.Cache
    ) throws -> Bool {
        let tokens: [String]
        if arguments.first?.caseInsensitiveCompare("help") == .orderedSame {
            tokens = Array(arguments.dropFirst())
        } else {
            let searchable = arguments.prefix { $0 != "--" }
            guard let index = searchable.firstIndex(where: Self.isHelpToken) else { return false }
            tokens = Array(searchable.prefix(upTo: index))
        }

        let path = self.droppingLeadingRuntimeOptions(from: tokens)
        guard let name = path.first else {
            self.printRootHelp()
            return true
        }
        guard let root = cache.root(named: name) else {
            throw CommanderProgramError.unknownCommand(path.joined(separator: " "))
        }
        let match = self.matchingPrefix(of: path, from: root)
        self.printCommandHelp(match.descriptor, path: match.path)
        return true
    }

    private static func handleRootEarlyExitRequest(arguments: [String]) -> Bool {
        let searchable = Array(arguments.prefix { $0 != "--" })
        guard let index = searchable.firstIndex(where: { self.isHelpToken($0) || self.isVersionToken($0) }) else {
            return false
        }
        guard self.containsOnlyLeadingRuntimeOptions(Array(searchable.prefix(index))) else { return false }

        let token = searchable[index]
        if self.isHelpToken(token) {
            self.printRootHelp()
            return true
        }

        let jsonTokens = Set(["--json", "-j", "--json-output", "--jsonOutput"])
        if searchable.contains(where: jsonTokens.contains) {
            outputSuccessCodable(data: Version.metadata, logger: .shared)
        } else {
            print(Version.fullVersion)
        }
        return true
    }

    private static let runtimeValueOptionNames: Set<String> = {
        let signature = CommandSignature().withPeekabooRuntimeFlags().flattened()
        return Set(signature.options.flatMap { option in
            option.names.map(\.commandLineToken)
        })
    }()

    private static let runtimeFlagNames: Set<String> = {
        let signature = CommandSignature().withPeekabooRuntimeFlags().flattened()
        return Set(signature.flags.flatMap { flag in
            flag.names.map(\.commandLineToken)
        })
    }()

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

    /// Empty-input detection must not inherit root help/version's intentional tolerance for unknown options.
    private static func containsOnlyRecognizedRuntimeOptions(_ tokens: [String]) -> Bool {
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            let components = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(components[0])
            if self.runtimeFlagNames.contains(name) {
                guard components.count == 1 else { return false }
                index += 1
                continue
            }
            guard self.runtimeValueOptionNames.contains(name) else { return false }
            if components.count == 2 {
                guard !components[1].isEmpty else { return false }
                index += 1
                continue
            }
            index += 1
            guard index < tokens.count, !tokens[index].hasPrefix("-") else { return false }
            index += 1
        }
        return true
    }

    private static func droppingLeadingRuntimeOptions(from tokens: [String]) -> [String] {
        var index = 0
        while index < tokens.count, tokens[index].hasPrefix("-") {
            let token = tokens[index]
            index += 1
            if self.runtimeOptionConsumesFollowingValue(token), index < tokens.count {
                index += 1
            }
        }
        return Array(tokens.dropFirst(index))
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
