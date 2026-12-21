import Commander

protocol CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature
}

struct CommanderCommandDescriptor {
    let metadata: CommandDescriptor
    let type: any ParsableCommand.Type
    let subcommands: [CommanderCommandDescriptor]
}

struct CommanderCommandSummary: Codable {
    struct Argument: Codable {
        let label: String
        let help: String?
        let isOptional: Bool
    }

    struct Option: Codable {
        let names: [String]
        let help: String?
        let parsing: String
    }

    struct Flag: Codable {
        let names: [String]
        let help: String?
    }

    let name: String
    let abstract: String
    let discussion: String?
    let arguments: [Argument]
    let options: [Option]
    let flags: [Flag]
    let subcommands: [CommanderCommandSummary]
}

@MainActor
enum CommanderRegistryBuilder {
    @MainActor
    final class Cache {
        static let shared = Cache()

        fileprivate let entries: [CommandRegistryEntry]
        fileprivate var descriptors: [ObjectIdentifier: CommanderCommandDescriptor] = [:]

        init(entries: [CommandRegistryEntry] = CommandRegistry.entries) {
            self.entries = entries
        }

        func root(named name: String) -> CommanderCommandDescriptor? {
            guard let entry = self.entries.first(where: {
                CommanderRegistryBuilder.commandName(for: $0.type) == name
            }) else { return nil }
            return CommanderRegistryBuilder.buildDescriptor(for: entry.type, cache: self)
        }
    }

    static func buildDescriptors(cache: Cache = .shared) -> [CommanderCommandDescriptor] {
        cache.entries.map { self.buildDescriptor(for: $0.type, cache: cache) }
    }

    static func buildCommandSummaries(cache: Cache = .shared) -> [CommanderCommandSummary] {
        self.buildDescriptors(cache: cache).map { CommanderCommandSummary(descriptor: $0) }
    }

    static func buildDescriptor(
        for type: any ParsableCommand.Type,
        cache: Cache = .shared
    ) -> CommanderCommandDescriptor {
        let key = ObjectIdentifier(type)
        if let cached = cache.descriptors[key] {
            return cached
        }
        let description = type.commandDescription
        let signature = self.resolveSignature(for: type)
            .flattened()
            .withPeekabooRuntimeFlags()
        let childDescriptors = description.subcommands.map { self.buildDescriptor(for: $0, cache: cache) }
        let defaultName = description.defaultSubcommand.map { self.commandName(for: $0) }
        let metadata = CommandDescriptor(
            name: commandName(for: type),
            abstract: description.abstract,
            discussion: description.discussion,
            signature: signature,
            subcommands: childDescriptors.map(\.metadata),
            defaultSubcommandName: defaultName
        )
        let descriptor = CommanderCommandDescriptor(metadata: metadata, type: type, subcommands: childDescriptors)
        cache.descriptors[key] = descriptor
        return descriptor
    }

    static func commandName(for type: any ParsableCommand.Type) -> String {
        if let explicit = type.commandDescription.commandName {
            return explicit
        }
        return String(describing: type)
    }

    private static func resolveSignature(for type: any ParsableCommand.Type) -> CommandSignature {
        if let provider = type as? any CommanderSignatureProviding.Type {
            return provider.commanderSignature()
        }
        return CommandSignature.describe(type.init())
    }
}

extension CommanderCommandSummary {
    fileprivate init(descriptor: CommanderCommandDescriptor) {
        let signature = descriptor.metadata.signature
        self.name = descriptor.metadata.name
        self.abstract = descriptor.metadata.abstract
        self.discussion = descriptor.metadata.discussion
        self.arguments = signature.arguments.map { argument in
            Argument(
                label: argument.label,
                help: argument.help,
                isOptional: argument.isOptional
            )
        }
        self.options = signature.options.map { option in
            Option(
                names: option.names
                    .filter { !$0.isAlias }
                    .map(\.cliSpelling),
                help: option.help,
                parsing: option.parsing.displayName
            )
        }
        self.flags = signature.flags.map { flag in
            Flag(
                names: flag.names
                    .filter { !$0.isAlias }
                    .map(\.cliSpelling),
                help: flag.help
            )
        }
        self.subcommands = descriptor.subcommands
            .filter { !$0.metadata.name.hasPrefix("_") }
            .map { CommanderCommandSummary(descriptor: $0) }
    }
}

extension OptionDefinition {
    nonisolated static func commandOption(
        _ label: String,
        help: String? = nil,
        long: String? = nil,
        short: Character? = nil,
        parsing: OptionParsingStrategy = .singleValue
    ) -> OptionDefinition {
        var names: [CommanderName] = []
        if let short {
            names.append(.short(short))
        }
        names.append(.long(long ?? label.commanderized()))
        return OptionDefinition.make(label: label, names: names, help: help, parsing: parsing)
    }
}

extension FlagDefinition {
    nonisolated static func commandFlag(
        _ label: String,
        help: String? = nil,
        long: String? = nil,
        short: Character? = nil
    ) -> FlagDefinition {
        var names: [CommanderName] = []
        if let short {
            names.append(.short(short))
        }
        names.append(.long(long ?? label.commanderized()))
        return FlagDefinition.make(label: label, names: names, help: help)
    }
}

extension String {
    fileprivate nonisolated func commanderized() -> String {
        guard !isEmpty else { return self }
        var scalars: [Character] = []
        for character in self {
            if character.isUppercase {
                scalars.append("-")
                scalars.append(Character(character.lowercased()))
            } else {
                scalars.append(character)
            }
        }
        return String(scalars)
    }
}

extension CommanderName {
    fileprivate var cliSpelling: String {
        switch self {
        case let .short(value), let .aliasShort(value):
            "-\(value)"
        case let .long(value), let .aliasLong(value):
            "--\(value)"
        }
    }
}

extension OptionParsingStrategy {
    fileprivate var displayName: String {
        switch self {
        case .singleValue:
            "singleValue"
        case .upToNextOption:
            "upToNextOption"
        case .remaining:
            "remaining"
        }
    }
}
