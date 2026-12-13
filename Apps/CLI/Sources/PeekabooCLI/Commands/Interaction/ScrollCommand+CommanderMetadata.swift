import Commander

extension ScrollCommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "direction",
                    help: "Scroll direction: up, down, left, or right"
                ),
                .commandOption(
                    "amount",
                    help: "Number of native scroll units or wheel ticks"
                ),
                .commandOption(
                    "on",
                    help: "Element ID to scroll on (from 'see' command)"
                ),
                .commandOption(
                    "snapshot",
                    help: "Explicit fresh screenshot snapshot required with --at; --on may use 'latest' or omit it"
                ),
                .commandOption(
                    "at",
                    help: "Background x,y coordinates relative to the captured window; mutually exclusive with --on"
                ),
                .commandOption(
                    "delay",
                    help: "Scroll delay; bare values are milliseconds, or use ms/s suffixes"
                ),
            ],
            flags: [
                .commandFlag(
                    "global",
                    help: "Interpret --at as global display points (still exact-window background delivery)"
                ),
                .commandFlag(
                    "smooth",
                    help: "Use smooth scrolling with smaller increments"
                ),
            ],
            optionGroups: InteractionTargetOptions.withFocus()
        )
    }
}
