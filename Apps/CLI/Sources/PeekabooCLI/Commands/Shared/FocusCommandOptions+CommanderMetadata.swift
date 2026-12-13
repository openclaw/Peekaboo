import Commander

extension FocusCommandOptions {
    static func commanderSignature(
        includeForeground: Bool = true,
        includeAutoFocusControl: Bool = true,
        includeBackgroundDelivery: Bool = false
    ) -> CommandSignature {
        var flags: [FlagDefinition] = []
        if includeForeground {
            flags.append(.commandFlag(
                "foreground",
                help: "Focus the target and use foreground delivery where supported"
            ))
        }
        flags.append(contentsOf: [
            .commandFlag(
                "spaceSwitch",
                help: "Switch to the window's Space if on a different Space"
            ),
            .commandFlag(
                "bringToCurrentSpace",
                help: "Bring window to current Space instead of switching"
            ),
        ])
        if includeAutoFocusControl {
            flags.append(.commandFlag(
                "noAutoFocus",
                help: "Disable automatic focus before interaction"
            ))
        }
        if includeBackgroundDelivery {
            flags.append(.commandFlag(
                "focusBackground",
                help: "Deprecated compatibility alias; targeted background delivery is already the default"
            ))
        }

        return CommandSignature(
            options: [
                .commandOption(
                    "focusTimeout",
                    help: "Focus timeout; bare values are milliseconds, or use ms/s suffixes"
                ),
                .commandOption(
                    "focusRetryCount",
                    help: "Number of retries for focus operations"
                ),
            ],
            flags: flags
        )
    }
}
