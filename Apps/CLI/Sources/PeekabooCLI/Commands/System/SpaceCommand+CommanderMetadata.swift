import Commander

extension ListSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            flags: [
                .commandFlag(
                    "detailed",
                    help: "Include detailed window information"
                ),
            ]
        )
    }
}

extension SwitchSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "to",
                    help: "Space number to switch to (1-based)"
                ),
            ],
            flags: [
                .commandFlag(
                    "foreground",
                    help: "Required explicit consent to switch the visible Space"
                ),
            ]
        )
    }
}

extension MoveWindowSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "app",
                    help: "Target application name, bundle ID, or 'PID:12345'"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID"
                ),
                .commandOption(
                    "windowId",
                    help: "Target window by CoreGraphics window ID"
                ),
                .commandOption(
                    "windowTitle",
                    help: "Target window by title"
                ),
                .commandOption(
                    "windowIndex",
                    help: "Target window by index"
                ),
                .commandOption(
                    "to",
                    help: "Space number to move window to (1-based)"
                ),
            ],
            flags: [
                .commandFlag(
                    "toCurrent",
                    help: "Move window to current Space"
                ),
                .commandFlag(
                    "follow",
                    help: "Switch to the target Space after moving"
                ),
                .commandFlag(
                    "foreground",
                    help: "Required explicit consent when --follow switches the visible Space"
                ),
            ]
        )
    }
}
