import Commander

extension MenuCommand.ClickSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "item",
                    help: "Menu item to click"
                ),
                .commandOption(
                    "path",
                    help: "Menu path for nested items"
                ),
            ],
            flags: [
                .commandFlag(
                    "foreground",
                    help: "Allow frontmost-menu targeting or focus a target; background clicks require --app/--pid"
                ),
            ],
            optionGroups: InteractionTargetOptions.withFocus(includeForeground: false)
        )
    }
}

extension MenuCommand.ListSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            flags: [
                .commandFlag(
                    "includeDisabled",
                    help: "Include disabled menu items"
                ),
                .commandFlag(
                    "foreground",
                    help: "Focus the target before listing its menu"
                ),
            ],
            optionGroups: InteractionTargetOptions.withFocus(includeForeground: false)
        )
    }
}
