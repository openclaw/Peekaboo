import Commander

extension TypeCommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(
                    label: "text",
                    help: "Text to type",
                    isOptional: true
                ),
            ],
            options: [
                .commandOption(
                    "textOption",
                    help: "Text to type (alternative to positional argument)",
                    long: "text"
                ),
                .commandOption(
                    "snapshot",
                    help: "Snapshot ID (or explicit 'latest'); no snapshot is inferred when omitted"
                ),
                .commandOption(
                    "at",
                    help: "Exact-window focus point in x,y form; requires a fresh screenshot snapshot"
                ),
                .commandOption(
                    "coordinateSpaceOption",
                    help: "Coordinate basis: global_display_points, image_pixels, or normalized",
                    long: "coordinate-space"
                ),
                .commandOption(
                    "delay",
                    help: "Keystroke delay; bare values are milliseconds, or use ms/s suffixes"
                ),
                .commandOption(
                    "profile",
                    help: "Typing profile: linear (default) or human"
                ),
                .commandOption(
                    "wpm",
                    help: "Approximate human typing speed (words per minute)"
                ),
            ],
            flags: [
                .commandFlag(
                    "acceptDispatched",
                    help: "Accept dispatched but unverified typing as success; observe before retrying"
                ),
                .commandFlag(
                    "clear",
                    help: clearHelp
                ),
            ],
            optionGroups: InteractionTargetOptions.withFocus(includeBackgroundDelivery: true)
        )
    }
}
