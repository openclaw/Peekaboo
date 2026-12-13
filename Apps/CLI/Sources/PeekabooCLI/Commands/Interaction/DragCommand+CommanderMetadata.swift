import Commander

extension DragCommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "from",
                    help: "Starting element ID or coordinates as 'x,y'"
                ),
                .commandOption(
                    "to",
                    help: "Target element ID or coordinates as 'x,y'"
                ),
                .commandOption(
                    "toApp",
                    help: "Target application (e.g., 'Trash', 'Finder')"
                ),
                .commandOption(
                    "snapshot",
                    help: "Snapshot ID for element resolution, or 'latest'"
                ),
                .commandOption(
                    "duration",
                    help: "Drag duration; bare values are milliseconds, or use ms/s suffixes"
                ),
                .commandOption(
                    "steps",
                    help: "Number of intermediate steps"
                ),
                .commandOption(
                    "modifiers",
                    help: "Comma-separated modifiers: cmd,shift,option,ctrl,fn"
                ),
                .commandOption(
                    "button",
                    help: "Mouse button to hold during drag (left or right)"
                ),
                .commandOption(
                    "profile",
                    help: "Movement profile (linear or human)"
                ),
            ],
            optionGroups: InteractionTargetOptions.withFocus()
        )
    }
}
