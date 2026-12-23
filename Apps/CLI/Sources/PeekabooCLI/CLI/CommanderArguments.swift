import Commander

struct CommanderArguments {
    let tokens: [String]
    private let isAction: Bool
    private let childArguments: ArraySlice<String>

    init(_ arguments: [String], captureAction: Bool) {
        self.isAction = captureAction
        guard captureAction,
              let index = arguments.prefix(while: { $0 != "--" })
                  .firstIndex(where: { $0 == "--command" || $0.hasPrefix("--command=") })
        else {
            self.tokens = arguments
            self.childArguments = []
            return
        }
        let end = min(arguments.count, index + (arguments[index] == "--command" ? 2 : 1))
        self.tokens = Array(arguments[..<end])
        self.childArguments = arguments[end...]
    }

    func validated(_ values: ParsedValues, signature: CommandSignature) throws(CommanderError) -> ParsedValues {
        var result = values
        if self.isAction, values.options["command"] != nil {
            result.options["command"]?.append(contentsOf: self.childArguments)
        } else if self.isAction, values.positional.isEmpty {
            throw .missingArgument("command")
        }
        let targets = self.isAction ? values.positional.prefix(1) : values.positional[...]
        for (index, value) in targets.enumerated() where value.allSatisfy(\.isWhitespace) {
            let arguments = signature.arguments
            throw .missingArgument(arguments[min(index, arguments.count - 1)].label)
        }
        return result
    }
}
